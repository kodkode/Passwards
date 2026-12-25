import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// The Settings window: a list of panes at the left, the chosen one at the right.
/// It opens while locked too; then account data is hidden and whatever protects the
/// vault can't be changed.
struct SettingsScene: View {
    let appState: AppState
    /// Lets other views open Settings on a particular pane (`SettingsPane.rawValue`).
    @AppStorage(SettingsScene.tabKey) private var tab = SettingsPane.general.rawValue
    static let tabKey = "settingsTab"

    var body: some View {
        let pane = SettingsPane(stored: tab)
        SettingsLayout(pane: pane, select: { tab = $0.rawValue }) {
            switch pane {
            case .account: AccountPane(appState: appState)
            case .general: GeneralPane(appState: appState)
            case .appearance: AppearancePane()
            case .security: SecurityPane(appState: appState)
            case .privacy: PrivacyPane(isLocked: appState.phase != .unlocked)
            case .browser: BrowserPane(appState: appState)
            case .shortcuts: ShortcutsPane()
            case .developer: DeveloperSettingsView(appState: appState)
            case .advanced: AdvancedPane(appState: appState)
            case .about: AboutPane(appState: appState)
            }
        }
        .background(SettingsWindowStyle())
    }
}

struct SettingsLayout<Content: View>: View {
    let pane: SettingsPane
    let select: (SettingsPane) -> Void
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(selected: pane, select: select).frame(width: 250)
            Theme.contentEdge.frame(width: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 26) { content }
                    .padding(.horizontal, 30)
                    .padding(.top, 24)
                    .padding(.bottom, 34)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(pane) // start each pane at its top
            .background(Theme.detailBackground)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(pane.title)
        }
        .overlay(alignment: .top) { Theme.contentEdge.frame(height: 1) }
        .frame(width: 840, height: 640)
        .tint(Theme.accent)
        .navigationTitle("Settings")
    }
}

/// Paints the title bar in the sidebar's flat tone.
private struct SettingsWindowStyle: NSViewRepresentable {
    final class StyleView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.titlebarAppearsTransparent = true
            window?.titlebarSeparatorStyle = .none
            window?.backgroundColor = NSColor(Theme.sidebarBackground)
        }
    }

    func makeNSView(context: Context) -> StyleView { StyleView() }
    func updateNSView(_ nsView: StyleView, context: Context) {}
}
