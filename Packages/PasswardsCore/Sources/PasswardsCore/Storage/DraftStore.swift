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
/// Device-only: never synced or backed up.
public struct DraftStore: Sendable {
    static let key = "editorDraft"
    let value: SealedValue<EditorDraft>

    public init(database: AppDatabase, keyStore: KeyStore) {
        value = SealedValue(database: database, keyStore: keyStore, name: Self.key, purpose: "draft")
    }

    public func save(_ draft: EditorDraft) async throws { try await value.save(draft) }
    public func load() async throws -> EditorDraft? { try await value.load() }
    public func clear() async throws { try await value.clear() }
}
