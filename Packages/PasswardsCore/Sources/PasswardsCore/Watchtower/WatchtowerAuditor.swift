import Foundation

extension Category {
    /// Whether the primary secret is a password someone chose or generated. In the
    /// other categories it's a number, key or phrase that can't be changed at will,
    /// so rating it is pointless and none of it may go to the breach service.
    public var holdsPassword: Bool {
        switch self {
        case .login, .password, .server, .database, .emailAccount, .wirelessRouter: true
        default: false
        }
    }
}

public struct WatchtowerAuditor: Sendable {
    /// nil skips the vulnerable-password check.
    public var hibp: HIBPClient?
    /// nil skips the compromised-website check.
    public var sites: SiteBreachClient?
    public var checks: Set<WatchtowerCheck>

    public init(hibp: HIBPClient? = nil, sites: SiteBreachClient? = nil,
                checks: Set<WatchtowerCheck> = Set(WatchtowerCheck.allCases)) {
        self.hibp = hibp
        self.sites = sites
        self.checks = checks
    }

    /// Runs the checks over decrypted items; archived and trashed ones are skipped.
    /// Stops asking the network as soon as the surrounding task is cancelled.
    ///
    /// The network can be slow, so `local` gets everything found on this Mac first,
    /// with the network findings of the `previous` report. Those checks stay
    /// `incomplete` until this run has finished them: an item may be new or changed,
    /// or a check only just turned on.
    public func audit(items: [VaultItem], now: Date = Date(), previous: WatchtowerReport? = nil,
                      local: (@Sendable (WatchtowerReport) async -> Void)? = nil) async -> WatchtowerReport {
        var report = WatchtowerReport()
        let active = items.filter { $0.trashedAt == nil && !$0.overview.isArchived }

        func flag(_ check: WatchtowerCheck, _ item: VaultItem) {
            guard checks.contains(check), !item.overview.watchtowerExclusions.contains(check.rawValue) else { return }
            report.flagged[check, default: []].insert(item.id)
        }

        let passwords = active.compactMap { item in Self.password(of: item).map { (item: item, password: $0) } }

        for (item, password) in passwords {
            let score = PasswordStrength.score(password)
            report.strengths[score, default: []].insert(item.id)
            if score <= .weak { flag(.weakPasswords, item) }
        }

        for group in Dictionary(grouping: passwords, by: \.password).values where group.count > 1 {
            group.forEach { flag(.reusedPasswords, $0.item) }
            report.reusedGroups.append(group.map(\.item.id))
        }

        for item in active {
            let websites = item.overview.allWebsites.compactMap(SiteMatcher.webURL)

            if websites.contains(where: { $0.scheme?.lowercased() == "http" && !Self.isLocal($0.host() ?? "") }) {
                flag(.unsecuredWebsites, item)
            }
            if item.overview.category == .login, !item.overview.hasOTP,
               websites.contains(where: { url in
                   PublicSuffixList.shared.registrableDomain(host: url.host()?.lowercased() ?? "")
                       .map(TwoFADirectory.supportsTOTP) ?? false
               }) {
                flag(.twoFactorAvailable, item)
            }
            if let (expiry, warnFrom) = Self.expiry(of: item), warnFrom <= now {
                report.expiryDates[item.id] = expiry
                flag(.expiringItems, item)
            }
        }

        for group in Self.duplicateGroups(in: active) {
            group.forEach { flag(.duplicateItems, $0) }
            report.duplicateGroups.append(group.map(\.id))
        }

        let network: Set<WatchtowerCheck> = checks.intersection([.vulnerablePasswords, .compromisedWebsites])
        if let local, !network.isEmpty {
            var early = report
            let kept = Set(active.map(\.id))
            for check in network {
                early.flagged[check] = previous?.items(for: check).intersection(kept)
                for item in active where item.overview.watchtowerExclusions.contains(check.rawValue) {
                    early.flagged[check]?.remove(item.id)
                }
            }
            early.siteBreaches = previous?.siteBreaches ?? [:]
            early.incomplete = network
            early.score = early.computedScore()
            early.generatedAt = Date()
            await local(early)
        }

        if let hibp, checks.contains(.vulnerablePasswords) {
            let answer = await hibp.breached(Set(passwords.map(\.password)))
            for (item, password) in passwords where answer.found.contains(password) { flag(.vulnerablePasswords, item) }
            if !answer.complete { report.incomplete.insert(.vulnerablePasswords) }
        }

        if let sites, checks.contains(.compromisedWebsites) {
            do {
                let byDomain = Dictionary(grouping: try await sites.breaches(now: now), by: \.domain)
                for (item, _) in passwords {
                    let changed = item.details.passwordHistory.map(\.replacedAt).max() ?? item.createdAt
                    let breaches = item.overview.allWebsites.compactMap { url in
                        SiteMatcher.webURL(url)?.host()
                            .flatMap { SiteBreachClient.breach(host: $0.lowercased(), passwordChanged: changed, in: byDomain) }
                    }
                    guard let latest = breaches.max(by: { $0.date < $1.date }) else { continue }
                    report.siteBreaches[item.id] = latest
                    flag(.compromisedWebsites, item)
                }
            } catch {
                report.incomplete.insert(.compromisedWebsites)
            }
        }

        report.score = report.computedScore()
        report.generatedAt = Date()
        return report
    }

    /// The item's password, if it has one worth rating.
    static func password(of item: VaultItem) -> String? {
        guard item.overview.category.holdsPassword,
              let field = item.details.firstField(withPurpose: .password), field.kind != .sshKey, !field.value.isEmpty
        else { return nil }
        return field.value
    }

    /// Routers and other devices at home often have no https to switch to.
    static func isLocal(_ host: String) -> Bool {
        let host = host.lowercased()
        return !host.contains(".") || PublicSuffixList.isIPAddress(host)
            || ["local", "localhost", "lan", "home", "internal", "arpa"].contains { host.hasSuffix(".\($0)") }
    }

    // MARK: Duplicates

    /// Items in the same vault that are exact copies: same category, title, tags, field
    /// contents, location and expiry reminder. A "(copy)" at the end of a title, which Duplicate adds, is
    /// ignored. Items with a file never match, since the files themselves aren't
    /// compared, nor do items whose alert the user ignored: that copy is on purpose.
    public static func duplicateGroups(in items: [VaultItem]) -> [[VaultItem]] {
        struct Content: Hashable {
            var vault: String, category: Category, title: String, notes: String
            var tags: Set<String>, fields: [[String]]
            var place: [String?], reminder: Int?
        }
        let groups = Dictionary(grouping: items) { item -> Content? in
            guard !item.overview.watchtowerExclusions.contains(WatchtowerCheck.duplicateItems.rawValue) else { return nil }
            var title = item.overview.title.trimmingCharacters(in: .whitespaces).lowercased()
            while title.hasSuffix("(copy)") { title = title.dropLast(6).trimmingCharacters(in: .whitespaces) }
            let fields = item.details.sections.flatMap { section in
                section.fields.filter { !$0.value.isEmpty }.map { (section: section.title, field: $0) }
            }
            let notes = item.details.notes.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !fields.contains(where: { $0.field.kind == .file }), !(fields.isEmpty && notes.isEmpty) else { return nil }
            return Content(vault: item.vaultID, category: item.overview.category, title: title, notes: notes,
                           tags: Set(item.overview.tags),
                           // The section too: an email account has a "password" in two of them.
                           fields: fields.map {
                               [$0.section, $0.field.label, "\($0.field.kind)", $0.field.value,
                                $0.field.autofillRule?.rawValue ?? "", $0.field.linkedItemID ?? ""]
                           }.sorted { $0.lexicographicallyPrecedes($1) },
                           place: [item.details.location?.label, item.details.location?.address],
                           reminder: item.details.expiryAlert?.leadDays)
        }
        return groups.compactMap { content, items in content == nil || items.count < 2 ? nil : items }
    }

    /// The copies that can go, leaving one of each: the favorite, else the oldest. One
    /// with an earlier password that the kept one doesn't have stays too.
    public static func extraCopies(in items: [VaultItem]) -> [VaultItem] {
        let active = items.filter { $0.trashedAt == nil && !$0.overview.isArchived }
        return duplicateGroups(in: active).flatMap { group -> [VaultItem] in
            let group = group.sorted {
                $0.overview.isFavorite != $1.overview.isFavorite ? $0.overview.isFavorite : $0.createdAt < $1.createdAt
            }
            let known = Set(group[0].details.passwordHistory.map(\.value))
            return group.dropFirst().filter { $0.details.passwordHistory.allSatisfy { known.contains($0.value) } }
        }
    }

    /// Moves the extra copies to Recently Deleted. Looks them up again first, so a
    /// report from before an edit can't remove an item that's no longer a copy.
    public static func trashExtraCopies(in repository: ItemRepository) async throws {
        for copy in extraCopies(in: try await repository.allItems()) {
            try await repository.moveToTrash(itemID: copy.id)
        }
    }

    // MARK: Domains

    /// The registrable domain (eTLD+1) of a URL or bare host, e.g.
    /// "https://www.login.github.com/x" → "github.com", "x.bank.co.uk" →
    /// "bank.co.uk", "a.github.io" → "a.github.io".
    ///
    /// This is the credential-release boundary for the browser bridge, so it is
    /// computed against the bundled Public Suffix List (`PublicSuffixList`), NOT
    /// a last-two-labels guess: `evil.co.uk` and `bank.co.uk` must resolve to
    /// different registrable domains, and unrelated tenants on `github.io` /
    /// `*.vercel.app` / `*.pages.dev` must not collapse together. Returns nil for
    /// an unparseable input or a bare public suffix (`co.uk`, `github.io`).
    public static func registrableDomain(_ urlString: String) -> String? {
        guard let host = SiteMatcher.url(urlString)?.host()?.lowercased() else { return nil }
        return PublicSuffixList.shared.registrableDomain(host: host)
    }

    // MARK: Expiry

    /// How long before an item runs out it's worth a warning: a passport takes
    /// longer to replace than a card, and many countries want months left on it.
    static func expiryWarningMonths(for category: Category) -> Int {
        switch category {
        case .passport: 10
        case .apiCredential: 3
        default: 2
        }
    }

    /// When the item runs out and from when to warn: the reminder set on one of its
    /// dates, else the fields labeled as an expiry.
    static func expiry(of item: VaultItem) -> (date: Date, warnFrom: Date)? {
        let calendar = Calendar.gregorianLocal
        let fields = item.details.sections.flatMap(\.fields)
        if let alert = item.details.expiryAlert, let field = fields.first(where: { $0.id == alert.fieldID }),
           let date = endOfValidity(field), let from = calendar.date(byAdding: .day, value: -alert.leadDays, to: date) {
            return (date, from)
        }
        guard let date = fields.filter({ $0.label.lowercased().contains("expir") }).compactMap(endOfValidity).min(),
              let from = calendar.date(byAdding: .month, value: -expiryWarningMonths(for: item.overview.category), to: date)
        else { return nil }
        return (date, from)
    }

    /// The first moment after the date in `field`.
    private static func endOfValidity(_ field: ItemField) -> Date? {
        let parts = field.value.split(separator: "-").map { Int($0) }
        let calendar = Calendar.gregorianLocal
        // An item is still good on its last day or in its last month.
        switch (field.kind, parts.count) {
        case (.date, 3):
            guard let year = parts[0], let month = parts[1], let day = parts[2],
                  let start = calendar.date(from: DateComponents(year: year, month: month, day: day)) else { return nil }
            return calendar.date(byAdding: .day, value: 1, to: start)
        case (.monthYear, 2):
            guard let year = parts[0], let month = parts[1], (1...12).contains(month),
                  let start = calendar.date(from: DateComponents(year: year, month: month)) else { return nil }
            return calendar.date(byAdding: .month, value: 1, to: start)
        default:
            return nil
        }
    }
}

extension Calendar {
    /// Stored dates are Gregorian whatever calendar the Mac uses.
    static var gregorianLocal: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }
}
