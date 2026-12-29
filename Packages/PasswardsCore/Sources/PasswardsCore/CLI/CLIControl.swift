import Foundation

/// Wire types for the local CLI control channel: the `passwards` CLI connects
/// to the running app and asks it to list items or read fields. Plaintext JSON
/// over a private Unix socket (same user only); secret reads are additionally
/// gated by the app behind a Touch ID prompt, which is the real authorization.
public struct CLIRequest: Codable, Sendable, Equatable {
    public enum Command: String, Codable, Sendable {
        case list   // non-secret overview of the items
        case vaults // the vaults' names
        case get    // read field values (secret): the app asks for approval
    }

    /// Which fields a `get` reads.
    public enum Selection: Codable, Sendable, Equatable {
        /// The item's main secret, such as the password of a login.
        case primary
        /// The current one-time password.
        case oneTimePassword
        /// By label or ID. `section` narrows it down to one section.
        case fields([String], section: String?, attribute: SecretReference.Attribute?)
        case all
    }

    public var command: Command
    /// A vault's name or ID. For `list` it filters; for `get` it's where to look.
    public var vault: String?
    /// `get`: an item's title or ID.
    public var item: String?
    /// `get`
    public var selection: Selection?
    /// `get`: an empty field among those named is an error, because plain text would only
    /// show an empty line. Older commands leave it out.
    public var needsValues: Bool?
    // `list` filters
    public var category: String?
    public var tag: String?
    public var favorite: Bool?

    public init(command: Command, vault: String? = nil, item: String? = nil, selection: Selection? = nil, needsValues: Bool? = nil,
                category: String? = nil, tag: String? = nil, favorite: Bool? = nil) {
        self.command = command
        self.vault = vault
        self.item = item
        self.selection = selection
        self.needsValues = needsValues
        self.category = category
        self.tag = tag
        self.favorite = favorite
    }
}

public struct CLIVaultSummary: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
}

public struct CLIItemSummary: Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var username: String
    public var category: String
    public var vault: CLIVaultSummary
    public var tags: [String]
    public var favorite: Bool
}

public struct CLIFieldValue: Codable, Sendable, Equatable {
    public var id: String
    public var label: String
    public var section: String?
    public var type: String
    public var value: String
}

/// Why a request was refused. The raw value is the tool's exit code, so scripts
/// can tell the cases apart; keep the numbers stable.
public struct CLIFailure: Error, Codable, Sendable, Equatable {
    public enum Code: Int32, Codable, Sendable {
        case failed = 1
        case usage = 2
        case unreachable = 3
        case locked = 4
        case notFound = 5
        case ambiguous = 6
        case denied = 7
    }

    public var code: Code
    public var message: String

    public init(_ code: Code, _ message: String) {
        self.code = code
        self.message = message
    }

    public static let locked = CLIFailure(.locked, "Passwards is locked. Unlock it, then try again.")
}

public struct CLIResponse: Codable, Sendable, Equatable {
    public var failure: CLIFailure?
    public var vaults: [CLIVaultSummary]?
    public var items: [CLIItemSummary]?
    /// `get`: the item and the fields read from it.
    public var item: CLIItemSummary?
    public var fields: [CLIFieldValue]?

    public init(failure: CLIFailure? = nil, vaults: [CLIVaultSummary]? = nil, items: [CLIItemSummary]? = nil,
                item: CLIItemSummary? = nil, fields: [CLIFieldValue]? = nil) {
        self.failure = failure
        self.vaults = vaults
        self.items = items
        self.item = item
        self.fields = fields
    }
}

/// Resolves CLI control requests against the unlocked vault. Implemented by the
/// app; abstract here so the protocol/server are testable headless.
public protocol CLIControlBackend: Sendable {
    func handle(_ request: CLIRequest, peer: SocketPeer) async -> CLIResponse
}
