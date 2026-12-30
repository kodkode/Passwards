import Foundation
import LocalAuthentication
import PasswardsOrchestration
import os
import PasswardsCore

/// Serves the `passwards` CLI's control channel: lists items and reads fields on
/// request. Opt-in (Developer → Command Line); only works while unlocked; and
/// every read (`get`) is gated behind a Touch ID prompt, so a program can't
/// quietly read your vault even with the socket. What a request refers to is
/// decided by `CLIResolver`.
@Observable
@MainActor
final class CLIControlController: CLIControlBackend {
    @ObservationIgnored private unowned let appState: AppState
    @ObservationIgnored private var server: CLIControlServer?
    private(set) var status = ServiceStatus.off

    init(appState: AppState) {
        self.appState = appState
    }

    static var isEnabled: Bool { DeveloperSettings.shared.commandLineEnabled }

    func startIfEnabled() {
        guard Self.isEnabled, server == nil else { return }
        let server = CLIControlServer(socketPath: CLIControlServer.defaultSocketPath(), backend: self)
        do {
            try server.start()
            self.server = server
            status = .running
        } catch {
            Logger(subsystem: "com.michael.passwards", category: "cli-control")
                .error("couldn't start: \(error.kindForLog, privacy: .public) \(String(describing: error), privacy: .private)")
            status = .failed(error.localizedDescription)
        }
    }

    func stop() {
        server?.stop()
        server = nil
        status = .off
    }

    func setEnabled(_ enabled: Bool) {
        DeveloperSettings.shared.commandLineEnabled = enabled
        if enabled { startIfEnabled() } else { stop() }
    }

    // MARK: CLIControlBackend

    func handle(_ request: CLIRequest, peer: SocketPeer) async -> CLIResponse {
        let app = RequestingApp(peer)
        // `whileUnlocked` drops the answer if the vault locks meanwhile.
        let response = await appState.core.whileUnlocked { () -> CLIResponse in
            guard let store = appState.vaultStore else { return CLIResponse(failure: .locked) }
            let resolver = CLIResolver(vaults: store.vaults, items: store.summaries)
            do {
                switch request.command {
                case .vaults:
                    record(app, "vault list", nil, .allowed)
                    return CLIResponse(vaults: resolver.vaultList())
                case .list:
                    let items = try resolver.itemList(request)
                    record(app, "item list", nil, .allowed)
                    return CLIResponse(items: items)
                case .get:
                    return try await get(request, app: app, peer: peer, store: store, resolver: resolver)
                }
            } catch {
                return CLIResponse(failure: error as? CLIFailure ?? CLIFailure(.failed, error.localizedDescription))
            }
        }
        return response ?? CLIResponse(failure: .locked)
    }

    private func get(_ request: CLIRequest, app: RequestingApp, peer: SocketPeer, store: VaultStore, resolver: CLIResolver) async throws -> CLIResponse {
        let session = appState.core.lockCount
        func checkSession() throws {
            guard appState.phase == .unlocked, appState.core.lockCount == session else { throw CLIFailure.locked }
        }
        let response = try await resolver.get(request, app: app.name, read: { await store.item(id: $0) }) { item, reason in
            let prompt = LAContext()
            let watcher = peer.onHangUp { prompt.invalidate() }
            let approved = await LocalAuthorization.request(reason: reason, context: prompt)
            watcher.cancel()
            try checkSession()
            guard approved, peer.isConnected() else {
                record(app, "item get", item.title, .denied)
                throw CLIFailure(.denied, "Not approved.")
            }
        }
        try checkSession()
        record(app, "item get", response.item?.title, .approved)
        return response
    }

    private func record(_ app: RequestingApp, _ command: String, _ subject: String?, _ outcome: DeveloperActivity.Outcome) {
        DeveloperActivityStore.shared.record(DeveloperActivity(
            tool: .commandLine, app: app.name, appBundleID: app.bundleID, command: command, subject: subject, outcome: outcome))
    }
}
