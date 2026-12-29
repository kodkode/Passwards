import CloudKit
import Foundation
import GRDB

/// Deletions made on this device, until iCloud has them.
///
/// CloudKit deletes a record whatever its version, and tells the other devices only its
/// name. None of them can know whether the one that deleted it had seen the newest
/// version; only this device can. So a deletion covers what was seen here and nothing
/// else: it is sent after a complete fetch that began later, and an item that turns out
/// to have a newer version stays, with its files and its vault. One such check allows one
/// request; a retry needs a new one.
extension SyncEngine {
    // MARK: Sending

    static let firstCheckDelay = Duration.seconds(2)
    /// The longest a check can wait for its request, for example if the Mac sleeps in between.
    static let checkLifetime = Duration.seconds(60)

    /// Everything deleted here that iCloud hasn't heard of. Leaves out an item that iCloud
    /// has in a vault that isn't here yet, and its files: it stays once the vault arrives.
    private static func unsentDeletions(_ db: Database) throws -> Set<String> {
        let waiting = try waitingRecords(db)
        let rows = try Row.fetchAll(db, sql: "SELECT recordName, purgedItem FROM tombstone")
        return Set(rows.compactMap { row -> String? in
            let name: String = row["recordName"], item: String? = row["purgedItem"]
            return waiting[name] == nil && item.flatMap { waiting[$0] } == nil ? name : nil
        })
    }

    private var freshlyChecked: Set<String> {
        guard let checkedDeletions, ContinuousClock.now - checkedDeletions.at < Self.checkLifetime else { return [] }
        return checkedDeletions.names
    }

    func deletionsToSend() async throws -> [String] {
        let checked = freshlyChecked
        return try await database.writer.read(Self.unsentDeletions).intersection(checked).sorted()
    }

    /// What the next fetch can settle; empty if nothing needs one. Ask before it begins.
    func deletionsToCheck() async throws -> Set<String> {
        let unsent = try await database.writer.read(Self.unsentDeletions)
        return unsent.isSubset(of: freshlyChecked) ? [] : unsent
    }

    /// A fetch that began after these deletions is complete. What it brought has been
    /// compared, unless some of it couldn't be stored.
    func noteChecked(_ names: Set<String>) {
        guard !hasFailures, !fetchFailed else { return }
        checkedDeletions = (names, .now)
    }

    /// These go into a request. If that fails, or its answer gets lost, another device may
    /// have uploaded something by the time of the retry.
    func useCheck(for names: [String]) {
        checkedDeletions?.names.subtract(names)
    }

    /// Longer each time until a deletion gets through. A check that succeeds isn't enough:
    /// if only the deletion keeps failing, that would go on every few seconds.
    func nextDeletionCheckDelay() -> Duration {
        defer { deletionCheckDelay = min(deletionCheckDelay * 2, .seconds(900)) }
        return deletionCheckDelay
    }

    /// Syncs soon if a deletion still has to be compared, and less and less often while
    /// that fails: nothing else would send it once the device is online again.
    func scheduleDeletionCheck() async {
        guard let unchecked = try? await deletionsToCheck(), !unchecked.isEmpty, deletionCheck == nil, engine != nil else { return }
        let delay = nextDeletionCheckDelay()
        deletionCheck = Task {
            try? await Task.sleep(for: delay)
            deletionCheck = nil
            guard !Task.isCancelled, engine != nil, (try? await deletionsToCheck())?.isEmpty == false else { return }
            await manualSync()
        }
    }

    /// iCloud has deleted these. True if one came back here in the meantime, because the
    /// newer version arrived while the deletion was on its way: it is uploaded again.
    func noteDeleted(_ recordIDs: [CKRecord.ID]) async -> Bool {
        let names = recordIDs.map(\.recordName)
        checkedDeletions?.names.subtract(names)
        if !names.isEmpty { deletionCheckDelay = Self.firstCheckDelay }
        return (try? await database.writer.write { db in
            var isBack = false
            for name in names {
                if try !AppDatabase.hasTombstone(db, name) {
                    for (prefix, change) in [
                        ("vault-", "vault SET ckSystemFields = NULL, syncState = 'pending' WHERE id = ?"),
                        ("item-", "item SET ckSystemFields = NULL, syncState = 'pending' WHERE id = ?"),
                        ("attach-", "attachment SET syncState = 'pending' WHERE syncState = 'synced' AND id = ?"),
                    ] {
                        guard let id = name.dropPrefixOrNil(prefix) else { continue }
                        try db.execute(sql: "UPDATE " + change, arguments: [id])
                        if db.changesCount > 0 { isBack = true }
                    }
                }
                try AppDatabase.removeTombstones(db, [name])
            }
            return isBack
        }) ?? false
    }

    // MARK: Comparing

    /// What the comparison needs of a record that arrives.
    private struct Arrival: Sendable {
        let name: String, parent: String?
        let updatedAt: Date?, isTrashed: Bool
        let tag: String?, systemFields: Data
    }

    private enum Fate {
        case unaffected
        /// The deletion stands, also for what another device added.
        case deleted
        /// The deletion didn't know this version. `vault`: which was deleted with it.
        case back(vault: String?)
    }

    private static func fate(_ db: Database, _ record: Arrival, tag: (CKRecord) -> String?) throws -> Fate {
        let isDeleted = try AppDatabase.hasTombstone(db, record.name)
        let vaultOrItem = try record.parent.flatMap { try AppDatabase.hasTombstone(db, $0) ? $0 : nil }
        guard let id = record.name.dropPrefixOrNil("item-") else {
            // A new vault name is nothing to keep, and a file comes with its item.
            return isDeleted || vaultOrItem != nil ? .deleted : .unaffected
        }
        guard isDeleted || vaultOrItem != nil else {
            // Uploaded again by another device before the deletion of its files was sent.
            let hasDeletedFiles = try Bool.fetchOne(
                db, sql: "SELECT EXISTS (SELECT 1 FROM tombstone WHERE purgedItem = ?)", arguments: [record.name]) ?? false
            return hasDeletedFiles ? .back(vault: nil) : .unaffected
        }
        // Moved out of the vault before it was deleted: not part of the deletion.
        if !isDeleted, try ItemRecord.exists(db, key: id) { return .unaffected }
        guard !record.isTrashed, let updatedAt = record.updatedAt else { return .deleted }
        if isDeleted, try wasSeen(db, record, updatedAt, tag: tag) { return .deleted }
        return .back(vault: vaultOrItem)
    }

    /// Whether the item was deleted here in this version or a later one.
    private static func wasSeen(_ db: Database, _ record: Arrival, _ updatedAt: Date, tag: (CKRecord) -> String?) throws -> Bool {
        let row = try Row.fetchOne(db, sql: "SELECT deletedAt, purgedVersion FROM tombstone WHERE recordName = ?", arguments: [record.name])
        // Removed after its 30 days in the trash. Nobody asked for that, so only dates count.
        if let row, let purged = Date.fromDatabaseValue(row["purgedVersion"]) { return updatedAt <= purged }
        guard let version = try AppDatabase.deletedVersion(db, record.name) else {
            // Deleted by an earlier version of the app: a later change can't have been seen.
            return row.flatMap { Date.fromDatabaseValue($0["deletedAt"]) }.map { updatedAt <= $0 } ?? false
        }
        if let arrived = record.tag, let known = version.systemFields.flatMap(RecordCoder.unarchiveSystemFields).flatMap(tag), arrived == known {
            return true
        }
        // The same version can get a new tag. Dates are stored to the millisecond.
        return abs(version.updatedAt.timeIntervalSince(updatedAt)) < 0.001
    }

    /// Whether a record that arrives belongs to something deleted here. If the deletion
    /// didn't know it, that is taken back first; this throws if its vault can't be had.
    func isDeletedHere(_ record: CKRecord) async throws -> Bool {
        let arrival = Arrival(
            name: record.recordID.recordName, parent: Self.parent(of: record),
            updatedAt: record["updatedAt"] as? Date, isTrashed: record["trashedAt"] != nil,
            tag: versionTag(record), systemFields: RecordCoder.archiveSystemFields(record))
        let tag = versionTag
        var vaults: [String: VaultRecord?] = [:]
        while true {
            let (isDeleted, back, missing) = try await database.writer.write { [vaults] db -> (Bool, [String], String?) in
                switch try Self.fate(db, arrival, tag: tag) {
                case .unaffected:
                    return (false, [], nil)
                case .deleted:
                    try Self.addDeletion(db, of: arrival)
                    return (true, [], nil)
                case .back(let vault):
                    guard let vault else { return (false, try Self.takeBack(db, arrival.name), nil) }
                    guard let row = vaults[vault] else { return (false, [], vault) }
                    return (false, try Self.takeBack(db, arrival.name, vault: vault, row: row), nil)
                }
            }
            if let missing {
                // It was ignored when it arrived, and CloudKit doesn't send it again.
                guard let found = try await fetchRecords([recordID(missing)])[recordID(missing)] else { throw CKError(.networkFailure) }
                vaults.updateValue(found.flatMap(Self.vaultRow), forKey: missing)
                continue
            }
            if !back.isEmpty {
                checkedDeletions?.names.subtract(back)
                engine?.state.remove(pendingRecordZoneChanges: back.map { .deleteRecord(recordID($0)) })
            }
            if isDeleted { await scheduleDeletionCheck() }
            return isDeleted
        }
    }

    private static func vaultRow(_ record: CKRecord) -> VaultRecord? {
        var vault = RecordCoder.vaultRecord(from: record)
        vault?.ckSystemFields = RecordCoder.archiveSystemFields(record)
        return vault
    }

    private static func addDeletion(_ db: Database, of record: Arrival) throws {
        guard try !AppDatabase.hasTombstone(db, record.name) else { return }
        try AppDatabase.addTombstones(db, [record.name])
        let item = record.name.hasPrefix("item-") ? record.name : record.parent
        try db.execute(sql: "UPDATE tombstone SET purgedItem = ? WHERE recordName = ?", arguments: [item, record.name])
        if item == record.name, let updatedAt = record.updatedAt {
            try AppDatabase.setDeletedVersion(db, .init(updatedAt: updatedAt, systemFields: record.systemFields), record.name)
        }
    }

    /// Takes back the deletion of an item, its files and its vault; everything else in the
    /// vault stays deleted. `row` is nil if iCloud no longer has the vault: then the item
    /// waits for the device that still does. Returns the record names.
    private static func takeBack(_ db: Database, _ item: String, vault: String? = nil, row: VaultRecord? = nil) throws -> [String] {
        // Nobody deleted a purged item, and it isn't news that one is there again whose
        // deletion was already sent.
        let isNews = try vault != nil || Bool.fetchOne(
            db, sql: "SELECT purgedVersion IS NULL FROM tombstone WHERE recordName = ?", arguments: [item]) ?? false
        let files = try String.fetchAll(
            db, sql: "SELECT recordName FROM tombstone WHERE purgedItem = ? AND recordName <> ?", arguments: [item, item])
        let names = [item] + files + (vault.map { [$0] } ?? [])
        try AppDatabase.removeTombstones(db, names)
        // In the same transaction, or a quit now would leave the item without its vault.
        try row?.save(db)
        if !files.isEmpty {
            var waiting = try waitingRecords(db)
            for file in files { waiting[file] = item } // deleted here already, so fetched again
            try setWaitingRecords(db, waiting)
        }
        if isNews { try AppDatabase.noteReturned(db, itemID: String(item.dropFirst("item-".count))) }
        return names
    }
}
