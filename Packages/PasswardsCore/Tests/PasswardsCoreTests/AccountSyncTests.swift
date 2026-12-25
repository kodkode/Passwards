import Testing
import Foundation
import CloudKit
import GRDB
@testable import PasswardsCore

/// Account conflicts between this device and CloudKit. Exercises the engine's
/// record handling directly; no CloudKit calls are made.
@Suite("Account sync")
struct AccountSyncTests {
    private let zoneID = CKRecordZone.ID(zoneName: SyncEngine.zoneName)

    private func newAccount(_ password: String) throws -> AccountCrypto.NewAccount {
        try AccountCrypto.createAccount(email: "t@example.com", password: password, iterations: 1000)
    }

    private func rekeyed(_ account: AccountCrypto.NewAccount, to password: String) throws -> AccountCrypto.AccountKeyRecord {
        try AccountCrypto.changePassword(
            record: account.record, masterKey: account.masterKey, newPassword: password, secretKey: account.secretKey)
    }

    private func serverRecord(_ record: AccountCrypto.AccountKeyRecord) -> CKRecord {
        let row = AccountRecord(
            id: record.accountID, email: record.email, kdfSalt: record.kdfSalt,
            kdfIterations: record.kdfIterations, encMasterKey: record.encMasterKey, createdAt: Date())
        return RecordCoder.record(for: row, recordID: CKRecord.ID(recordName: "account", zoneID: zoneID))
    }

    private func setUp(
        remote: AccountCrypto.AccountKeyRecord? = nil, fetchError: CKError.Code? = nil
    ) throws -> (db: AppDatabase, repo: VaultRepository, engine: SyncEngine) {
        let db = try AppDatabase.inMemory()
        let engine = SyncEngine(database: db, containerIdentifier: "iCloud.test") {
            if let fetchError { throw CKError(fetchError) }
            return remote
        }
        return (db, VaultRepository(database: db, keyStore: KeyStore()), engine)
    }

    private func unlocks(_ repo: VaultRepository, _ password: String, _ account: AccountCrypto.NewAccount) async throws -> Bool {
        let record = try #require(try await repo.account()).keyRecord
        return (try? AccountCrypto.unlock(record: record, password: password, secretKey: account.secretKey)) != nil
    }

    @Test("A password set during recovery survives the first sync")
    func recoveryPasswordSurvivesFirstSync() async throws {
        let account = try newAccount("forgotten")
        let (_, repo, engine) = try setUp()
        try await repo.saveAccount(try rekeyed(account, to: "brand-new"), locallyChanged: true)

        await engine.applyRemoteRecord(serverRecord(account.record))

        #expect(try await unlocks(repo, "brand-new", account))
        #expect(try await !unlocks(repo, "forgotten", account))
        #expect(await engine.accountNeedsPush())
    }

    @Test("Once pushed, a later password change from another device is adopted")
    func remotePasswordChangeAdoptedAfterPush() async throws {
        let account = try newAccount("one")
        let (_, repo, engine) = try setUp()
        let second = try rekeyed(account, to: "two")
        try await repo.saveAccount(second, locallyChanged: true)
        await engine.noteAccountSynced(serverRecord(second))
        #expect(await !engine.accountNeedsPush())

        await engine.applyRemoteRecord(serverRecord(try rekeyed(account, to: "three")))
        #expect(try await unlocks(repo, "three", account))
    }

    @Test("A change made while a push is in flight still needs pushing")
    func changeDuringPushStaysPending() async throws {
        let account = try newAccount("one")
        let (_, repo, engine) = try setUp()
        try await repo.saveAccount(account.record)
        let inFlight = serverRecord(account.record)
        try await repo.saveAccount(try rekeyed(account, to: "two"), locallyChanged: true)

        await engine.noteAccountSynced(inFlight)
        #expect(await engine.accountNeedsPush())
        await engine.applyRemoteRecord(inFlight)
        #expect(try await unlocks(repo, "two", account))
    }

    @Test("A fresh sign-in takes the server's newer record")
    func freshSignInAdoptsServer() async throws {
        let account = try newAccount("one")
        let (_, repo, engine) = try setUp()
        try await repo.saveAccount(account.record)
        await engine.applyRemoteRecord(serverRecord(try rekeyed(account, to: "two")))
        #expect(try await unlocks(repo, "two", account))
    }

    @Test("Sync refuses to start when iCloud holds a different account")
    func startHaltsOnForeignAccount() async throws {
        let mine = try newAccount("mine"), theirs = try newAccount("theirs")
        let (_, repo, engine) = try setUp(remote: theirs.record)
        try await repo.createInitialAccount(mine.record)

        await engine.start()

        #expect(await engine.status == .accountConflict)
        #expect(await engine.engine == nil)
        #expect(try await repo.account()?.id == mine.record.accountID)
    }

    @Test("After a conflict, saves don't keep asking iCloud")
    func conflictIsSticky() async throws {
        actor Counter { var count = 0; func bump() { count += 1 } }
        let mine = try newAccount("mine"), theirs = try newAccount("theirs")
        let db = try AppDatabase.inMemory(), lookups = Counter()
        try await VaultRepository(database: db, keyStore: KeyStore()).createInitialAccount(mine.record)
        let engine = SyncEngine(database: db, containerIdentifier: "iCloud.test") {
            await lookups.bump()
            return theirs.record
        }
        await engine.start()
        await engine.manualSync()
        await engine.manualSync()
        #expect(await lookups.count == 1)
        #expect(await engine.status == .accountConflict)
    }

    @Test("A foreign account record arriving later halts sync and keeps no etag")
    func foreignRecordHaltsSync() async throws {
        let mine = try newAccount("mine"), theirs = try newAccount("theirs")
        let (db, repo, engine) = try setUp()
        try await repo.createInitialAccount(mine.record)

        await engine.applyRemoteRecord(serverRecord(theirs.record))

        #expect(await engine.status == .accountConflict)
        // Without the other account's etag, no save can overwrite its record.
        #expect(try await db.syncMetaValue(key: "accountSystemFields") == nil)
        #expect(try await repo.account()?.id == mine.record.accountID)
    }

    @Test("An unverified account doesn't sync offline; a verified one can")
    func offlineVerification() async throws {
        let account = try newAccount("pw")
        let (db, repo, offline) = try setUp(fetchError: .networkUnavailable)
        try await repo.createInitialAccount(account.record)
        #expect(await !offline.verifyCloudAccount())

        let online = SyncEngine(database: db, containerIdentifier: "iCloud.test") { account.record }
        #expect(await online.verifyCloudAccount())
        #expect(await offline.verifyCloudAccount())
    }

    @Test("Another account's vault doesn't stop my own items from loading")
    func foreignVaultIsSkipped() async throws {
        let mine = try await TestEnvironment.make(), theirs = try await TestEnvironment.make()
        try await mine.items.create(VaultItem(vaultID: mine.vault.id))
        try await theirs.items.create(VaultItem(vaultID: theirs.vault.id))
        let (vaults, items) = try await theirs.database.writer.read {
            (try VaultRecord.fetchAll($0), try ItemRecord.fetchAll($0))
        }
        try await mine.database.writer.write { db in
            for vault in vaults { try vault.insert(db) }
            for item in items { try item.insert(db) }
        }

        #expect(try await mine.vaults.allVaults().map(\.id) == [mine.vault.id])
        #expect(try await mine.items.allSummaries().count == 1)
        #expect(try await mine.items.allItems().count == 1)

        // A locked or wrong key must still fail loudly, not look like an empty vault.
        await mine.keyStore.lock()
        await #expect(throws: CryptoError.self) { try await mine.items.allSummaries() }
        await mine.keyStore.setMasterKey(EncryptedBlob.generateKey())
        await #expect(throws: CryptoError.self) { try await mine.vaults.allVaults() }
    }
}
