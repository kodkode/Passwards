import Foundation
import PasswardsCore

/// What's wrong with a new account password, in the order to mention it.
public enum NewPasswordProblem: Equatable, Sendable {
    case tooShort, tooWeak, sameAsCurrent

    public static let minimumLength = 10

    public static func check(_ new: String, current: String = "") -> NewPasswordProblem? {
        if new.count < minimumLength { return .tooShort }
        if PasswordStrength.score(new) < .fair { return .tooWeak }
        if new == current { return .sameAsCurrent }
        return nil
    }
}

/// What signing out would lose on this Mac.
public enum SignOutRisk: Equatable, Sendable {
    /// iCloud has everything.
    case none
    /// Some changes haven't been sent yet.
    case unsentChanges
    /// Sync isn't running, so some or all of the vault may exist only here.
    case onlyOnThisMac
    /// An open edit, which neither iCloud nor a backup would have.
    case unsavedEdit

    public init(hasUnsavedEdit: Bool, hasUnsentChanges: Bool, sync: SyncController.DisplayStatus) {
        self = switch sync {
        case _ where hasUnsavedEdit: .unsavedEdit
        // The iCloud account in use now may not be the one that got the changes.
        case .accountConflict, .accountUnavailable: .onlyOnThisMac
        case .idle, .syncing: hasUnsentChanges ? .unsentChanges : .none
        case .disabled, .error: hasUnsentChanges ? .onlyOnThisMac : .none
        }
    }
}

/// The sign-in details another device needs, as text for a QR code. Holds the Secret
/// Key but never the account password. The scheme isn't registered anywhere on
/// purpose: a phone's camera must not offer to search the web for it.
public struct SetupCode: Equatable, Sendable {
    public let email: String
    public let secretKey: SecretKey

    public init(email: String, secretKey: SecretKey) {
        self.email = email
        self.secretKey = secretKey
    }

    private static let scheme = "passwards-setup"

    public var text: String {
        var parts = URLComponents()
        parts.scheme = Self.scheme
        parts.host = "v1"
        parts.queryItems = [URLQueryItem(name: "email", value: email), URLQueryItem(name: "key", value: secretKey.formatted)]
        // A plus sign in an address must not come back as a space.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.string ?? ""
    }

    public init?(text: String) {
        guard let parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme == Self.scheme, parts.host == "v1",
              let email = parts.queryItems?.first(where: { $0.name == "email" })?.value, !email.isEmpty,
              let key = parts.queryItems?.first(where: { $0.name == "key" })?.value.flatMap(SecretKey.init(parsing:))
        else { return nil }
        self.init(email: email, secretKey: key)
    }
}
