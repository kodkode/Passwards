import Foundation

/// Where small device-only secrets are kept: the Keychain, or memory in tests.
public protocol BlobStore: Sendable {
    func save(_ data: Data, service: String, account: String) throws
    func load(service: String, account: String) -> Data?
    func delete(service: String, account: String)
}

public struct KeychainBlobs: BlobStore {
    public init() {}
    public func save(_ data: Data, service: String, account: String) throws {
        try KeychainStore.saveBlob(data, service: service, account: account)
    }
    public func load(service: String, account: String) -> Data? {
        KeychainStore.loadBlob(service: service, account: account)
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
    public func load(accountID: String) -> SecretKey? {
        blobs.load(service: KeychainStore.service, account: accountID)
            .flatMap { SecretKey(parsing: String(decoding: $0, as: UTF8.self)) }
    }
    public func delete(accountID: String) {
        blobs.delete(service: KeychainStore.service, account: accountID)
    }
}
