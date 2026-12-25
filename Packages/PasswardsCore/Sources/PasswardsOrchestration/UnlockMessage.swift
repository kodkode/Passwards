import CloudKit
import Foundation
import PasswardsCore

/// The one line under the password field, for the lock screen and Quick Access.
public enum UnlockMessage {
    /// The most useful thing to say, or nil.
    /// - Parameter failure: what went wrong with the password just typed.
    public static func text(
        failure: String?, problem: AccountController.BiometricProblem?, touchID: AccountController.TouchIDStatus,
        reason: LockReason?, needsSecretKey: Bool = false
    ) -> String? {
        if let failure { return failure }
        if needsSecretKey { return "This Mac doesn’t have your Secret Key. It’s in your Emergency Kit." }
        if problem == .fingerprintsChanged {
            return "The fingerprints on this Mac changed. Type your password, then turn Touch ID on again in Settings."
        }
        if touchID == .passwordDue { return "Type your password to keep using Touch ID." }
        if problem == .lockedOut || touchID == .lockedOut { return "Touch ID is blocked for now. Type your password." }
        if problem == .unavailable || touchID == .unavailable {
            return "Touch ID isn’t available now. Type your password."
        }
        if problem == .notRecognized { return "That fingerprint wasn’t recognized." }
        return reason.flatMap(text)
    }

    static func text(for reason: LockReason) -> String? {
        switch reason {
        case .manual: nil
        case .idle: "Locked because this Mac wasn’t used for a while."
        case .sleep: "Locked because this Mac or its display went to sleep."
        case .screenLocked: "Locked together with the screen of this Mac."
        case .screensaver: "Locked because the screen saver started."
        case .background: "Locked because Passwards wasn’t used for a while."
        }
    }

    /// A failed unlock with a password.
    public static func unlockFailure(_ error: Error, withSecretKey: Bool = false) -> String {
        switch error as? AccountController.UnlockError {
        case .invalidSecretKeyFormat: incompleteSecretKey
        case .missingSecretKey: "Type your Secret Key too. It’s in your Emergency Kit."
        case .wrongCredentials: withSecretKey ? "The password or the Secret Key is incorrect." : "That password is incorrect. Please try again."
        case nil: "Unlocking didn’t work: \(error.localizedDescription)"
        }
    }

    static let incompleteSecretKey = "That isn’t a complete Secret Key. It starts with A3 and has 34 letters and numbers."

    /// A failed sign-in, recovery or restore while setting up this Mac.
    public static func setupFailure(_ error: Error) -> String {
        let isLookup = error is CKError || error is URLError
        if let error = error as? SyncController.LookupError ?? (isLookup ? .init(error) : nil) {
            return switch error {
            case .offline: "iCloud can’t be reached. Check the internet connection and try again."
            case .notSignedIn: "This Mac isn’t signed in to iCloud. Sign in under System Settings, then try again."
            case .other(let message): "iCloud didn’t answer: \(message)"
            }
        }
        if let error = error as? AccountController.RecoveryError {
            return switch error {
            case .invalidCode: "That recovery code doesn’t open this account. Check it and try again."
            case .noAccountFound: "There’s no Passwards account in this iCloud account."
            case .noRecoveryConfigured: "This account has no recovery code. Sign in with the password and Secret Key instead."
            case .wrongCurrentPassword: "That password is incorrect."
            case .notUnlocked: "Passwards was locked meanwhile. Please try again."
            }
        }
        return error is AccountController.UnlockError
            ? unlockFailure(error, withSecretKey: true) : "That didn’t work: \(error.localizedDescription)"
    }
}
