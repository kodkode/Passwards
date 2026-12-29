import Foundation

/// Where small device-only secrets are kept: the Keychain, or memory in tests.
public protocol BlobStore: Sendable {
    func save(_ data: Data, service: String, account: String) throws
    /// nil only if there is no such entry. Throws if that can't be told, for example while
    /// the device is locked.
    func load(service: String, account: String) throws -> Data?
    func delete(service: String, account: String)
}

public struct KeychainBlobs: BlobStore {
    public init() {}
    public func save(_ data: Data, service: String, account: String) throws {
        try KeychainStore.saveBlob(data, service: service, account: account)
    }
    public func load(service: String, account: String) throws -> Data? {
        try KeychainStore.readBlob(service: service, account: account)
    }
    public func delete(service: String, account: String) {
        KeychainStore.deleteBlob(service: service, account: account)
    }
}

/// The Secret Keys on this device, the same entries as in `KeychainStore`.
public struct SecretKeys: Sendable {
    let blobs: any BlobStore

    public init(blobs: any BlobStore = KeychainBlobs()) {
        self.blobs = blobs
    }

    public func save(_ key: SecretKey, accountID: String) throws {
        try blobs.save(Data(key.formatted.utf8), service: KeychainStore.service, account: accountID)
    }
    /// nil also if it can't be read. Never take that for a missing one where something is
    /// overwritten or deleted; see `entry`.
    public func load(accountID: String) -> SecretKey? {
        (try? entry(accountID: accountID)).flatMap(Self.key)
    }

    /// What is stored, even if it isn't a valid Secret Key; nil only if there is nothing.
    public func entry(accountID: String) throws -> Data? {
        try blobs.load(service: KeychainStore.service, account: accountID)
    }
    /// Puts back what `entry` returned earlier. Returns whether it is there again, and
    /// throws if that can't be told. Only looking tells, not whether the change failed.
    public func reset(to entry: Data?, accountID: String) throws -> Bool {
        if let entry {
            try? blobs.save(entry, service: KeychainStore.service, account: accountID)
        } else {
            delete(accountID: accountID)
        }
        return try self.entry(accountID: accountID) == entry
    }
    public static func key(in entry: Data) -> SecretKey? {
        SecretKey(parsing: String(decoding: entry, as: UTF8.self))
    }
    public func delete(accountID: String) {
        blobs.delete(service: KeychainStore.service, account: accountID)
    }
}
