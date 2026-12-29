import CloudKit
import Foundation
import GRDB
import Testing
@testable import PasswardsCore

/// After `stop()` the vault may be replaced, so whatever the engine was still doing must
/// not store or delete anything any more.
@Suite("Stopping sync")
struct SyncStopTests {
    private final class Box: @unchecked Sendable { // used by one test at a time
        var engine: SyncEngine?
        var wasAsked = false
    }

    /// Every row and every attached file.
    private func contents(_ database: AppDatabase) async throws -> [String] {
        let rows = try await database.writer.read { db in
            try ["account", "accountKeyBackup", "vault", "item", "itemVersion", "attachment", "tombstone", "syncMeta"].flatMap { table in
                try Row.fetchAll(db, sql: "SELECT * FROM \(table) ORDER BY 1").map { "\(table) \($0.debugDescription)" }
            }
        }
        let files = try FileManager.default.contentsOfDirectory(at: database.attachmentsDirectory, includingPropertiesForKeys: nil)
        return try rows + files.map { "\($0.lastPathComponent) \(try Data(contentsOf: $0).hashValue)" }.sorted()
    }

    @Test("A lookup in iCloud that outlives the engine can't change the vault", arguments: [true, false])
    func stopDuringLookup(isRestored: Bool) async throws {
        let zone = SyncTestZone()
        let a = try await SyncTestDevice.make(zone)
        let travel = try await a.env.vaults.createVault(attributes: VaultAttributes(name: "Travel"))
        let (item, _) = try await a.env.itemWithFile(vaultID: travel.id)
        try await a.push()
        let b = try await a.another()
        let database = a.env.database
        let store = BackupStore(database: database, attachmentsDirectory: database.attachmentsDirectory)
        let backup = try await store.collect()
        // Deleted here, changed there: the engine asks iCloud for the vault.
        try await a.env.vaults.deleteVault(id: travel.id)
        try await b.edit(item.id, notes: "later")
        try await b.push()
        let incoming = try #require(zone.records["item-\(item.id)"])

        let before = try await contents(database)

        let box = Box()
        let engine = SyncEngine(database: database, containerIdentifier: "iCloud.test", fetchAccount: { nil }, fetchRecords: { ids in
            await box.engine?.stop()
            if isRestored { try await store.restore(account: backup.account, contents: backup.contents) }
            box.wasAsked = true
            var found: [CKRecord.ID: CKRecord?] = [:]
            for id in ids { found.updateValue(zone.records[id.recordName], forKey: id) }
            return found
        }, versionTag: { $0.parent?.recordID.recordName })
        box.engine = engine
        defer { box.engine = nil }
        await engine.applyRemoteRecord(incoming)

        #expect(box.wasAsked)
        guard isRestored else {
            #expect(try await contents(database) == before)
            return
        }
        #expect(try await a.env.row(item.id)?.syncState == "pending")
        #expect(try await a.env.items.item(id: item.id)?.details.notes != "later")
        #expect(try await a.env.tombstones().isEmpty)
    }

    /// A device whose whole vault is waiting to be sent, and everything that can come from
    /// iCloud for it.
    private struct Arrivals {
        let database: AppDatabase
        let records: [CKRecord], account: CKRecord, item: CKRecord, orphan: CKRecord

        init() async throws {
            let zone = SyncTestZone()
            let device = try await SyncTestDevice.make(zone)
            let (item, _) = try await device.env.itemWithFile(vaultID: device.env.vault.id)
            let new = try AccountCrypto.createAccount(email: "a@example.com", password: "synthetic", iterations: 1000)
            try await device.env.vaults.saveAccount(new.record)
            self.item = try #require(await device.engine.buildRecord(recordName: "item-\(item.id)"))
            orphan = try #require(self.item.copy() as? CKRecord)
            orphan["vaultId"] = UUID().uuidString
            try await device.push() // no fetch has confirmed these uploads yet
            database = device.env.database
            records = Array(zone.records.values)
            var stored = try #require(try await device.env.vaults.account())
            stored.email = "new@example.com"
            account = RecordCoder.record(for: stored, recordID: await device.engine.recordID("account"))
            try await database.setSyncMetaValue(Data("old".utf8), key: SyncEngine.stateKey)
            try await database.writer.write { db in
                try db.execute(sql: "UPDATE item SET syncState = 'pending', trashedAt = '2020-01-01 00:00:00.000'")
                try db.execute(sql: "UPDATE vault SET syncState = 'pending'")
                try db.execute(sql: "UPDATE attachment SET syncState = 'pending'")
            }
        }

        /// All that changes something without asking for a real iCloud.
        func handle(with engine: SyncEngine) async {
            func deletions(_ type: String) -> [CKRecord.ID] { records.filter { $0.recordType == type }.map(\.recordID) }
            await engine.applyFetched([orphan], deletions: [])
            await engine.finishFetch()
            await engine.saveState(Data("new".utf8))
            await engine.applyFetched([account] + records, deletions: [])
            await engine.markSynced(item)
            for record in records { await engine.markSynced(record) }
            await engine.noteAccountSynced(account)
            _ = await engine.verifyCloudAccount()
            _ = try? await engine.noteCloudUser("another")
            for record in records { await engine.resolveConflict(with: record) }
            for record in records { await engine.recreate(record.recordID) }
            _ = await engine.noteDeleted([item.recordID])
            for type in ["Attachment", "Item", "Vault"] { await engine.applyFetched([], deletions: deletions(type)) }
            await engine.finishFetch()
            try? await engine.uploadEverythingAgain(newAccount: true)
            await engine.haltForAccountConflict()
        }
    }

    @Test("Nothing the engine does after the stop changes anything")
    func everyOperation() async throws {
        let arrivals = try await Arrivals(), database = arrivals.database
        let engine = SyncTestZone().engine(database)
        await engine.beginFetch()
        await engine.stop()
        let before = try await contents(database)
        await arrivals.handle(with: engine)
        await engine.enqueuePendingChanges()
        await engine.manualSync()

        #expect(try await contents(database) == before)
        #expect(await engine.status == .idle) // it no longer speaks for the app either
        #expect(await engine.buildRecord(recordName: "account") == nil) // nor sends what is in the vault now
    }

    /// Raises the stop sign while the engine makes its `last`th change, and notes every row
    /// that changes after that one.
    private final class StopDuring: TransactionObserver, @unchecked Sendable { // used on the database's queue only
        let last: Int
        let writer: any DatabaseWriter
        var engine: SyncEngine?
        private var isOver = false
        private(set) var asked = 0
        private(set) var changedLater: [String] = []
        init(_ last: Int, _ writer: any DatabaseWriter) { (self.last, self.writer) = (last, writer) }
        func ask() {
            asked += 1
            guard asked == last else { return }
            engine?.stopSign.raise()
            // Next in the queue, before anything the engine can add once this change is made.
            writer.asyncWriteWithoutTransaction { [self] _ in isOver = true }
        }
        func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool { true }
        func databaseDidChange(with event: DatabaseEvent) {
            if isOver { changedLater.append("\(event.kind) \(event.tableName)") }
        }
        func databaseDidCommit(_ db: Database) {}
        func databaseDidRollback(_ db: Database) {}
    }

    /// Most operations make several changes, and the stop can come between any two.
    @Test("A stop between any two changes ends them")
    func stopAnywhere() async throws {
        var changes = 0
        for number in 1...500 {
            let arrivals = try await Arrivals()
            let stop = StopDuring(number, arrivals.database.writer)
            let engine = SyncTestZone().engine(arrivals.database.changeable { stop.ask() })
            stop.engine = engine
            defer { stop.engine = nil }
            arrivals.database.writer.add(transactionObserver: stop, extent: .databaseLifetime)
            await engine.beginFetch()
            await arrivals.handle(with: engine)
            #expect(stop.changedLater.isEmpty, "stopped during change \(number)")
            if stop.asked < number { break }
            changes = number
        }
        #expect(changes > 30 && changes < 500)
    }

    /// The database takes one change at a time, so a change can be waiting there too.
    @Test("A change that waits for its turn while the engine is stopped isn't made")
    func stopWhileWaiting() async throws {
        let database = try await TestEnvironment.make().database
        let engine = SyncTestZone().engine(database)
        let isBusy = DispatchSemaphore(value: 0), mayEnd = DispatchSemaphore(value: 0)
        let other = Task {
            try await database.writer.write { _ in
                isBusy.signal()
                mayEnd.wait()
            }
        }
        await withCheckedContinuation { done in DispatchQueue.global().async { isBusy.wait(); done.resume() } }
        let change = Task { await engine.saveState(Data("late".utf8)) }
        try await Task.sleep(for: .milliseconds(100))
        await engine.stop()
        mayEnd.signal()
        try await other.value
        await change.value
        #expect(try await database.syncMetaValue(key: SyncEngine.stateKey) == nil)
    }

    private enum Deletion: CaseIterable { case item, noLongerUsed, neverUsed }

    /// The files go after the rows, and in between the vault can be replaced.
    @Test("A deletion leaves the file of an attachment that is back", arguments: Deletion.allCases)
    private func restoredDuringDeletion(_ deletion: Deletion) async throws {
        let zone = SyncTestZone()
        let a = try await SyncTestDevice.make(zone)
        let (item, file) = try await a.env.itemWithFile(vaultID: a.env.vault.id)
        let database = a.env.database
        let (itemRow, fileRow) = try await database.writer.read { db in
            try (#require(try ItemRecord.fetchOne(db, key: item.id)), #require(try AttachmentRecord.fetchOne(db, key: file)))
        }
        let watcher = AfterCommit {
            database.writer.asyncWrite({ db in
                try itemRow.save(db)
                try fileRow.save(db)
            }, completion: { _, _ in })
        }
        let store = try AttachmentStore(database: database, keyStore: a.env.keyStore)
        switch deletion {
        case .item:
            database.writer.add(transactionObserver: watcher, extent: .databaseLifetime)
            try await a.env.items.deletePermanently(itemID: item.id)
        case .noLongerUsed:
            var item = item
            item.details.sections = []
            try await a.env.items.update(item)
            try await database.writer.write { try $0.execute(sql: "DELETE FROM itemVersion") }
            database.writer.add(transactionObserver: watcher, extent: .databaseLifetime)
            _ = try await store.removeDropped()
        case .neverUsed:
            try await database.writer.write { try $0.execute(sql: "UPDATE attachment SET syncState = 'added'") }
            database.writer.add(transactionObserver: watcher, extent: .databaseLifetime)
            try await store.collectGarbage(olderThan: -60)
        }

        #expect(watcher.hasRun)
        #expect(try await database.writer.read { try AttachmentRecord.exists($0, key: file) })
        #expect(FileManager.default.fileExists(atPath: database.attachmentsDirectory.appendingPathComponent(file).path))
    }

    /// Runs once, before anyone waiting for that commit hears of it.
    private final class AfterCommit: TransactionObserver, @unchecked Sendable {
        private var action: (() -> Void)?
        init(_ action: @escaping () -> Void) { self.action = action }
        var hasRun: Bool { action == nil }
        func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool { true }
        func databaseDidChange(with event: DatabaseEvent) {}
        func databaseDidCommit(_ db: Database) {
            action?()
            action = nil
        }
        func databaseDidRollback(_ db: Database) {}
    }
}
