import PasswardsCore
import PasswardsOrchestration
import SwiftUI

/// What the main window has to say right after an unlock: the Touch ID offer and
/// start list on a new Mac, and settings that were put back.
struct FirstUnlock: ViewModifier {
    @Bindable var appState: AppState
    @AppStorage(StartList.settingKey) private var showsStartList = false
    @Environment(\.openSettings) private var openSettings

    private var isUnlocked: Bool { appState.phase == .unlocked }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottomTrailing) {
                if isUnlocked, showsStartList, !appState.offersTouchID {
                    StartList(appState: appState) { showsStartList = false }.padding(20)
                }
            }
            .sheet(isPresented: Binding(get: { isUnlocked && appState.offersTouchID }, set: { appState.offersTouchID = $0 })) {
                TouchIDOffer(appState: appState) { appState.offersTouchID = false }
            }
            .alert(
                "Security settings were put back",
                isPresented: Binding(get: { isUnlocked && !appState.core.restoredSettings.isEmpty }, set: { if !$0 { appState.core.dismissRestoredSettings() } })
            ) {
                Button("OK") {}
                Button("Open Settings…") { openSettings() }
            } message: {
                Text("Another program changed these settings, so they’re back to what they were: \(SettingNames.list(appState.core.restoredSettings)). Change them in Settings while Passwards is unlocked.")
            }
            .alert(
                "Touch ID is off",
                isPresented: Binding(
                    get: { isUnlocked && appState.core.restoredSettings.isEmpty && appState.core.touchIDNotRestored != nil },
                    set: { if !$0 { appState.core.dismissTouchIDNotice() } })
            ) {
                Button("OK") {}
                Button("Open Settings…") { openSettings() }
            } message: {
                Text(appState.core.touchIDNotRestored == .fingerprintsChanged
                     ? "The fingerprints on this Mac have changed since you turned it on. If that was you, turn on Touch ID again in Settings under Security."
                     : "It couldn’t be set up again after you typed your password. Passwards tries again the next time, or you can turn it on in Settings under Security.")
            }
    }
}

/// The protected settings in words.
enum SettingNames {
    static func list(_ keys: [String]) -> String {
        var names: [String] = []
        for key in keys.map(name) where !names.contains(key) { names.append(key) }
        return names.formatted(.list(type: .and))
    }

    private static func name(_ key: String) -> String {
        switch key {
        case SettingsKeys.requirePasswordAfterHours, SettingsKeys.lastPasswordUnlock: "when your password is asked for"
        case SettingsKeys.clipboardClearSeconds: "clearing the clipboard"
        case SettingsKeys.concealPasswords, SettingsKeys.alwaysShowPasswords, SettingsKeys.holdOptionToReveal,
             SettingsKeys.alwaysShowWiFiQR: "hiding passwords"
        case SettingsKeys.cliAccessEnabled: "command-line access"
        case SettingsKeys.sshAgentEnabled, SettingsKeys.sshApprovalRequired, SettingsKeys.sshApprovalCacheSeconds,
             SettingsKeys.sshApprovalScope, SettingsKeys.sshApprovalDuration, SettingsKeys.developerActivityEnabled: "the SSH agent"
        case SettingsKeys.richIconsEnabled: "website icons"
        case SettingsKeys.copiesCodeAfterFill: "copying one-time passwords"
        default: "when Passwards locks"
        }
    }
}

extension DeveloperSettings {
    /// Reads the switches again after they were changed behind this object's back.
    static func restored() -> (sshAgent: Bool, commandLine: Bool) {
        let defaults = UserDefaults.standard
        // Read first: assigning one below writes it back.
        let scope = defaults.string(forKey: SettingsKeys.sshApprovalScope).flatMap(SSHApprovalScope.init) ?? .everyRequest
        let duration = (defaults.object(forKey: SettingsKeys.sshApprovalDuration) as? Int).flatMap(ApprovalDuration.init) ?? .untilLock
        let recordsActivity = defaults.object(forKey: SettingsKeys.developerActivityEnabled) as? Bool ?? true
        if shared.approvalScope != scope { shared.approvalScope = scope }
        if shared.approvalDuration != duration { shared.approvalDuration = duration }
        if shared.recordsActivity != recordsActivity { shared.recordsActivity = recordsActivity }
        return (defaults.bool(forKey: SettingsKeys.sshAgentEnabled), defaults.bool(forKey: SettingsKeys.cliAccessEnabled))
    }
}
