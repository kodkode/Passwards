import Foundation

/// The security checks. All of them compare on this device. Only two use the
/// network: `vulnerablePasswords` sends the first 5 characters of a hash, and
/// `compromisedWebsites` downloads a public list that is the same for everyone.
///
/// Raw values are saved in items (`watchtowerExclusions`), so never rename one.
public enum WatchtowerCheck: String, Sendable, CaseIterable, Identifiable, Codable {
    case compromisedWebsites
    case vulnerablePasswords
    case reusedPasswords
    case weakPasswords
    case unsecuredWebsites
    case twoFactorAvailable
    case expiringItems
    case duplicateItems

    public var id: String { rawValue }

    public var displayName: String { title(count: 2) }

    public func title(count: Int) -> String {
        let one = count == 1
        return switch self {
        case .compromisedWebsites: one ? "Compromised Website" : "Compromised Websites"
        case .vulnerablePasswords: one ? "Vulnerable Password" : "Vulnerable Passwords"
        case .reusedPasswords: one ? "Reused Password" : "Reused Passwords"
        case .weakPasswords: one ? "Weak Password" : "Weak Passwords"
        case .unsecuredWebsites: one ? "Unsecured Website" : "Unsecured Websites"
        case .twoFactorAvailable: "Two-Factor Authentication"
        case .expiringItems: one ? "Expiring Item" : "Expiring Items"
        case .duplicateItems: one ? "Duplicate Item" : "Duplicate Items"
        }
    }

    public var explanation: String { explanation(count: 2) }

    /// About all flagged items together. For one item's banner see `WatchtowerAlert`.
    public func explanation(count: Int) -> String {
        let one = count == 1
        return switch self {
        case .compromisedWebsites:
            one ? "This website had a data breach after you last changed the password."
                : "These websites had a data breach after you last changed the password."
        case .vulnerablePasswords:
            one ? "This password has appeared in a known data breach. Change it now."
                : "These passwords have appeared in known data breaches. Change them now."
        case .reusedPasswords: "The same password is used by more than one item."
        case .weakPasswords: one ? "This password is easy to guess." : "These passwords are easy to guess."
        case .unsecuredWebsites:
            one ? "This website address uses http, which isn’t encrypted. Switch to https if the site supports it."
                : "These website addresses use http, which isn’t encrypted. Switch to https if the site supports it."
        case .twoFactorAvailable:
            one ? "This website offers two-factor authentication, but the item has no one-time password."
                : "These websites offer two-factor authentication, but the items have no one-time password."
        case .expiringItems: one ? "This item has expired or expires soon." : "These items have expired or expire soon."
        case .duplicateItems:
            one ? "There’s an identical copy of this item in the same vault." : "These items have identical copies in the same vault."
        }
    }

    /// What the page says when the check found nothing.
    public var clearTitle: String {
        switch self {
        case .compromisedWebsites: "No compromised websites"
        case .vulnerablePasswords: "No vulnerable passwords"
        case .reusedPasswords: "No reused passwords"
        case .weakPasswords: "No weak passwords"
        case .unsecuredWebsites: "No unsecured websites"
        case .twoFactorAvailable: "No two-factor suggestions"
        case .expiringItems: "Nothing expires soon"
        case .duplicateItems: "No duplicate items"
        }
    }

    /// 0 most serious … 3 information.
    public var severity: Int {
        switch self {
        case .compromisedWebsites, .vulnerablePasswords: 0
        case .reusedPasswords: 1
        case .weakPasswords, .unsecuredWebsites: 2
        case .twoFactorAvailable, .expiringItems, .duplicateItems: 3
        }
    }

    // MARK: On/off switches

    /// UserDefaults key of this check's on/off switch (a Bool; missing means on).
    /// The vulnerable-password key is the one Settings already used.
    public var settingsKey: String {
        self == .vulnerablePasswords ? "watchtowerHIBPEnabled" : "watchtowerCheck.\(rawValue)"
    }

    public static func enabled(in defaults: UserDefaults = .standard) -> Set<WatchtowerCheck> {
        Set(allCases.filter { defaults.object(forKey: $0.settingsKey) as? Bool ?? true })
    }
}
