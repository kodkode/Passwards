import Foundation

/// What a Watchtower run found. Holds item IDs only, never a password. It still
/// says which items are weak, so keep it in memory and drop it on lock.
public struct WatchtowerReport: Sendable, Equatable {
    public var flagged: [WatchtowerCheck: Set<String>] = [:]
    /// Checks that couldn't finish (no connection). What they did find is in
    /// `flagged`, but nothing may be called clear.
    public var incomplete: Set<WatchtowerCheck> = []
    public var generatedAt: Date = .distantPast

    /// Every item with a real password, by strength.
    public var strengths: [PasswordStrength.Score: Set<String>] = [:]
    /// Items sharing one password, one group per password.
    public var reusedGroups: [[String]] = []
    /// Identical items, one group per original.
    public var duplicateGroups: [[String]] = []
    /// The breach behind each compromised website, by item ID.
    public var siteBreaches: [String: SiteBreach] = [:]
    /// When each expiring item runs out, by item ID.
    public var expiryDates: [String: Date] = [:]
    /// 0–1000, or nil without any passwords to rate.
    public var score: Int?

    public init() {}

    public func items(for check: WatchtowerCheck) -> Set<String> {
        flagged[check] ?? []
    }

    public func checks(for itemID: String) -> [WatchtowerCheck] {
        WatchtowerCheck.allCases.filter { flagged[$0]?.contains(itemID) ?? false }
    }

    public var totalIssues: Int {
        flagged.values.reduce(0) { $0 + $1.count }
    }

    /// Finished every check and found nothing.
    public var isAllClear: Bool {
        generatedAt != .distantPast && totalIssues == 0 && incomplete.isEmpty
    }

    public var passwordCount: Int { strengths.values.reduce(0) { $0 + $1.count } }

    /// The score in the same words as password strength.
    public var rating: PasswordStrength.Score? { score.map(Self.rating) }

    static func rating(for score: Int) -> PasswordStrength.Score {
        switch score {
        case ..<250: .terrible
        case ..<500: .weak
        case ..<700: .fair
        case ..<900: .good
        default: .excellent
        }
    }

    /// The average health of all passwords: strength first, then what makes a
    /// strong password unsafe anyway. Fixing any issue on an item raises it.
    func computedScore() -> Int? {
        let count = passwordCount
        guard count > 0 else { return nil }
        var total = 0.0
        for (strength, ids) in strengths {
            for id in ids {
                var health = switch strength {
                case .terrible: 0.1
                case .weak: 0.3
                case .fair: 0.7
                case .good: 0.9
                case .excellent: 1.0
                }
                if items(for: .vulnerablePasswords).contains(id) || items(for: .compromisedWebsites).contains(id) {
                    health *= 0.1
                }
                if items(for: .reusedPasswords).contains(id) { health *= 0.4 }
                if items(for: .unsecuredWebsites).contains(id) { health *= 0.9 }
                if items(for: .twoFactorAvailable).contains(id) { health *= 0.95 }
                total += health
            }
        }
        return Int((total / Double(count) * 1000).rounded())
    }
}
