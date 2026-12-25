import Testing
import Foundation
import CryptoKit
@testable import PasswardsCore

@Suite("Watchtower")
struct WatchtowerTests {
    func login(_ title: String, password: String, urls: [String] = [], username: String = "user", otp: String = "", vaultID: String = "v") -> VaultItem {
        var item = VaultItem(vaultID: vaultID)
        var fields = [
            ItemField(label: "username", kind: .text, value: username, purpose: .username),
            ItemField(label: "password", kind: .concealed, value: password, purpose: .password),
        ]
        if !otp.isEmpty {
            fields.append(ItemField(label: "one-time password", kind: .otp, value: otp))
        }
        fields.append(contentsOf: urls.map { ItemField(label: "website", kind: .url, value: $0) })
        item.details = ItemDetails(sections: [ItemSection(fields: fields)])
        item.overview = ItemOverview(title: title, subtitle: username, urls: urls, category: .login, hasOTP: !otp.isEmpty)
        return item
    }

    @Test func weakAndReused() async {
        let auditor = WatchtowerAuditor(hibp: nil)
        let strong1 = PasswordGenerator.random(.init(length: 24))
        let strong2 = PasswordGenerator.random(.init(length: 24))
        let items = [
            login("A", password: "abc123", urls: ["https://a.com"]),
            login("B", password: strong1, urls: ["https://b.com"]),
            login("C", password: strong1, urls: ["https://c.com"]),
            login("D", password: strong2, urls: ["https://d.com"]),
        ]
        let report = await auditor.audit(items: items)
        #expect(report.items(for: .weakPasswords) == [items[0].id])
        #expect(report.items(for: .reusedPasswords) == [items[1].id, items[2].id])
        #expect(report.items(for: .duplicateItems).isEmpty)
    }

    @Test func unsecuredAndDuplicates() async {
        let auditor = WatchtowerAuditor(hibp: nil)
        let pw1 = PasswordGenerator.random(.init(length: 24))
        let pw2 = PasswordGenerator.random(.init(length: 24))
        let items = [
            login("Old Site", password: pw1, urls: ["http://insecure.example.com"]),
            login("GitHub", password: pw2, urls: ["https://github.com"], username: "michael"),
            login("GitHub (copy)", password: pw2, urls: ["https://github.com"], username: "michael"),
            // Same site and user, but not a copy.
            login("GitHub", password: pw1, urls: ["https://github.com"], username: "michael"),
            // A copy in another vault may be there on purpose.
            login("GitHub", password: pw2, urls: ["https://github.com"], username: "michael", vaultID: "other"),
            // Devices at home often have no https.
            login("Router", password: pw1, urls: ["http://192.168.1.1", "http://router.local", "http://nas"]),
        ]
        let report = await auditor.audit(items: items)
        #expect(report.items(for: .unsecuredWebsites) == [items[0].id])
        #expect(report.items(for: .duplicateItems) == [items[1].id, items[2].id])
        #expect(report.duplicateGroups.map(Set.init) == [[items[1].id, items[2].id]])
    }

    @Test("Removing copies keeps the favorite, else the oldest, and leaves ignored ones alone")
    func extraCopies() {
        var items = (0..<4).map { login("Same", password: "p\($0 / 4)") }
        for i in items.indices { items[i].createdAt = Date(timeIntervalSince1970: Double(i)) }
        #expect(WatchtowerAuditor.extraCopies(in: items).map(\.id) == items[1...].map(\.id))
        items[2].overview.isFavorite = true
        items[3].overview.watchtowerExclusions = [WatchtowerCheck.duplicateItems.rawValue]
        #expect(WatchtowerAuditor.extraCopies(in: items).map(\.id) == [items[0].id, items[1].id])
        items[0].trashedAt = Date()
        #expect(WatchtowerAuditor.extraCopies(in: items).map(\.id) == [items[1].id])
    }

    @Test("Ignoring one of two copies settles it for both")
    func ignoredCopy() async {
        var items = (0..<2).map { _ in login("Same", password: "p") }
        items[1].overview.watchtowerExclusions = [WatchtowerCheck.duplicateItems.rawValue]
        #expect(await WatchtowerAuditor().audit(items: items).items(for: .duplicateItems).isEmpty)
        items.append(login("Same", password: "p"))
        #expect(await WatchtowerAuditor().audit(items: items).items(for: .duplicateItems) == [items[0].id, items[2].id])
    }

    @Test("Items that differ in one thing are not copies")
    func almostCopies() {
        func email(_ main: String, _ smtp: String) -> VaultItem {
            var item = login("Mail", password: main)
            item.details.sections.append(ItemSection(title: "SMTP", fields: [ItemField(label: "password", kind: .concealed, value: smtp)]))
            item.details.sections[0].fields[1].purpose = nil
            return item
        }
        let plain = email("one", "two")
        var tagged = plain, noted = plain, renamed = plain
        tagged.overview.tags = ["Work"]; noted.details.notes = "x"; renamed.overview.title = "Mail 2"
        let swapped = email("two", "one")
        for other in [tagged, noted, renamed, swapped] {
            #expect(WatchtowerAuditor.duplicateGroups(in: [plain, other]).isEmpty)
        }
        #expect(WatchtowerAuditor.duplicateGroups(in: [plain, email("one", "two")]).count == 1)
    }

    @Test("Removing copies looks them up again and moves them to Recently Deleted")
    func trashCopies() async throws {
        let env = try await TestEnvironment.make()
        for _ in 0..<3 { try await env.items.create(login("Same", password: "p", vaultID: env.vault.id)) }
        var all = try await env.items.allItems()
        var edited = try #require(all.last)
        edited.details.notes = "changed since"
        try await env.items.update(edited)
        try await WatchtowerAuditor.trashExtraCopies(in: env.items)
        all = try await env.items.allItems()
        #expect(all.count == 3)
        #expect(all.filter { $0.trashedAt != nil }.count == 1)
        #expect(all.first { $0.id == edited.id }?.trashedAt == nil)
    }

    @Test("An alert hidden for today comes back at midnight, and is sealed on disk")
    func hiddenAlerts() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Jerusalem"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 21)))
        let old = ["weakPasswords/gone": now.addingTimeInterval(-1)]
        let hidden = HiddenAlertsStore.hiding(.weakPasswords, itemID: "a", in: old, now: now, calendar: calendar)
        #expect(hidden == ["weakPasswords/a": now.addingTimeInterval(3 * 3600)])

        let env = try await TestEnvironment.make()
        let store = HiddenAlertsStore(database: env.database, keyStore: env.keyStore)
        #expect(try await store.load().isEmpty)
        try await store.save(hidden)
        #expect(try await store.load() == hidden)
        let blob = try #require(try await env.database.syncMetaValue(key: "hiddenAlerts"))
        #expect(!String(decoding: blob, as: UTF8.self).contains("weak"))
        await env.keyStore.lock()
        await #expect(throws: (any Error).self) { try await store.load() }
    }

    @Test("Empty items and items with files are never copies of each other")
    func notDuplicates() {
        var note = VaultItem(vaultID: "v"), file = VaultItem(vaultID: "v")
        note.overview = ItemOverview(title: "Untitled", category: .secureNote)
        file.overview = ItemOverview(title: "Scan", category: .document)
        file.details = ItemDetails(sections: [ItemSection(fields: [ItemField(label: "file", kind: .file, value: "a")])])
        var note2 = note, file2 = file
        note2.id = "n2"; file2.id = "f2"
        #expect(WatchtowerAuditor.duplicateGroups(in: [note, note2, file, file2]).isEmpty)
    }

    @Test func twoFactorAvailable() async {
        let auditor = WatchtowerAuditor(hibp: nil)
        #expect(TwoFADirectory.totpDomains.count > 1000)
        #expect(TwoFADirectory.supportsTOTP(domain: "github.com"))

        let strong = { PasswordGenerator.random(.init(length: 24)) }
        let items = [
            login("GitHub", password: strong(), urls: ["https://github.com"]),
            login("GitHub with OTP", password: strong(), urls: ["https://github.com"], username: "other", otp: "JBSWY3DPEHPK3PXP"),
            login("No 2FA site", password: strong(), urls: ["https://definitely-not-in-directory-xyz.example"]),
        ]
        let report = await auditor.audit(items: items)
        #expect(report.items(for: .twoFactorAvailable) == [items[0].id])
    }

    @Test func expiringItems() async {
        let auditor = WatchtowerAuditor(hibp: nil)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone(identifier: "UTC")
        let soon = formatter.string(from: Date().addingTimeInterval(20 * 86_400))
        let far = formatter.string(from: Date().addingTimeInterval(400 * 86_400))

        var passport = VaultItem(vaultID: "v")
        passport.overview = ItemOverview(title: "Passport", category: .passport)
        passport.details = ItemDetails(sections: [ItemSection(fields: [
            ItemField(label: "expiry date", kind: .date, value: soon)
        ])])
        var passport2 = VaultItem(vaultID: "v")
        passport2.overview = ItemOverview(title: "Passport 2", category: .passport)
        passport2.details = ItemDetails(sections: [ItemSection(fields: [
            ItemField(label: "expiry date", kind: .date, value: far)
        ])])

        let report = await auditor.audit(items: [passport, passport2])
        #expect(report.items(for: .expiringItems) == [passport.id])
    }

    @Test func exclusionsAreRespected() async {
        let auditor = WatchtowerAuditor(hibp: nil)
        var item = login("A", password: "abc123", urls: ["http://a.com"])
        item.overview.watchtowerExclusions = [WatchtowerCheck.weakPasswords.rawValue]
        let report = await auditor.audit(items: [item])
        #expect(report.items(for: .weakPasswords).isEmpty)
        #expect(report.items(for: .unsecuredWebsites) == [item.id])
    }

    @Test func archivedAndTrashedSkipped() async {
        let auditor = WatchtowerAuditor(hibp: nil)
        var archived = login("A", password: "abc123")
        archived.overview.isArchived = true
        var trashed = login("B", password: "abc123")
        trashed.trashedAt = Date()
        let report = await auditor.audit(items: [archived, trashed])
        #expect(report.totalIssues == 0)
    }

    // MARK: Only real passwords

    @Test("Card numbers, PINs, IDs, licence keys and recovery phrases are not passwords")
    func onlyRealPasswords() async {
        let asked = Asked()
        let items = Category.allCases.map { category in
            var item = login(category.rawValue, password: "1234")
            item.overview.category = category
            return item
        }
        let expected = Set(items.filter {
            [.login, .password, .server, .database, .emailAccount, .wirelessRouter].contains($0.overview.category)
        }.map(\.id))
        let report = await WatchtowerAuditor(hibp: HIBPClient { try await asked.answer($0, breachedPassword: "1234") }).audit(items: items)
        #expect(report.items(for: .weakPasswords) == expected)
        #expect(report.items(for: .reusedPasswords) == expected)
        #expect(report.items(for: .vulnerablePasswords) == expected)
        #expect(report.passwordCount == expected.count)
        #expect(await asked.count == 1)
    }

    @Test("A private key is not looked up as a password, a readable password is")
    func keysAreNotPasswords() async {
        var item = login("A", password: "abc123")
        item.details.sections[0].fields[1].kind = .text
        #expect(await WatchtowerAuditor().audit(items: [item]).passwordCount == 1)
        item.details.sections[0].fields[1].kind = .sshKey
        #expect(await WatchtowerAuditor().audit(items: [item]).passwordCount == 0)
    }

    // MARK: Breached passwords

    @Test("Each password is looked up once, also when checking again")
    func rememberedLookups() async {
        let asked = Asked()
        let auditor = WatchtowerAuditor(hibp: HIBPClient { try await asked.answer($0, breachedPassword: "abc123") })
        let items = [login("A", password: "abc123"), login("B", password: "abc123"), login("C", password: PasswordGenerator.random())]
        for _ in 0..<2 {
            #expect(await auditor.audit(items: items).items(for: .vulnerablePasswords) == [items[0].id, items[1].id])
        }
        #expect(await asked.count == 2)
    }

    /// Stands in for the breach service.
    actor Asked {
        private(set) var count = 0
        private(set) var atOnce = 0
        private var running = 0

        func answer(_ request: URLRequest, breachedPassword: String? = nil, fail: Bool = false, delay: Duration = .zero) async throws -> (Data, URLResponse) {
            count += 1; running += 1
            defer { running -= 1 }
            atOnce = max(atOnce, running)
            try await Task.sleep(for: delay)
            if fail { throw URLError(.notConnectedToInternet) }
            var body = "0018A45C4D1DEF81644B54AB7F969B88D65:0"
            if let breachedPassword {
                let hash = Insecure.SHA1.hash(data: Data(breachedPassword.utf8)).map { String(format: "%02X", $0) }.joined()
                if request.url!.lastPathComponent == hash.prefix(5) { body += "\r\n\(hash.dropFirst(5)):42" }
            }
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    private func distinctLogins(_ count: Int) -> [VaultItem] {
        (0..<count).map { login("Site \($0)", password: "vR7!mQ2#xL9$-\($0)", urls: ["https://site\($0).example"]) }
    }

    @Test("A failed lookup is reported, never shown as all clear, and gives up early")
    func failedLookups() async {
        let asked = Asked()
        let report = await WatchtowerAuditor(hibp: HIBPClient { try await asked.answer($0, fail: true) }).audit(items: distinctLogins(50))
        #expect(report.incomplete == [.vulnerablePasswords])
        #expect(!report.isAllClear)
        #expect(await asked.count < 15)
    }

    @Test("A sign-in page instead of an answer counts as a failure")
    func captivePortal() async {
        let hibp = HIBPClient { request in
            (Data("<html>Welcome</html>".utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        #expect(await WatchtowerAuditor(hibp: hibp).audit(items: distinctLogins(1)).incomplete == [.vulnerablePasswords])
    }

    @Test("Looks up several passwords at once, but not all")
    func parallelLookups() async {
        let asked = Asked()
        let report = await WatchtowerAuditor(hibp: HIBPClient { try await asked.answer($0, delay: .milliseconds(5)) }).audit(items: distinctLogins(30))
        #expect(report.isAllClear)
        #expect(await asked.count == 30)
        #expect((2...6).contains(await asked.atOnce))
    }

    @Test("Cancelling (a lock) stops the lookups")
    func cancelledLookups() async throws {
        let asked = Asked()
        let items = distinctLogins(200)
        let audit = Task {
            await WatchtowerAuditor(hibp: HIBPClient { try await asked.answer($0, delay: .milliseconds(20)) }).audit(items: items)
        }
        while await asked.count == 0 { try await Task.sleep(for: .milliseconds(1)) }
        audit.cancel()
        let report = await audit.value
        #expect(!report.isAllClear)
        #expect(await asked.count < 60)
    }

    // MARK: Compromised websites

    private static let breachesJSON = """
    [{"Name":"Adobe","Title":"Adobe","Domain":"adobe.com","BreachDate":"2013-10-04","DataClasses":["Email addresses","Passwords"],
      "IsVerified":true,"IsFabricated":false,"IsSensitive":false,"IsRetired":false,"IsSpamList":false,"IsMalware":false,"IsStealerLog":false},
     {"Name":"Forum","Title":"Example Forum","Domain":"www.forum.example.com","BreachDate":"2020-06-01","DataClasses":["Passwords"],"IsVerified":true},
     {"Name":"MailOnly","Title":"Mail Only","Domain":"mail-only.com","BreachDate":"2020-06-01","DataClasses":["Email addresses"],"IsVerified":true},
     {"Name":"Fake","Title":"Fake","Domain":"fake.com","BreachDate":"2020-06-01","DataClasses":["Passwords"],"IsVerified":true,"IsFabricated":true},
     {"Name":"Combo","Title":"Combo List","Domain":"","BreachDate":"2020-06-01","DataClasses":["Passwords"],"IsVerified":true}]
    """

    private func sites(_ name: String = UUID().uuidString, status: Int = 200) -> SiteBreachClient {
        SiteBreachClient(cacheFile: FileManager.default.temporaryDirectory.appendingPathComponent("breaches-\(name).json")) { request in
            (Data(Self.breachesJSON.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }

    @Test("Flags a login whose site was breached after the password last changed")
    func compromisedWebsites() async {
        let day = { (string: String) in try! Date(string + "T12:00:00Z", strategy: .iso8601) }
        func item(_ url: String, created: String, changed: String? = nil) -> VaultItem {
            var item = login(url, password: PasswordGenerator.random(), urls: [url])
            item.createdAt = day(created)
            item.updatedAt = Date() // any edit moves this, so it must not count
            if let changed { item.details.passwordHistory = [.init(value: "old", replacedAt: day(changed))] }
            return item
        }
        let old = item("https://www.adobe.com/login", created: "2012-01-01")
        let forum = item("forum.example.com", created: "2019-01-01")
        let items = [
            old, forum,
            item("https://adobe.com", created: "2012-01-01", changed: "2014-01-01"),
            item("https://adobe.com", created: "2015-01-01"),
            item("https://example.com", created: "2012-01-01"), // only its forum was breached
            item("https://mail-only.com", created: "2012-01-01"),
            item("https://fake.com", created: "2012-01-01"),
        ]
        let report = await WatchtowerAuditor(sites: sites()).audit(items: items)
        #expect(report.items(for: .compromisedWebsites) == [old.id, forum.id])
        #expect(report.siteBreaches[old.id]?.title == "Adobe")
        #expect(report.incomplete.isEmpty)
    }

    @Test("The breach list is kept a day, reused offline, and never assumed")
    func breachListCache() async throws {
        let name = UUID().uuidString
        #expect(try await sites(name).breaches().count == 2)
        let offline = sites(name, status: 503)
        #expect(try await offline.breaches().count == 2)
        #expect(try await offline.breaches(now: Date().addingTimeInterval(5 * 86_400)).count == 2)
        await #expect(throws: URLError.self) { try await offline.breaches(now: Date().addingTimeInterval(60 * 86_400)) }

        let report = await WatchtowerAuditor(sites: sites(status: 503)).audit(items: distinctLogins(1))
        #expect(report.incomplete == [.compromisedWebsites])
        #expect(!report.isAllClear)
    }

    // MARK: Switches, score and wording

    @Test("A check that's off flags nothing and makes no request")
    func disabledChecks() async throws {
        let asked = Asked()
        let defaults = try #require(UserDefaults(suiteName: "watchtower-tests"))
        defer { defaults.removePersistentDomain(forName: "watchtower-tests") }
        #expect(WatchtowerCheck.enabled(in: defaults) == Set(WatchtowerCheck.allCases))
        for check in [WatchtowerCheck.vulnerablePasswords, .weakPasswords] { defaults.set(false, forKey: check.settingsKey) }
        let auditor = WatchtowerAuditor(hibp: HIBPClient { try await asked.answer($0, breachedPassword: "abc123") },
                                        checks: WatchtowerCheck.enabled(in: defaults))
        let report = await auditor.audit(items: [login("A", password: "abc123")])
        #expect(report.isAllClear)
        #expect(await asked.count == 0)
        #expect(report.strengths[.terrible]?.count == 1) // still rated

        let list = SiteBreachClient(cacheFile: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)) {
            try await asked.answer($0)
        }
        _ = await WatchtowerAuditor(sites: list, checks: Set(WatchtowerCheck.allCases).subtracting([.compromisedWebsites]))
            .audit(items: distinctLogins(1))
        #expect(await asked.count == 0)
    }

    @Test("What this Mac can check is ready before the network answers")
    func localFirst() async {
        actor Early { var report: WatchtowerReport?; func set(_ new: WatchtowerReport) { report = new } }
        let asked = Asked(), early = Early()
        let auditor = WatchtowerAuditor(hibp: HIBPClient { try await asked.answer($0, breachedPassword: "abc123") },
                                        checks: [.weakPasswords, .vulnerablePasswords])
        var item = login("A", password: "abc123")
        let final = await auditor.audit(items: [item]) { report in
            #expect(await asked.count == 0)
            await early.set(report)
        }
        #expect(await early.report?.items(for: .weakPasswords) == [item.id])
        #expect(await early.report?.incomplete == [.vulnerablePasswords]) // not known yet, so not clear
        #expect(final.items(for: .vulnerablePasswords) == [item.id])
        #expect(final.incomplete.isEmpty)

        // The next time, what was found stands until the new answer, unless it's now
        // ignored. But nothing is clear yet: this password hasn't been looked up.
        let new = login("B", password: PasswordGenerator.random())
        _ = await auditor.audit(items: [item, new], previous: final) { await early.set($0) }
        #expect(await early.report?.items(for: .vulnerablePasswords) == [item.id])
        #expect(await early.report?.incomplete == [.vulnerablePasswords])
        item.overview.watchtowerExclusions = [WatchtowerCheck.vulnerablePasswords.rawValue]
        _ = await auditor.audit(items: [item], previous: final) { await early.set($0) }
        #expect(await early.report?.items(for: .vulnerablePasswords).isEmpty == true)
    }

    @Test func score() async {
        let auditor = WatchtowerAuditor()
        #expect(await auditor.audit(items: []).score == nil)
        let good = distinctLogins(3)
        let best = await auditor.audit(items: good)
        #expect(best.score == 1000)
        #expect(best.rating == .excellent)
        let worse = await auditor.audit(items: good + [login("Bad", password: "abc123")])
        #expect(worse.score! < 1000)
        let reused = await auditor.audit(items: [login("A", password: "abc123"), login("B", password: "abc123")])
        #expect(reused.score! < 100)
        #expect(reused.rating == .terrible)
        #expect(reused.passwordCount == 2)
    }

    @Test func alerts() async throws {
        func summary(_ item: VaultItem) -> ItemSummary {
            ItemSummary(id: item.id, vaultID: item.vaultID, overview: item.overview, createdAt: item.createdAt, updatedAt: item.updatedAt, trashedAt: nil)
        }
        let shared = "vR7!mQ2#xL9$"
        let two = [login("A", password: shared, urls: ["github.com"]), login("B", password: shared, urls: ["http://b.example"])]
        var alerts = await WatchtowerAuditor().audit(items: two).alerts(for: summary(two[0]))
        #expect(alerts.map(\.check) == [.reusedPasswords, .twoFactorAvailable])
        #expect(alerts[0].message.hasPrefix("1 other item uses"))
        #expect(alerts[0].action == .changePassword(website: URL(string: "https://github.com")))
        guard case .addOneTimePassword(let guide) = alerts[1].action else { Issue.record("no 2FA action"); return }
        #expect(guide?.host() == "docs.github.com")

        alerts = await WatchtowerAuditor().audit(items: two + [login("C", password: shared)]).alerts(for: summary(two[1]))
        #expect(alerts[0].message.hasPrefix("2 other items use"))
        #expect(alerts[1].action == .useHTTPS)

        // The button opens the website the alert is about, not just the first one.
        var report = WatchtowerReport()
        let many = login("D", password: shared, urls: ["https://definitely-not-in-directory-xyz.example", "https://github.com", "login.adobe.com"])
        report.flagged = [.compromisedWebsites: [many.id], .twoFactorAvailable: [many.id]]
        report.siteBreaches = [many.id: SiteBreach(title: "Adobe", domain: "adobe.com", date: Date(timeIntervalSince1970: 0))]
        alerts = report.alerts(for: summary(many))
        #expect(alerts[0].action == .changePassword(website: URL(string: "https://login.adobe.com")))
        guard case .addOneTimePassword(let second) = alerts[1].action else { Issue.record("no 2FA action"); return }
        #expect(second != nil)
    }

    @Test("Expiry warnings follow the kind of item, and the last day still counts")
    func expiryWindows() async throws {
        let now = try #require(Calendar.gregorianLocal.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 9)))
        func item(_ category: PasswardsCore.Category, _ kind: FieldKind, _ value: String) -> VaultItem {
            var item = VaultItem(vaultID: "v")
            item.overview = ItemOverview(title: "x", category: category)
            item.details = ItemDetails(sections: [ItemSection(fields: [ItemField(label: "Expires", kind: kind, value: value)])])
            return item
        }
        let message = { (item: VaultItem) async -> String? in
            let report = await WatchtowerAuditor().audit(items: [item], now: now)
            let summary = ItemSummary(id: item.id, vaultID: "v", overview: item.overview, createdAt: now, updatedAt: now, trashedAt: nil)
            return report.alerts(for: summary, now: now).first.map { "\($0.title): \($0.message)" }
        }
        #expect(await message(item(.creditCard, .monthYear, "2026-05"))?.hasPrefix("Expiring Soon") == nil) // ends May 31
        #expect(await message(item(.creditCard, .monthYear, "2026-04"))?.hasPrefix("Expiring Soon: This item expires in 51 days") == true)
        #expect(await message(item(.creditCard, .monthYear, "2026-02"))?.hasPrefix("Expired:") == true)
        #expect(await message(item(.creditCard, .date, "2026-03-10"))?.contains("expires today") == true)
        #expect(await message(item(.creditCard, .date, "2026-03-11"))?.contains("expires tomorrow") == true)
        #expect(await message(item(.creditCard, .date, "2026-03-09"))?.hasPrefix("Expired:") == true)
        #expect(await message(item(.passport, .date, "2026-12-01")) != nil)
        #expect(await message(item(.apiCredential, .date, "2026-06-01")) != nil)
        #expect(await message(item(.membership, .date, "2026-06-01")) == nil)
        #expect(await message(item(.membership, .date, "soon")) == nil)
    }

    @Test func hibpResponseParsing() {
        // Recorded-style fixture: suffix list for some prefix.
        let body = """
        0018A45C4D1DEF81644B54AB7F969B88D65:1
        00D4F6E8FA6EECAD2A3AA415EEC418D38EC:2
        011053FD0102E94D6AE2F8B83D76FAF94F6:9999
        """
        #expect(HIBPClient.match(suffix: "011053FD0102E94D6AE2F8B83D76FAF94F6", in: Data(body.utf8)) == 9999)
        #expect(HIBPClient.match(suffix: "0018A45C4D1DEF81644B54AB7F969B88D65", in: Data(body.utf8)) == 1)
        #expect(HIBPClient.match(suffix: "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF", in: Data(body.utf8)) == 0)
    }

    @Test func registrableDomain() {
        #expect(WatchtowerAuditor.registrableDomain("https://www.login.github.com/session") == "github.com")
        #expect(WatchtowerAuditor.registrableDomain("github.com") == "github.com")
        #expect(WatchtowerAuditor.registrableDomain("not a url") == nil)
        #expect(WatchtowerAuditor.registrableDomain("httpie.io") == "httpie.io")
    }

    @Test("The breach list is only compared at the start of a line, whatever its line ends and case")
    func hibpLines() {
        let suffix = "011053FD0102E94D6AE2F8B83D76FAF94F6"
        func count(_ body: String) -> Int { HIBPClient.match(suffix: suffix, in: Data(body.utf8)) }
        #expect(count("\(suffix):12\r\nX:1") == 12)
        #expect(count("X:1\r\n\(suffix.lowercased()):7\r\n") == 7)
        #expect(count("X\(suffix):5\n\(suffix)") == 0)
        #expect(count("\(suffix):0\r\n") == 0) // padding
        #expect(count("") == 0)
    }

    @Test("A copy with another place, reminder or earlier password isn't an extra one")
    func copiesThatDiffer() {
        var items = (0..<2).map { login("Alarm", password: "p\($0 / 2)") }
        for i in items.indices { items[i].createdAt = Date(timeIntervalSince1970: Double(i)) }
        #expect(WatchtowerAuditor.extraCopies(in: items).count == 1)
        var place = items
        place[0].details.location = ItemLocation(label: "Cabin")
        place[1].details.location = ItemLocation(label: "Office")
        #expect(WatchtowerAuditor.extraCopies(in: place).isEmpty)
        var reminder = items
        reminder[1].details.expiryAlert = ExpiryAlert(fieldID: UUID(), leadDays: 30)
        #expect(WatchtowerAuditor.extraCopies(in: reminder).isEmpty)
        var history = items
        history[1].details.passwordHistory = [PasswordHistoryEntry(value: "old", replacedAt: Date())]
        #expect(WatchtowerAuditor.extraCopies(in: history).isEmpty)
        history[0].details.passwordHistory = history[1].details.passwordHistory
        #expect(WatchtowerAuditor.extraCopies(in: history).count == 1)
    }
}
