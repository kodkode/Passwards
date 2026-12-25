import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// Settings > Developer: the same switches as the Developer page.
struct DeveloperSettingsView: View {
    let appState: AppState
    @AppStorage(SettingsKeys.sidebarShowsDeveloper) private var showsDeveloper = true

    var body: some View {
        @Bindable var settings = DeveloperSettings.shared
        let isLocked = appState.phase != .unlocked
        if isLocked { SettingsLockedNote(text: "Unlock Passwards to change these.") }
        Group {
            SettingsSection("SSH agent") {
                SettingsCheckbox(
                    "Use Passwards as my SSH agent", note: "Terminal, Git and other tools can then sign in with the SSH keys in your vault.",
                    isOn: Binding(get: { settings.sshAgentEnabled }, set: { appState.sshAgent?.setEnabled($0) }))
                problem(appState.sshAgent?.status)
                SettingsPopup("Ask me to approve", selection: $settings.approvalScope, choices: SSHApprovalScope.allCases, name: \.title)
                if settings.approvalScope != .everyRequest {
                    SettingsPopup("Remember my approval for", selection: $settings.approvalDuration, choices: ApprovalDuration.allCases, name: \.title)
                }
                SettingsNote("Locking Passwards ends every approval.")
            }
            SettingsSection("Command line") {
                SettingsCheckbox(
                    "Let the passwards command read my vault", note: "Only while Passwards is unlocked, and every read asks for Touch ID.",
                    isOn: Binding(get: { settings.commandLineEnabled }, set: { appState.cliControl?.setEnabled($0) }))
                problem(appState.cliControl?.status)
            }
            SettingsSection("Activity") {
                SettingsCheckbox("Record which programs use my keys and items", note: "Encrypted, and only on this Mac.", isOn: $settings.recordsActivity)
            }
        }
        // Whoever finds the Mac with the vault locked can't loosen these.
        .disabled(isLocked)
        .onChange(of: settings.approvalScope) { appState.sshAgent?.clearApprovals() }
        .onChange(of: settings.approvalDuration) { appState.sshAgent?.clearApprovals() }

        SettingsSection("Developer page") {
            SettingsCheckbox("Show Developer in the sidebar", note: "Setup steps, your keys and the activity list are there.", isOn: $showsDeveloper)
        }
    }

    @ViewBuilder private func problem(_ status: ServiceStatus?) -> some View {
        if case .failed(let reason)? = status { SettingsProblem("This couldn’t start: \(reason)") }
    }
}
