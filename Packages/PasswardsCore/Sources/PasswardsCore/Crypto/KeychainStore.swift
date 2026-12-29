import Foundation
import Security

/// Keychain persistence for the Secret Key. Device-only, never synchronized.
public enum KeychainStore {
    static let service = "com.michael.passwards.secret-key"

    public static func saveSecretKey(_ key: SecretKey, accountID: String) throws {
        let data = Data(key.formatted.utf8)
        if TestMode.isOn { return TestKeychain.save(data, service: service, account: accountID) }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountID,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrSynchronizable as String: false,
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let addQuery = query.merging(attributes) { _, new in new }
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw CryptoError.keychainError(addStatus) }
        } else {
            guard status == errSecSuccess else { throw CryptoError.keychainError(status) }
        }
    }

    public static func loadSecretKey(accountID: String) -> SecretKey? {
        if TestMode.isOn {
            return TestKeychain.load(service: service, account: accountID)
                .flatMap { SecretKey(parsing: String(decoding: $0, as: UTF8.self)) }
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountID,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let string = String(data: data, encoding: .utf8) else { return nil }
        return SecretKey(parsing: string)
    }

    public static func deleteSecretKey(accountID: String) {
        if TestMode.isOn { return TestKeychain.delete(service: service, account: accountID) }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountID,
        ]
        SecItemDelete(query as CFDictionary)
    }

    /// Every account's Secret Key, for when it isn't known which account was here.
    public static func deleteAllSecretKeys() { deleteAll(service: service) }

    public static func deleteAll(service: String) {
        if TestMode.isOn { return TestKeychain.deleteAll(service: service) }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        // The Mac's older keychain removes one item per call.
        for _ in 0..<100 where SecItemDelete(query as CFDictionary) != errSecSuccess { return }
    }

    // MARK: Generic blob storage (used for the biometric-wrapped master key)

    public static func saveBlob(_ data: Data, service: String, account: String) throws {
        if TestMode.isOn { return TestKeychain.save(data, service: service, account: account) }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrSynchronizable as String: false,
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let addStatus = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw CryptoError.keychainError(addStatus) }
        } else {
            guard status == errSecSuccess else { throw CryptoError.keychainError(status) }
        }
    }

    /// nil also if it can't be read, see `readBlob`.
    public static func loadBlob(service: String, account: String) -> Data? {
        try? readBlob(service: service, account: account)
    }

    /// nil only if there is no such entry.
    static func readBlob(service: String, account: String) throws -> Data? {
        if TestMode.isOn { return TestKeychain.load(service: service, account: account) }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return try contents(status, result)
    }

    static func contents(_ status: OSStatus, _ result: AnyObject?) throws -> Data? {
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw CryptoError.keychainError(status) }
        guard let data = result as? Data else { throw CryptoError.keychainError(errSecDecode) }
        return data
    }

    public static func deleteBlob(service: String, account: String) {
        if TestMode.isOn { return TestKeychain.delete(service: service, account: account) }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
