import Foundation
import CryptoKit
import LocalAuthentication
import Security
import os

/// The fingerprint sensor and the Secure Enclave key it guards.
public protocol TouchIDHardware: Sendable {
    /// nil when Touch ID can be used right now.
    func problem() -> TouchIDUnlock.Problem?
    /// Stands for the fingerprints known to this device; changes when one is added
    /// or removed. nil while the sensor can't be used.
    func fingerprints() -> Data?
    /// Creates the key and encrypts `data` to it.
    func wrap(_ data: Data) throws -> Data
    /// Asks for a finger and decrypts what `wrap` returned.
    func unwrap(_ wrapped: Data, reason: String) async -> TouchIDUnlock.UnlockResult
    func removeKey()
}

struct SecureEnclaveTouchID: TouchIDHardware {
    static let keyTag = "com.michael.passwards.se-unlock-key"
    static let log = Logger(subsystem: "com.michael.passwards", category: "biometric")

    func problem() -> TouchIDUnlock.Problem? { Self.usableContext().problem }
    func fingerprints() -> Data? { Self.usableContext().context?.domainState.biometry.stateHash }

    private static func usableContext() -> (context: LAContext?, problem: TouchIDUnlock.Problem?) {
        var error: NSError?
        let context = LAContext()
        if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) { return (context, nil) }
        return (nil, (error as? LAError)?.code == .biometryLockout ? .lockedOut : .unavailable)
    }

    func wrap(_ data: Data) throws -> Data {
        var acError: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            nil,
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            [.privateKeyUsage, .biometryCurrentSet],
            &acError
        ) else {
            Self.log.error("enroll: SecAccessControlCreateWithFlags failed: \(acError?.takeRetainedValue().localizedDescription ?? "nil", privacy: .public)")
            throw CryptoError.secureEnclaveFailed
        }

        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecAttrTokenID as String: kSecAttrTokenIDSecureEnclave,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: true,
                kSecAttrApplicationTag as String: Data(Self.keyTag.utf8),
                kSecAttrAccessControl as String: access,
            ],
        ]
        var error: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            Self.log.error("enroll: SecKeyCreateRandomKey (Secure Enclave) failed: \(error?.takeRetainedValue().localizedDescription ?? "nil", privacy: .public)")
            throw CryptoError.secureEnclaveFailed
        }
        guard let publicKey = SecKeyCopyPublicKey(privateKey) else {
            Self.log.error("enroll: SecKeyCopyPublicKey returned nil")
            throw CryptoError.secureEnclaveFailed
        }
        guard let wrapped = SecKeyCreateEncryptedData(
            publicKey,
            .eciesEncryptionCofactorVariableIVX963SHA256AESGCM,
            data as CFData,
            &error
        ) else {
            Self.log.error("enroll: SecKeyCreateEncryptedData failed: \(error?.takeRetainedValue().localizedDescription ?? "nil", privacy: .public)")
            throw CryptoError.secureEnclaveFailed
        }
        Self.log.info("enroll: Touch ID enrollment succeeded")
        return wrapped as Data
    }

    func unwrap(_ wrapped: Data, reason: String) async -> TouchIDUnlock.UnlockResult {
        let context = LAContext()
        context.localizedReason = reason
        do {
            guard try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) else {
                return .userCancelled
            }
        } catch let laError as LAError {
            switch laError.code {
            case .authenticationFailed: return .notRecognized
            case .biometryLockout: return .lockedOut
            case .biometryNotAvailable, .biometryNotEnrolled, .biometryDisconnected, .biometryNotPaired: return .unavailable
            default: return .userCancelled
            }
        } catch {
            return .userCancelled
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: Data(Self.keyTag.utf8),
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecReturnRef as String: true,
            kSecUseAuthenticationContext as String: context,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else {
            // SE key gone (e.g. biometric set changed) — treat as invalidated.
            return .invalidated
        }
        let privateKey = result as! SecKey
        var error: Unmanaged<CFError>?
        guard let keyData = SecKeyCreateDecryptedData(
            privateKey,
            .eciesEncryptionCofactorVariableIVX963SHA256AESGCM,
            wrapped as CFData,
            &error
        ) else {
            return .invalidated
        }
        return .success(SymmetricKey(data: keyData as Data))
    }

    func removeKey() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: Data(Self.keyTag.utf8),
        ]
        SecItemDelete(query as CFDictionary)
    }
}

#if DEBUG
/// The test app's fingerprint sensor: no prompt, no Secure Enclave. Launch it with
/// `-testBiometrics success`, `cancel`, `wrong`, `lockedOut`, `changed` or
/// `unavailable`, and `success:3` to answer after three seconds. Without it there is
/// no sensor. The "wrapped" key is the made-up vault's own.
struct ScriptedTouchID: TouchIDHardware {
    private static let tried = OSAllocatedUnfairLock(initialState: false)

    private var script: (answer: String, delay: Double) {
        let parts = (UserDefaults.standard.string(forKey: "testBiometrics") ?? "unavailable").split(separator: ":")
        return (String(parts.first ?? ""), parts.count > 1 ? Double(parts[1]) ?? 0 : 0)
    }

    func problem() -> TouchIDUnlock.Problem? {
        switch script.answer {
        case "unavailable": .unavailable
        case "lockedOut": Self.tried.withLock { $0 } ? .lockedOut : nil
        default: nil
        }
    }

    func fingerprints() -> Data? { problem() == nil ? Data("test finger".utf8) : nil }
    func wrap(_ data: Data) throws -> Data { data }
    func removeKey() {}

    func unwrap(_ wrapped: Data, reason: String) async -> TouchIDUnlock.UnlockResult {
        let script = script
        if script.delay > 0 { try? await Task.sleep(for: .seconds(script.delay)) }
        Self.tried.withLock { $0 = true }
        return switch script.answer {
        case "success": .success(SymmetricKey(data: wrapped))
        case "wrong": .notRecognized
        case "lockedOut": .lockedOut
        case "changed": .invalidated
        case "unavailable": .unavailable
        default: .userCancelled
        }
    }
}
#endif
