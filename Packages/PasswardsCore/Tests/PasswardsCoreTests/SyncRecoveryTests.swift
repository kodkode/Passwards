import CloudKit
import Foundation
import GRDB
import Testing
@testable import PasswardsCore

/// What sync does when something can't be applied yet, or iCloud isn't what it was.
@Suite("Sync recovery")
struct SyncRecoveryTests {
    /// Records iCloud has, by name; a missing one is gone.
    private final class Cloud: @unchecked Sendable {
        var records: [String: CKRecord] = [:]
        var requests = 0
        var isOffline = false
        func engine(_ env: TestEnvironment) -> SyncEngine {
            SyncEngine(database: env.database, containerIdentifier: "iCloud.test", fetchAccount: { nil }) { ids in
                self.requests += 1
                if self.isOffline { throw CKError(.networkFailure) }
                var found: [CKRecord.ID: CKRecord?] = [:]
                for id in ids { found.updateValue(self.records[id.recordName], forKey: id) }
                return found
            }
        }
    }

    private func token(_ env: TestEnvironment) async throws -> Data? { try await env.database.syncMetaValue(key: SyncEngine.stateKey) }
    private func date(_ days: Double) -> Date { Date().addingTimeInterval(days * 86_400) }

    /// An item whose trashed version is 35 days old here.
    private func oldTrash() async throws -> (env: TestEnvironment, item: VaultItem, file: String) {
        let env = try await TestEnvironment.make()
        let (item, file) = try await env.itemWithFile()
        let old = date(-35)
        try await env.database.writer.write {
            try $0.execute(sql: "UPDATE item SET trashedAt = ?, updatedAt = ? WHERE id = ?", arguments: [old, old, item.id])
        }
        try await env.markAllSynced()
        return (env, item, file)
    }

    @Test("An item restored on another device survives the purge of its old copy here, with its file")
    func purgeAfterRemoteRestore() async throws {
        let (env, item, file) = try await oldTrash()
        let cloud = Cloud(), engine = cloud.engine(env)
        let attachment = try #require(await engine.buildRecord(recordName: "attach-\(file)"))
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.copyItem(at: env.attachments.fileURL(file), to: copy)
        attachment["asset"] = CKAsset(fileURL: copy)
        cloud.records["attach-\(file)"] = attachment
        let restored = try await env.incoming(item.id, updatedAt: date(-15))
        restored["trashedAt"] = nil

        try await env.items.purgeTrash()
        #expect(try await env.row(item.id) == nil)
        #expect(try await env.tombstones() == ["item-\(item.id)", "attach-\(file)"])

        await engine.applyFetched([restored], deletions: [])
        await engine.finishFetch()
        #expect(try await env.row(item.id)?.trashedAt == nil)
        #expect(try await env.row(item.id) != nil)
        #expect(try await env.tombstones().isEmpty)
        #expect(try await env.attachments.decrypt(attachmentID: file) == Data("scan".utf8))
        #expect(try await env.database.writer.read(SyncEngine.waitingRecords).isEmpty)
    }

    @Test("A purge stands against an older version, and what the user deleted stays deleted")
    func otherDeletionsStand() async throws {
        let (env, item, _) = try await oldTrash()
        let older = try await env.incoming(item.id, updatedAt: date(-40)), newer = try await env.incoming(item.id, updatedAt: date(-1))
        let trashed = try await env.incoming(item.id, updatedAt: date(-1))
        (older["trashedAt"], newer["trashedAt"]) = (nil, nil)
        try await env.items.purgeTrash()
        for record in [older, trashed] { await env.engine.applyRemoteRecord(record) }
        #expect(try await env.row(item.id) == nil)

        try await env.database.writer.write { try $0.execute(sql: "DELETE FROM tombstone") }
        await env.engine.applyRemoteRecord(newer)
        try await env.items.deletePermanently(itemID: item.id)
        await env.engine.applyRemoteRecord(newer)
        #expect(try await env.row(item.id) == nil)
    }

    @Test("Another iCloud account, or an emptied one, gets everything", arguments: [true, false])
    func uploadsEverything(newAccount: Bool) async throws {
        let env = try await TestEnvironment.make()
        _ = try await env.itemWithFile()
        let engine = env.engine
        for name in try await names(env) { await engine.markSynced(try #require(await engine.buildRecord(recordName: name))) }
        await engine.noteAccountSynced(try #require(await engine.buildRecord(recordName: "account")))
        await engine.saveState(Data([1]))
        #expect(try await env.database.hasUnsentChanges() == false)

        try await engine.uploadEverythingAgain(newAccount: newAccount)
        #expect(try await env.database.hasUnsentChanges())
        #expect(await engine.accountNeedsPush())
        #expect(try await token(env) == (newAccount ? nil : Data([1])))
        let left = try await env.database.writer.read {
            try Int.fetchOne($0, sql: "SELECT (SELECT COUNT(*) FROM item WHERE syncState = 'synced' OR ckSystemFields IS NOT NULL) + (SELECT COUNT(*) FROM vault WHERE syncState = 'synced' OR ckSystemFields IS NOT NULL) + (SELECT COUNT(*) FROM attachment WHERE syncState = 'synced')")
        }
        #expect(left == 0)
    }

    private func names(_ env: TestEnvironment) async throws -> [String] {
        try await env.database.writer.read {
            try String.fetchAll($0, sql: "SELECT 'vault-' || id FROM vault UNION ALL SELECT 'item-' || id FROM item UNION ALL SELECT 'attach-' || id FROM attachment")
        }
    }

    @Test("A different iCloud user is noticed, the first one and the same one aren't")
    func cloudUser() async throws {
        let engine = try await TestEnvironment.make().engine
        #expect(try await engine.noteCloudUser("a") == false)
        #expect(try await engine.noteCloudUser("a") == false)
        #expect(try await engine.noteCloudUser("b"))
    }

    @Test("A record that can't be stored is kept, holds the token back and is stored later")
    func fullDisk() async throws {
        let env = try await TestEnvironment.make()
        let big = try await env.items.create(VaultItem(
            vaultID: env.vault.id, overview: ItemOverview(title: "Big"), details: ItemDetails(notes: String(repeating: "x", count: 400_000))))
        let record = try await env.incoming(big.id)
        try await env.database.writer.writeWithoutTransaction { db in
            try db.execute(sql: "DELETE FROM item")
            try db.execute(sql: "VACUUM")
            let pages = try Int.fetchOne(db, sql: "PRAGMA page_count") ?? 0
            _ = try Int.fetchOne(db, sql: "PRAGMA max_page_count = \(pages + 8)")
        }
        let engine = env.engine
        await engine.applyFetched([record], deletions: [])
        await engine.saveState(Data([1]))
        await engine.finishFetch()
        await engine.settleStatus()
        #expect(await engine.failedRecords.count == 1)
        #expect(try await token(env) == nil)
        guard case .error = await engine.status else { Issue.record("not reported"); return }

        try await env.database.writer.writeWithoutTransaction { _ = try Int.fetchOne($0, sql: "PRAGMA max_page_count = 100000") }
        await engine.finishFetch()
        await engine.settleStatus()
        #expect(try await env.row(big.id) != nil)
        #expect(try await token(env) == Data([1]))
        #expect(await engine.status == .idle)
    }

    @Test("A deletion that can't be stored is tried again")
    func failedDeletion() async throws {
        let env = try await TestEnvironment.make()
        let (item, _) = try await env.itemWithFile()
        try await env.markAllSynced()
        let engine = env.engine
        try await env.database.writer.write { try $0.execute(sql: "CREATE TRIGGER stop BEFORE DELETE ON item BEGIN SELECT RAISE(ABORT, 'no'); END") }
        await engine.applyFetched([], deletions: [engine.recordID("item-\(item.id)")])
        #expect(await engine.failedDeletions.count == 1)
        try await env.database.writer.write { try $0.execute(sql: "DROP TRIGGER stop") }
        await engine.finishFetch()
        #expect(try await env.row(item.id) == nil)
        #expect(await engine.failedDeletions.isEmpty)
    }

    /// This device without the vault, item and file that iCloud has.
    private func otherDevice() async throws -> (env: TestEnvironment, cloud: Cloud, vault: CKRecord, item: CKRecord, attachment: CKRecord, file: String) {
        let env = try await TestEnvironment.make()
        let travel = try await env.vaults.createVault(attributes: VaultAttributes(name: "Travel"))
        let (item, file) = try await env.itemWithFile(vaultID: travel.id)
        let engine = env.engine
        var records: [CKRecord] = []
        for name in ["vault-\(travel.id)", "item-\(item.id)", "attach-\(file)"] {
            records.append(try #require(await engine.buildRecord(recordName: name)))
        }
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.moveItem(at: env.attachments.fileURL(file), to: copy)
        records[2]["asset"] = CKAsset(fileURL: copy)
        try await env.database.writer.write { _ = try VaultRecord.deleteOne($0, key: travel.id) }
        let cloud = Cloud()
        for record in records { cloud.records[record.recordID.recordName] = record }
        return (env, cloud, records[0], records[1], records[2], file)
    }

    @Test("Items fetched before their vault exists arrive once it does, also after a relaunch")
    func lateVault() async throws {
        let (env, cloud, vault, item, attachment, file) = try await otherDevice()
        var engine = cloud.engine(env)
        await engine.applyFetched([item, attachment], deletions: [])
        await engine.saveState(Data([1]))
        await engine.finishFetch()
        #expect(try await token(env) == Data([1]))
        #expect(cloud.requests == 0)

        engine = cloud.engine(env)
        cloud.isOffline = true
        await engine.applyFetched([vault], deletions: [])
        await engine.finishFetch()
        #expect(try await env.items.allItems().isEmpty)
        cloud.isOffline = false
        await engine.finishFetch()
        #expect(try await env.items.allItems().count == 1)
        #expect(try await env.attachments.decrypt(attachmentID: file) == Data("scan".utf8))
        let requests = cloud.requests
        await engine.finishFetch()
        #expect(cloud.requests == requests)
    }

    @Test("What was deleted with its vault isn't asked for")
    func deletedVault() async throws {
        let (env, cloud, vault, item, _, _) = try await otherDevice()
        let engine = cloud.engine(env)
        await engine.applyFetched([item], deletions: [])
        await engine.finishFetch()
        await engine.applyFetched([], deletions: [vault.recordID])
        await engine.finishFetch()
        #expect(try await env.database.writer.read(SyncEngine.waitingRecords).isEmpty)
    }

    @Test("An attachment that arrives without its file is asked for again, and never replaces a good one")
    func attachmentWithoutFile() async throws {
        let (env, cloud, vault, item, attachment, file) = try await otherDevice()
        let engine = cloud.engine(env)
        let empty = CKRecord(recordType: "Attachment", recordID: attachment.recordID)
        for key in attachment.allKeys() where key != "asset" { empty[key] = attachment[key] }
        cloud.records[attachment.recordID.recordName] = empty
        await engine.applyFetched([vault, item, empty], deletions: [])
        await engine.saveState(Data([1]))
        await engine.finishFetch()
        #expect(try await env.attachmentState(file) == nil)
        #expect(try await token(env) == Data([1]))

        cloud.records[attachment.recordID.recordName] = attachment
        await engine.finishFetch()
        #expect(try await env.attachmentState(file) == "synced")
        await engine.applyRemoteRecord(empty)
        #expect(try await env.attachments.decrypt(attachmentID: file) == Data("scan".utf8))
    }

    @Test("A waiting attachment that can't be stored is asked for again after a relaunch")
    func waitingAndFullDisk() async throws {
        let (env, cloud, vault, item, attachment, file) = try await otherDevice()
        var engine = cloud.engine(env)
        await engine.applyFetched([vault, attachment], deletions: [])
        await engine.finishFetch()

        let files = try env.attachments.fileURL(file).deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: files.path)
        await engine.applyFetched([item], deletions: [])
        await engine.finishFetch()
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: files.path)
        #expect(await engine.failedRecords.count == 1)
        #expect(try await env.database.writer.read(SyncEngine.waitingRecords).count == 1)

        engine = cloud.engine(env)
        await engine.finishFetch()
        #expect(try await env.attachmentState(file) == "synced")
        #expect(try await env.database.writer.read(SyncEngine.waitingRecords).isEmpty)
    }

    @Test("An old item in the trash isn't purged while a newer version waits for its vault")
    func purgeAndWaiting() async throws {
        let (env, item, _) = try await oldTrash()
        let restored = try await env.incoming(item.id, vaultID: UUID().uuidString, updatedAt: date(-1))
        restored["trashedAt"] = nil
        let engine = env.engine
        await engine.applyFetched([restored], deletions: [])
        await engine.finishFetch()
        #expect(try await env.database.purgeTrash() == false)
        #expect(try await env.row(item.id) != nil)
        #expect(try await env.tombstones().isEmpty)
    }

    @Test("A deletion, also a purge, is sent only after a complete fetch that began later, and soon after it")
    func deletionsWaitForFetch() async throws {
        let (env, item, file) = try await oldTrash()
        let other = try await env.itemWithFile(), late = try await env.itemWithFile(), engine = env.engine
        try await env.items.purgeTrash()
        try await env.items.deletePermanently(itemID: other.item.id)
        #expect(try await engine.deletionsToSend().isEmpty)

        let before = try await engine.deletionsToCheck()
        #expect(before == ["item-\(item.id)", "attach-\(file)", "item-\(other.item.id)", "attach-\(other.fileID)"])
        try await env.items.deletePermanently(itemID: late.item.id) // while the fetch is running
        await engine.noteChecked(before)
        #expect(try await Set(engine.deletionsToSend()) == before)
        #expect(try await engine.deletionsToCheck().isSuperset(of: ["item-\(late.item.id)"]))

        await engine.age(by: SyncEngine.checkLifetime) // offline since then
        #expect(try await engine.deletionsToSend().isEmpty)
        #expect(try await engine.deletionsToCheck().isSuperset(of: before))
    }

    @Test("An iCloud account without this vault gets all of it, although it was uploaded before")
    func emptyCloudAccount() async throws {
        let env = try await TestEnvironment.make()
        _ = try await env.itemWithFile()
        let engine = Cloud().engine(env) // has no account
        #expect(await engine.verifyCloudAccount())
        for name in try await names(env) { await engine.markSynced(try #require(await engine.buildRecord(recordName: name))) }
        await engine.noteAccountSynced(try #require(await engine.buildRecord(recordName: "account")))
        #expect(await engine.verifyCloudAccount())
        #expect(try await env.database.hasUnsentChanges() == false)

        try await env.database.removeSyncMetaValues(keys: ["cloudAccountVerified"]) // signed out
        let next = Cloud().engine(env)
        #expect(await next.verifyCloudAccount())
        #expect(try await env.database.hasUnsentChanges())
        #expect(await next.accountNeedsPush())
    }

    @Test("Checking the same iCloud account again uploads nothing and keeps the token")
    func sameCloudAccount() async throws {
        let env = try await TestEnvironment.make()
        _ = try await env.itemWithFile()
        let account = try #require(try await env.vaults.account())
        let engine = SyncEngine(database: env.database, containerIdentifier: "iCloud.test", fetchAccount: { account.keyRecord })
        for name in try await names(env) { await engine.markSynced(try #require(await engine.buildRecord(recordName: name))) }
        await engine.noteAccountSynced(try #require(await engine.buildRecord(recordName: "account")))
        await engine.saveState(Data([1]))
        #expect(await engine.verifyCloudAccount()) // not checked before
        #expect(try await env.database.hasUnsentChanges() == false)
        #expect(await engine.accountNeedsPush() == false)
        #expect(try await token(env) == Data([1]))
    }

    @Test("A short connection problem isn't reported, since it is tried again")
    func passingUploadProblem() async throws {
        let engine = try await TestEnvironment.make().engine
        await engine.noteUploadProblem(CKError(.networkFailure))
        await engine.settleStatus()
        #expect(await engine.status == .idle)
    }

    @Test("A refused upload stays visible until it is tried again")
    func refusedUpload() async throws {
        let engine = try await TestEnvironment.make().engine
        await engine.noteUploadProblem(CKError(.quotaExceeded))
        await engine.settleStatus()
        #expect(await engine.status == .error("iCloud storage is full"))
    }

    @Test("A password change here keeps a recovery code that arrived from another device")
    func passwordChangeKeepsRecovery() async throws {
        let env = try await TestEnvironment.make()
        let before = try #require(try await env.vaults.account())
        try await env.vaults.setRecoveryFields(recoveryBlob: Data([1]), encRecoveryCode: Data([2]), accountID: before.id)
        let record = AccountCrypto.AccountKeyRecord( // read before that
            accountID: before.id, email: before.email, kdfSalt: before.kdfSalt, kdfIterations: before.kdfIterations, encMasterKey: Data([9]))
        try await env.vaults.savePassword(record)
        let after = try #require(try await env.vaults.account())
        #expect(after.encMasterKey == Data([9]))
        #expect(after.recoveryEnabled && after.recoveryBlob == Data([1]))
        #expect(await env.engine.accountNeedsPush())
    }
}

extension SyncEngine {
    /// As if the last check were this much older.
    func age(by duration: Duration) {
        if let checked = checkedDeletions { checkedDeletions = (checked.names, checked.at - duration) }
    }
}
