import Foundation

/// A vault-backed OpenSSH agent listening on a Unix domain socket. Point
/// `SSH_AUTH_SOCK` at `socketPath` and `ssh`/`git` will list and use the SSH
/// Key items the backend exposes. Read-only: it answers REQUEST_IDENTITIES and
/// SIGN_REQUEST and fails everything else.
///
/// Security rests on the socket being private to this user plus the backend's own
/// gating (vault unlocked, approval per signature).
public final class SSHAgentServer: Sendable {
    public let socketPath: String
    private let server: UnixSocketServer

    public init(socketPath: String, backend: SSHAgentBackend) {
        self.socketPath = socketPath
        server = UnixSocketServer(path: socketPath) { message, peer in
            await SSHAgentProtocol.handle(message, backend: backend, peer: peer)
        }
    }

    public func start() throws { try server.start() }
    public func stop() { server.stop() }

    /// The agent socket's stable location: the shared App Group container so a
    /// non-sandboxed `ssh` can reach it (falling back to the home directory in
    /// unentitled contexts like the CLI in some setups, or tests).
    nonisolated public static func defaultSocketPath() -> String {
        if let test = TestMode.socketPath("agent.sock") { return test }
        if let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: BrowserBridgeServer.appGroupIdentifier) {
            return container.appendingPathComponent("agent.sock").path
        }
        #if os(macOS)
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".2password-agent.sock").path
        #else
        // The SSH agent is a macOS-only feature; on iOS the group container
        // always resolves, so this fallback is unreachable. Kept compilable only
        // because iOS links PasswardsCore. (`homeDirectoryForCurrentUser` is
        // unavailable on iOS.)
        return NSTemporaryDirectory() + ".2password-agent.sock"
        #endif
    }
}
