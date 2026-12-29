import Foundation
import CryptoKit
import GRDB
import os

/// Item persistence. Encrypts on write, decrypts on read; every detail-changing
/// save snapshots the previous payload into `itemVersion` first.
public struct ItemRepository: Sendable {
    let database: AppDatabase
    let keyStore: KeyStore
    private static let log = Logger(subsystem: "com.michael.passwards", category: "items")

    public init(database: AppDatabase, keyStore: KeyStore) {
        self.database = database
        self.keyStore = keyStore
    }

    // MARK: Keys

    /// Item rows with their keys, leaving out another account's vaults. `unreadable` are
    /// the items whose key doesn't open. `ids` nil means every item.
    private func openRecords(ids: [String]? = nil) async throws -> (opened: [(record: ItemRecord, key: SymmetricKey)], unreadable: [ItemRecord]) {
        let (vaults, records) = try await database.writer.read { db in
            (try VaultRecord.fetchAll(db), try ids.map { try ItemRecord.fetchAll(db, keys: $0) } ?? ItemRecord.fetchAll(db))
        }
        let foreign = try await keyStore.foreignVaultIDs(in: vaults)
        // All of them before the first item, so a lock in the middle throws instead of
        // looking like damaged items.
        var vaultKeys: [String: SymmetricKey] = [:]
        for vault in vaults where !foreign.contains(vault.id) {
            vaultKeys[vault.id] = try await keyStore.vaultKey(vaultID: vault.id, encVaultKey: vault.encVaultKey)
        }
        var opened: [(ItemRecord, SymmetricKey)] = []
        opened.reserveCapacity(records.count)
        var unreadable: [ItemRecord] = []
        for record in records {
            guard let vaultKey = vaultKeys[record.vaultId] else { continue }
            if let key = try? EncryptedBlob.unwrapKey(record.encItemKey, under: vaultKey, aad: "item:\(record.id)") {
                opened.append((record, key))
            } else {
                unreadable.append(record)
            }
        }
        return (opened, unreadable)
    }

    /// An item keeps its key for life, even when moved, so a key fetched here still
    /// fits the row that a later transaction reads.
    private func itemKeys(ids: [String]?) async throws -> [String: SymmetricKey] {
        Dictionary(try await openRecords(ids: ids).opened.map { ($0.record.id, $0.key) }, uniquingKeysWith: { a, _ in a })
    }

    private func itemKey(id: String) async throws -> SymmetricKey {
        guard let key = try await itemKeys(ids: [id])[id] else { throw CryptoError.decryptionFailed }
        return key
    }

    private static func overview(_ record: ItemRecord, key: SymmetricKey) throws -> ItemOverview {
        try EncryptedBlob.open(ItemOverview.self, from: record.encOverview, key: key, aad: "overview:\(record.id)")
    }

    private static func details(_ record: ItemRecord, key: SymmetricKey) throws -> ItemDetails {
        try EncryptedBlob.open(ItemDetails.self, from: record.encDetails, key: key, aad: "details:\(record.id)")
    }

    private static func item(_ record: ItemRecord, key: SymmetricKey) throws -> VaultItem {
        VaultItem(
            id: record.id, vaultID: record.vaultId,
            overview: try overview(record, key: key), details: try details(record, key: key),
            createdAt: record.createdAt, updatedAt: record.updatedAt, trashedAt: record.trashedAt)
    }

    /// The date for a change that replaces a version dated `previous`: always later,
    /// even if that one came from a device whose clock is ahead, or it would lose
    /// against it in sync. Sync compares to the millisecond.
    static func date(after previous: Date) -> Date {
        max(Date(), previous.addingTimeInterval(0.002))
    }

    /// A history entry with what the row holds now.
    private static func versionRecord(_ record: ItemRecord) -> ItemVersionRecord {
        ItemVersionRecord(
            id: nil, itemId: record.id, versionNumber: record.contentVersion,
            encOverview: record.encOverview, encDetails: record.encDetails, editedAt: record.updatedAt)
    }

    private static func markChanged(_ record: inout ItemRecord) {
        record.updatedAt = date(after: record.updatedAt)
        record.syncState = "pending"
    }

    // MARK: Create

    @discardableResult
    public func create(_ item: VaultItem) async throws -> VaultItem {
        try await insert(item, files: [])
    }

    public struct NewFile: Sendable {
        public var filename: String
        public var data: Data
        public init(filename: String, data: Data) {
            self.filename = filename
            self.data = data
        }
    }

    /// Creates an item together with its attachments, all or nothing. `files` is
    /// keyed by the ID of the `.file` field each one belongs to.
    @discardableResult
    public func create(_ item: VaultItem, files: [UUID: NewFile]) async throws -> VaultItem {
        var item = item
        var attachments: [PendingFile] = []
        item.details.replaceFileValues { field in
            guard let file = files[field.id] else { return field.value }
            let id = UUID().uuidString
            attachments.append(PendingFile(id: id) { file })
            return id
        }
        return try await insert(item, files: attachments)
    }

    /// Copies an item and its attachments under a new item key. The copy isn't a
    /// favorite or in the trash; everything else is the same.
    @discardableResult
    public func duplicate(itemID: String, toVault vaultID: String? = nil, title: String? = nil) async throws -> VaultItem {
        guard let original = try await item(id: itemID) else { throw AttachmentStore.AttachmentError.notFound }
        var copy = VaultItem(vaultID: vaultID ?? original.vaultID, overview: original.overview, details: original.details)
        if let title { copy.overview.title = title }
        copy.overview.isFavorite = false
        if copy.vaultID != original.vaultID {
            let there = try await database.writer.read { [copy] in try Self.itemIDs($0, inVault: copy.vaultID) }
            copy.details.keepLinks(to: there)
        }

        let store = try AttachmentStore(database: database, keyStore: keyStore)
        var files: [PendingFile] = []
        func newID(for id: String) -> String {
            let new = UUID().uuidString
            files.append(PendingFile(id: new) {
                NewFile(filename: try await store.metadata(attachmentID: id).filename, data: try await store.decrypt(attachmentID: id))
            })
            return new
        }
        copy.details.replaceFileValues { $0.value.isEmpty ? "" : newID(for: $0.value) }
        copy.overview.iconAttachmentID = copy.overview.iconAttachmentID.map(newID)
        return try await insert(copy, files: files)
    }

    /// Loaded only when its turn comes, so a copy never holds all files in memory.
    private struct PendingFile {
        let id: String
        let load: () async throws -> NewFile
    }

    private func insert(_ item: VaultItem, files: [PendingFile]) async throws -> VaultItem {
        guard let vaultRecord = try await database.writer.read({ db in
            try VaultRecord.fetchOne(db, key: item.vaultID)
        }) else { throw CryptoError.decryptionFailed }
        var item = item
        item.applyAutofillRules()
        let vaultKey = try await keyStore.vaultKey(vaultID: item.vaultID, encVaultKey: vaultRecord.encVaultKey)
        let itemKey = EncryptedBlob.generateKey()
        let record = ItemRecord(
            id: item.id,
            vaultId: item.vaultID,
            encItemKey: try EncryptedBlob.wrapKey(itemKey, under: vaultKey, aad: "item:\(item.id)"),
            encOverview: try EncryptedBlob.seal(item.overview, key: itemKey, aad: "overview:\(item.id)"),
            encDetails: try EncryptedBlob.seal(item.details, key: itemKey, aad: "details:\(item.id)"),
            contentVersion: 1,
            createdAt: item.createdAt,
            updatedAt: item.updatedAt,
            trashedAt: item.trashedAt,
            syncState: "pending",
            ckSystemFields: nil
        )
        // The files are moved in with their rows, or a restore could take them for some of
        // the replaced vault.
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("new-item-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: staging) }
        do {
            var attachments: [AttachmentRecord] = []
            for file in files {
                let loaded = try await file.load()
                attachments.append(try AttachmentStore.write(
                    loaded.data, filename: loaded.filename, id: file.id, itemID: item.id, key: itemKey,
                    syncState: "pending", directory: staging))
            }
            let rows = attachments, directory = database.attachmentsDirectory
            try await database.writer.write { db in
                try record.insert(db)
                if !rows.isEmpty { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
                for row in rows {
                    try row.insert(db)
                    try FileManager.default.moveItem(at: staging.appendingPathComponent(row.id), to: directory.appendingPathComponent(row.id))
                }
            }
        } catch {
            for file in files {
                try? FileManager.default.removeItem(at: database.attachmentsDirectory.appendingPathComponent(file.id))
            }
            throw error
        }
        return item
    }

    // MARK: Update

    /// Saves an edit. The previous payload is preserved as a version row.
    public func update(_ item: VaultItem) async throws {
        let key = try await itemKey(id: item.id)
        var item = item
        item.applyAutofillRules()
        let encOverview = try EncryptedBlob.seal(item.overview, key: key, aad: "overview:\(item.id)")
        let encDetails = try EncryptedBlob.seal(item.details, key: key, aad: "details:\(item.id)")

        try await database.writer.write { [item] db in
            guard var record = try ItemRecord.fetchOne(db, key: item.id) else { throw CryptoError.decryptionFailed }
            try Self.versionRecord(record).insert(db)
            // An unreadable previous version is still replaced; its files are just left alone.
            let oldAttachments = (try? Self.item(record, key: key).attachmentIDs) ?? []

            record.encOverview = encOverview
            record.encDetails = encDetails
            record.contentVersion += 1
            record.trashedAt = item.trashedAt
            Self.markChanged(&record)
            try record.update(db)
            try AttachmentStore.setInUse(db, item.attachmentIDs, previously: oldAttachments, itemID: item.id)
        }
    }

    /// Overview-only update (favorite toggle, archive, tags) without a history entry.
    public func updateOverview(_ overview: ItemOverview, itemID: String) async throws {
        try await updateOverview(itemID: itemID) { $0 = overview }
    }

    /// Changes the stored overview, so an edit that arrived since the caller read it stays.
    public func updateOverview(itemID: String, _ change: @escaping @Sendable (inout ItemOverview) -> Void) async throws {
        _ = try await itemKey(id: itemID) // throws if the item is gone
        try await changeOverviews(itemIDs: [itemID]) {
            // The websites come from the fields, which don't change here.
            let stored = $0
            change(&$0)
            $0.urls = stored.urls
            $0.autofillRules = stored.autofillRules
        }
    }

    /// Changes the overviews of `itemIDs` (nil = every item, also archived and
    /// trashed) in one transaction. Returns the IDs that really changed.
    @discardableResult
    private func changeOverviews(
        itemIDs: [String]?, _ change: @escaping @Sendable (inout ItemOverview) -> Void
    ) async throws -> [String] {
        let keys = try await itemKeys(ids: itemIDs)
        return try await database.writer.write { db in
            var changed: [String] = []
            for (id, key) in keys {
                guard var record = try ItemRecord.fetchOne(db, key: id) else { continue }
                // One that can't be read stays as it is.
                guard let old = try? Self.overview(record, key: key) else { continue }
                var new = old
                change(&new)
                guard new != old else { continue }
                record.encOverview = try EncryptedBlob.seal(new, key: key, aad: "overview:\(id)")
                record.contentVersion += 1
                Self.markChanged(&record)
                try record.update(db)
                if new.iconAttachmentID != old.iconAttachmentID {
                    let details = try Self.details(record, key: key)
                    try AttachmentStore.setInUse(
                        db, details.attachmentIDs(with: new), previously: details.attachmentIDs(with: old), itemID: id)
                }
                changed.append(id)
            }
            return changed
        }
    }

    // MARK: Changes to several items
    //
    // Each call is one transaction, skips items already in the wanted state, and
    // returns the IDs it changed (what an Undo has to revert).

    @discardableResult
    public func setArchived(_ archived: Bool, itemIDs: [String]) async throws -> [String] {
        try await changeOverviews(itemIDs: itemIDs) { $0.isArchived = archived }
    }

    @discardableResult
    public func setFavorite(_ favorite: Bool, itemIDs: [String]) async throws -> [String] {
        try await changeOverviews(itemIDs: itemIDs) { $0.isFavorite = favorite }
    }

    @discardableResult
    public func addTag(_ tag: String, itemIDs: [String]) async throws -> [String] {
        let tag = TagPath.normalized(tag)
        guard !tag.isEmpty else { return [] }
        return try await changeOverviews(itemIDs: itemIDs) {
            if !$0.tags.contains(tag) { $0.tags.append(tag) }
        }
    }

    /// Removes exactly this tag, not the ones nested under it.
    @discardableResult
    public func removeTag(_ tag: String, itemIDs: [String]) async throws -> [String] {
        try await changeOverviews(itemIDs: itemIDs) { $0.tags.removeAll { $0 == tag } }
    }

    /// Renames a tag and those nested under it on every item, archived and trashed
    /// ones too. Renaming to an existing tag merges the two.
    @discardableResult
    public func renameTag(_ tag: String, to newName: String) async throws -> [String] {
        let newName = TagPath.normalized(newName)
        guard !newName.isEmpty else { return [] }
        return try await changeOverviews(itemIDs: nil) { $0.tags = TagPath.renaming(tag, to: newName, in: $0.tags) }
    }

    /// Removes a tag and those nested under it from every item. The items stay.
    @discardableResult
    public func deleteTag(_ tag: String) async throws -> [String] {
        try await changeOverviews(itemIDs: nil) { $0.tags.removeAll { TagPath.contains(tag, $0) } }
    }

    @discardableResult
    public func moveToTrash(itemIDs: [String]) async throws -> [String] {
        try await setTrashed(Date(), itemIDs: itemIDs)
    }

    @discardableResult
    public func restoreFromTrash(itemIDs: [String]) async throws -> [String] {
        try await setTrashed(nil, itemIDs: itemIDs)
    }

    public func moveToTrash(itemID: String) async throws { try await moveToTrash(itemIDs: [itemID]) }
    public func restoreFromTrash(itemID: String) async throws { try await restoreFromTrash(itemIDs: [itemID]) }

    private func setTrashed(_ date: Date?, itemIDs: [String]) async throws -> [String] {
        try await database.writer.write { db in
            var changed: [String] = []
            // Trashing twice must not restart the 30 days.
            for var record in try ItemRecord.fetchAll(db, keys: itemIDs) where (record.trashedAt == nil) != (date == nil) {
                record.trashedAt = date
                Self.markChanged(&record)
                try record.update(db)
                changed.append(record.id)
            }
            return changed
        }
    }

    /// Moves items (and their history/attachments) to another vault by re-wrapping
    /// their keys under the destination vault key. Only items in the same vault can be
    /// linked, so other links go; moving straight back brings them back.
    @discardableResult
    public func move(itemIDs: [String], toVault vaultID: String) async throws -> [String] {
        let keys = try await itemKeys(ids: itemIDs)
        guard let destination = try await database.writer.read({ db in
            try VaultRecord.fetchOne(db, key: vaultID)
        }) else { throw CryptoError.decryptionFailed }
        let vaultKey = try await keyStore.vaultKey(vaultID: vaultID, encVaultKey: destination.encVaultKey)
        return try await database.writer.write { db in
            var changed: [String] = []
            let linkable = try Self.itemIDs(db, inVault: vaultID).union(keys.keys)
            for (id, key) in keys {
                guard var record = try ItemRecord.fetchOne(db, key: id), record.vaultId != vaultID else { continue }
                record.vaultId = vaultID
                if let details = try? Self.details(record, key: key) {
                    let moved = try Self.relinked(details, of: record, key: key, linkable: linkable, db)
                    if moved != details {
                        try Self.versionRecord(record).insert(db)
                        record.encDetails = try EncryptedBlob.seal(moved, key: key, aad: "details:\(id)")
                    }
                }
                record.contentVersion += 1
                record.encItemKey = try EncryptedBlob.wrapKey(key, under: vaultKey, aad: "item:\(id)")
                Self.markChanged(&record)
                try record.update(db)
                changed.append(id)
            }
            return changed
        }
    }

    private static func itemIDs(_ db: Database, inVault vaultID: String) throws -> Set<String> {
        try Set(String.fetchAll(db, sql: "SELECT id FROM item WHERE vaultId = ?", arguments: [vaultID]))
    }

    /// `details` with the links that work in the new vault, including those the previous
    /// move took out if nothing changed since.
    private static func relinked(
        _ details: ItemDetails, of record: ItemRecord, key: SymmetricKey, linkable: Set<String>, _ db: Database
    ) throws -> ItemDetails {
        var kept = details
        kept.keepLinks(to: linkable)
        let last = try ItemVersionRecord.filter(Column("itemId") == record.id).order(Column("id").desc).fetchOne(db)
        guard let last, last.versionNumber == record.contentVersion - 1,
              last.encOverview == record.encOverview, // a move leaves it alone, an edit seals it again
              var before = try? EncryptedBlob.open(ItemDetails.self, from: last.encDetails, key: key, aad: "details:\(record.id)")
        else { return kept }
        var (plainBefore, plainNow) = (before, details)
        plainBefore.keepLinks(to: [])
        plainNow.keepLinks(to: [])
        before.keepLinks(to: linkable)
        return plainBefore == plainNow && before.links.count > kept.links.count ? before : kept
    }

    public func move(itemID: String, toVault vaultID: String) async throws {
        try await move(itemIDs: [itemID], toVault: vaultID)
    }

    // MARK: Read

    public func item(id: String) async throws -> VaultItem? {
        guard let record = try await database.writer.read({ try ItemRecord.fetchOne($0, key: id) }) else { return nil }
        return try Self.item(record, key: try await itemKey(id: id))
    }

    /// Items with changes iCloud doesn't have yet. Works while locked.
    public func pendingItemIDs() async throws -> Set<String> {
        try await database.writer.read { try Set(String.fetchAll($0, sql: "SELECT id FROM item WHERE syncState = 'pending'")) }
    }

    /// What could be read, and the items that couldn't (their ID and their vault's):
    /// damaged ones, or ones from a newer version. They are left as they are.
    public struct Readable<Value: Sendable>: Sendable {
        public var values: [Value]
        public var unreadable: [String: String]
    }

    private func readAll<Value>(_ open: (ItemRecord, SymmetricKey) throws -> Value) async throws -> Readable<Value> {
        let records = try await openRecords()
        var result = Readable<Value>(values: [], unreadable: Dictionary(uniqueKeysWithValues: records.unreadable.map { ($0.id, $0.vaultId) }))
        result.values.reserveCapacity(records.opened.count)
        for (record, key) in records.opened {
            do {
                result.values.append(try open(record, key))
            } catch {
                result.unreadable[record.id] = record.vaultId
            }
        }
        if !result.unreadable.isEmpty {
            Self.log.error("couldn't read items \(result.unreadable.keys.joined(separator: ", "), privacy: .public)")
        }
        return result
    }

    /// Decrypts all overviews (the unlock-time cache). Throws only when locked or when
    /// nothing opens.
    public func readSummaries() async throws -> Readable<ItemSummary> {
        try await readAll { record, key in
            ItemSummary(
                id: record.id, vaultID: record.vaultId, overview: try Self.overview(record, key: key),
                createdAt: record.createdAt, updatedAt: record.updatedAt, trashedAt: record.trashedAt)
        }
    }

    /// Fully decrypts every item (overview + details). Used by Watchtower and
    /// export; run off the main thread.
    public func readItems() async throws -> Readable<VaultItem> {
        try await readAll(Self.item)
    }

    /// `readSummaries` and `readItems` for callers that don't tell the user about gaps.
    public func allSummaries() async throws -> [ItemSummary] { try await readSummaries().values }
    public func allItems() async throws -> [VaultItem] { try await readItems().values }

    // MARK: Permanent deletion

    public func deletePermanently(itemID: String) async throws {
        try await deletePermanently(itemIDs: [itemID])
    }

    public func deletePermanently(itemIDs: [String]) async throws {
        try await database.delete { try AppDatabase.deleteItems($0, ids: itemIDs) }
    }

    public func emptyTrash() async throws {
        try await database.delete { db in
            try AppDatabase.deleteItems(db, ids: String.fetchAll(db, sql: "SELECT id FROM item WHERE trashedAt IS NOT NULL"))
        }
    }

    /// Permanently removes items trashed more than `days` days ago.
    public func purgeTrash(olderThanDays days: Int = 30) async throws {
        try await database.purgeTrash(olderThanDays: days)
    }

    /// The items that were deleted here, themselves or with their vault, and are back
    /// because another device had changed or added them. Each is returned once: to tell
    /// the user, for whom the vault may have been locked until now.
    public func takeReturnedItems() async throws -> Set<String> { try await database.takeReturnedItems() }

    #if DEBUG
    /// For the test app, which has no iCloud.
    public func pretendReturned(_ itemIDs: [String]) async throws {
        guard TestMode.isOn else { return }
        try await database.writer.write { db in
            for id in itemIDs { try AppDatabase.noteReturned(db, itemID: id) }
        }
    }
    #endif

    // MARK: History

    public struct DecryptedVersion: Sendable, Identifiable {
        public let id: Int64
        public let versionNumber: Int
        public let overview: ItemOverview
        public let details: ItemDetails
        public let editedAt: Date
    }

    public func versions(itemID: String) async throws -> [DecryptedVersion] {
        guard let key = try await itemKeys(ids: [itemID])[itemID] else { return [] }
        let rows = try await database.writer.read { db in
            try ItemVersionRecord
                .filter(Column("itemId") == itemID)
                .order(Column("versionNumber").desc)
                .fetchAll(db)
        }
        return rows.compactMap { row in
            // One damaged version doesn't hide the others.
            guard let id = row.id,
                  let overview = try? EncryptedBlob.open(ItemOverview.self, from: row.encOverview, key: key, aad: "overview:\(itemID)"),
                  let details = try? EncryptedBlob.open(ItemDetails.self, from: row.encDetails, key: key, aad: "details:\(itemID)")
            else { return nil }
            return DecryptedVersion(id: id, versionNumber: row.versionNumber, overview: overview, details: details, editedAt: row.editedAt)
        }
    }

    /// Restores a historical version by saving it as a new edit. Where the item is
    /// (favorite, archive, trash) and its ignored alerts stay as they are, and so does
    /// the password history, which gains the password being replaced.
    public func restoreVersion(_ version: DecryptedVersion, itemID: String) async throws {
        guard let current = try await item(id: itemID) else { return }
        var item = current
        item.overview = version.overview
        item.overview.isFavorite = current.overview.isFavorite
        item.overview.isArchived = current.overview.isArchived
        item.overview.watchtowerExclusions = current.overview.watchtowerExclusions
        if let icon = version.overview.iconAttachmentID,
           try await database.writer.read({ try !AttachmentRecord.exists($0, key: icon) }) {
            item.overview.iconAttachmentID = current.overview.iconAttachmentID // its picture is gone
        }
        item.details = version.details
        item.details.keepPasswordHistory(of: current.details)
        try await update(item)
    }
}

extension ItemDetails {
    /// The items this one links to.
    var links: [String] {
        sections.flatMap(\.fields).compactMap { $0.kind == .linkedItem ? ($0.value.isEmpty ? nil : $0.value) : $0.linkedItemID }
    }

    /// Removes links to other items. A "sign in with" field keeps the provider's name.
    mutating func keepLinks(to ids: Set<String>) {
        removeFields { $0.kind == .linkedItem && !$0.value.isEmpty && !ids.contains($0.value) }
        for s in sections.indices {
            for f in sections[s].fields.indices {
                if let id = sections[s].fields[f].linkedItemID, !ids.contains(id) { sections[s].fields[f].linkedItemID = nil }
            }
        }
    }

    mutating func replaceFileValues(_ value: (ItemField) -> String) {
        for s in sections.indices {
            for f in sections[s].fields.indices where sections[s].fields[f].kind == .file {
                sections[s].fields[f].value = value(sections[s].fields[f])
            }
        }
    }
}
