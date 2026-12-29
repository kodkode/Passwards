import Foundation
import CryptoKit

/// Touch ID unlock: the master key is wrapped to a Secure Enclave P-256 key
/// gated on the current biometric set. Re-enrolling fingerprints invalidates
/// the SE key, which we detect and surface as `.invalidated` so callers can
/// fall back to the password path and re-enroll.
public struct TouchIDUnlock: Sendable {
    public enum UnlockResult: Sendable {
        case success(SymmetricKey)
        case userCancelled
        case notRecognized // the finger was refused, but may be tried again
        case invalidated   // biometric set changed; re-enroll needed
        case unavailable
        case lockedOut     // too many failed attempts
    }

    /// Why the sensor can't be used at the moment.
    public enum Problem: Sendable { case unavailable, lockedOut }

    public enum ResumeResult: Sendable {
        case notPaused
        case resumed
        /// The sensor can't be used now; still paused.
        case later
        /// Other fingerprints than when Touch ID was set up. It's off now.
        case fingerprintsChanged
        /// Still paused, so the next password unlock tries again.
        case failed
    }

    static let service = "com.michael.passwards.biometric-wrapped"
    private enum Slot: String {
        case wrappedKey = "master"
        /// The fingerprints the wrapped key belongs to.
        case fingerprints
        /// Set instead of the wrapped key while Touch ID waits for the password.
        /// Holds the fingerprints it was set up with.
        case paused
    }

    let hardware: any TouchIDHardware
    let blobs: any BlobStore

    public init(hardware: any TouchIDHardware, blobs: any BlobStore) {
        self.hardware = hardware
        self.blobs = blobs
    }

    public var problem: Problem? { hardware.problem() }
    public var isAvailable: Bool { problem == nil }
    /// Whether Touch ID can open the vault now.
    public var isEnrolled: Bool { load(.wrappedKey) != nil }
    /// Whether it waits for the next password unlock to work again.
    public var isPaused: Bool { load(.paused) != nil }
    /// Whether the user has Touch ID turned on.
    public var isOn: Bool { isEnrolled || isPaused }

    /// Wraps and stores the master key. Replaces any previous enrollment.
    public func enroll(masterKey: SymmetricKey) throws {
        removeKey()
        let wrapped = try hardware.wrap(masterKey.withUnsafeBytes { Data($0) })
        do {
            try save(wrapped, .wrappedKey)
        } catch {
            hardware.removeKey()
            throw error
        }
        rememberFingerprints()
        delete(.paused)
    }

    /// Prompts Touch ID and unwraps the master key.
    public func unlock(reason: String = "unlock Passwards") async -> UnlockResult {
        guard let wrapped = load(.wrappedKey) else { return .unavailable }
        let result = await hardware.unwrap(wrapped, reason: reason)
        // The key only opens for the fingerprints it was made with, so these are they.
        if case .success = result { rememberFingerprints() }
        return result
    }

    /// Turns Touch ID off.
    public func disable() {
        removeKey()
        delete(.paused)
    }

    /// Removes the wrapped master key from this device but remembers that Touch ID is
    /// on, for `resume`. False (and nothing changes) when it isn't known which
    /// fingerprints it was set up with, because `resume` couldn't tell whether
    /// somebody has added one since.
    @discardableResult
    public func pause() -> Bool {
        guard isEnrolled, let fingerprints = load(.fingerprints),
              (try? save(fingerprints, .paused)) != nil, load(.paused) == fingerprints else { return false }
        removeKey()
        return true
    }

    /// Sets Touch ID up again after a password unlock, if `pause` had removed it.
    public func resume(masterKey: SymmetricKey) -> ResumeResult {
        guard let before = load(.paused) else { return .notPaused }
        guard hardware.problem() == nil, let now = hardware.fingerprints() else { return .later }
        guard now == before else {
            disable()
            return .fingerprintsChanged
        }
        return (try? enroll(masterKey: masterKey)) == nil ? .failed : .resumed
    }

    private func removeKey() {
        delete(.wrappedKey)
        delete(.fingerprints)
        hardware.removeKey()
    }

    private func rememberFingerprints() {
        guard let now = hardware.fingerprints(), now != load(.fingerprints) else { return }
        try? save(now, .fingerprints)
    }

    private func save(_ data: Data, _ slot: Slot) throws { try blobs.save(data, service: Self.service, account: slot.rawValue) }
    private func load(_ slot: Slot) -> Data? { try? blobs.load(service: Self.service, account: slot.rawValue) }
    private func delete(_ slot: Slot) { blobs.delete(service: Self.service, account: slot.rawValue) }
}

/// The one on this device.
public enum BiometricUnlock {
    public typealias UnlockResult = TouchIDUnlock.UnlockResult

    public static let shared: TouchIDUnlock = {
        #if DEBUG
        if TestMode.isOn { return TouchIDUnlock(hardware: ScriptedTouchID(), blobs: KeychainBlobs()) }
        #endif
        return TouchIDUnlock(hardware: SecureEnclaveTouchID(), blobs: KeychainBlobs())
    }()

    public static var isAvailable: Bool { shared.isAvailable }
    public static var isEnrolled: Bool { shared.isEnrolled }
    /// Whether the user has Touch ID turned on, even if it waits for the password.
    public static var isOn: Bool { shared.isOn }
    public static func enroll(masterKey: SymmetricKey) throws { try shared.enroll(masterKey: masterKey) }
    public static func unlock(reason: String = "unlock Passwards") async -> UnlockResult { await shared.unlock(reason: reason) }
    public static func disable() { shared.disable() }
}
