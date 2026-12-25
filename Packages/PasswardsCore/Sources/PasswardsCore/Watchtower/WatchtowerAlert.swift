import Foundation

/// One Watchtower finding about one item, worded for the banner on its page.
public struct WatchtowerAlert: Sendable, Equatable, Identifiable {
    /// What the banner's main button should do. The item page decides how.
    public enum Action: Sendable, Equatable {
        /// Open the website if there is one, and edit the item with a new password.
        case changePassword(website: URL?)
        /// Change the saved http address to https.
        case useHTTPS
        /// Edit the item to add a one-time password; `guide` explains the site's setup.
        case addOneTimePassword(guide: URL?)
        /// Show the identical copies.
        case reviewDuplicates

        public var title: String {
            switch self {
            case .changePassword: "Change Password"
            case .useHTTPS: "Use HTTPS"
            case .addOneTimePassword: "Add One-Time Password"
            case .reviewDuplicates: "Review Copies"
            }
        }
    }

    public var check: WatchtowerCheck
    public var title: String
    public var message: String
    /// nil when all that's left is to ignore it (an expiring item).
    public var action: Action?

    public var id: String { check.rawValue }

    init(check: WatchtowerCheck, title: String, message: String, action: Action?) {
        self.check = check
        self.title = title
        self.message = message
        self.action = action
    }

    /// General wording, for when the report isn't at hand.
    public init(check: WatchtowerCheck) {
        self.init(check: check, title: check.title(count: 1), message: check.explanation(count: 1), action: nil)
    }
}

extension WatchtowerReport {
    /// The banners for an item, most serious first.
    public func alerts(for item: ItemSummary, now: Date = Date()) -> [WatchtowerAlert] {
        checks(for: item.id).map { alert($0, for: item, now: now) }
    }

    private func alert(_ check: WatchtowerCheck, for item: ItemSummary, now: Date) -> WatchtowerAlert {
        let websites = item.overview.allWebsites.compactMap(SiteMatcher.webURL)
        let website = websites.first
        let change = WatchtowerAlert.Action.changePassword(website: website)
        switch check {
        case .compromisedWebsites:
            let breach = siteBreaches[item.id]
            let what = breach.map { "\($0.title) had a data breach in \(Self.month($0.date))" } ?? "This website had a data breach"
            let breached = websites.first { breach?.includes(host: $0.host() ?? "") ?? false }
            return WatchtowerAlert(check: check, title: check.title(count: 1),
                message: "\(what), and you haven’t changed this password since. Change it now.",
                action: .changePassword(website: breached ?? website))
        case .vulnerablePasswords:
            return WatchtowerAlert(check: check, title: check.title(count: 1),
                message: "This password has appeared in a data breach, so attackers will try it. Change it now.", action: change)
        case .reusedPasswords:
            let others = max(1, (reusedGroups.first { $0.contains(item.id) }?.count ?? 2) - 1)
            return WatchtowerAlert(check: check, title: check.title(count: 1),
                message: "\(others) other \(others == 1 ? "item uses" : "items use") this password too. If one website leaks it, the others are open as well.",
                action: change)
        case .weakPasswords:
            return WatchtowerAlert(check: check, title: check.title(count: 1),
                message: "This password is easy to guess. Replace it with a generated one.", action: change)
        case .unsecuredWebsites:
            return WatchtowerAlert(check: check, title: check.title(count: 1),
                message: "This item’s address uses http, so others on the network can read what you send. Switch to https if the site supports it.",
                action: .useHTTPS)
        case .twoFactorAvailable:
            let guide = websites.lazy.compactMap { $0.host() }.compactMap(WatchtowerAuditor.registrableDomain)
                .compactMap(TwoFADirectory.guide).first
            return WatchtowerAlert(check: check, title: check.title(count: 1),
                message: "This website can ask for a one-time password when you sign in. Turn it on there, then add the setup code to this item.",
                action: .addOneTimePassword(guide: guide))
        case .expiringItems:
            guard let expiry = expiryDates[item.id] else {
                return WatchtowerAlert(check: check, title: check.title(count: 1), message: check.explanation(count: 1), action: nil)
            }
            // `expiry` is the first moment it's no longer valid.
            let lastDay = Calendar.gregorianLocal.date(byAdding: .day, value: -1, to: expiry) ?? expiry
            let day = lastDay.formatted(date: .long, time: .omitted)
            if expiry <= now {
                return WatchtowerAlert(check: check, title: "Expired", message: "This item expired on \(day).", action: nil)
            }
            let days = Calendar.gregorianLocal.dateComponents([.day], from: Calendar.gregorianLocal.startOfDay(for: now), to: lastDay).day ?? 0
            let left = days == 0 ? "today" : days == 1 ? "tomorrow" : days < 60 ? "in \(days) days" : "in \(days / 30) months"
            return WatchtowerAlert(check: check, title: "Expiring Soon", message: "This item expires \(left), on \(day).", action: nil)
        case .duplicateItems:
            let others = max(1, (duplicateGroups.first { $0.contains(item.id) }?.count ?? 2) - 1)
            return WatchtowerAlert(check: check, title: check.title(count: 1),
                message: others == 1 ? "There’s another identical copy of this item in the same vault."
                    : "There are \(others) other identical copies of this item in the same vault.",
                action: .reviewDuplicates)
        }
    }

    private static func month(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(timeZone: .gmt).month(.wide).year())
    }
}
