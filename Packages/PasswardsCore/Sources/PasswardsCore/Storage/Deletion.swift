import Foundation
import GRDB

/// Permanent deletion. Rows go in one transaction with the tombstones that make sync
/// delete them elsewhere; attachment files are removed after it commits, and one left
/// behind by a crash is swept up at the next launch.
extension AppDatabase {
    static func addTombstones(_ db: Database, _ recordNames: some Sequence<String>) throws {
        for name in recordNames {
            try db.execute(
                sql: "INSERT INTO tombstone (recordName, deletedAt) VALUES (?, ?) ON CONFLICT(recordName) DO NOTHING",
                arguments: [name, Date()]
            )
        }
    }

    static func hasTombstone(_ db: Database, _ recordName: String) throws -> Bool {
        try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM tombstone WHERE recordName = ?)", arguments: [recordName]) ?? false
    }

    /// Deletes items with their history and attachments. Returns the attachments
    /// whose files the caller must remove once the transaction has committed.
    static func deleteItems(_ db: Database, ids: [String]) throws -> [String] {
        let attachments = try ids.flatMap {
            try String.fetchAll(db, sql: "SELECT id FROM attachment WHERE itemId = ?", arguments: [$0])
        }
        try addTombstones(db, ids.map { "item-\($0)" } + attachments.map { "attach-\($0)" })
        for id in ids {
            try noteDeletedVersion(db, itemID: id)
            _ = try ItemRecord.deleteOne(db, key: id)
        }
        return attachments
    }

    // MARK: Which version was deleted
    //
    // CloudKit deletes a record whatever its version, so the deletion remembers which one
    // this device had seen, see `SyncEngine+Deletions`. That is in `syncMeta`, one row per
    // item, as long as its tombstone is there. The tombstones of an item and its files
    // carry its record name in `purgedItem`, not only those of a purge.

    struct DeletedVersion: Codable {
        var updatedAt: Date
        /// Of the newest version seen in iCloud. An unsent edit is on top of that one.
        var systemFields: Data?
    }

    private static func deletedVersionKey(_ recordName: String) -> String { "deletedVersion:" + recordName }

    static func deletedVersion(_ db: Database, _ recordName: String) throws -> DeletedVersion? {
        try Data.fetchOne(db, sql: "SELECT value FROM syncMeta WHERE key = ?", arguments: [deletedVersionKey(recordName)])
            .flatMap { try? JSONDecoder().decode(DeletedVersion.self, from: $0) }
    }

    static func setDeletedVersion(_ db: Database, _ version: DeletedVersion, _ recordName: String) throws {
        try setSyncMetaValue(db, JSONEncoder().encode(version), key: deletedVersionKey(recordName))
    }

    /// Before the row is deleted. One whose date is damaged goes without a version.
    private static func noteDeletedVersion(_ db: Database, itemID: String) throws {
        let name = "item-\(itemID)"
        try db.execute(
            sql: "UPDATE tombstone SET purgedItem = ? WHERE recordName = ? OR recordName IN (SELECT 'attach-' || id FROM attachment WHERE itemId = ?)",
            arguments: [name, name, itemID])
        guard let row = try Row.fetchOne(db, sql: "SELECT updatedAt, ckSystemFields FROM item WHERE id = ?", arguments: [itemID]),
              let updatedAt = Date.fromDatabaseValue(row["updatedAt"]) else { return }
        try setDeletedVersion(db, DeletedVersion(updatedAt: updatedAt, systemFields: Data.fromDatabaseValue(row["ckSystemFields"])), name)
    }

    static func removeTombstones(_ db: Database, _ recordNames: some Sequence<String>) throws {
        for name in recordNames {
            try db.execute(sql: "DELETE FROM tombstone WHERE recordName = ?", arguments: [name])
            try db.execute(sql: "DELETE FROM syncMeta WHERE key = ?", arguments: [deletedVersionKey(name)])
        }
    }

    // MARK: Items that came back

    private static let returnedItemsKey = "itemsBackAfterDeletion"

    static func returnedItems(_ db: Database) throws -> Set<String> {
        try Data.fetchOne(db, sql: "SELECT value FROM syncMeta WHERE key = ?", arguments: [returnedItemsKey])
            .flatMap { try? JSONDecoder().decode(Set<String>.self, from: $0) } ?? []
    }

    static func noteReturned(_ db: Database, itemID: String) throws {
        try setSyncMetaValue(db, JSONEncoder().encode(returnedItems(db).union([itemID])), key: returnedItemsKey)
    }

    /// See `ItemRepository.takeReturnedItems`.
    func takeReturnedItems() async throws -> Set<String> {
        try await writer.write { db in
            let items = try Self.returnedItems(db)
            guard !items.isEmpty else { return [] }
            try db.execute(sql: "DELETE FROM syncMeta WHERE key = ?", arguments: [Self.returnedItemsKey])
            return try items.filter { try ItemRecord.exists(db, key: $0) }
        }
    }

    /// Deletes a vault and everything in it. See `deleteItems`.
    static func deleteVault(_ db: Database, id: String) throws -> [String] {
        let items = try String.fetchAll(db, sql: "SELECT id FROM item WHERE vaultId = ?", arguments: [id])
        let attachments = try deleteItems(db, ids: items)
        try addTombstones(db, ["vault-\(id)"])
        _ = try VaultRecord.deleteOne(db, key: id)
        return attachments
    }

    /// Permanently deletes items trashed more than `days` days ago; true if there were
    /// any. Reads plaintext columns only, so it works while locked. `purgedVersion` in the
    /// tombstones marks them as a purge, which any later version takes back.
    @discardableResult
    func purgeTrash(olderThanDays days: Int = 30) async throws -> Bool {
        let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
        let due = try await writer.read { db in
            let waiting = try SyncEngine.waitingRecords(db) // iCloud has a newer version of these
            // A date stored by an earlier version that can't be read isn't an old one.
            return try ItemRecord.fetchAll(db, sql: "SELECT * FROM item WHERE trashedAt < ? AND trashedAt > '1970'", arguments: [cutoff])
                .filter { waiting["item-\($0.id)"] == nil }
        }
        guard !due.isEmpty else { return false }
        try await delete { db in
            var files: [String] = []
            for item in due {
                // Restored meanwhile.
                guard let now = try ItemRecord.fetchOne(db, key: item.id), now.trashedAt == item.trashedAt else { continue }
                let attachments = try Self.deleteItems(db, ids: [item.id])
                try db.execute(
                    sql: "UPDATE tombstone SET purgedVersion = ? WHERE purgedItem = ?", arguments: [now.updatedAt, "item-\(item.id)"])
                files += attachments
            }
            return files
        }
        return true
    }

    /// Runs a deletion, then removes the files it returns.
    func delete(_ deletion: @escaping @Sendable (Database) throws -> [String]) async throws {
        try await removeFiles(write(deletion), in: attachmentsDirectory)
    }

    /// Removes the files of deleted attachments, except of those that a restore has brought
    /// back in between. If it fails, `collectGarbage` does it later.
    func removeFiles(_ ids: [String], in directory: URL) async {
        guard !ids.isEmpty else { return }
        try? await write { db in
            for id in ids where try !AttachmentRecord.exists(db, key: id) {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(id))
            }
        }
    }
}
