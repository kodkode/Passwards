import Foundation
import GRDB
import Testing
@testable import PasswardsCore

/// The sealed, device-only stores.
@Suite("Private device-only data")
struct PrivateStoreTests {
    private func blob(_ env: TestEnvironment, _ key: String) async throws -> Data? {
        try await env.database.syncMetaValue(key: key)
    }

    @Test("Item usage counts, and forgets deleted items")
    func usage() async throws {
        let env = try await TestEnvironment.make()
        let store = ItemUsageStore(database: env.database, keyStore: env.keyStore)
        let a = try await env.items.create(VaultItem(vaultID: env.vault.id))
        let b = try await env.items.create(VaultItem(vaultID: env.vault.id))
        #expect(try await store.all().isEmpty)
        let now = Date(timeIntervalSince1970: 1_000_000)
        try await store.recordUse(itemID: a.id, at: now)
        try await store.recordUse(itemID: a.id, at: now.addingTimeInterval(-5))
        #expect(try await store.all() == [a.id: ItemUsage(lastUsed: now, count: 2)])
        try await env.items.deletePermanently(itemID: a.id)
        try await store.recordUse(itemID: b.id, at: now)
        #expect(try await Set(store.all().keys) == [b.id])
    }

    @Test("Uses recorded at the same moment all count")
    func concurrentUses() async throws {
        let env = try await TestEnvironment.make()
        let store = ItemUsageStore(database: env.database, keyStore: env.keyStore)
        let item = try await env.items.create(VaultItem(vaultID: env.vault.id))
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<20 { group.addTask { try await store.recordUse(itemID: item.id) } }
            try await group.waitForAll()
        }
        #expect(try await store.all()[item.id]?.count == 20)
    }

    @Test("Nothing is readable on disk or while locked")
    func sealed() async throws {
        let env = try await TestEnvironment.make()
        let state = UIStateStore(database: env.database, keyStore: env.keyStore)
        try await state.add("secret clinic", to: .recentSearches)
        let stored = try #require(try await blob(env, "uiState"))
        #expect(stored.range(of: Data("clinic".utf8)) == nil)
        #expect(stored.range(of: Data("recentSearches".utf8)) == nil)
        await env.keyStore.lock()
        await #expect(throws: (any Error).self) { try await state.get(.recentSearches) }
        await #expect(throws: (any Error).self) { try await state.add("x", to: .recentSearches) }
        #expect(try await blob(env, "uiState") == stored)
    }

    @Test("Recent searches are newest first, without repeats, and limited")
    func uiState() async throws {
        let env = try await TestEnvironment.make()
        let state = UIStateStore(database: env.database, keyStore: env.keyStore)
        #expect(try await state.get(.recentSearches) == nil)
        for search in ["bank", "mail", " Bank ", "  "] { try await state.add(search, to: .recentSearches) }
        #expect(try await state.get(.recentSearches) == ["Bank", "mail"])
        try await state.add("new", to: .recentSearches, limit: 2)
        #expect(try await state.get(.recentSearches) == ["new", "Bank"])

        let place = SavedPlace(section: "tag", value: "Work")
        try await state.set(place, for: .lastPlace)
        #expect(try await state.get(.lastPlace) == place)
        try await state.set(nil, for: .lastPlace)
        #expect(try await state.get(.lastPlace) == nil)
        #expect(try await state.get(.recentSearches)?.count == 2)
    }

    @Test("Collections keep their order and leave out deleted vaults")
    func collections() async throws {
        let env = try await TestEnvironment.make()
        let store = CollectionStore(database: env.database, keyStore: env.keyStore)
        let travel = try await env.vaults.createVault(attributes: VaultAttributes(name: "Travel"))
        var home = VaultCollection(name: "Home", vaultIDs: [env.vault.id, travel.id])
        try await store.save(home)
        try await store.save(VaultCollection(name: "All later ones", includesNewVaults: true))
        home.name = "Family"
        try await store.save(home)
        #expect(try await store.all().map(\.name) == ["Family", "All later ones"])

        try await env.vaults.deleteVault(id: travel.id)
        #expect(try await store.all()[0].vaultIDs == [env.vault.id])
        let new = try await env.vaults.createVault(attributes: VaultAttributes(name: "New"))
        #expect(try await store.all().map { $0.contains(vaultID: new.id) } == [false, true])
        #expect(try await store.all()[1].contains(vaultID: env.vault.id) == false)
        try await store.delete(id: home.id)
        #expect(try await store.all().count == 1)
    }

    @Test("The activity log is newest first and keeps the last 500")
    func activityLog() async throws {
        let env = try await TestEnvironment.make()
        let log = ActivityLogStore(database: env.database, keyStore: env.keyStore)
        try await log.record(DeveloperActivity(tool: .ssh, app: "Terminal", command: "ssh", subject: "first", outcome: .approved))
        for i in 1...ActivityLogStore.capacity {
            try await log.record(DeveloperActivity(tool: .commandLine, app: "Terminal", command: "item get", subject: "\(i)", outcome: .denied))
        }
        let entries = try await log.entries()
        #expect(entries.count == 500)
        #expect(entries.first?.subject == "500" && entries.last?.subject == "1")
        try await log.clear()
        #expect(try await log.entries().isEmpty)
    }

    @Test("What an old backup had in the trash isn't deleted at the first sync after a restore")
    func restoredTrash() async throws {
        let env = try await TestEnvironment.make()
        let item = try await env.items.create(VaultItem(vaultID: env.vault.id, overview: ItemOverview(title: "Old")))
        try await env.database.writer.write {
            try $0.execute(sql: "UPDATE item SET trashedAt = ?", arguments: [Date().addingTimeInterval(-60 * 86_400)])
        }
        let backup = BackupStore(database: env.database, attachmentsDirectory: env.database.attachmentsDirectory)
        let (account, contents, _) = try await backup.collect()
        try await backup.restore(account: account, contents: contents)
        #expect(try await env.database.purgeTrash() == false)
        #expect(try await env.items.item(id: item.id)?.trashedAt != nil)
    }

    @Test("A backup carries collections and the new item data, but not device-only history")
    func backup() async throws {
        let env = try await TestEnvironment.make()
        var attributes = env.vault.attributes
        attributes.description = "Bills"
        try await env.vaults.updateVaultAttributes(attributes, vaultID: env.vault.id)
        var item = VaultItem(vaultID: env.vault.id)
        item.details.location = ItemLocation(label: "Home")
        try await env.items.create(item)
        let collection = VaultCollection(name: "Family", vaultIDs: [env.vault.id])
        try await CollectionStore(database: env.database, keyStore: env.keyStore).save(collection)
        let usage = ItemUsageStore(database: env.database, keyStore: env.keyStore)
        try await usage.recordUse(itemID: item.id)

        let backup = BackupStore(database: env.database, attachmentsDirectory: env.database.attachmentsDirectory)
        let (account, contents, _) = try await backup.collect()
        try await backup.restore(account: account, contents: contents)
        #expect(try await CollectionStore(database: env.database, keyStore: env.keyStore).all().map(\.name) == ["Family"])
        #expect(try await env.items.item(id: item.id)?.details.location?.label == "Home")
        #expect(try await env.vaults.allVaults().first?.attributes.description == "Bills")
        #expect(try await usage.all().isEmpty)
    }

    @Test("A vault that arrives while the collection is edited counts as new")
    func collectionWithLateVault() async throws {
        let env = try await TestEnvironment.make()
        let store = CollectionStore(database: env.database, keyStore: env.keyStore)
        let left = try await env.vaults.createVault(attributes: VaultAttributes(name: "Left out"))
        let shown = Set(try await env.vaults.allVaults().map(\.id))
        let late = try await env.vaults.createVault(attributes: VaultAttributes(name: "Late"))
        try await store.save(VaultCollection(name: "C", vaultIDs: [env.vault.id], includesNewVaults: true), shownVaultIDs: shown)
        let saved = try #require(try await store.all().first)
        #expect(saved.contains(vaultID: late.id) && saved.contains(vaultID: env.vault.id) && !saved.contains(vaultID: left.id))
    }
}
