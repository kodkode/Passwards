import CryptoKit
import Foundation
import PasswardsCore

/// UserDefaults keys shared across the app + the orchestration layer. The values
/// are the on-disk contract, so both platforms read/write the same keys.
public enum SettingsKeys {
    public static let lastPasswordUnlock = "lastPasswordUnlock"
    public static let requirePasswordAfterHours = "requirePasswordAfterHours"
    public static let lockOnSleep = "lockOnSleep"
    public static let lockOnScreensaver = "lockOnScreensaver"
    /// Read it through `LockSettings`, which knows what to do when it isn't set.
    public static let lockOnScreenLock = "lockOnScreenLock"
    public static let idleLockMinutes = "idleLockMinutes"
    public static let lockWhenBackgroundMinutes = "lockWhenBackgroundMinutes"
    public static let clipboardClearSeconds = "clipboardClearSeconds"
    public static let concealPasswords = "concealPasswords"
    public static let richIconsEnabled = "richIconsEnabled"
    public static let watchtowerHIBPEnabled = "watchtowerHIBPEnabled"
    public static let watchtowerEnabled = "watchtowerEnabled"
    public static let theme = "appTheme"
    public static let sshAgentEnabled = "sshAgentEnabled"
    public static let sshApprovalRequired = "sshApprovalRequired"
    public static let sshApprovalCacheSeconds = "sshApprovalCacheSeconds"
    public static let cliAccessEnabled = "cliAccessEnabled"

    // Mac app
    /// Bool, on unless turned off.
    public static let showMenuBarIcon = "showMenuBarExtra"
    /// What a click on that icon opens: "menu" (default) or "quickAccess".
    public static let menuBarClick = "menuBarClick"
    /// The ID of the vault new items go to; missing or empty for automatic. Read it
    /// through `defaultVaultID(among:)`.
    public static let defaultVaultID = "defaultVaultID"
    /// Bool, on unless turned off: a new login starts with the account's email address.
    public static let editorPrefillsUsername = "editorPrefillsUsername"
    /// Bool, on unless turned off: windows of single items float above other windows.
    public static let itemWindowsOnTop = "itemWindowsOnTop"
    /// Bool, off unless turned on: passwords show while Option is held down.
    public static let holdOptionToReveal = "holdOptionToReveal"
    /// Bool, off unless turned on: passwords and card numbers are never hidden.
    public static let alwaysShowPasswords = "alwaysShowPasswords"
    /// Bool, on unless turned off: notes are shown with their Markdown formatting.
    public static let formatsNotes = "formatsNotes"
    /// Bool, off unless turned on: the QR code of a Wi-Fi network shows without asking.
    public static let alwaysShowWiFiQR = "alwaysShowWiFiQR"
    /// Bool, off unless turned on: a browser fill also copies the item's current code.
    public static let copiesCodeAfterFill = "copiesCodeAfterFill"
    /// Bool, off unless turned on: item menus offer the item's JSON and ID.
    public static let showsDebugActions = "showsDebugActions"

    // Mac main window
    /// "comfortable" (default) or "compact".
    public static let density = "interfaceDensity"
    /// Double, 1 = actual size.
    public static let interfaceZoom = "interfaceZoom"
    public static let sidebarShowsCategories = "sidebarShowsCategories"
    public static let sidebarShowsTags = "sidebarShowsTags"
    public static let sidebarShowsDeveloper = "sidebarShowsDeveloper"
}

extension SettingsKeys {
    /// The vault chosen for new items, or nil for automatic. A vault that was deleted
    /// (here or on another Mac) doesn't count.
    public static func defaultVaultID(among vaults: [Vault], in defaults: UserDefaults = .standard) -> String? {
        let id = defaults.string(forKey: defaultVaultID)
        return vaults.contains { $0.id == id } ? id : nil
    }
}

/// Sendable wrapper to move a SymmetricKey across a `Task.detached` boundary.
public struct SymmetricKeyBox: @unchecked Sendable {
    public let key: SymmetricKey
    public init(key: SymmetricKey) { self.key = key }
}
