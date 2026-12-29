import Foundation
import Security
import Testing
@testable import PasswardsCore

/// What the real Keychain answers, without asking it.
@Suite("Reading the Keychain")
struct KeychainReadTests {
    @Test("Only an entry that isn't there counts as missing")
    func missing() throws {
        #expect(try KeychainStore.contents(errSecItemNotFound, nil) == nil)
        #expect(try KeychainStore.contents(errSecSuccess, Data([1]) as NSData) == Data([1]))
    }

    @Test("Any other answer is an error", arguments: [
        errSecInteractionNotAllowed, errSecAuthFailed, errSecNotAvailable, errSecMissingEntitlement, errSecSuccess,
    ])
    func unreadable(status: OSStatus) {
        #expect(throws: CryptoError.self) { try KeychainStore.contents(status, nil) }
    }
}
