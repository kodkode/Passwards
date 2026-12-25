import SwiftUI
import PasswardsCore
import PasswardsOrchestration

struct AdvancedPane: View {
    let appState: AppState
    @State private var restoreChoice: Backup.Chosen?
    @State private var sheet: AccountSheet?

    var body: some View {
        AdvancedPaneContent(
            access: appState.settingsAccess,
            sync: SyncController.hasCloudKitEntitlement ? Binding(
                get: { appState.sync.syncEnabled }, set: { appState.sync.syncEnabled = $0 }) : nil,
            syncStatus: appState.syncStatusText, syncExplanation: appState.syncExplanation,
            backUp: { Backup.saveBackup(appState: appState) },
            restore: { Task { if let chosen = await Backup.chooseBackupFile() { restoreChoice = chosen } } },
            reset: { sheet = .reset })
        .sheet(item: $restoreChoice) { chosen in
            RestoreBackupSheet(appState: appState, fileData: chosen.data, header: chosen.file)
        }
        .accountSheet($sheet, appState: appState)
    }
}

struct AdvancedPaneContent: View {
    let access: SettingsAccess
    /// nil in a build that can't use iCloud.
    let sync: Binding<Bool>?
    let syncStatus: String
    let syncExplanation: String
    let backUp: () -> Void
    let restore: () -> Void
    let reset: () -> Void
    @AppStorage(SettingsKeys.showsDebugActions) private var showsDebugActions = false

    var body: some View {
        if access == .locked { SettingsLockedNote(text: "Unlock Passwards to change sync or save a backup.") }
        SettingsSection("iCloud") {
            if let sync {
                SettingsCheckbox("Sync with iCloud", isOn: sync).disabled(access != .unlocked)
                SettingsNote("\(syncStatus). \(syncExplanation)")
            } else {
                SettingsNote("This build of Passwards can’t use iCloud, so your vault is only on this Mac. Save a backup now and then.")
            }
        }
        SettingsSection("Encrypted backup") {
            SettingsNote("One encrypted file with your whole vault, for when this Mac is lost and iCloud can’t help. Opening it takes your account password and Secret Key, or a recovery code.")
            HStack(spacing: 10) {
                Button("Save Encrypted Backup…", action: backUp).disabled(access != .unlocked)
                Button("Restore from Backup…", action: restore)
            }
            .buttonStyle(FlatButtonStyle())
            SettingsNote("Restoring replaces everything in Passwards on this Mac.")
        }
        SettingsSection("Debugging") {
            SettingsCheckbox(
                "Show debugging actions for items",
                note: "Adds Copy Item JSON and Copy Item ID to the item menus. The JSON contains the item’s passwords.",
                isOn: $showsDebugActions)
        }
        if access != .noAccount {
            SettingsSection("Start over") {
                SettingsNote("Deletes the vault, its keys and all settings from this Mac. What’s in iCloud stays there.")
                Button("Reset Passwards on This Mac…", action: reset)
                    .buttonStyle(FlatButtonStyle())
            }
        }
    }
}
