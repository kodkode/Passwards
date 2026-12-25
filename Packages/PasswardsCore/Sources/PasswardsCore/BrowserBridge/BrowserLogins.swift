import Foundation

/// What the browser bridge does with items, kept apart from the app so it can be
/// tested: which login a save goes to, how it is written, and what a list shows.
public enum BrowserLogins {
    /// An address the browser can open: a saved one may have no scheme.
    /// ("httpbin.org" has none either, so looking for "http" isn't enough.)
    public static func address(_ saved: String) -> String {
        let trimmed = saved.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.contains("://") ? trimmed : "https://\(trimmed)"
    }

    /// Logins that may be offered on `page`, those saved for exactly this host first,
    /// then favorites, then by title.
    public static func logins(in summaries: [ItemSummary], matching page: String) -> [ItemSummary] {
        let host = host(page)
        return logins(in: summaries).filter { $0.overview.allowsAutofill(on: page) }
            .map { (login: $0, isExact: $0.overview.allWebsites.contains { Self.host($0) == host }) }
            .sorted { a, b in
                if a.isExact != b.isExact { return a.isExact }
                if a.login.overview.isFavorite != b.login.overview.isFavorite { return a.login.overview.isFavorite }
                let order = a.login.overview.title.localizedCaseInsensitiveCompare(b.login.overview.title)
                return order == .orderedSame ? a.login.id < b.login.id : order == .orderedAscending
            }
            .map(\.login)
    }

    /// Without "www.", which sites use or leave out as they like.
    private static func host(_ saved: String) -> String? {
        let host = URL(string: address(saved))?.host()?.lowercased()
        return host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 }
    }

    public static func logins(in summaries: [ItemSummary]) -> [ItemSummary] {
        summaries.filter { $0.trashedAt == nil && !$0.overview.isArchived && $0.overview.category == .login }
    }

    // MARK: Listing

    /// Items per reply. A reply must stay under the browser's 1 MB message limit.
    static let pageSize = 250

    /// One page of the popup's list and the offset of the next, if there is more.
    /// `alerts` are the titles of each item's open Watchtower alerts, by item ID.
    public static func popupPage(of logins: [ItemSummary], from offset: Int, alerts: [String: [String]] = [:]) -> (matches: [BrowserResponse.Match], next: Int?) {
        let sorted = logins.sorted {
            let order = $0.overview.title.localizedCaseInsensitiveCompare($1.overview.title)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        let start = min(max(offset, 0), sorted.count)
        let end = min(start + pageSize, sorted.count)
        let matches = sorted[start..<end].map { summary in
            var match = Self.match(summary)
            match.title = String(match.title.prefix(200))
            match.username = String(match.username.prefix(200))
            match.hasPassword = summary.overview.strengthBucket != nil
            match.favorite = summary.overview.isFavorite
            match.urls = summary.overview.allWebsites.prefix(3).map { String($0.prefix(300)) }
            match.vaultID = summary.vaultID
            match.alerts = alerts[summary.id]
            return match
        }
        return (matches, end < sorted.count ? end : nil)
    }

    /// Title and username only: this also goes to web pages' content scripts.
    public static func match(_ summary: ItemSummary) -> BrowserResponse.Match {
        BrowserResponse.Match(itemID: summary.id, title: summary.overview.title, username: summary.overview.subtitle,
                              hasCode: summary.overview.hasOTP ? true : nil)
    }

    // MARK: Saving

    /// The saved login a sign-in belongs to: the same username, or the site's only
    /// login when the page showed no username (many change-password pages don't).
    public static func existing(username: String, among siteLogins: [ItemSummary]) -> ItemSummary? {
        if username.isEmpty, siteLogins.count == 1 { return siteLogins[0] }
        // Hardly any site tells "Me@example.org" from "me@example.org".
        return siteLogins.first { $0.overview.subtitle == username }
            ?? siteLogins.first { $0.overview.subtitle.caseInsensitiveCompare(username) == .orderedSame }
    }

    public enum SaveTarget: Equatable {
        case new
        case update(itemID: String)
        /// The chosen item isn't a login for this site.
        case notAllowed
    }

    public static func target(for request: BrowserRequest, among siteLogins: [ItemSummary]) -> SaveTarget {
        if let itemID = request.itemID {
            return siteLogins.contains { $0.id == itemID } ? .update(itemID: itemID) : .notAllowed
        }
        if request.createNew == true { return .new }
        return existing(username: request.username ?? "", among: siteLogins).map { .update(itemID: $0.id) } ?? .new
    }

    /// Writes the password, adding the field when the item has none.
    public static func setPassword(_ password: String, in details: inout ItemDetails) {
        for s in details.sections.indices {
            if let f = details.sections[s].fields.firstIndex(where: { $0.purpose == .password }) {
                details.sections[s].fields[f].value = password
                return
            }
        }
        let field = ItemField(label: "password", kind: .concealed, value: password, purpose: .password)
        if details.sections.isEmpty { details.sections = [ItemSection()] }
        // Right after the username, where a login normally has it.
        for s in details.sections.indices {
            if let f = details.sections[s].fields.firstIndex(where: { $0.purpose == .username }) {
                details.sections[s].fields.insert(field, at: f + 1)
                return
            }
        }
        details.sections[0].fields.insert(field, at: 0)
    }

    public static func newLogin(title: String?, username: String, password: String, url: String, vaultID: String) -> VaultItem {
        var item = VaultItem(vaultID: vaultID)
        item.overview.category = .login
        let title = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        item.overview.title = title.isEmpty ? (URL(string: address(url))?.host() ?? url) : title
        item.details = ItemDetails(sections: CategoryTemplates.template(for: .login))
        for s in item.details.sections.indices {
            for f in item.details.sections[s].fields.indices {
                switch (item.details.sections[s].fields[f].purpose, item.details.sections[s].fields[f].kind) {
                case (.username, _): item.details.sections[s].fields[f].value = username
                case (.password, _): item.details.sections[s].fields[f].value = password
                case (_, .url): item.details.sections[s].fields[f].value = withoutQuery(url)
                default: break
                }
            }
        }
        return item
    }

    /// Sign-in addresses often carry one-time tokens after the "?", and may carry a
    /// name and password before the host.
    static func withoutQuery(_ url: String) -> String {
        guard var parts = URLComponents(string: url) else { return url }
        parts.user = nil
        parts.password = nil
        parts.query = nil
        parts.fragment = nil
        return parts.string ?? url
    }

    // MARK: Generator

    /// nil when the page allows fewer characters than a safe password needs.
    public static func generate(_ recipe: BrowserRequest.Recipe?) -> String? {
        let limit = recipe?.maxLength ?? .max
        switch recipe?.kind {
        case "pin":
            return PasswordGenerator.pin(length: recipe?.length ?? 6)
        case "memorable":
            let password = PasswordGenerator.memorable(.init(
                wordCount: recipe?.length ?? 4,
                separator: recipe?.separator.flatMap(PasswordGenerator.Separator.init) ?? .hyphens,
                capitalize: recipe?.capitalize ?? false))
            if password.count <= limit { return password }
            fallthrough // too long for the page
        case "smart":
            let password = PasswordGenerator.smart()
            if password.count <= limit { return password }
            fallthrough // too long for the page
        default:
            guard limit >= 8 else { return nil }
            let length = recipe?.kind == "memorable" ? 20 : recipe?.length ?? 20
            return PasswordGenerator.random(.init(
                length: min(length, limit), includeNumbers: recipe?.numbers ?? true, includeSymbols: recipe?.symbols ?? true))
        }
    }
}
