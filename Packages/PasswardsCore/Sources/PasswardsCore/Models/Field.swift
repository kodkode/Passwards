import Foundation

/// Field type. Unknown raw values are preserved round-trip so newer payloads
/// (e.g. a future `passkey` kind) survive being opened by this version.
public enum FieldKind: Codable, Sendable, Equatable, Hashable {
    case text
    case concealed
    case email
    case url
    case phone
    case otp
    case date        // value: "YYYY-MM-DD"
    case monthYear   // value: "YYYY-MM"
    case address     // value: multi-line string
    case file        // value: attachment UUID string
    case linkedItem  // value: item UUID string
    case sshKey      // value: PEM private key (concealed, monospaced)
    case signInWith  // value: provider name ("Google"); `linkedItemID` = that login
    case unknown(String)

    private var rawString: String {
        switch self {
        case .text: "text"
        case .concealed: "concealed"
        case .email: "email"
        case .url: "url"
        case .phone: "phone"
        case .otp: "otp"
        case .date: "date"
        case .monthYear: "monthYear"
        case .address: "address"
        case .file: "file"
        case .linkedItem: "linkedItem"
        case .sshKey: "sshKey"
        case .signInWith: "signInWith"
        case .unknown(let raw): raw
        }
    }

    public init(rawString: String) {
        switch rawString {
        case "text": self = .text
        case "concealed": self = .concealed
        case "email": self = .email
        case "url": self = .url
        case "phone": self = .phone
        case "otp": self = .otp
        case "date": self = .date
        case "monthYear": self = .monthYear
        case "address": self = .address
        case "file": self = .file
        case "linkedItem": self = .linkedItem
        case "sshKey": self = .sshKey
        case "signInWith": self = .signInWith
        default: self = .unknown(rawString)
        }
    }

    public init(from decoder: Decoder) throws {
        self.init(rawString: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawString)
    }

    /// Whether the value is hidden behind dots until revealed.
    public var isSecret: Bool {
        switch self {
        case .concealed, .otp, .sshKey: true
        default: false
        }
    }

    public var displayName: String {
        switch self {
        case .text: "Text"
        case .concealed: "Password"
        case .email: "Email"
        case .url: "URL"
        case .phone: "Phone"
        case .otp: "One-Time Password"
        case .date: "Date"
        case .monthYear: "Month/Year"
        case .address: "Address"
        case .file: "File"
        case .linkedItem: "Linked Item"
        case .sshKey: "SSH Private Key"
        case .signInWith: "Sign In With"
        case .unknown: "Unknown"
        }
    }
}

/// Marks the well-known fields so generic code (copy shortcuts, Watchtower,
/// autofill later) can find them regardless of label or position. An open string, so
/// one from a newer version survives.
public struct FieldPurpose: RawRepresentable, Codable, Sendable, Hashable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let username = FieldPurpose(rawValue: "username")
    public static let password = FieldPurpose(rawValue: "password")
    public static let notes = FieldPurpose(rawValue: "notes")
}

/// Which pages of its site a website field may fill. An open string, so a rule from
/// a newer version survives; treat one this build doesn't know like `never`.
public struct AutofillRule: RawRepresentable, Codable, Sendable, Hashable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let anywhere = AutofillRule(rawValue: "anywhere")
    /// Same host and port only; `www.` counts as a different host.
    public static let exactHost = AutofillRule(rawValue: "exactHost")
    public static let never = AutofillRule(rawValue: "never")

    var strictness: Int {
        switch self {
        case .anywhere: 0
        case .exactHost: 1
        default: 2
        }
    }
}

public struct ItemField: Codable, Sendable, Identifiable, Equatable, Hashable {
    public var id: UUID
    public var label: String
    public var kind: FieldKind
    public var value: String
    public var purpose: FieldPurpose?
    // Everything added after the first release is optional, so older data decodes.
    /// For website fields. nil means `.anywhere`.
    public var autofillRule: AutofillRule?
    /// For `.signInWith`: the login of the provider account.
    public var linkedItemID: String?

    public init(
        id: UUID = UUID(), label: String, kind: FieldKind, value: String = "", purpose: FieldPurpose? = nil,
        autofillRule: AutofillRule? = nil, linkedItemID: String? = nil
    ) {
        self.id = id
        self.label = label
        self.kind = kind
        self.value = value
        self.purpose = purpose
        self.autofillRule = autofillRule
        self.linkedItemID = linkedItemID
    }
}

/// What a section is for. An open string, so a kind from a newer version survives.
public struct SectionKind: RawRepresentable, Codable, Sendable, Hashable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    /// Each field is a question (`label`) with a concealed answer (`value`).
    public static let securityQuestions = SectionKind(rawValue: "securityQuestions")
}

public struct ItemSection: Codable, Sendable, Identifiable, Equatable, Hashable {
    public var id: UUID
    public var title: String
    public var fields: [ItemField]
    /// nil for an ordinary section.
    public var kind: SectionKind?

    public init(id: UUID = UUID(), title: String = "", fields: [ItemField] = [], kind: SectionKind? = nil) {
        self.id = id
        self.title = title
        self.fields = fields
        self.kind = kind
    }
}
