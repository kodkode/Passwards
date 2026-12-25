import Foundation

/// A server saved on an SSH Key item as an ssh:// address.
public struct SSHBookmark: Identifiable, Equatable, Sendable {
    /// Opens a connection in Terminal.
    public let url: URL
    public let itemID: String
    public let keyTitle: String
    let host: String
    let user: String?
    let port: Int?

    public var id: String { itemID + url.absoluteString }

    public init?(address: String, itemID: String, keyTitle: String) {
        guard let parts = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "ssh", let host = parts.host, !host.isEmpty else { return nil }
        // Only what a server address needs, so a crafted one can't smuggle in anything
        // else: a name that starts with “-” would be read as an option.
        let user = parts.user.flatMap { $0.isEmpty ? nil : $0 }
        guard ![host, user ?? ""].contains(where: { $0.hasPrefix("-") || $0 != $0.singleLine }) else { return nil }
        var clean = URLComponents()
        clean.scheme = "ssh"
        clean.user = user
        clean.host = host
        clean.port = parts.port
        guard let url = clean.url else { return nil }
        self.url = url
        self.itemID = itemID
        self.keyTitle = keyTitle
        // An IPv6 address has brackets in a web address, but not on the command line.
        self.host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        self.user = user
        port = parts.port
    }

    /// "ssh deploy@example.com -p 2222"
    public var command: String {
        "ssh " + [user, host].compactMap { $0.map(ShellText.quoted) }.joined(separator: "@") + (port.map { " -p \($0)" } ?? "")
    }

    /// Lines for ~/.ssh/config.
    public func config(socketPath: String) -> String {
        ShellText.sshConfig(host: host, user: user, port: port, socketPath: socketPath)
    }
}
