import Foundation
import CryptoKit
import GRDB
import ImageIO
import UniformTypeIdentifiers

public struct AttachmentMetadata: Codable, Sendable, Equatable {
    public var filename: String
    public var size: Int

    public init(filename: String, size: Int) {
        self.filename = filename
        self.size = size
    }
}

/// Encrypted file attachments: ciphertext files on disk keyed by attachment ID,
/// metadata sealed in the database, both under the owning item's key.
public struct AttachmentStore: Sendable {
    public static let maxFileSize = 25 * 1024 * 1024

    let database: AppDatabase
    let keyStore: KeyStore
    public let directory: URL

    public init(database: AppDatabase, keyStore: KeyStore, directory: URL? = nil) throws {
        self.database = database
        self.keyStore = keyStore
        self.directory = directory ?? database.attachmentsDirectory
        try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    public enum AttachmentError: Error {
        case fileTooLarge
        case notFound
        case notAnImage
    }

    private func itemKey(itemID: String) async throws -> SymmetricKey {
        guard let itemRecord = try await database.writer.read({ db in
            try ItemRecord.fetchOne(db, key: itemID)
        }), let vaultRecord = try await database.writer.read({ db in
            try VaultRecord.fetchOne(db, key: itemRecord.vaultId)
        }) else { throw CryptoError.decryptionFailed }
        return try await keyStore.itemKey(
            itemID: itemID,
            encItemKey: itemRecord.encItemKey,
            vaultID: itemRecord.vaultId,
            encVaultKey: vaultRecord.encVaultKey
        )
    }

    /// Encrypts and stores file data; returns the attachment ID to put in a `.file`
    /// field (or `iconAttachmentID`). Save the item afterwards: until then the file
    /// isn't uploaded, and if that never happens it is removed at a later launch.
    @discardableResult
    public func add(data: Data, filename: String, itemID: String) async throws -> String {
        let key = try await itemKey(itemID: itemID)
        // In the transaction, or a restore could take the file for one of the replaced vault.
        return try await database.writer.write { [directory] db in
            let record = try Self.write(
                data, filename: filename, id: UUID().uuidString, itemID: itemID, key: key,
                syncState: AttachmentRecord.added, directory: directory)
            try record.insert(db)
            return record.id
        }
    }

    /// Writes the ciphertext file and returns the row to insert for it.
    static func write(
        _ data: Data, filename: String, id: String, itemID: String, key: SymmetricKey, syncState: String, directory: URL
    ) throws -> AttachmentRecord {
        guard data.count <= maxFileSize else { throw AttachmentError.fileTooLarge }
        let metadata = AttachmentMetadata(filename: filename, size: data.count)
        let record = AttachmentRecord(
            id: id,
            itemId: itemID,
            encMetadata: try EncryptedBlob.seal(metadata, key: key, aad: "attachmeta:\(id)"),
            fileSize: data.count,
            syncState: syncState
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try EncryptedBlob.seal(data, key: key, aad: "attachfile:\(id)")
            .write(to: directory.appendingPathComponent(id), options: .atomic)
        return record
    }

    public func metadata(attachmentID: String) async throws -> AttachmentMetadata {
        guard let record = try await database.writer.read({ db in
            try AttachmentRecord.fetchOne(db, key: attachmentID)
        }) else { throw AttachmentError.notFound }
        let key = try await itemKey(itemID: record.itemId)
        return try EncryptedBlob.open(AttachmentMetadata.self, from: record.encMetadata, key: key, aad: "attachmeta:\(attachmentID)")
    }

    public func decrypt(attachmentID: String) async throws -> Data {
        guard let record = try await database.writer.read({ db in
            try AttachmentRecord.fetchOne(db, key: attachmentID)
        }) else { throw AttachmentError.notFound }
        let key = try await itemKey(itemID: record.itemId)
        let ciphertext = try Data(contentsOf: fileURL(attachmentID))
        return try EncryptedBlob.open(ciphertext, key: key, aad: "attachfile:\(attachmentID)")
    }

    public func fileURL(_ attachmentID: String) -> URL {
        directory.appendingPathComponent(attachmentID)
    }

    // MARK: Item icons

    static let iconPixels = 256

    /// Stores an image the user picked as an item's icon, scaled down and without its
    /// metadata (a photo can carry a location). Put the returned ID in the overview's
    /// `iconAttachmentID` and save the item.
    public func addIcon(imageData: Data, itemID: String) async throws -> String {
        try await add(data: Self.iconPNG(from: imageData), filename: "icon.png", itemID: itemID)
    }

    /// PNG data of an item's own icon, nil if it has none or the image isn't here yet.
    public func icon(for overview: ItemOverview) async -> Data? {
        guard let id = overview.iconAttachmentID else { return nil }
        return try? await decrypt(attachmentID: id)
    }

    static func iconPNG(from data: Data) throws -> Data {
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: iconPixels,
        ] as CFDictionary
        let output = NSMutableData()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options),
              let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
        else { throw AttachmentError.notAnImage }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw AttachmentError.notAnImage }
        return output as Data
    }

    // MARK: Removing files nothing needs

    /// Called with every save: what the item referred to before and refers to now.
    /// Files it started to use are uploaded; files it stopped using leave iCloud, and
    /// stay on this Mac until `removeDropped` finds that nothing can bring them back.
    static func setInUse(_ db: Database, _ used: Set<String>, previously: Set<String>, itemID: String) throws {
        for var row in try AttachmentRecord.filter(Column("itemId") == itemID).fetchAll(db) {
            if used.contains(row.id), [AttachmentRecord.added, AttachmentRecord.dropped].contains(row.syncState) {
                row.syncState = "pending"
                try db.execute(sql: "DELETE FROM tombstone WHERE recordName = ?", arguments: ["attach-\(row.id)"])
            } else if previously.contains(row.id), !used.contains(row.id), row.syncState != AttachmentRecord.dropped {
                row.syncState = AttachmentRecord.dropped
                try AppDatabase.addTombstones(db, ["attach-\(row.id)"])
            } else {
                continue
            }
            try row.update(db)
        }
    }

    /// Settles attachments an item stopped using, here or on another device: kept if
    /// an older version or the unsaved edit needs them, uploaded again if the item
    /// does (its edit won over the other device's), deleted otherwise. Needs the
    /// vault unlocked. Returns whether sync has something to send.
    public func removeDropped() async throws -> Bool {
        let itemIDs = try await database.writer.read { db in
            try String.fetchAll(db, sql: "SELECT DISTINCT itemId FROM attachment WHERE syncState = ?", arguments: [AttachmentRecord.dropped])
        }
        guard !itemIDs.isEmpty else { return false }
        var keys: [String: SymmetricKey] = [:]
        for id in itemIDs { keys[id] = try? await itemKey(itemID: id) }
        let drafts = DraftStore(database: database, keyStore: keyStore).value
        let masterKey = try await drafts.masterKey()

        let (files, reuploads) = try await database.writer.write { [keys] db in
            let draft = try drafts.read(db, masterKey: masterKey)
            let drafted = [draft?.item, draft?.base].compactMap { $0 }
                .reduce(into: Set<String>()) { $0.formUnion($1.attachmentIDs) }
            var files: [String] = [], reuploads = false
            for (itemID, key) in keys {
                func used(_ encOverview: Data, _ encDetails: Data) throws -> Set<String> {
                    let overview = try EncryptedBlob.open(ItemOverview.self, from: encOverview, key: key, aad: "overview:\(itemID)")
                    let details = try EncryptedBlob.open(ItemDetails.self, from: encDetails, key: key, aad: "details:\(itemID)")
                    return details.attachmentIDs(with: overview)
                }
                let versions = try ItemVersionRecord.filter(Column("itemId") == itemID).fetchAll(db)
                // If anything can't be read, it may need the file: leave that item alone.
                guard let item = try ItemRecord.fetchOne(db, key: itemID),
                      let current = try? used(item.encOverview, item.encDetails),
                      let older = try? versions.reduce(into: drafted, { $0.formUnion(try used($1.encOverview, $1.encDetails)) })
                else { continue }
                let dropped = try AttachmentRecord
                    .filter(Column("itemId") == itemID && Column("syncState") == AttachmentRecord.dropped).fetchAll(db)
                for row in dropped {
                    if current.contains(row.id) {
                        reuploads = true
                    } else if !older.contains(row.id) {
                        try row.delete(db)
                        files.append(row.id)
                    }
                }
                try Self.setInUse(db, current, previously: [], itemID: itemID)
            }
            return (files, reuploads)
        }
        await database.removeFiles(files, in: directory)
        return reuploads
    }

    /// Removes ciphertext files without a row, e.g. after a crash, and attachments
    /// whose item was never saved. Files are written before their rows, so recent
    /// ones are left alone. Works while locked.
    public func collectGarbage(olderThan age: TimeInterval = 86_400) async throws {
        let cutoff = Date().addingTimeInterval(-age)
        let files = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
        let old = files.filter { file in
            guard UUID(uuidString: file.lastPathComponent) != nil,
                  let written = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            else { return false }
            return written < cutoff
        }
        let unused = try await database.writer.write { db in
            // An unsaved edit may refer to added files, and can't be read while locked.
            let hasDraft = try Bool.fetchOne(
                db, sql: "SELECT EXISTS (SELECT 1 FROM syncMeta WHERE key = ?)", arguments: [DraftStore.key]) ?? false
            return try old.filter { file in
                guard let row = try AttachmentRecord.fetchOne(db, key: file.lastPathComponent) else { return true }
                return try !hasDraft && row.syncState == AttachmentRecord.added && row.delete(db)
            }
        }
        await database.removeFiles(unused.map(\.lastPathComponent), in: directory)
    }
}
