import PasswardsOrchestration
import SwiftUI

struct BrowserPane: View {
    let appState: AppState

    var body: some View {
        PairedBrowsersView(appState: appState)
        BrowserFillSettings(isLocked: appState.phase != .unlocked)
        BrowserSetupSteps()
    }
}

struct BrowserFillSettings: View {
    let isLocked: Bool
    @AppStorage(BrowserBridgeController.copiesCodeKey) private var copiesCode = false

    var body: some View {
        SettingsSection("Filling in") {
            SettingsCheckbox(
                "Copy the one-time password after filling",
                note: isLocked ? "Unlock Passwards to change this." : "For logins that have one, ready to paste on the next page. It’s cleared like any other copied code.",
                isOn: $copiesCode)
            .disabled(isLocked)
        }
    }
}

struct BrowserSetupSteps: View {
    var body: some View {
        SettingsSection("Set up a browser") {
            SetupStep(number: 1, title: "Install the helper") {
                SettingsNote("Click Install beside your browser in the list above. It’s a small file that lets the browser find Passwards on this Mac.")
            }
            SetupStep(number: 2, title: "Add the extension") {
                SettingsNote("In the browser, open the page below. Turn on Developer mode, click “Load unpacked”, and choose the BrowserExtension folder from the Passwards project.")
                CodeBox(code: "chrome://extensions")
            }
            SetupStep(number: 3, title: "Connect the two") {
                SettingsNote("Click the Passwards icon in the browser’s toolbar and choose Connect. Passwards and the browser show a 6-digit code. Approve only if they match.")
            }
            SettingsNote("Safari needs no helper. Turn on Passwards in Safari’s own Settings, under Extensions, then connect as in step 3.")
        }
    }
}
