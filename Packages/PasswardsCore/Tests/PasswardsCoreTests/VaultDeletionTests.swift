import CloudKit
import Foundation
import GRDB
import Testing
@testable import PasswardsCore

@Suite("Deleting a vault")
struct VaultDeletionTests {
    private func secondVault(_ env: TestEnvironment) async throws -> Vault {
        try await env.vaults.createVault(attributes: VaultAttributes(name: "Travel"))
    }

    @Test("Takes its items and files with it, here and in iCloud")
    func deletesContents() async throws {
        let env = try await TestEnvironment.make()
        let travel = try await secondVault(env)
        let (gone, file) = try await env.itemWithFile(vaultID: travel.id)
        let (kept, keptFile) = try await env.itemWithFile()
        try await env.vaults.deleteVault(id: travel.id)
        #expect(try await env.vaults.allVaults().map(\.id) == [env.vault.id])
        #expect(try await env.items.allSummaries().map(\.id) == [kept.id])
        #expect(!env.hasFile(file) && env.hasFile(keptFile))
        #expect(try await env.tombstones() == ["vault-\(travel.id)", "item-\(gone.id)", "attach-\(file)"])
    }

    @Test("The last vault can't be deleted")
    func lastVault() async throws {
        let env = try await TestEnvironment.make()
        await #expect(throws: VaultRepositoryError.lastVault) { try await env.vaults.deleteVault(id: env.vault.id) }
        #expect(try await env.vaults.allVaults().count == 1)
    }

    /// For a newer version of an item, see `StaleDeletionTests`.
    @Test("A late rename, the deleted version or a new item in the trash doesn't bring it back")
    func staysDeleted() async throws {
        let env = try await TestEnvironment.make()
        let travel = try await secondVault(env)
        let (item, file) = try await env.itemWithFile(vaultID: travel.id)
        let engine = env.engine
        let vaultRecord = try #require(await engine.buildRecord(recordName: "vault-\(travel.id)"))
        let deleted = try await env.incoming(item.id)
        let attachment = try #require(await engine.buildRecord(recordName: "attach-\(file)"))
        let newID = UUID().uuidString
        let new = CKRecord(recordType: "Item", recordID: await engine.recordID("item-\(newID)"))
        for key in deleted.allKeys() { new[key] = deleted[key] }
        new["trashedAt"] = Date()

        try await env.vaults.deleteVault(id: travel.id)
        for record in [vaultRecord, deleted, attachment, new] { await engine.applyRemoteRecord(record) }

        #expect(try await env.vaults.allVaults().count == 1)
        #expect(try await env.items.allSummaries().isEmpty)
        #expect(!env.hasFile(file))
        // The unknown item is removed from iCloud too.
        #expect(try await env.tombstones().contains("item-\(newID)"))
        #expect(await engine.deferredRecords.isEmpty)
    }

    @Test("An item moved out before the deletion survives a stale copy of it")
    func movedOutItemSurvives() async throws {
        let env = try await TestEnvironment.make()
        let travel = try await secondVault(env)
        let (item, _) = try await env.itemWithFile(vaultID: travel.id)
        let stale = try await env.incoming(item.id, updatedAt: Date().addingTimeInterval(60))
        try await env.items.move(itemID: item.id, toVault: env.vault.id)
        try await env.markAllSynced()
        try await env.vaults.deleteVault(id: travel.id)
        await env.engine.applyRemoteRecord(stale)
        let row = try #require(try await env.row(item.id))
        #expect(row.vaultId == env.vault.id)
        #expect(row.syncState == "pending") // put back over the stale copy
    }

    @Test("Deleted on another device: contents go here too, including what only this device uploaded")
    func remoteDeletion() async throws {
        let env = try await TestEnvironment.make()
        let travel = try await secondVault(env)
        let (item, file) = try await env.itemWithFile(vaultID: travel.id)
        try await env.markAllSynced()
        let engine = env.engine
        await engine.applyRemoteDeletion(engine.recordID("vault-\(travel.id)"))
        #expect(try await env.vaults.allVaults().map(\.id) == [env.vault.id])
        #expect(!env.hasFile(file))
        #expect(try await env.tombstones() == ["item-\(item.id)", "attach-\(file)"])

        // A rename that failed because the vault is gone isn't uploaded as a new vault.
        await engine.recreate(engine.recordID("vault-\(travel.id)"))
        #expect(await engine.buildRecord(recordName: "vault-\(travel.id)") == nil)
    }

    @Test("Deleted on another device: an item iCloud hasn't seen stays, with its vault")
    func remoteDeletionWithUnsentItem() async throws {
        let env = try await TestEnvironment.make()
        let travel = try await secondVault(env)
        let (item, file) = try await env.itemWithFile(vaultID: travel.id)
        let engine = env.engine
        await engine.applyRemoteDeletion(engine.recordID("vault-\(travel.id)"))
        #expect(try await env.row(item.id)?.vaultId == travel.id)
        #expect(env.hasFile(file))
        #expect(try await env.tombstones().isEmpty)
        for name in ["vault-\(travel.id)", "item-\(item.id)", "attach-\(file)"] {
            #expect(await engine.buildRecord(recordName: name) != nil)
        }
    }

    /// Another device made a new vault, moved the item there and deleted the item's
    /// old vault. Returns this device, and what iCloud sends it.
    private func movedElsewhere() async throws -> (
        env: TestEnvironment, old: Vault, new: Vault, item: VaultItem, file: String, records: [CKRecord]
    ) {
        let env = try await TestEnvironment.make()
        let old = try await secondVault(env)
        let (item, file) = try await env.itemWithFile(vaultID: old.id)
        try await env.markAllSynced()
        let new = try await env.vaults.createVault(attributes: VaultAttributes(name: "New"))
        let vaultRecord = try #require(await env.engine.buildRecord(recordName: "vault-\(new.id)"))
        try await env.database.writer.write { _ = try VaultRecord.deleteOne($0, key: new.id) }
        let row = try #require(try await env.row(item.id))
        let oldRecord = try #require(try await env.vaults.vaultRecord(id: old.id))
        let itemKey = try await env.keyStore.itemKey(
            itemID: item.id, encItemKey: row.encItemKey, vaultID: old.id, encVaultKey: oldRecord.encVaultKey)
        let newKey = try await env.keyStore.vaultKey(vaultID: new.id, encVaultKey: vaultRecord["encVaultKey"] as? Data ?? Data())
        let itemRecord = try await env.incoming(item.id, vaultID: new.id, updatedAt: Date().addingTimeInterval(60))
        itemRecord["encItemKey"] = try EncryptedBlob.wrapKey(itemKey, under: newKey, aad: "item:\(item.id)")
        return (env, old, new, item, file, [itemRecord, vaultRecord]) // the item before its vault
    }

    @Test("An item another device moved out of a vault survives that vault's deletion", arguments: [1, 2, 3])
    func movedItemSurvivesRemoteDeletion(batches: Int) async throws {
        let (env, old, new, item, file, records) = try await movedElsewhere()
        let engine = env.engine
        let deletion = [await engine.recordID("vault-\(old.id)")]
        // CloudKit sends each record where it last changed, so the deletion can come first.
        switch batches {
        case 1: await engine.applyFetched(records, deletions: deletion)
        case 2:
            await engine.applyFetched([], deletions: deletion)
            await engine.applyFetched(records, deletions: [])
        default:
            await engine.applyFetched([], deletions: deletion)
            await engine.applyFetched([records[0]], deletions: [])
            await engine.applyFetched([records[1]], deletions: [])
        }
        await engine.finishFetch()

        #expect(try await Set(env.vaults.allVaults().map(\.id)) == [env.vault.id, new.id])
        #expect(try await env.items.item(id: item.id)?.vaultID == new.id)
        #expect(try await env.attachments.decrypt(attachmentID: file) == Data("scan".utf8))
        #expect(try await env.tombstones().isEmpty)
    }

    @Test("The sync token isn't stored while a fetched change is only in memory")
    func tokenWaits() async throws {
        let (env, old, _, _, _, records) = try await movedElsewhere()
        let engine = env.engine
        func token() async throws -> Data? { try await env.database.syncMetaValue(key: SyncEngine.stateKey) }
        await engine.saveState(Data([1]))
        #expect(try await token() == Data([1]))
        await engine.applyFetched([], deletions: [engine.recordID("vault-\(old.id)")])
        await engine.saveState(Data([2]))
        #expect(try await token() == Data([1]))
        await engine.applyFetched([records[0]], deletions: [])
        await engine.saveState(Data([3]))
        await engine.finishFetch()
        #expect(try await token() == Data([3]))
    }

    @Test("An item deleted while it waits for its vault to arrive doesn't come back")
    func deletedWhileDeferred() async throws {
        let (env, _, _, item, _, records) = try await movedElsewhere()
        let engine = env.engine
        await engine.applyFetched([records[0]], deletions: [])
        #expect(await engine.deferredRecords.count == 1)
        await engine.applyFetched([], deletions: [engine.recordID("item-\(item.id)")])
        await engine.applyFetched([records[1]], deletions: [])
        await engine.finishFetch()
        #expect(try await env.row(item.id) == nil)
    }

    @Test("If two devices delete the last two vaults, one stays")
    func neverWithoutVault() async throws {
        let env = try await TestEnvironment.make()
        try await env.markAllSynced()
        let engine = env.engine
        await engine.applyRemoteDeletion(engine.recordID("vault-\(env.vault.id)"))
        let vault = try #require(try await env.database.writer.read { try VaultRecord.fetchOne($0) })
        #expect(vault.syncState == "pending" && vault.ckSystemFields == nil)
    }

    @Test("A vault's description is saved, and old vaults have none")
    func description() async throws {
        let env = try await TestEnvironment.make()
        var attributes = env.vault.attributes
        #expect(attributes.description == nil)
        attributes.description = "Shared bills"
        try await env.vaults.updateVaultAttributes(attributes, vaultID: env.vault.id)
        func stored() async throws -> VaultAttributes? { try await env.vaults.allVaults().first?.attributes }
        #expect(try await stored()?.description == "Shared bills")
        // A rename by code that doesn't know about descriptions keeps it.
        try await env.vaults.updateVaultAttributes(VaultAttributes(name: "Home"), vaultID: env.vault.id)
        #expect(try await stored() == VaultAttributes(name: "Home", description: "Shared bills"))
        attributes.description = ""
        try await env.vaults.updateVaultAttributes(attributes, vaultID: env.vault.id)
        #expect(try await stored()?.description == nil)
    }
}
