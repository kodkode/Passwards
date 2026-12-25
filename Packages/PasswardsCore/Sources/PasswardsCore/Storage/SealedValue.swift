import CryptoKit
import Foundation
import GRDB

/// One small private value kept on this device only: sealed under the master key
/// (AAD `<purpose>:<accountID>`) in `syncMeta`, so it is readable only while
/// unlocked, never synced, and gone when the vault is erased or replaced by a
/// backup. Nothing is cached, so there is nothing to drop on lock.
struct SealedValue<Value: Codable & Sendable>: Sendable {
    let database: AppDatabase
    let keyStore: KeyStore
    /// The `syncMeta` key.
    let name: String
    let purpose: String

    func load() async throws -> Value? {
        guard try await database.syncMetaValue(key: name) != nil else { return nil }
        let key = try await masterKey()
        return try await database.writer.read { try read($0, masterKey: key) }
    }

    func save(_ value: Value) async throws {
        let key = try await masterKey()
        try await database.writer.write { try write($0, value, masterKey: key) }
    }

    /// Reads, changes and writes in one transaction, so concurrent updates all count.
    func update(from initial: Value, _ change: @escaping @Sendable (Database, inout Value) throws -> Void) async throws {
        let key = try await masterKey()
        try await database.writer.write { db in
            var value = try read(db, masterKey: key) ?? initial
            try change(db, &value)
            try write(db, value, masterKey: key)
        }
    }

    func clear() async throws {
        try await database.removeSyncMetaValues(keys: [name])
    }

    func masterKey() async throws -> SymmetricKey {
        guard let key = await keyStore.masterKey else { throw CryptoError.decryptionFailed }
        return key
    }

    func read(_ db: Database, masterKey: SymmetricKey) throws -> Value? {
        guard let blob = try Data.fetchOne(db, sql: "SELECT value FROM syncMeta WHERE key = ?", arguments: [name]) else {
            return nil
        }
        return try EncryptedBlob.open(Value.self, from: blob, key: masterKey, aad: aad(db))
    }

    private func write(_ db: Database, _ value: Value, masterKey: SymmetricKey) throws {
        try AppDatabase.setSyncMetaValue(db, EncryptedBlob.seal(value, key: masterKey, aad: aad(db)), key: name)
    }

    private func aad(_ db: Database) throws -> String {
        guard let id = try AccountRecord.fetchOne(db)?.id else { throw CryptoError.decryptionFailed }
        return "\(purpose):\(id)"
    }
}
