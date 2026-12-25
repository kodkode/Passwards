import Foundation
import PasswardsOrchestration
import os
import PasswardsCore

/// An SSH Key item as the Developer page shows it. No private material.
struct AgentKey: Identifiable, Equatable {
    /// The item's ID.
    let id: String
    let title: String
    var type = ""
    var fingerprint = ""
    /// The `authorized_keys` line.
    var publicKey = ""
    /// Why the agent can't offer this key.
    var problem: String?
}

/// Owns the vault-backed SSH agent. When enabled it listens on a Unix socket
/// (point `SSH_AUTH_SOCK` at it) and serves the SSH Key items in the vault:
/// `ssh`/`git` can list and sign with them. Keys are only served while the
/// vault is unlocked, and every signature needs the user's approval, given now
/// or remembered from earlier in the same unlocked session.
@Observable
@MainActor
final class SSHAgentController: SSHAgentBackend {
    @ObservationIgnored private unowned let appState: AppState
    @ObservationIgnored private var server: SSHAgentServer?
    @ObservationIgnored private var approvals = SSHApprovals()
    @ObservationIgnored private let prompt: SSHApprovalPrompt
    /// The prompt on screen, or the last one waiting behind it.
    @ObservationIgnored private var lastPrompt: Task<Void, Never>?
    /// Requests from programs in the background, for the menu bar icon.
    let held = HeldSSHRequests()
    private(set) var status = ServiceStatus.off

    init(appState: AppState) {
        self.appState = appState
        prompt = SSHApprovalPrompt()
        onEveryLock(of: appState.core, self) { controller in
            controller.approvals.clear()
            controller.held.drop()
            controller.prompt.cancel()
            LocalAuthorization.cancelAll()
            DeveloperActivityStore.shared.vaultDidLock()
        }
    }

    static var isEnabled: Bool { DeveloperSettings.shared.sshAgentEnabled }

    /// Stable App Group container path the user exports as SSH_AUTH_SOCK.
    static func socketPath() -> String { SSHAgentServer.defaultSocketPath() }

    func startIfEnabled() {
        guard Self.isEnabled, server == nil else { return }
        let server = SSHAgentServer(socketPath: Self.socketPath(), backend: self)
        do {
            try server.start()
            self.server = server
            status = .running
        } catch {
            Self.log.error("couldn't start: \(error.kindForLog, privacy: .public) \(String(describing: error), privacy: .private)")
            status = .failed(error.localizedDescription)
        }
    }

    func stop() {
        server?.stop()
        server = nil
        status = .off
        clearApprovals()
        held.drop()
        prompt.cancel()
    }

    /// Persists the choice and starts/stops the listener.
    func setEnabled(_ enabled: Bool) {
        DeveloperSettings.shared.sshAgentEnabled = enabled
        if enabled { startIfEnabled() } else { stop() }
    }

    // MARK: Approval

    /// For when the approval settings change: a stricter choice must count at once.
    func clearApprovals() { approvals.clear() }

    private func approve(_ key: SSHApprovalPrompt.Key, blob: Data, for app: RequestingApp, peer: SocketPeer) async -> DeveloperActivity.Outcome {
        if isApproved(blob, app) { return .remembered }
        if HeldSSHRequests.shouldHold(app),
           await !held.wait(keyBlob: blob, keyTitle: key.title, app: app, peer: peer) { return .denied }
        // git and others ask several times at once. One prompt at a time, and an
        // answer that covers the next request saves its prompt.
        let previous = lastPrompt
        let answer = Task { () -> DeveloperActivity.Outcome in
            await previous?.value
            guard appState.phase == .unlocked, server != nil, peer.isConnected() else { return .denied }
            if isApproved(blob, app) { return .remembered }
            let session = appState.core.lockCount
            guard let scope = await prompt.ask(key: key, app: app, peer: peer) else { return .denied }
            guard appState.phase == .unlocked, appState.core.lockCount == session, server != nil else { return .denied }
            approvals.remember(keyBlob: blob, scope: scope, client: app.identity,
                               duration: DeveloperSettings.shared.approvalDuration.seconds, lockCount: session)
            held.release { isApproved($0.keyBlob, $0.app) }
            return .approved
        }
        lastPrompt = Task { _ = await answer.value }
        return await answer.value
    }

    private func isApproved(_ blob: Data, _ app: RequestingApp) -> Bool {
        approvals.covers(keyBlob: blob, client: app.identity, lockCount: appState.core.lockCount)
    }

    // MARK: SSHAgentBackend

    func identities() async -> [(blob: Data, comment: String)] {
        await appState.core.whileUnlocked {
            await sshItems().compactMap { item in
                guard let key = try? item.key.get() else { return nil }
                return (key.publicKeyBlob, key.comment.isEmpty ? item.summary.overview.title : key.comment)
            }
        } ?? []
    }

    func sign(keyBlob: Data, data: Data, flags: UInt32, peer: SocketPeer) async -> Data? {
        let app = RequestingApp(peer)
        let session = appState.core.lockCount
        // `whileUnlocked` drops the result if the vault locks at any point in here,
        // such as while the prompt is open.
        let signature = await appState.core.whileUnlocked { () -> Data? in
            // Only what the prompt shows is kept meanwhile, not the private key.
            guard let (itemID, shown) = await sshItems().lazy.compactMap({ item -> (String, SSHApprovalPrompt.Key)? in
                guard let key = try? item.key.get(), key.publicKeyBlob == keyBlob else { return nil }
                return (item.summary.id, .init(title: item.summary.overview.title, type: key.typeDescription,
                                               fingerprint: key.fingerprintSHA256))
            }).first else { return nil } // not one of ours
            var outcome = await approve(shown, blob: keyBlob, for: app, peer: peer)
            var signature: Data?
            if outcome != .denied {
                let item = await appState.vaultStore?.item(id: itemID)
                if appState.phase == .unlocked, appState.core.lockCount == session,
                   let item, let key = try? await Self.key(in: item).get(), key.publicKeyBlob == keyBlob,
                   appState.phase == .unlocked, appState.core.lockCount == session {
                    signature = await Task.detached { try? key.sign(data, flags: flags) }.value
                }
                if signature == nil { outcome = .failed }
            }
            guard appState.phase == .unlocked, appState.core.lockCount == session else { return nil }
            DeveloperActivityStore.shared.record(DeveloperActivity(
                tool: .ssh, app: app.name, appBundleID: app.bundleID, command: app.command,
                subject: shown.title, outcome: outcome))
            return signature
        }
        return signature ?? nil
    }

    // MARK: Keys

    /// Every SSH Key item, usable or not, for the Developer page.
    func keys() async -> [AgentKey] {
        await appState.core.whileUnlocked {
            await sshItems().map { item in
                var row = AgentKey(id: item.summary.id, title: item.summary.overview.title)
                switch item.key {
                case .success(let key):
                    row.type = key.typeDescription
                    row.fingerprint = key.fingerprintSHA256
                    row.publicKey = key.authorizedKeyLine
                case .failure(let error): row.problem = error.localizedDescription
                }
                return row
            }
        } ?? []
    }

    private struct EmptyKey: LocalizedError {
        var errorDescription: String? { "This item has no private key yet." }
    }

    /// Off the main actor: a large RSA key takes a noticeable moment.
    private static func key(in item: VaultItem) async -> Result<SSHKey, Error> {
        guard let text = item.details.firstField(ofKind: .sshKey)?.value, !text.isEmpty else { return .failure(EmptyKey()) }
        return await Task.detached { Result { try SSHKey.parse(text) } }.value
    }

    /// Decrypts every SSH Key item. Logs, without naming them, how many can't be used.
    private func sshItems() async -> [(summary: ItemSummary, key: Result<SSHKey, Error>)] {
        guard let store = appState.vaultStore else { return [] }
        let summaries = store.summaries
            .filter { $0.overview.category == .sshKey && $0.trashedAt == nil && !$0.overview.isArchived }
            .sorted { $0.overview.title.localizedStandardCompare($1.overview.title) == .orderedAscending }
        var result: [(ItemSummary, Result<SSHKey, Error>)] = []
        for summary in summaries {
            guard let item = await store.item(id: summary.id) else { continue }
            let key = await Self.key(in: item)
            if case .failure = key { Self.log.notice("item \(summary.id, privacy: .public) holds no usable key") }
            result.append((summary, key))
        }
        return result
    }

    private static let log = Logger(subsystem: "com.michael.passwards", category: "ssh-agent")
}
