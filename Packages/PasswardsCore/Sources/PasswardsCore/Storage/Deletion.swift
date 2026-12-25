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
        for id in ids { _ = try ItemRecord.deleteOne(db, key: id) }
        return attachments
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
    /// any. Reads plaintext columns only, so it works while locked. The tombstones carry
    /// what was deleted, see `cancelPurge`.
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
                for name in ["item-\(item.id)"] + attachments.map({ "attach-\($0)" }) {
                    try db.execute(
                        sql: "UPDATE tombstone SET purgedItem = ?, purgedVersion = ? WHERE recordName = ?",
                        arguments: ["item-\(item.id)", now.updatedAt, name])
                }
                files += attachments
            }
            return files
        }
        return true
    }

    /// Takes a purge back if the item was restored on another device after the version
    /// that was purged here: nobody asked for that deletion. Returns the record names it
    /// had marked as deleted, or nil if this wasn't a purge.
    static func cancelPurge(_ db: Database, recordName: String, restored: Date) throws -> [String]? {
        let purged = try Date.fetchOne(db, sql: "SELECT purgedVersion FROM tombstone WHERE recordName = ?", arguments: [recordName])
        guard let purged, restored > purged else { return nil }
        let names = try String.fetchAll(db, sql: "SELECT recordName FROM tombstone WHERE purgedItem = ?", arguments: [recordName])
        try db.execute(sql: "DELETE FROM tombstone WHERE purgedItem = ?", arguments: [recordName])
        return names
    }

    /// Runs a deletion, then removes the files it returns.
    func delete(_ deletion: @escaping @Sendable (Database) throws -> [String]) async throws {
        for id in try await writer.write(deletion) {
            try? FileManager.default.removeItem(at: attachmentsDirectory.appendingPathComponent(id))
        }
    }
}
