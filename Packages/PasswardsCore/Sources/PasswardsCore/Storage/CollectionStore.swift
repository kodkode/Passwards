import Foundation
import GRDB

/// A named set of vaults.
public struct VaultCollection: Codable, Sendable, Identifiable, Equatable {
    public var id: String
    public var name: String
    public var symbolName: String
    public var colorToken: String
    public var vaultIDs: Set<String>
    /// Also covers vaults added after the collection was last saved.
    public var includesNewVaults: Bool
    /// The vaults that existed when it was saved.
    var knownVaultIDs: Set<String> = []

    public init(
        id: String = UUID().uuidString, name: String, symbolName: String = "square.stack.fill",
        colorToken: String = "blue", vaultIDs: Set<String> = [], includesNewVaults: Bool = false
    ) {
        self.id = id
        self.name = name
        self.symbolName = symbolName
        self.colorToken = colorToken
        self.vaultIDs = vaultIDs
        self.includesNewVaults = includesNewVaults
    }

    public func contains(vaultID: String) -> Bool {
        vaultIDs.contains(vaultID) || (includesNewVaults && !knownVaultIDs.contains(vaultID))
    }
}

/// The user's collections, in display order. Kept on this device, because syncing them
/// would need a new CloudKit record type; an encrypted backup does carry them.
public struct CollectionStore: Sendable {
    static let key = "collections"
    let value: SealedValue<[VaultCollection]>

    public init(database: AppDatabase, keyStore: KeyStore) {
        value = SealedValue(database: database, keyStore: keyStore, name: Self.key, purpose: "collections")
    }

    public func all() async throws -> [VaultCollection] {
        guard var all = try await value.load() else { return [] }
        let vaults = try await value.database.writer.read { try Set(String.fetchAll($0, sql: "SELECT id FROM vault")) }
        for i in all.indices { all[i].vaultIDs.formIntersection(vaults) } // leaves out deleted vaults
        return all
    }

    /// Adds a collection, or replaces the one with the same ID in place. `shownVaultIDs`
    /// are the vaults the user could choose from: one that arrived since counts as new.
    public func save(_ collection: VaultCollection, shownVaultIDs: Set<String>? = nil) async throws {
        try await value.update(from: []) { db, all in
            var collection = collection
            let vaults = try Set(String.fetchAll(db, sql: "SELECT id FROM vault"))
            collection.knownVaultIDs = shownVaultIDs.map(vaults.intersection) ?? vaults
            collection.vaultIDs.formIntersection(vaults)
            if let index = all.firstIndex(where: { $0.id == collection.id }) {
                all[index] = collection
            } else {
                all.append(collection)
            }
        }
    }

    public func delete(id: String) async throws {
        try await value.update(from: []) { _, all in all.removeAll { $0.id == id } }
    }
}
