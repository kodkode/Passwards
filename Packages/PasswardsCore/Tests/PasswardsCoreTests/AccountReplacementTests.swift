import CloudKit
import Foundation
import GRDB
import Synchronization
import Testing
@testable import PasswardsCore

/// Replacing another account in iCloud, against a made-up iCloud.
@Suite("Replacing the account in iCloud")
struct AccountReplacementTests {
    /// Keeps the times itself, since only the real iCloud can set a record's date.
    private actor FakeCloud: ReplacementCloud {
        enum Step: Sendable { case fetch, save, list, delete }
        var account: CKRecord?
        var others: [(id: CKRecord.ID, changed: Date?)] = []
        var log: [String] = []
        var failing: Step?
        /// Called when a request has arrived, before its answer.
        var onArrival: @Sendable (Step) async -> Void = { _ in }
        /// The save arrives, but the answer is lost.
        var losesAnswer = false

        init(account: CKRecord?, others: [(id: CKRecord.ID, changed: Date?)]) {
            self.account = account
            self.others = others
        }

        func fail(at step: Step?, losesAnswer: Bool = false) { failing = step; self.losesAnswer = losesAnswer }
        func whenArrived(_ action: @escaping @Sendable (Step) async -> Void) { onArrival = action }
        func put(_ record: CKRecord?) { account = record }
        func touchAccount(_ date: Date) { account = account.map { Dated($0, date) } }
        func add(_ id: CKRecord.ID, _ changed: Date?) { others.append((id, changed)) }
        private func check(_ step: Step) throws { if failing == step { throw CKError(.networkFailure) } }

        func accountRecord() async throws -> CKRecord? {
            try check(.fetch)
            await onArrival(.fetch)
            return account.map { Dated($0, $0.modificationDate) }
        }
        func save(_ record: CKRecord) async throws -> CKRecord {
            try check(.save)
            log.append("save")
            account = Dated(record, .now)
            await onArrival(.save)
            if losesAnswer { throw CKError(.networkFailure) }
            return account!
        }
        func allRecords() async throws -> [(id: CKRecord.ID, changed: Date?)] {
            try check(.list)
            let listed = others // what comes from now on isn't in the answer
            await onArrival(.list)
            return listed
        }
        func delete(_ ids: [CKRecord.ID]) async throws {
            try check(.delete)
            log.append("delete \(ids.count)")
            others.removeAll { ids.contains($0.id) }
            await onArrival(.delete)
        }
    }

    /// A record with a date of change, as one from iCloud has.
    private final class Dated: CKRecord, @unchecked Sendable {
        private var date: Date?
        convenience init(_ record: CKRecord, _ date: Date?) {
            self.init(recordType: record.recordType, recordID: record.recordID)
            for key in record.allKeys() { self[key] = record[key] }
            self.date = date
        }
        override var modificationDate: Date? { date }
    }

    private let zoneID = CKRecordZone.ID(zoneName: SyncEngine.zoneName)
    private func id(_ name: String) -> CKRecord.ID { CKRecord.ID(recordName: name, zoneID: zoneID) }

    private func row(_ account: AccountCrypto.NewAccount) -> AccountRecord {
        AccountRecord(
            id: account.record.accountID, email: account.record.email, kdfSalt: account.record.kdfSalt,
            kdfIterations: account.record.kdfIterations, encMasterKey: account.record.encMasterKey, createdAt: Date())
    }

    private struct Setup {
        let mine, theirs: AccountCrypto.NewAccount
        let db: AppDatabase
        let cloud: FakeCloud
        let engine: SyncEngine
    }

    private func setUp(others: Int = 3) async throws -> Setup {
        let mine = try AccountCrypto.createAccount(email: "new@example.com", password: "mine", iterations: 1000)
        let theirs = try AccountCrypto.createAccount(email: "old@example.com", password: "theirs", iterations: 1000)
        let db = try AppDatabase.inMemory()
        try await VaultRepository(database: db, keyStore: KeyStore()).createInitialAccount(mine.record)
        let record = RecordCoder.record(for: row(theirs), recordID: id("account"))
        record["recoveryEnabled"] = 1
        record["recoveryBlob"] = Data("old recovery".utf8)
        record["encRecoveryCode"] = Data("old code".utf8)
        let yesterday = Date.now.addingTimeInterval(-86_400)
        let cloud = FakeCloud(account: record, others: (0..<others).map { (id("item-\($0)"), yesterday) })
        return Setup(mine: mine, theirs: theirs, db: db, cloud: cloud, engine: engine(db, cloud))
    }

    private func engine(_ db: AppDatabase, _ cloud: FakeCloud) -> SyncEngine {
        SyncEngine(database: db, containerIdentifier: "iCloud.test", fetchAccount: {
            try await cloud.accountRecord().flatMap(RecordCoder.accountKeyRecord)
        }, cloud: cloud)
    }

    /// As at a launch: halted by the other account.
    private func halt(_ s: Setup) async {
        _ = await s.engine.verifyCloudAccount()
        #expect(await s.engine.status == .accountConflict)
    }

    private func expectDone(_ s: Setup, _ engine: SyncEngine) async throws {
        #expect(await s.cloud.account?["accountID"] as? String == s.mine.record.accountID)
        #expect(await s.cloud.others.isEmpty)
        #expect(try await !engine.hasReplacement())
        #expect(await !engine.hasAccountConflict)
        #expect(await engine.verifyCloudAccount())
    }

    @Test("The account is replaced first, then the old records go, and nothing of the old one stays")
    func replaces() async throws {
        let s = try await setUp(others: 450)
        await halt(s)
        #expect(try await s.engine.replaceCloudAccount(s.theirs.record.accountID) == .replaced)
        try await expectDone(s, s.engine)
        #expect(await s.cloud.log == ["save", "delete 200", "delete 200", "delete 50"])
        let account = try #require(await s.cloud.account)
        #expect(account["recoveryBlob"] == nil && account["encRecoveryCode"] == nil)
        #expect(account["recoveryEnabled"] as? Int == 0)
        #expect(account["email"] as? String == "new@example.com")
        #expect(await !s.engine.accountNeedsPush())
    }

    @Test("Everything here is uploaded again")
    func uploadsEverything() async throws {
        let env = try await TestEnvironment.make()
        try await env.items.create(VaultItem(vaultID: env.vault.id))
        try await env.database.writer.write { db in
            try db.execute(sql: "UPDATE vault SET syncState = 'synced'")
            try db.execute(sql: "UPDATE item SET syncState = 'synced'")
        }
        let mine = try AccountCrypto.createAccount(email: "new@example.com", password: "mine", iterations: 1000)
        let theirs = try AccountCrypto.createAccount(email: "old@example.com", password: "theirs", iterations: 1000)
        try await env.database.writer.write { db in
            try AccountRecord.deleteAll(db)
            try row(mine).insert(db)
        }
        let cloud = FakeCloud(account: RecordCoder.record(for: row(theirs), recordID: id("account")), others: [])
        let engine = engine(env.database, cloud)
        _ = await engine.verifyCloudAccount()
        #expect(try await engine.replaceCloudAccount(theirs.record.accountID) == .replaced)
        let synced = try await env.database.writer.read {
            try Int.fetchOne($0, sql: "SELECT (SELECT count(*) FROM vault WHERE syncState = 'synced') + (SELECT count(*) FROM item WHERE syncState = 'synced')")
        }
        #expect(synced == 0)
    }

    @Test("A failure before the overwrite changes nothing, also not later", arguments: [0, 1])
    func failsBeforehand(point: Int) async throws {
        let s = try await setUp()
        await halt(s)
        await s.cloud.fail(at: point == 0 ? .fetch : .list)
        await #expect(throws: CKError.self) { try await s.engine.replaceCloudAccount(s.theirs.record.accountID) }
        #expect(try await !s.engine.hasReplacement())
        #expect(await s.cloud.log.isEmpty)
    }

    @Test("An overwrite that didn't get through is dropped, not done later by itself")
    func droppedIfNotSaved() async throws {
        let s = try await setUp()
        await halt(s)
        await s.cloud.fail(at: .save)
        await #expect(throws: CKError.self) { try await s.engine.replaceCloudAccount(s.theirs.record.accountID) }
        await s.cloud.fail(at: nil)
        let next = engine(s.db, s.cloud)
        await next.start()
        #expect(await next.status == .accountConflict)
        #expect(await s.cloud.log.isEmpty)
        #expect(await s.cloud.others.count == 3)
        // The user can still ask again.
        #expect(try await next.replaceCloudAccount(s.theirs.record.accountID) == .replaced)
        try await expectDone(s, next)
    }

    @Test("Interrupted after the overwrite, a new launch or a second try finishes it", arguments: [false, true], [false, true])
    func resumes(losesAnswer: Bool, triesAgain: Bool) async throws {
        let s = try await setUp()
        await halt(s)
        await s.cloud.fail(at: losesAnswer ? nil : .delete, losesAnswer: losesAnswer)
        await #expect(throws: CKError.self) { try await s.engine.replaceCloudAccount(s.theirs.record.accountID) }
        #expect(await s.cloud.others.count == 3)
        #expect(try await s.engine.hasReplacement())
        await s.cloud.fail(at: nil)
        if triesAgain {
            #expect(try await s.engine.replaceCloudAccount(s.theirs.record.accountID) == .replaced)
            try await expectDone(s, s.engine)
        } else {
            let next = engine(s.db, s.cloud)
            try await next.resumeReplacement()
            try await expectDone(s, next)
        }
    }

    /// Lists are asked for twice: before the overwrite, and before the old records go.
    @Test("After a stop nothing more changes in iCloud, and a new engine finishes what was begun",
          arguments: [(FakeCloud.Step.fetch, 1), (.list, 1), (.save, 1), (.list, 2), (.delete, 1), (.delete, 2)], [false, true])
    private func stopped(during stop: (step: FakeCloud.Step, count: Int), isRestored: Bool) async throws {
        let s = try await setUp(others: 450)
        await halt(s)
        let store = BackupStore(database: s.db, attachmentsDirectory: s.db.attachmentsDirectory)
        let backup = try await store.collect()
        let count = Mutex(0), logAtStop = Mutex<[String]?>(nil)
        await s.cloud.whenArrived { [cloud = s.cloud, engine = s.engine] step in
            guard step == stop.step, count.withLock({ $0 += 1; return $0 }) == stop.count else { return }
            await engine.stop()
            // The vault is replaced by a backup of the same account while iCloud still answers.
            if isRestored { _ = try? await store.restore(account: backup.account, contents: backup.contents) }
            let log = await cloud.log
            logAtStop.withLock { $0 = log }
        }
        await #expect(throws: (any Error).self) { try await s.engine.replaceCloudAccount(s.theirs.record.accountID) }
        let log = try #require(logAtStop.withLock { $0 })
        #expect(await s.cloud.log == log)

        let isBegun = log.contains("save")
        #expect(try await s.engine.hasReplacement() == isBegun)
        await s.cloud.whenArrived { _ in }
        let next = engine(s.db, s.cloud)
        try await next.resumeReplacement()
        if isBegun {
            try await expectDone(s, next)
        } else {
            #expect(await !next.verifyCloudAccount())
            #expect(await s.cloud.log.isEmpty)
            #expect(await s.cloud.others.count == 450)
        }
    }

    @Test("What an old device uploaded between the list and the overwrite goes, also if the stop comes before the answer",
          arguments: [false, true], [false, true])
    func lateRecordAndStop(isStopped: Bool, isRestored: Bool) async throws {
        let s = try await setUp()
        await halt(s)
        let store = BackupStore(database: s.db, attachmentsDirectory: s.db.attachmentsDirectory)
        let backup = try await store.collect(), late = id("item-late"), new = id("item-new"), isListed = Mutex(false)
        await s.cloud.whenArrived { [cloud = s.cloud, engine = s.engine] step in
            if step == .list, isListed.withLock({ defer { $0 = true }; return !$0 }) {
                await cloud.add(late, .now)
                try? await Task.sleep(for: .milliseconds(5))
            } else if step == .save, isStopped {
                await engine.stop()
                if isRestored { _ = try? await store.restore(account: backup.account, contents: backup.contents) }
                await cloud.add(new, .now.addingTimeInterval(5)) // from another device with this account
            }
        }
        let outcome = try? await s.engine.replaceCloudAccount(s.theirs.record.accountID)
        #expect((outcome == nil) == isStopped)
        await s.cloud.whenArrived { _ in }
        let next = engine(s.db, s.cloud)
        try await next.resumeReplacement()
        #expect(await s.cloud.others.map(\.id) == (isStopped ? [new] : []))
        #expect(try await !next.hasReplacement())
    }

    /// The next engine may be done with it, or the user may have asked for another one.
    @Test("An answer that comes after the stop changes only the note it belongs to", arguments: [false, true])
    func lateAnswer(hasAnother: Bool) async throws {
        let s = try await setUp()
        await halt(s)
        let another = hasAnother ? try JSONEncoder().encode(SyncEngine.Replacement(account: "another", records: [])) : nil
        await s.cloud.whenArrived { [db = s.db, engine = s.engine] step in
            guard step == .save else { return }
            await engine.stop()
            try? await db.removeSyncMetaValues(keys: [SyncEngine.replacementKey])
            if let another { try? await db.setSyncMetaValue(another, key: SyncEngine.replacementKey) }
        }
        _ = try? await s.engine.replaceCloudAccount(s.theirs.record.accountID)
        #expect(try await s.db.syncMetaValue(key: SyncEngine.replacementKey) == another)
    }

    /// Raises the stop sign as soon as the wish to replace the account is stored.
    private final class StopOnceNoted: TransactionObserver {
        let stopSign: SyncEngine.StopSign
        init(_ engine: SyncEngine) { stopSign = engine.stopSign }
        func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool { true }
        func databaseDidChange(with event: DatabaseEvent) {}
        func databaseDidRollback(_ db: Database) {}
        func databaseDidCommit(_ db: Database) {
            let isNoted = try? Bool.fetchOne(
                db, sql: "SELECT EXISTS (SELECT 1 FROM syncMeta WHERE key = ?)", arguments: [SyncEngine.replacementKey])
            if isNoted == true { stopSign.raise() }
        }
    }

    @Test("A stop just before the overwrite prevents it")
    func stoppedBeforeOverwrite() async throws {
        let s = try await setUp()
        await halt(s)
        s.db.writer.add(transactionObserver: StopOnceNoted(s.engine), extent: .databaseLifetime)
        await #expect(throws: (any Error).self) { try await s.engine.replaceCloudAccount(s.theirs.record.accountID) }
        #expect(s.engine.stopSign.isUp)
        #expect(await s.cloud.log.isEmpty)
        let next = engine(s.db, s.cloud)
        try await next.resumeReplacement()
        #expect(try await !next.hasReplacement())
        #expect(await !next.verifyCloudAccount())
        #expect(await s.cloud.others.count == 3)
    }

    @Test("If the old account itself is restored in between, none of its records are deleted")
    func otherAccountRestored() async throws {
        let s = try await setUp()
        await halt(s)
        let otherDB = try AppDatabase.inMemory()
        try await VaultRepository(database: otherDB, keyStore: KeyStore()).createInitialAccount(s.theirs.record)
        let backup = try await BackupStore(database: otherDB, attachmentsDirectory: otherDB.attachmentsDirectory).collect()
        await s.cloud.fail(at: .delete)
        await #expect(throws: CKError.self) { try await s.engine.replaceCloudAccount(s.theirs.record.accountID) }
        await s.cloud.fail(at: nil)
        await s.engine.stop()
        try await BackupStore(database: s.db, attachmentsDirectory: s.db.attachmentsDirectory)
            .restore(account: backup.account, contents: backup.contents)
        let next = engine(s.db, s.cloud)
        await next.start()
        #expect(await next.status == .accountConflict)
        #expect(await s.cloud.others.count == 3)
        #expect(try await !next.hasReplacement())
    }

    @Test("While it can't finish, sync doesn't start")
    func unfinishedBlocksSync() async throws {
        let s = try await setUp()
        await halt(s)
        await s.cloud.fail(at: .delete)
        await #expect(throws: CKError.self) { try await s.engine.replaceCloudAccount(s.theirs.record.accountID) }
        for engine in [s.engine, engine(s.db, s.cloud)] {
            await engine.start()
            #expect(await engine.engine == nil)
            guard case .error = await engine.status else { Issue.record("no error shown"); continue }
        }
    }

    @Test("What a device with this account uploaded stays, even if it changed the password since", arguments: [false, true])
    func keepsNewerRecords(losesAnswer: Bool) async throws {
        let s = try await setUp()
        await halt(s)
        await s.cloud.fail(at: losesAnswer ? nil : .delete, losesAnswer: losesAnswer)
        await #expect(throws: CKError.self) { try await s.engine.replaceCloudAccount(s.theirs.record.accountID) }
        await s.cloud.fail(at: nil)
        await s.cloud.add(id("item-new"), .now.addingTimeInterval(5))
        await s.cloud.touchAccount(.now.addingTimeInterval(60))
        try await engine(s.db, s.cloud).resumeReplacement()
        #expect(await s.cloud.others.map(\.id.recordName) == ["item-new"])
    }

    @Test("What an old device uploaded after the list was made goes too")
    func removesLateRecords() async throws {
        let s = try await setUp()
        await halt(s)
        await s.cloud.fail(at: .delete)
        await #expect(throws: CKError.self) { try await s.engine.replaceCloudAccount(s.theirs.record.accountID) }
        await s.cloud.fail(at: nil)
        await s.cloud.add(id("item-late"), .now.addingTimeInterval(-60))
        try await s.engine.resumeReplacement()
        try await expectDone(s, s.engine)
    }

    @Test("Shows what tells the other account apart")
    func describesOther() async throws {
        let s = try await setUp()
        await s.cloud.add(id("vault-1"), nil)
        let other = try #require(try await s.engine.otherCloudAccount())
        #expect(other.email == "old@example.com" && other.id == s.theirs.record.accountID)
        #expect(other.items == 3 && other.lastChange != nil)
        await s.cloud.put(RecordCoder.record(for: row(s.mine), recordID: id("account")))
        #expect(try await s.engine.otherCloudAccount() == nil)
    }

    @Test("An account the user wasn't shown is never replaced")
    func thirdAccount() async throws {
        let s = try await setUp()
        await halt(s)
        let third = try AccountCrypto.createAccount(email: "third@example.com", password: "third", iterations: 1000)
        await s.cloud.put(RecordCoder.record(for: row(third), recordID: id("account")))
        #expect(try await s.engine.replaceCloudAccount(s.theirs.record.accountID) == .changedMeanwhile)
        #expect(await s.cloud.log.isEmpty)
        #expect(await s.cloud.others.count == 3)
        #expect(try await !s.engine.hasReplacement())
    }

    @Test("Without a conflict nothing happens")
    func needsConflict() async throws {
        let s = try await setUp()
        #expect(try await s.engine.replaceCloudAccount(s.theirs.record.accountID) == .notNeeded)
        #expect(await s.cloud.log.isEmpty)
        #expect(try await !s.engine.hasReplacement())
    }

    @Test("A wish left from an earlier account on this device is dropped")
    func otherLocalAccount() async throws {
        let s = try await setUp()
        let stale = SyncEngine.Replacement(account: "someone else", records: ["item-0"])
        try await s.db.setSyncMetaValue(JSONEncoder().encode(stale), key: SyncEngine.replacementKey)
        try await s.engine.resumeReplacement()
        #expect(await s.cloud.log.isEmpty)
        #expect(try await !s.engine.hasReplacement())
    }

    @Test("A device with the old account stops instead of uploading it again")
    func oldDeviceHalts() async throws {
        let s = try await setUp()
        await halt(s)
        #expect(try await s.engine.replaceCloudAccount(s.theirs.record.accountID) == .replaced)
        let oldDB = try AppDatabase.inMemory()
        try await VaultRepository(database: oldDB, keyStore: KeyStore()).createInitialAccount(s.theirs.record)
        let old = engine(oldDB, s.cloud)
        await old.applyRemoteRecord(try #require(await s.cloud.account))
        #expect(await old.status == .accountConflict)
        #expect(await old.engine == nil)
    }
}
