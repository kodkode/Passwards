import Foundation
import GRDB
import Testing
@testable import PasswardsCore

@Suite("Changing several items")
struct BulkItemTests {
    private func make(_ env: TestEnvironment, tags: [String] = []) async throws -> VaultItem {
        try await env.items.create(VaultItem(vaultID: env.vault.id, overview: ItemOverview(title: "Item", tags: tags)))
    }
    private func tags(_ env: TestEnvironment, _ id: String) async throws -> [String]? {
        try await env.items.item(id: id)?.overview.tags
    }

    @Test("Changes what isn't already so, dates it later, and marks it for sync")
    func bulkChanges() async throws {
        let env = try await TestEnvironment.make()
        let a = try await make(env), b = try await make(env)
        let ids = [a.id, b.id]
        let other = try await env.vaults.createVault(attributes: VaultAttributes(name: "Other"))
        let changes: [(String, ([String]) async throws -> [String])] = [
            ("archive", { try await env.items.setArchived(true, itemIDs: $0) }),
            ("unarchive", { try await env.items.setArchived(false, itemIDs: $0) }),
            ("favorite", { try await env.items.setFavorite(true, itemIDs: $0) }),
            ("tag", { try await env.items.addTag(" Work / Clients/", itemIDs: $0) }),
            ("untag", { try await env.items.removeTag("Work/Clients", itemIDs: $0) }),
            ("move", { try await env.items.move(itemIDs: $0, toVault: other.id) }),
            ("trash", { try await env.items.moveToTrash(itemIDs: $0) }),
            ("restore", { try await env.items.restoreFromTrash(itemIDs: $0) }),
        ]
        for (name, change) in changes {
            try await env.markAllSynced()
            let before = try #require(try await env.row(a.id)).updatedAt
            #expect(try await Set(change(ids)) == Set(ids), "\(name)")
            let after = try #require(try await env.row(a.id))
            #expect(after.updatedAt > before, "\(name)")
            #expect(after.syncState == "pending", "\(name)")
            #expect(try await change(ids).isEmpty, "\(name) again")
        }
        let summary = try #require(try await env.items.allSummaries().first { $0.id == a.id })
        #expect(summary.vaultID == other.id && summary.trashedAt == nil)
        #expect(summary.overview.isFavorite && !summary.overview.isArchived && summary.overview.tags.isEmpty)

        try await env.items.deletePermanently(itemIDs: ids)
        #expect(try await env.items.allSummaries().isEmpty)
        #expect(try await env.tombstones() == Set(ids.map { "item-\($0)" }))
    }

    @Test("A change beats a version dated by a device whose clock is ahead")
    func clockAhead() async throws {
        let env = try await TestEnvironment.make()
        let item = try await make(env)
        let future = Date().addingTimeInterval(3600)
        try await env.database.writer.write { try $0.execute(sql: "UPDATE item SET updatedAt = ?", arguments: [future]) }
        try await env.items.moveToTrash(itemID: item.id)
        let row = try #require(try await env.row(item.id))
        #expect(row.updatedAt.timeIntervalSince(future) >= 0.001)
    }

    @Test("Renaming a tag reaches nested, archived and trashed items, and merges duplicates")
    func renameTag() async throws {
        let env = try await TestEnvironment.make()
        let nested = try await make(env, tags: ["Work/Clients", "Work", "Job"])
        let archived = try await make(env, tags: ["Work"])
        let trashed = try await make(env, tags: ["Work/Old"])
        let similar = try await make(env, tags: ["Workshop"])
        try await env.items.setArchived(true, itemIDs: [archived.id])
        try await env.items.moveToTrash(itemID: trashed.id)

        #expect(try await Set(env.items.renameTag("Work", to: "Job")) == [nested.id, archived.id, trashed.id])
        #expect(try await tags(env, nested.id) == ["Job/Clients", "Job"])
        #expect(try await tags(env, archived.id) == ["Job"])
        #expect(try await tags(env, trashed.id) == ["Job/Old"])
        #expect(try await tags(env, similar.id) == ["Workshop"])

        try await env.items.deleteTag("Job")
        for id in [nested.id, archived.id, trashed.id] { #expect(try await tags(env, id) == []) }
        #expect(try await tags(env, similar.id) == ["Workshop"])
    }

    @Test("Restoring a version keeps the password history and where the item is")
    func restoreVersion() async throws {
        func login(_ password: String) -> [ItemSection] {
            [ItemSection(fields: [ItemField(label: "password", kind: .concealed, value: password, purpose: .password)])]
        }
        let env = try await TestEnvironment.make()
        var item = try await make(env)
        item.details.sections = login("one")
        try await env.items.update(item)
        item.details.sections = login("two")
        item.details.passwordHistory = [PasswordHistoryEntry(value: "one", replacedAt: Date())]
        try await env.items.update(item)
        try await env.items.setFavorite(true, itemIDs: [item.id])
        try await env.items.setArchived(true, itemIDs: [item.id])

        let version = try #require(try await env.items.versions(itemID: item.id).first {
            $0.details.firstField(withPurpose: .password)?.value == "one"
        })
        try await env.items.restoreVersion(version, itemID: item.id)
        let restored = try #require(try await env.items.item(id: item.id))
        #expect(restored.details.firstField(withPurpose: .password)?.value == "one")
        #expect(restored.details.passwordHistory.map(\.value) == ["one", "two"])
        #expect(restored.overview.isFavorite && restored.overview.isArchived && restored.trashedAt == nil)
    }

    @Test("A duplicate has its own key and its own copies of the files")
    func duplicate() async throws {
        let env = try await TestEnvironment.make()
        let other = try await env.vaults.createVault(attributes: VaultAttributes(name: "Other"))
        let (item, file) = try await env.itemWithFile("contents")
        try await env.items.setFavorite(true, itemIDs: [item.id])
        let copy = try await env.items.duplicate(itemID: item.id, toVault: other.id, title: "Passport copy")

        #expect(copy.id != item.id && copy.vaultID == other.id)
        #expect(copy.overview.title == "Passport copy" && !copy.overview.isFavorite)
        let copiedFile = copy.details.sections[0].fields[0].value
        #expect(copiedFile != file)
        try await env.items.deletePermanently(itemID: item.id)
        let store = try env.attachments
        #expect(try await store.decrypt(attachmentID: copiedFile) == Data("contents".utf8))
        #expect(try await store.metadata(attachmentID: copiedFile).filename == "scan.pdf")
        #expect(try await env.items.versions(itemID: copy.id).isEmpty)
        #expect(await env.engine.buildRecord(recordName: "attach-\(copiedFile)") != nil)
    }

    @Test("A duplicate that can't be completed leaves nothing behind")
    func failedDuplicate() async throws {
        let env = try await TestEnvironment.make()
        let (item, file) = try await env.itemWithFile()
        let store = try env.attachments
        try FileManager.default.removeItem(at: store.fileURL(file))
        await #expect(throws: (any Error).self) { try await env.items.duplicate(itemID: item.id) }
        #expect(try await env.items.allSummaries().count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.directory.path).isEmpty)
    }

    private func url(_ value: String, _ rule: AutofillRule?) -> ItemField {
        ItemField(label: "website", kind: .url, value: value, autofillRule: rule)
    }

    @Test("A website with an autofill rule is never among the plain ones, whatever saves the item")
    func autofillRules() async throws {
        let env = try await TestEnvironment.make()
        func stored() async throws -> ItemOverview { try #require(try await env.items.allSummaries().first?.overview) }
        var item = VaultItem(vaultID: env.vault.id)
        let fields = [
            url("https://a.com", .exactHost), url("https://a.com", .never), url("https://a.com", nil),
            url("https://b.com", nil), url("https://c.com", AutofillRule(rawValue: "later")),
        ]
        item.details.sections = [ItemSection(fields: fields)]
        item.overview.urls = fields.map(\.value) // as `VaultQuery.reconcileOverview` leaves them
        try await env.items.create(item)
        #expect(try await stored().urls == ["https://b.com"])
        #expect(try await stored().allWebsites == ["https://b.com", "https://a.com", "https://c.com"])
        #expect(try await stored().autofillRule(for: "https://a.com") == .never) // the stricter of two
        #expect(try await stored().autofillRule(for: "https://b.com") == .anywhere)
        #expect(try await stored().autofillRule(for: "https://c.com") == AutofillRule(rawValue: "later"))

        try await env.items.update(item)
        #expect(try await stored().urls == ["https://b.com"])

        // An overview-only change by a caller that knows nothing of the rules.
        var overview = item.overview
        overview.title = "Renamed"
        try await env.items.updateOverview(overview, itemID: item.id)
        #expect(try await stored().title == "Renamed")
        #expect(try await stored().urls == ["https://b.com"])
        #expect(try await stored().autofillRules?.count == 2)

        // Without the rules every address is back; restoring brings the rules back.
        var open = item
        open.details.sections[0].fields = [url("https://a.com", nil)]
        open.overview.urls = ["https://a.com"]
        try await env.items.update(open)
        #expect(try await stored().urls == ["https://a.com"])
        #expect(try await stored().autofillRules == nil)
        let version = try #require(try await env.items.versions(itemID: item.id).last)
        try await env.items.restoreVersion(version, itemID: item.id)
        #expect(try await stored().urls == ["https://b.com"])
        #expect(try await stored().autofillRules?.count == 2)
    }

    @Test("Autofill follows each website's rule", arguments: [
        ("https://a.com", nil, "https://login.a.com/x", true),
        ("https://a.com", AutofillRule.exactHost, "https://a.com/login", true),
        ("a.com", .exactHost, "https://A.com:443/login", true),
        ("https://a.com:8443", .exactHost, "https://a.com:8443", true),
        ("https://a.com", .exactHost, "https://a.com:8443", false),
        ("https://a.com", .exactHost, "https://www.a.com", false),
        ("https://a.com", .exactHost, "http://a.com", false),
        ("https://a.com", .never, "https://a.com", false),
        ("https://a.com", AutofillRule(rawValue: "later"), "https://a.com", false),
    ] as [(String, AutofillRule?, String, Bool)])
    func allowsAutofill(saved: String, rule: AutofillRule?, page: String, expected: Bool) {
        var item = VaultItem(vaultID: "v")
        item.details.sections = [ItemSection(fields: [url(saved, rule)])]
        item.overview.urls = [saved]
        item.applyAutofillRules()
        #expect(item.overview.allowsAutofill(on: page) == expected)
    }

    @Test("Picked by hand: fill on its own site, ask elsewhere, refuse where a rule or http rules it out")
    func autofillChoice() {
        func choice(_ saved: String, _ rule: AutofillRule? = nil, _ pages: [String]) -> ItemOverview.AutofillChoice {
            var item = VaultItem(vaultID: "v")
            item.details.sections = [ItemSection(fields: [ItemField(label: "website", kind: .url, value: saved, autofillRule: rule)])]
            item.applyAutofillRules()
            if rule == nil { item.overview.urls = [saved] }
            return item.overview.autofillChoice(on: pages)
        }
        #expect(choice("https://bank.com", nil, ["login.bank.com"]) == .fill)
        #expect(choice("https://bank.com", nil, ["https://other.com", "https://bank.com"]) == .fill)
        #expect(choice("https://bank.com", nil, ["https://bank.com.evil.com"]) == .ask)
        #expect(choice("https://bank.com", nil, []) == .ask)
        #expect(choice("https://bank.com", nil, ["http://bank.com"]) == .refuse)
        #expect(choice("https://bank.com", .never, ["https://bank.com"]) == .refuse)
        #expect(choice("https://bank.com", .exactHost, ["https://login.bank.com"]) == .refuse)
        #expect(choice("https://bank.com", .exactHost, ["https://bank.com"]) == .fill)
    }

    @Test("Restoring a version keeps ignored alerts, and the icon if the old one's picture is gone")
    func restoreKeepsAlertsAndIcon() async throws {
        let env = try await TestEnvironment.make()
        var item = try await make(env)
        item.overview.iconAttachmentID = UUID().uuidString // never stored here
        try await env.items.update(item)
        item.overview.iconAttachmentID = nil
        item.overview.watchtowerExclusions = ["weak"]
        try await env.items.update(item)
        let version = try #require(try await env.items.versions(itemID: item.id).first)
        #expect(version.overview.iconAttachmentID != nil)
        try await env.items.restoreVersion(version, itemID: item.id)
        let restored = try #require(try await env.items.item(id: item.id)?.overview)
        #expect(restored.watchtowerExclusions == ["weak"])
        #expect(restored.iconAttachmentID == nil)
    }

    @Test("Changes that iCloud doesn't have yet are counted, also while locked")
    func pendingChanges() async throws {
        let env = try await TestEnvironment.make()
        let a = try await make(env), b = try await make(env)
        try await env.markAllSynced()
        #expect(try await env.items.pendingItemIDs().isEmpty)
        #expect(try await env.database.hasUnsentChanges() == false)
        try await env.items.setFavorite(true, itemIDs: [a.id])
        await env.keyStore.lock()
        #expect(try await env.items.pendingItemIDs() == [a.id])
        try await env.markAllSynced()
        try await env.items.deletePermanently(itemID: b.id)
        #expect(try await env.items.pendingItemIDs().isEmpty)
        #expect(try await env.database.hasUnsentChanges())
    }

    @Test("Synced records carry the new item data")
    func recordsCarryNewData() async throws {
        let env = try await TestEnvironment.make()
        var item = VaultItem(vaultID: env.vault.id)
        let date = ItemField(label: "expires", kind: .date, value: "2030-01-01")
        item.details = ItemDetails(
            sections: [ItemSection(fields: [date], kind: .securityQuestions)],
            location: ItemLocation(label: "Home", latitude: 1.5, longitude: 2),
            expiryAlert: ExpiryAlert(fieldID: date.id, leadDays: 60))
        try await env.items.create(item)
        let record = try await env.incoming(item.id)
        try await env.database.writer.write { try $0.execute(sql: "DELETE FROM item") }
        await env.engine.applyRemoteRecord(record)
        #expect(try await env.items.item(id: item.id)?.details == item.details)
    }
}
