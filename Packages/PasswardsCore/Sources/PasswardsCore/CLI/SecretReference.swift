import Foundation

/// A pointer to one field: `op://vault/item/[section/]field[?query]`. The
/// vault may be left out as `op://item/field`. Holds names or IDs, no secrets.
public struct SecretReference: Equatable, Sendable {
    public enum Attribute: String, Codable, Sendable, CaseIterable {
        /// The current one-time password.
        case otp
        /// The setup secret behind a one-time password.
        case otpSecret = "otp-secret"
        /// An SSH private key in OpenSSH format, whichever format it was saved in.
        case openSSH = "openssh"

        fileprivate var query: String { self == .openSSH ? "ssh-format=openssh" : "attribute=\(rawValue)" }
    }

    public var vault: String?
    public var item: String
    public var section: String?
    public var field: String
    public var attribute: Attribute?

    public init(vault: String? = nil, item: String, section: String? = nil, field: String, attribute: Attribute? = nil) {
        self.vault = vault
        self.item = item
        self.section = section
        self.field = field
        self.attribute = attribute
    }

    private static let scheme = "op://"

    public static func parse(_ string: String) throws(CLIFailure) -> SecretReference {
        guard string.lowercased().hasPrefix(scheme) else {
            throw CLIFailure(.usage, "“\(string)” isn’t a secret reference. Use op://vault/item/field.")
        }
        let halves = string.dropFirst(scheme.count).split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        var attribute: Attribute?
        if halves.count == 2 {
            var query = halves[1].lowercased()
            if query.hasPrefix("attr=") { query = "attribute=" + query.dropFirst("attr=".count) }
            guard let value = Attribute.allCases.first(where: { $0.query == query }) else {
                throw CLIFailure(.usage, "“?\(halves[1])” isn’t supported. Use ?attribute=otp for the current one-time password, ?attribute=otp-secret for its setup secret, or ?ssh-format=openssh for an SSH private key. If a name contains “?”, use the ID instead.")
            }
            attribute = value
        }
        let parts = halves.first.map { $0.split(separator: "/", omittingEmptySubsequences: false).map(String.init) } ?? []
        guard (2...4).contains(parts.count), parts.allSatisfy({ !$0.isEmpty }) else {
            throw CLIFailure(.usage, "“\(string)” isn’t complete. Use op://vault/item/field or op://vault/item/section/field. If a name contains “/”, use the ID instead.")
        }
        return SecretReference(vault: parts.count > 2 ? parts[0] : nil, item: parts[parts.count > 2 ? 1 : 0],
                               section: parts.count == 4 ? parts[2] : nil, field: parts[parts.count - 1],
                               attribute: attribute)
    }

    public var text: String {
        Self.scheme + [vault, item, section, field].compactMap(\.self).joined(separator: "/")
            + (attribute.map { "?" + $0.query } ?? "")
    }

    /// Whether `name` can be written in a reference as it is.
    static func canHold(_ name: String) -> Bool {
        !name.isEmpty && name.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || "-_. ".unicodeScalars.contains($0)
        }
    }
}
