import CryptoKit
import Foundation
import GRDB

/// Reads the whole vault out of the database (+ attachment files) for a backup,
/// and writes it back on restore. Works on raw ciphertext rows — it never needs
/// to decrypt anything, so it can run purely at the storage layer.
public struct BackupStore: Sendable {
    let database: AppDatabase
    let attachmentsDirectory: URL
    /// Tests can say what the system reports.
    var freeSpace: @Sendable (URL) -> FreeSpace = { FreeSpace(at: $0) }

    public init(database: AppDatabase, attachmentsDirectory: URL) {
        self.database = database
        self.attachmentsDirectory = attachmentsDirectory
    }

    public enum StoreError: Error { case noAccount, insufficientDiskSpace }

    /// Gathers every row plus each attachment's ciphertext file. `missingFiles` are the
    /// attachments in use whose file couldn't be read, so isn't in the backup.
    public func collect() async throws -> (account: AccountRecord, contents: BackupContents, missingFiles: [AttachmentRecord]) {
        let (account, vaults, items, versions, attachments) = try await database.writer.read { db in
            (
                try AccountRecord.fetchOne(db),
                try VaultRecord.fetchAll(db),
                try ItemRecord.fetchAll(db),
                try ItemVersionRecord.fetchAll(db),
                try AttachmentRecord.fetchAll(db)
            )
        }
        guard let account else { throw StoreError.noAccount }

        var files: [String: Data] = [:]
        var missing: [AttachmentRecord] = []
        for attachment in attachments {
            let url = attachmentsDirectory.appendingPathComponent(attachment.id)
            if let data = try? Data(contentsOf: url) {
                files[attachment.id] = data
            } else if ![AttachmentRecord.added, AttachmentRecord.dropped].contains(attachment.syncState) {
                missing.append(attachment)
            }
        }

        let contents = BackupContents(
            vaults: vaults, items: items, itemVersions: versions,
            attachments: attachments, attachmentFiles: files,
            collections: try await database.syncMetaValue(key: CollectionStore.key)
        )
        return (account, contents, missing)
    }

    /// Replaces the entire local vault with the backup's contents. Restored rows
    /// are marked `pending` with no CloudKit metadata so they re-sync cleanly.
    ///
    /// One transaction decides: until it is committed, an error or a crash leaves the old
    /// vault with all its files, and from then on the restored one is complete. No file of
    /// the restored vault is written after the commit, where a failure would come too late.
    ///   1. Pre-flight the free space the attachment ciphertext needs, BEFORE we
    ///      touch anything (`insufficientDiskSpace` aborts with the old vault intact).
    ///   2. In the transaction, so that nobody removes files meanwhile: write the attachment
    ///      ciphertext that isn't here yet or is damaged, see `putFiles`. After an error
    ///      that is undone; after a crash `AttachmentStore.collectGarbage` removes the new
    ///      files, and a repaired one is as good for the old vault.
    ///   3. Clear + re-insert every row in the same transaction. `syncMeta` is in the wipe
    ///      list so the CKSyncEngine state token is reset: on the next `start()` the
    ///      device re-bootstraps a full fetch against the server instead of resuming
    ///      from a stale token and silently dropping already-synced items the backup
    ///      doesn't contain. What the app still has to do is noted there too.
    ///   4. Only now remove the files that were here at the start of the transaction, and no
    ///      others: one that came later is just being added. If that fails, they are only in
    ///      the way.
    ///
    /// `passwordChanged`: `account` has a password that was chosen just now. That is
    /// noted in the same transaction, or a crash right after it would let the first sync
    /// bring the older password back from iCloud.
    ///
    /// `masterKey` tells whether the backup's copy of a file is a good one. Without it, that
    /// is taken for granted.
    ///
    /// `beforeCommit`: called when everything else is in place, for what lies outside the
    /// database and could fail to be undone. If it throws, nothing is restored.
    ///
    /// Returns the account as it was stored.
    @discardableResult
    public func restore(
        account: AccountRecord, contents: BackupContents, masterKey: SymmetricKey? = nil, passwordChanged: Bool = false,
        beforeCommit: @escaping @Sendable () throws -> Void = {}
    ) async throws -> AccountRecord {
        // The IDs become file names, and a crafted backup could name a path elsewhere.
        let attachmentIDs = Set(contents.attachments.map(\.id))
        guard attachmentIDs.allSatisfy({ UUID(uuidString: $0) != nil }), attachmentIDs.isSuperset(of: contents.attachmentFiles.keys) else {
            throw BackupError.unreadable
        }
        try FileManager.default.createDirectory(at: attachmentsDirectory, withIntermediateDirectories: true)
        try ensureDiskSpace(for: contents.attachmentFiles)

        let (stored, replaced, obsolete) = try await database.writer.writeWithoutTransaction { db in
            var written: [WrittenFile] = []
            do {
                // Now, because a file that comes later isn't the replaced vault's.
                let obsolete = ((try? FileManager.default.contentsOfDirectory(atPath: attachmentsDirectory.path)) ?? [])
                    .filter { !attachmentIDs.contains($0) }
                var stored: AccountRecord?
                try db.inTransaction(.immediate) {
                    try putFiles(of: contents, masterKey: masterKey, written: &written)
                    stored = try Self.replaceRows(db, account: account, contents: contents, passwordChanged: passwordChanged)
                    try beforeCommit()
                    return .commit
                }
                guard let stored else { throw StoreError.noAccount }
                return (stored, written.compactMap(\.before), obsolete)
            } catch {
                for file in written {
                    // In one step, so a good copy is in place at any moment.
                    if let before = file.before { rename(before.path, file.url.path) }
                    try? FileManager.default.removeItem(at: file.before ?? file.url)
                }
                throw error
            }
        }

        for file in replaced { try? FileManager.default.removeItem(at: file) }
        // Until the write-ahead log is on the disk for good, a power failure could undo the
        // commit, and the old vault would need its files. If it can't be written now
        // (somebody is reading), `collectGarbage` removes them at a later launch.
        guard (try? await database.writer.writeWithoutTransaction({ try $0.checkpoint(.full) })) != nil else { return stored }
        await database.removeFiles(obsolete, in: attachmentsDirectory)
        return stored
    }

    private struct WrittenFile {
        let url: URL
        /// Where the file that was there is until the vault is replaced; nil if there was none.
        var before: URL?
    }

    /// Writes the files that are missing here or damaged, and notes them in `written`.
    ///
    /// An attachment is encrypted once, under an ID and an item key of its own that never
    /// change. So if the backup's copy opens, it is the right one, also for the vault that is
    /// here now, and one here that differs is damaged. If the backup's doesn't open, the one
    /// here stays, whatever it is.
    ///
    /// The one here may be unreadable, which isn't the same as missing. It is kept by a
    /// second link to it, for which its contents don't matter. The link is named like an
    /// attachment, so after a crash `collectGarbage` removes it.
    private func putFiles(of contents: BackupContents, masterKey: SymmetricKey?, written: inout [WrittenFile]) throws {
        for (id, data) in contents.attachmentFiles {
            let url = attachmentsDirectory.appendingPathComponent(id)
            do {
                if try Data(contentsOf: url) == data { continue }
            } catch CocoaError.fileReadNoSuchFile {
                try data.write(to: url, options: .atomic)
                written.append(WrittenFile(url: url))
                continue
            } catch {} // unreadable
            guard Self.opens(data, attachment: id, of: contents, masterKey) else { continue }
            let before = attachmentsDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.linkItem(at: url, to: before)
            written.append(WrittenFile(url: url, before: before))
            // Moved there, because writing to `url` would take over permissions that may be
            // what makes the old one unreadable.
            let new = attachmentsDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: new) } // gone if all went well
            try data.write(to: new)
            guard rename(new.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        }
    }

    private static func opens(_ file: Data, attachment id: String, of contents: BackupContents, _ masterKey: SymmetricKey?) -> Bool {
        guard let masterKey else { return true }
        guard let itemID = contents.attachments.first(where: { $0.id == id })?.itemId,
              let item = contents.items.first(where: { $0.id == itemID }),
              let vault = contents.vaults.first(where: { $0.id == item.vaultId }),
              let vaultKey = try? EncryptedBlob.unwrapKey(vault.encVaultKey, under: masterKey, aad: "vault:\(vault.id)"),
              let itemKey = try? EncryptedBlob.unwrapKey(item.encItemKey, under: vaultKey, aad: "item:\(item.id)") else { return false }
        return (try? EncryptedBlob.open(file, key: itemKey, aad: "attachfile:\(id)")) != nil
    }

    private static func replaceRows(_ db: Database, account: AccountRecord, contents: BackupContents, passwordChanged: Bool) throws -> AccountRecord {
        // Old records an unfinished replacement still has to remove from iCloud. The next
        // `start()` decides whether that still holds for the account restored here.
        let replacement = try Data.fetchOne(db, sql: "SELECT value FROM syncMeta WHERE key = ?", arguments: [SyncEngine.replacementKey])
        for table in ["itemVersion", "attachment", "item", "vault", "account", "tombstone", "accountKeyBackup", "syncMeta"] {
            try db.execute(sql: "DELETE FROM \(table)")
        }

        try account.insert(db)
        if passwordChanged { try AppDatabase.markAccountLocallyChanged(db) }
        try AppDatabase.setSyncMetaValue(db, Data([1]), key: AppDatabase.touchIDOutdatedKey)
        if let replacement { try AppDatabase.setSyncMetaValue(db, replacement, key: SyncEngine.replacementKey) }

        for vault in contents.vaults {
            var v = vault
            v.syncState = "pending"
            v.ckSystemFields = nil
            try v.insert(db)
        }
        for item in contents.items {
            var i = item
            i.syncState = "pending"
            i.ckSystemFields = nil
            // Another 30 days, or an old backup's trash would be emptied at the first sync.
            if i.trashedAt != nil { i.trashedAt = Date() }
            try i.insert(db)
        }
        for version in contents.itemVersions {
            var ver = version
            ver.id = nil // let the autoincrement assign a fresh row id
            try ver.insert(db)
        }
        for attachment in contents.attachments {
            var a = attachment
            if ![AttachmentRecord.added, AttachmentRecord.dropped].contains(a.syncState) { a.syncState = "pending" }
            try a.insert(db)
        }
        if let collections = contents.collections {
            try AppDatabase.setSyncMetaValue(db, collections, key: CollectionStore.key)
        }
        guard let stored = try AccountRecord.fetchOne(db) else { throw StoreError.noAccount }
        return stored
    }

    /// Ensures the volume backing the attachments directory can hold the backup's
    /// ciphertext (plus a margin for the DB write) BEFORE the destructive restore,
    /// so a restore that can't fit is refused at once. Best-effort: if the OS won't report
    /// capacity, it doesn't block the restore, and a disk that runs full after all is an
    /// error like any other before the commit: the old vault stays.
    private func ensureDiskSpace(for files: [String: Data]) throws {
        let needed = files.values.reduce(0) { $0 + $1.count }
        guard needed > 0 else { return }
        guard let available = freeSpace(attachmentsDirectory).available else { return }
        if available < Int64(needed) + 16 * 1024 * 1024 {
            throw StoreError.insufficientDiskSpace
        }
    }
}

/// What the system says about the free space of a volume, in bytes.
struct FreeSpace: Sendable {
    /// Free now.
    var now: Int64?
    /// With what macOS would remove to make room. It says 0 when it can't tell: on a
    /// disk image, for example, or when the service that knows doesn't answer.
    var afterCleanup: Int64?

    /// Either is enough, since neither promises space that isn't there.
    var available: Int64? { [now, afterCleanup].compactMap(\.self).max() }
}

extension FreeSpace {
    init(at url: URL) {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        now = values?.volumeAvailableCapacity.map(Int64.init)
        afterCleanup = values?.volumeAvailableCapacityForImportantUsage
    }
}
