import Foundation
import KeyboardShortcuts
import PasswardsCore
import PasswardsOrchestration

/// Takes an account off this Mac. iCloud is never touched.
enum DeviceReset {
    /// Works while locked too. False if some files couldn't be deleted; then the keys are
    /// kept, or what's left could never be opened again.
    @discardableResult
    static func signOut(_ appState: AppState) async -> Bool {
        guard appState.phase != .loading else { return false } // the vault is being opened
        appState.resetFailed = false
        let accountID = appState.account?.id
        let pairings = appState.browserBridge?.pairedBrowsers ?? []
        if appState.phase == .unlocked {
            await appState.core.signOut()
        } else {
            await appState.core.waitForKeyRemoval()
            await appState.eraseVaultAndRestartOnboarding()
            if appState.phase == .onboarding {
                BiometricUnlock.disable()
                if let accountID {
                    KeychainStore.deleteSecretKey(accountID: accountID)
                    SecureSettings().forget(accountID: accountID)
                } else {
                    // The account couldn't be read, so its keys can't be named.
                    KeychainStore.deleteAllSecretKeys()
                    SecureSettings.forgetAll()
                }
            }
        }
        guard appState.phase == .onboarding else {
            appState.resetFailed = true
            return false
        }
        await forgetTheRest(appState, pairings: pairings)
        return true
    }

    private static func forgetTheRest(_ appState: AppState, pairings: [BrowserPairing]) async {
        for pairing in pairings { try? await appState.browserBridge?.revoke(pairing) }
        await FaviconLoader.shared.clearCache() // names the sites that were in the vault

        // These two are running, and the switches live in memory too.
        appState.sshAgent?.setEnabled(false)
        appState.cliControl?.setEnabled(false)
        let developer = DeveloperSettings.shared
        developer.approvalScope = .everyRequest
        developer.approvalDuration = .untilLock
        developer.recordsActivity = true

        // The recorder keeps its keys in the defaults as well, and must hear about it.
        if !TestMode.isOn { KeyboardShortcuts.reset(KeyboardShortcuts.Name.configurable) }
        let defaults = UserDefaults.standard
        for key in defaults.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?.keys.map(\.self) ?? []
        where !key.hasPrefix("KeyboardShortcuts_") && !key.hasPrefix("NS") {
            defaults.removeObject(forKey: key)
        }
        AppWindows.shared.showMain() // the welcome screen is there, not in Settings
    }
}
