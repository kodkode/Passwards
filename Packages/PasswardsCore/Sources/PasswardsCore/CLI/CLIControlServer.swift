import Foundation

/// Local control channel for the `passwards` CLI: framed JSON
/// (`CLIRequest`/`CLIResponse`) over a private Unix socket. Only runs when the
/// user enables command-line access; the backend gates every secret read behind
/// Touch ID.
public final class CLIControlServer: Sendable {
    private let server: UnixSocketServer

    public init(socketPath: String, backend: CLIControlBackend) {
        server = UnixSocketServer(path: socketPath) { message, peer in
            let response = if let request = try? JSONDecoder().decode(CLIRequest.self, from: message) {
                await backend.handle(request, peer: peer)
            } else {
                CLIResponse(failure: CLIFailure(.usage, "Passwards didn’t understand this request."))
            }
            return (try? JSONEncoder().encode(response)) ?? Data("{}".utf8)
        }
    }

    public func start() throws { try server.start() }
    public func stop() { server.stop() }

    nonisolated public static func defaultSocketPath() -> String {
        if let test = TestMode.socketPath("cli.sock") { return test }
        if let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: BrowserBridgeServer.appGroupIdentifier) {
            return container.appendingPathComponent("cli.sock").path
        }
        #if os(macOS)
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".2password-cli.sock").path
        #else
        // CLI control is a macOS-only feature; on iOS the group container always
        // resolves, so this fallback is unreachable. Kept compilable only because
        // iOS links PasswardsCore.
        return NSTemporaryDirectory() + ".2password-cli.sock"
        #endif
    }
}
