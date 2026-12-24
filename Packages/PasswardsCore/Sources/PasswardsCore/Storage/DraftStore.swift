import Foundation

/// An unsaved edit: the item as typed so far and, for an existing item, the version
/// the edit started from (nil for a new item).
public struct EditorDraft: Codable, Sendable, Equatable {
    public var item: VaultItem
    public var base: VaultItem?

    public init(item: VaultItem, base: VaultItem?) {
        self.item = item
        self.base = base
    }
}

/// Keeps the one in-progress edit on disk so a lock, quit, or crash can't lose it.
/// Sealed under the master key (AAD `draft:<accountID>`), so it's readable only
/// while unlocked. Lives in `syncMeta`: device-only, never synced or backed up.
public struct DraftStore: Sendable {
    static let key = "editorDraft"
    let database: AppDatabase
    let keyStore: KeyStore

    public init(database: AppDatabase, keyStore: KeyStore) {
        self.database = database
        self.keyStore = keyStore
    }

    private func aad() async throws -> String {
        guard let id = try await database.writer.read({ try AccountRecord.fetchOne($0)?.id }) else {
            throw CryptoError.decryptionFailed
        }
        return "draft:\(id)"
    }

    public func save(_ draft: EditorDraft) async throws {
        guard let key = await keyStore.masterKey else { throw CryptoError.decryptionFailed }
        try await database.setSyncMetaValue(EncryptedBlob.seal(draft, key: key, aad: aad()), key: Self.key)
    }

    public func load() async throws -> EditorDraft? {
        guard let blob = try await database.syncMetaValue(key: Self.key) else { return nil }
        guard let key = await keyStore.masterKey else { throw CryptoError.decryptionFailed }
        return try await EncryptedBlob.open(EditorDraft.self, from: blob, key: key, aad: aad())
    }

    public func clear() async throws {
        try await database.removeSyncMetaValues(keys: [Self.key])
    }
}
