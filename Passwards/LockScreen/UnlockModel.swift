import PasswardsCore
import PasswardsOrchestration
import SwiftUI

/// What is typed to unlock, and what went wrong. The lock screen and Quick Access
/// each have their own.
@Observable
final class UnlockModel {
    let appState: AppState

    var password = "" { didSet { if password != oldValue, !password.isEmpty { failure = nil } } }
    var secretKey = ""
    var isRevealed = false
    private(set) var isWorking = false
    private(set) var failure: String?
    private(set) var touchID = AccountController.TouchIDStatus.off
    /// Goes up when the field should take the keyboard again.
    private(set) var focusRequests = 0

    init(appState: AppState) { self.appState = appState }

    var needsSecretKey: Bool { appState.needsSecretKeyEntry }
    var canUnlock: Bool { !password.isEmpty && !isWorking && (!needsSecretKey || !secretKey.isEmpty) }

    var message: String? {
        UnlockMessage.text(
            failure: failure, problem: appState.core.biometricProblem, touchID: touchID,
            reason: appState.core.lockReason, needsSecretKey: needsSecretKey
        )
    }

    /// On appearing and activating: the lid may have been opened, or the password have
    /// become due. Asks the Keychain, so not while drawing.
    func refresh() { touchID = appState.core.touchIDStatus }

    /// Forgets everything that was typed.
    func clear() {
        password = ""
        secretKey = ""
        isRevealed = false
        failure = nil
    }

    func requestFocus() { focusRequests += 1 }

    func unlock() {
        guard canUnlock else { return }
        isWorking = true
        failure = nil
        Task {
            do {
                try await appState.unlock(password: password, typedSecretKey: needsSecretKey ? secretKey : nil)
                clear()
            } catch {
                let message = UnlockMessage.unlockFailure(error, withSecretKey: needsSecretKey)
                if case AccountController.UnlockError.wrongCredentials = error { password = "" }
                failure = message
                AccessibilityNotification.Announcement(message).post()
            }
            isWorking = false
        }
    }

    func useTouchID() {
        failure = nil
        Task {
            await appState.unlockWithTouchID()
            refresh()
            requestFocus()
        }
    }
}
