import Foundation
import CryptoKit
import GRDB
import ZIPFoundation

/// Stores a decoded import. Everything is encrypted first and then added in a
/// single transaction, so a cancelled, failed or interrupted import adds nothing.
public struct ImportWriter: Sendable {
    let vaults: VaultRepository
    let attachmentsDirectory: URL
    /// Encrypted files wait here until the transaction.
    let stagingDirectory: URL

    public init(vaults: VaultRepository, attachments: AttachmentStore) {
        self.vaults = vaults
        attachmentsDirectory = attachments.directory
        stagingDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("import-\(UUID().uuidString)", isDirectory: true)
    }

    public enum Destination: Sendable, Hashable {
        /// Creates the vaults that are in the file.
        case vaultsFromFile
        case newVault(name: String)
        case vault(id: String)
    }

    public struct Result: Sendable {
        public struct Vault: Sendable, Identifiable {
            public var id: String
            public var attributes: VaultAttributes
            public var itemCount: Int
            public var isNew: Bool
        }
        public var vaults: [Vault] = []
        public var fileCount = 0
        public var issues: [ImportIssue] = []
        public var itemCount: Int { vaults.reduce(0) { $0 + $1.itemCount } }
    }

    private struct Target {
        var id: String
        var key: SymmetricKey
        var newRecord: VaultRecord?
    }

    private struct Rows: Sendable {
        var vaults: [VaultRecord] = []
        var items: [ItemRecord] = []
        var attachments: [AttachmentRecord] = []
    }

    /// `progress` gets the share done, 0 to 1.
    public func write(_ batch: ImportBatch, to destination: Destination, progress: @Sendable (Double) -> Void = { _ in }) async throws -> Result {
        guard let masterKey = await vaults.keyStore.masterKey else { throw ImportError.locked }
        let batch = Self.arranged(batch, for: destination)
        var result = Result(issues: batch.issues)
        var rows = Rows()
        try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stagingDirectory) }

        // Item IDs are only unique within a vault, so look there first.
        let newIDs = batch.vaults.map { Dictionary($0.items.map { ($0.id, UUID().uuidString) }, uniquingKeysWith: { first, _ in first }) }
        let anyNewID = newIDs.reduce(into: [:]) { $0.merge($1) { first, _ in first } }
        var usedIDs: Set<String> = []

        var names = Set(try await vaults.allVaults().map { $0.attributes.name.lowercased() })
        let total = max(batch.itemCount, 1)
        let now = Date()
        var done = 0
        var archives: [URL: Archive] = [:]

        for (index, vault) in batch.vaults.enumerated() {
            if vault.items.isEmpty {
                if destination == .vaultsFromFile {
                    result.issues.append(ImportIssue(.skipped, item: vault.name, reason: "This vault is empty, so it wasn’t created."))
                }
                continue
            }
            var attributes = vault.attributes
            let target: Target
            if case .vault(let id) = destination {
                (target, attributes) = try await existingVault(id)
            } else {
                attributes.name = Self.uniqueName(attributes.name, taken: &names)
                target = try Self.newVault(attributes, masterKey: masterKey)
            }
            if let record = target.newRecord { rows.vaults.append(record) }

            for source in vault.items {
                try Task.checkCancellation()
                var item = source
                // A damaged file can repeat an ID.
                let mapped = newIDs[index][source.id] ?? UUID().uuidString
                let newID = usedIDs.insert(mapped).inserted ? mapped : UUID().uuidString
                item.id = newID
                let itemKey = EncryptedBlob.generateKey()

                let title = item.overview.title
                for s in item.details.sections.indices {
                    item.details.sections[s].fields = try item.details.sections[s].fields.compactMap { field in
                        var field = field
                        switch field.kind {
                        case .linkedItem where !field.value.isEmpty:
                            guard let target = newIDs[index][field.value] ?? anyNewID[field.value] else {
                                result.issues.append(ImportIssue(.incomplete, item: title, reason: "The link “\(field.label)” was left out: it leads to an item that isn’t in this file."))
                                return nil
                            }
                            field.value = target
                        case .file:
                            // Never keep an ID from the file: it isn't one of our attachments.
                            field.value = ""
                            guard let file = vault.files[source.id]?[field.id] else { break }
                            guard let data = try Self.read(file, archives: &archives) else {
                                result.issues.append(ImportIssue(.incomplete, item: title, reason: "“\(file.name)” is damaged and couldn’t be read."))
                                return nil
                            }
                            let record = try stage(data, name: file.name, itemID: newID, itemKey: itemKey)
                            rows.attachments.append(record)
                            field.value = record.id
                        case .signInWith where field.linkedItemID != nil:
                            // The provider's name stays, also if its login isn't in this file.
                            field.linkedItemID = field.linkedItemID.flatMap { newIDs[index][$0] ?? anyNewID[$0] }
                        default: break
                        }
                        return field
                    }
                }
                item.overview.iconAttachmentID = nil
                if let icon = vault.icons[source.id] {
                    if let data = try Self.read(icon, archives: &archives) {
                        let record = try stage(data, name: icon.name, itemID: newID, itemKey: itemKey)
                        rows.attachments.append(record)
                        item.overview.iconAttachmentID = record.id
                    } else {
                        result.issues.append(ImportIssue(.incomplete, item: title, reason: "Its custom icon is damaged and couldn’t be read."))
                    }
                }
                item.applyAutofillRules() // as ItemRepository does on every save
                item.createdAt = StoredDate.checked(item.createdAt) ?? now
                item.updatedAt = StoredDate.checked(item.updatedAt) ?? now
                item.trashedAt = item.trashedAt.map { StoredDate.checked($0) ?? now }
                for h in item.details.passwordHistory.indices {
                    item.details.passwordHistory[h].replacedAt = StoredDate.checked(item.details.passwordHistory[h].replacedAt) ?? now
                }

                rows.items.append(ItemRecord(
                    id: item.id,
                    vaultId: target.id,
                    encItemKey: try EncryptedBlob.wrapKey(itemKey, under: target.key, aad: "item:\(item.id)"),
                    encOverview: try EncryptedBlob.seal(item.overview, key: itemKey, aad: "overview:\(item.id)"),
                    encDetails: try EncryptedBlob.seal(item.details, key: itemKey, aad: "details:\(item.id)"),
                    contentVersion: 1,
                    createdAt: item.createdAt,
                    updatedAt: item.updatedAt,
                    trashedAt: item.trashedAt,
                    syncState: "pending",
                    ckSystemFields: nil
                ))
                done += 1
                if done * 100 / total > (done - 1) * 100 / total { progress(Double(done) / Double(total)) }
            }
            result.vaults.append(.init(id: target.id, attributes: attributes, itemCount: vault.items.count, isNew: target.newRecord != nil))
        }

        result.fileCount = rows.attachments.count
        try Task.checkCancellation()
        // Locked, or a different vault was restored meanwhile.
        guard await vaults.keyStore.masterKey == masterKey else { throw ImportError.locked }
        try await store(rows)
        return result
    }

    // MARK: Steps

    /// Puts everything in one vault unless the file's own vaults are wanted.
    private static func arranged(_ batch: ImportBatch, for destination: Destination) -> ImportBatch {
        let name: String
        switch destination {
        case .vaultsFromFile: return batch
        case .newVault(let newName): name = newName
        case .vault: name = "" // it has one
        }
        var batch = batch
        let attributes = VaultAttributes(name: name, symbolName: "tray.and.arrow.down.fill", colorToken: "purple")
        // Same items from different vaults can share an ID.
        var merged = ImportedVault(attributes: attributes)
        var taken: Set<String> = []
        for (index, vault) in batch.vaults.enumerated() {
            let ids = Dictionary(vault.items.map { ($0.id, taken.contains($0.id) ? "\(index)/\($0.id)" : $0.id) }, uniquingKeysWith: { first, _ in first })
            taken.formUnion(ids.keys)
            for var item in vault.items {
                item.id = ids[item.id] ?? item.id
                for s in item.details.sections.indices {
                    for f in item.details.sections[s].fields.indices {
                        let field = item.details.sections[s].fields[f]
                        if field.kind == .linkedItem { item.details.sections[s].fields[f].value = ids[field.value] ?? field.value }
                        item.details.sections[s].fields[f].linkedItemID = field.linkedItemID.map { ids[$0] ?? $0 }
                    }
                }
                merged.items.append(item)
            }
            for (id, files) in vault.files { merged.files[ids[id] ?? id] = files }
            for (id, icon) in vault.icons { merged.icons[ids[id] ?? id] = icon }
        }
        batch.vaults = [merged]
        return batch
    }

    static func uniqueName(_ name: String, taken: inout Set<String>) -> String {
        var candidate = name
        var number = 2
        while !taken.insert(candidate.lowercased()).inserted {
            candidate = "\(name) \(number)"
            number += 1
        }
        return candidate
    }

    private func existingVault(_ id: String) async throws -> (Target, VaultAttributes) {
        guard let record = try await vaults.vaultRecord(id: id) else { throw ImportError.vaultMissing }
        let key = try await vaults.keyStore.vaultKey(vaultID: id, encVaultKey: record.encVaultKey)
        return (Target(id: id, key: key), try EncryptedBlob.open(VaultAttributes.self, from: record.encAttributes, key: key, aad: "vaultAttrs:\(id)"))
    }

    private static func newVault(_ attributes: VaultAttributes, masterKey: SymmetricKey) throws -> Target {
        let id = UUID().uuidString, key = EncryptedBlob.generateKey(), now = Date()
        return Target(id: id, key: key, newRecord: VaultRecord(
            id: id,
            encVaultKey: try EncryptedBlob.wrapKey(key, under: masterKey, aad: "vault:\(id)"),
            encAttributes: try EncryptedBlob.seal(attributes, key: key, aad: "vaultAttrs:\(id)"),
            createdAt: now,
            syncState: "pending",
            updatedAt: now
        ))
    }

    /// nil when the file is damaged.
    private static func read(_ file: ImportedFile, archives: inout [URL: Archive]) throws -> Data? {
        let archive: Archive = try archives[file.archive] ?? Archive(url: file.archive, accessMode: .read)
        archives[file.archive] = archive
        guard let entry = archive[file.path] else { return nil }
        return try? OnePuxImporter.extract(entry, from: archive, limit: AttachmentStore.maxFileSize)
    }

    private func stage(_ data: Data, name: String, itemID: String, itemKey: SymmetricKey) throws -> AttachmentRecord {
        let id = UUID().uuidString
        try EncryptedBlob.seal(data, key: itemKey, aad: "attachfile:\(id)").write(to: stagingDirectory.appendingPathComponent(id))
        return AttachmentRecord(
            id: id,
            itemId: itemID,
            encMetadata: try EncryptedBlob.seal(AttachmentMetadata(filename: name, size: data.count), key: itemKey, aad: "attachmeta:\(id)"),
            fileSize: data.count,
            syncState: "pending"
        )
    }

    private func store(_ rows: Rows) async throws {
        let staging = stagingDirectory, final = attachmentsDirectory
        do {
            try await vaults.database.writer.write { db in
                for row in rows.vaults { try row.insert(db) }
                for row in rows.items { try row.insert(db) }
                for row in rows.attachments {
                    try row.insert(db)
                    try FileManager.default.moveItem(at: staging.appendingPathComponent(row.id), to: final.appendingPathComponent(row.id))
                }
            }
        } catch {
            for row in rows.attachments { try? FileManager.default.removeItem(at: final.appendingPathComponent(row.id)) }
            throw error
        }
    }
}
