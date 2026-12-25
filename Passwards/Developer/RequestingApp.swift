import AppKit
import PasswardsCore
import UniformTypeIdentifiers

extension SocketPeer {
    /// Runs `action` once the caller stops waiting, such as after Ctrl-C in Terminal,
    /// unless the returned task is cancelled first.
    func onHangUp(_ action: @escaping @MainActor () -> Void) -> Task<Void, Never> {
        Task {
            while isConnected() { guard (try? await Task.sleep(for: .seconds(1))) != nil else { return } }
            if !Task.isCancelled { action() }
        }
    }
}

/// The program that asked for a key or a secret, as shown to the user.
struct RequestingApp {
    let name: String
    let command: String
    let bundlePath: String?
    let identity: SSHClientIdentity?
    let hasTerminal: Bool

    init(_ peer: SocketPeer) {
        let app = peer.pid.flatMap {
            ClientApp(chain: ClientProcess.ancestry(of: $0), ownBundlePath: Bundle.main.bundlePath)
        }
        name = app?.name.singleLine ?? "An unknown program"
        command = app?.command.singleLine ?? ""
        bundlePath = app?.bundlePath
        identity = app?.identity
        hasTerminal = app?.hasTerminal ?? false
    }

    var bundleID: String? { bundlePath.flatMap(Bundle.init(path:))?.bundleIdentifier }

    var icon: NSImage {
        bundlePath.map(NSWorkspace.shared.icon(forFile:)) ?? NSWorkspace.shared.icon(for: .unixExecutable)
    }
}
