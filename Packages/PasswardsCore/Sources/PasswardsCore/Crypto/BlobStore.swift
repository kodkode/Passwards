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
