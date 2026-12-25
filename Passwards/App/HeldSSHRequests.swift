import AppKit
import PasswardsCore

/// SSH requests from programs the user isn't looking at. Rather than putting a prompt
/// in the way, they wait: the menu bar icon gets a dot and its menu lists them. Being
/// let through only means that the prompt may be shown.
@Observable
final class HeldSSHRequests {
    struct Request: Identifiable {
        let id: UUID
        let keyBlob: Data
        let keyTitle: String
        let app: RequestingApp
        fileprivate let answer: CheckedContinuation<Bool, Never>
        fileprivate let watcher: Task<Void, Never>
    }

    private(set) var requests: [Request] = []

    init() {
        // Lives as long as the app.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // The user went to the program that is waiting.
            MainActor.assumeIsolated { self?.release { !Self.isInBackground($0.app) } }
        }
    }

    /// Whether a request should wait. Without the menu bar icon there would be no sign
    /// of it, and a terminal program whose window isn't known (tmux) may well be in front.
    static func shouldHold(_ app: RequestingApp) -> Bool { StatusItemController.isShown && isInBackground(app) }

    private static func isInBackground(_ app: RequestingApp) -> Bool {
        guard let path = app.bundlePath else { return !app.hasTerminal }
        return NSWorkspace.shared.frontmostApplication?.bundleURL?.path != path
    }

    /// False if the caller gave up or everything was dropped.
    func wait(keyBlob: Data, keyTitle: String, app: RequestingApp, peer: SocketPeer) async -> Bool {
        let id = UUID()
        return await withCheckedContinuation { continuation in
            let watcher = peer.onHangUp { [weak self] in self?.finish(false) { $0.id == id } }
            requests.append(Request(id: id, keyBlob: keyBlob, keyTitle: keyTitle, app: app, answer: continuation, watcher: watcher))
        }
    }

    func release(where matches: (Request) -> Bool = { _ in true }) { finish(true, where: matches) }

    /// On lock, or when the agent stops.
    func drop() { finish(false) { _ in true } }

    private func finish(_ goesOn: Bool, where matches: (Request) -> Bool) {
        let done = requests.filter(matches)
        guard !done.isEmpty else { return }
        requests.removeAll(where: matches)
        for request in done {
            request.watcher.cancel()
            request.answer.resume(returning: goesOn)
        }
    }
}
