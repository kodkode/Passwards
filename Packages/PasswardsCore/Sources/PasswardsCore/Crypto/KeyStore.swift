import Foundation
import CryptoKit
import os

/// Holds decrypted keys while the vault is unlocked. `lock()` drops everything.
///
/// Key zeroization in Swift is best-effort: CryptoKit's SymmetricKey buffers
/// are freed but the runtime gives no hard guarantee about copies. This matches
/// the threat model of every Swift password manager.
public actor KeyStore {
    private static let log = Logger(subsystem: "com.michael.passwards", category: "keystore")

    public private(set) var masterKey: SymmetricKey?
    private var vaultKeys: [String: SymmetricKey] = [:]

    public init() {}

    public var isUnlocked: Bool { masterKey != nil }

    public func setMasterKey(_ key: SymmetricKey) {
        masterKey = key
    }

    public func cacheVaultKey(_ key: SymmetricKey, vaultID: String) {
        vaultKeys[vaultID] = key
    }

    func forgetVaultKey(vaultID: String) {
        vaultKeys[vaultID] = nil
    }

    /// Unwraps and caches a vault key from its stored wrapped form.
    public func vaultKey(vaultID: String, encVaultKey: Data) throws -> SymmetricKey {
        if let cached = vaultKeys[vaultID] { return cached }
        guard let masterKey else { throw CryptoError.decryptionFailed }
        let key = try EncryptedBlob.unwrapKey(encVaultKey, under: masterKey, aad: "vault:\(vaultID)")
        vaultKeys[vaultID] = key
        return key
    }

    /// Unwraps an item key under its vault key (not cached; transient use).
    public func itemKey(itemID: String, encItemKey: Data, vaultID: String, encVaultKey: Data) throws -> SymmetricKey {
        let vKey = try vaultKey(vaultID: vaultID, encVaultKey: encVaultKey)
        return try EncryptedBlob.unwrapKey(encItemKey, under: vKey, aad: "item:\(itemID)")
    }

    /// IDs of vaults whose key wasn't wrapped by this account's master key, i.e.
    /// vaults another account synced into the same iCloud zone. Callers skip them
    /// so one foreign vault can't stop the user's own items from loading. Throws
    /// when locked, or when NO vault opens (that means the key itself is wrong).
    func foreignVaultIDs(in records: [VaultRecord]) throws -> Set<String> {
        guard masterKey != nil else { throw CryptoError.decryptionFailed }
        let foreign = records.filter { (try? vaultKey(vaultID: $0.id, encVaultKey: $0.encVaultKey)) == nil }
        if !foreign.isEmpty {
            guard foreign.count < records.count else { throw CryptoError.decryptionFailed }
            Self.log.error("skipping \(foreign.count) vault(s) this account can't decrypt")
        }
        return Set(foreign.map(\.id))
    }

    public func lock() {
        masterKey = nil
        vaultKeys.removeAll()
    }
}
