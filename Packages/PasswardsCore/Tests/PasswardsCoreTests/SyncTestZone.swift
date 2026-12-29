import CloudKit
import Foundation
import GRDB
import Testing
@testable import PasswardsCore

/// A pretend iCloud zone that several devices sync with. It keeps the newest version of
/// each record and the order of changes, like CloudKit: a device gets what others changed
/// since its token, and a save on top of a version it hasn't stored is refused.
///
/// CloudKit's etag can't be set on a record, so `parent` stands in for it: it is kept in
/// the archived system fields in the same way.
final class SyncTestZone: @unchecked Sendable { // used by one test at a time
    struct Change { var number: Int, device: ObjectIdentifier? }
    private(set) var records: [String: CKRecord] = [:]
    private(set) var changes: [String: Change] = [:]
    private(set) var number = 0
    var isOffline = false
    /// Every accepted save and deletion.
    private(set) var uploads: [String] = []

    func save(_ record: CKRecord, from device: SyncTestDevice) throws {
        if let file = (record["asset"] as? CKAsset)?.fileURL {
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.copyItem(at: file, to: copy)
            record["asset"] = CKAsset(fileURL: copy)
        }
        note(record.recordID.recordName, device)
        record.parent = CKRecord.Reference(recordID: CKRecord.ID(recordName: "etag-\(number)", zoneID: record.recordID.zoneID), action: .none)
        records[record.recordID.recordName] = record
    }

    func delete(_ name: String, from device: SyncTestDevice) {
        guard records.removeValue(forKey: name) != nil else { return }
        note(name, device)
    }

    private func note(_ name: String, _ device: SyncTestDevice) {
        number += 1
        changes[name] = Change(number: number, device: ObjectIdentifier(device))
        uploads.append(name)
    }

    func engine(_ database: AppDatabase) -> SyncEngine {
        SyncEngine(database: database, containerIdentifier: "iCloud.test", fetchAccount: { nil }, fetchRecords: { ids in
            if self.isOffline { throw CKError(.networkFailure) }
            var found: [CKRecord.ID: CKRecord?] = [:]
            for id in ids { found.updateValue(self.records[id.recordName], forKey: id) }
            return found
        }, versionTag: { $0.parent?.recordID.recordName })
    }

    var itemNames: Set<String> { Set(records.keys.filter { $0.hasPrefix("item-") }) }
    var vaultNames: Set<String> { Set(records.keys.filter { $0.hasPrefix("vault-") }) }
}

extension SyncEngine {
    /// As at the end of the send in `manualSync`.
    func endCheck() { checkedDeletions = nil }
}

/// One device: a real database and sync engine, with `SyncTestZone` in CloudKit's place.
final class SyncTestDevice {
    let env: TestEnvironment
    let zone: SyncTestZone
    private(set) var engine: SyncEngine
    private var token = 0
    /// iCloud accepts what is sent, but the app quits before it hears that.
    var losesAnswers = false
    /// The request with the deletions is sent, but doesn't reach iCloud.
    var failsDeletions = false

    init(_ env: TestEnvironment, _ zone: SyncTestZone) {
        (self.env, self.zone, engine) = (env, zone, zone.engine(env.database))
    }

    static func make(_ zone: SyncTestZone) async throws -> SyncTestDevice {
        SyncTestDevice(try await .make(), zone)
    }

    /// Another device of the same account, with everything iCloud has.
    func another() async throws -> SyncTestDevice {
        let database = try AppDatabase.inMemory(), keyStore = KeyStore()
        await keyStore.setMasterKey(try #require(await env.keyStore.masterKey))
        let account = try #require(try await env.database.writer.read { try AccountRecord.fetchOne($0) })
        try await database.writer.write { try account.insert($0) }
        let new = SyncTestDevice(
            TestEnvironment(database: database, keyStore: keyStore, vaults: VaultRepository(database: database, keyStore: keyStore),
                            items: ItemRepository(database: database, keyStore: keyStore), vault: env.vault), zone)
        try await new.pull()
        return new
    }

    /// Quit and opened again: only what was stored is left.
    func relaunch() async throws {
        engine = zone.engine(env.database)
        token = try await storedToken()
        await engine.enqueuePendingChanges() // as `start()` does
    }

    func storedToken() async throws -> Int {
        try await env.database.syncMetaValue(key: SyncEngine.stateKey).flatMap { Int(String(decoding: $0, as: UTF8.self)) } ?? 0
    }

    // MARK: Fetching

    /// A complete fetch, in batches of `batch` changes. `reversed`: the newest first.
    /// `during` runs after iCloud has answered, before that is applied.
    func pull(batch: Int = .max, reversed: Bool = false, during: () async throws -> Void = {}) async throws {
        let end = zone.number
        var new = zone.changes.filter { $0.value.number > token && $0.value.device != ObjectIdentifier(self) }
            .sorted { ($0.value.number < $1.value.number) != reversed }.map(\.key)
        guard end > token else { return } // the engine reports no fetch then
        await engine.beginFetch()
        let answer = zone.records
        try await during()
        while !new.isEmpty {
            let part = Array(new.prefix(batch))
            new.removeFirst(part.count)
            var deleted: [CKRecord.ID] = []
            for name in part where answer[name] == nil { deleted.append(await engine.recordID(name)) }
            await engine.applyFetched(part.compactMap { answer[$0] }, deletions: deleted)
        }
        token = end
        await engine.saveState(Data(String(token).utf8))
        await engine.finishFetch()
    }

    // MARK: Sending

    /// The fetch before deletions are sent, see `manualSync`.
    func checkDeletions(during: () async throws -> Void = {}) async throws {
        let names = try await engine.deletionsToCheck()
        guard !names.isEmpty else { return }
        try await pull(during: during)
        await engine.settleFetched()
        await engine.noteChecked(names)
    }

    /// Sends what is pending, except `heldBack`. Returns how many rounds it took.
    /// `unchecked`: deletions too, without a fetch, like an earlier version of the app or
    /// a deletion that crosses another device's upload.
    @discardableResult
    func push(except heldBack: Set<String> = [], unchecked: Bool = false) async throws -> Int {
        if !unchecked { try await checkDeletions() }
        for round in 1...6 {
            await engine.enqueuePendingChanges()
            let saves = try await pendingSaves()
            let deletions = unchecked ? try await env.tombstones().sorted() : try await engine.deletionsToSend()
            var isDone = true
            for name in saves where !heldBack.contains(name) {
                guard let record = await engine.buildRecord(recordName: name) else { continue }
                let server = zone.records[name], etag = record.parent?.recordID
                if let server, server.parent?.recordID != etag {
                    await engine.resolveConflict(with: server)
                    if !name.hasPrefix("attach-") { // the same file, see `handleSaveFailure`
                        // Whether the engine wants to send its version on top of the server's.
                        if try await isPending(name), await engine.buildRecord(recordName: name)?.parent == server.parent { isDone = false }
                    }
                } else if server == nil, etag != nil { // see `.sentRecordZoneChanges`
                    try await pull()
                    await engine.recreate(record.recordID)
                    if try await isPending(name), await engine.buildRecord(recordName: name) != nil { isDone = false }
                } else {
                    try zone.save(record, from: self)
                    if !losesAnswers { await engine.markSynced(record) }
                }
            }
            let request = deletions.filter { !heldBack.contains($0) }
            await engine.useCheck(for: request) // see `nextRecordZoneChangeBatch`
            for name in request where !failsDeletions {
                zone.delete(name, from: self)
                if losesAnswers { continue }
                if await engine.noteDeleted([engine.recordID(name)]) { isDone = false }
            }
            if isDone {
                await engine.endCheck()
                return round
            }
        }
        Issue.record("still conflicting after 6 rounds")
        return .max
    }

    private func isPending(_ name: String) async throws -> Bool { try await pendingSaves().contains(name) }

    private func pendingSaves() async throws -> [String] {
        try await env.database.writer.read { db in
            var saves: [String] = []
            for (prefix, table) in [("vault-", "vault"), ("item-", "item"), ("attach-", "attachment")] {
                saves += try String.fetchAll(db, sql: "SELECT '\(prefix)' || id FROM \(table) WHERE syncState = 'pending'")
            }
            return saves
        }
    }

    // MARK: Looking

    func unconfirmed() async throws -> Set<String> { try await env.database.writer.read(SyncEngine.unconfirmedUploads) }
    func titles() async throws -> [String] { try await env.items.allSummaries().map(\.overview.title).sorted() }
    func vaultIDs() async throws -> Set<String> { try await Set(env.vaults.allVaults().map(\.id)) }
    func versions(_ itemID: String) async throws -> Int {
        try await env.database.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM itemVersion WHERE itemId = ?", arguments: [itemID]) ?? 0 }
    }
    func edit(_ itemID: String, notes: String) async throws {
        var item = try #require(try await env.items.item(id: itemID))
        item.details.notes = notes
        try await env.items.update(item)
    }
}
