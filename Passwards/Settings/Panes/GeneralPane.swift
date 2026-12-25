import SwiftUI
import PasswardsCore
import PasswardsOrchestration

struct GeneralPane: View {
    let appState: AppState
    @State private var loginItem = LoginItem()

    var body: some View {
        GeneralPaneContent(
            loginStatus: loginItem.status, loginProblem: loginItem.problem, setLogin: loginItem.set,
            vaults: appState.phase == .unlocked ? appState.vaultStore?.vaults ?? [] : [],
            isLocked: appState.phase != .unlocked)
        .onAppear(perform: loginItem.refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in loginItem.refresh() }
    }
}

struct GeneralPaneContent: View {
    let loginStatus: LoginItem.Status
    let loginProblem: String?
    let setLogin: (Bool) -> Void
    let vaults: [Vault]
    let isLocked: Bool

    @AppStorage(SettingsKeys.showMenuBarIcon) private var showsMenuBarIcon = true
    @AppStorage(SettingsKeys.menuBarClick) private var menuBarClick = "menu"
    @AppStorage(SettingsKeys.defaultVaultID) private var defaultVaultID = ""
    @AppStorage(SettingsKeys.editorPrefillsUsername) private var prefillsUsername = true
    @AppStorage(SettingsKeys.itemWindowsOnTop) private var itemWindowsOnTop = true
    @AppStorage(SettingsKeys.formatsNotes) private var formatsNotes = true
    @AppStorage(SettingsKeys.clipboardClearSeconds) private var clipboardClearSeconds = 90

    var body: some View {
        SettingsSection("App") {
            SettingsCheckbox(
                "Show Passwards in the menu bar", note: "Passwards then keeps running after ⌘Q. To quit it, press ⌥⌘Q or use the icon’s own menu.",
                isOn: $showsMenuBarIcon)
            if showsMenuBarIcon {
                SettingsPopup("Clicking the icon opens", selection: $menuBarClick, choices: ["menu", "quickAccess"]) {
                    $0 == "quickAccess" ? "Quick Access" : "Its menu"
                }
                .padding(.leading, 20)
            }
            LoginItemRow(status: loginStatus, problem: loginProblem, set: setLogin)
        }

        SettingsSection("Items") {
            VStack(alignment: .leading, spacing: 6) {
                if isLocked {
                    // Vault names are part of the vault.
                    SettingsPopup("Save new items in", selection: .constant(""), choices: [""]) { _ in "Locked" }.disabled(true)
                } else {
                    SettingsPopup("Save new items in", selection: vaultChoice, choices: [""] + vaults.map(\.id)) { id in
                        vaults.first { $0.id == id }?.attributes.name ?? "Automatic"
                    }
                }
                SettingsNote("Also for logins saved from your browser, unless you pick another vault there. While you’re looking at a single vault, new items go into that one. Automatic means the first vault.")
            }
            SettingsCheckbox("Fill in my email address as the username of new logins", isOn: $prefillsUsername)
            SettingsCheckbox("Keep item windows on top of other windows", note: "For windows opened with Open in New Window.", isOn: $itemWindowsOnTop)
            SettingsCheckbox("Format notes with Markdown", note: "Headings, lists, links and code. The note itself is not changed.", isOn: $formatsNotes)
        }

        SettingsSection("Clipboard") {
            SettingsPopup("Clear copied passwords and codes after", selection: $clipboardClearSeconds, choices: [30, 90, 180, 0], name: SettingsTime.seconds)
                .disabled(isLocked)
            SettingsNote(isLocked
                ? "Unlock Passwards to change this. Locking always clears what you copied."
                : "Only if nothing else was copied since. Locking always clears it.")
        }
    }

    /// Automatic when the chosen vault is gone.
    private var vaultChoice: Binding<String> {
        Binding(get: { vaults.contains { $0.id == defaultVaultID } ? defaultVaultID : "" }, set: { defaultVaultID = $0 })
    }
}
