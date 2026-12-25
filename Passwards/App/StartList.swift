import PasswardsCore
import SwiftUI

/// A few things worth doing on a new Mac. Goes away when closed or when all is done.
struct StartList: View {
    static let settingKey = "showsStartList"

    let appState: AppState
    let close: () -> Void
    @Environment(\.openSettings) private var openSettings
    @AppStorage(SettingsScene.tabKey) private var settingsTab = "general"
    /// Asks the Keychain, so only when the window comes to the front.
    @State private var touchID: Bool?
    @State private var hasBrowser = false

    private var steps: [(title: String, done: Bool, action: () -> Void)] {
        var steps: [(String, Bool, () -> Void)] = []
        if let touchID { steps.append(("Unlock with Touch ID", touchID, { show("security") })) }
        steps.append(("Bring your passwords over", !(appState.vaultStore?.summaries.isEmpty ?? true), {
            if let store = appState.vaultStore { ImportExport.showImport(appState: appState, store: store) }
        }))
        steps.append(("Make a recovery code", appState.hasRecoveryCode, { show("security") }))
        steps.append(("Connect your browser", hasBrowser, { show("browser") }))
        return steps
    }

    var body: some View {
        let steps = steps
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Getting started").font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        .frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Close")
                .accessibilityLabel("Close Getting Started")
            }
            .padding(.leading, 8)
            ForEach(steps, id: \.title) { step in
                Button(action: step.action) {
                    HStack(spacing: 9) {
                        Image(systemName: step.done ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(step.done ? AnyShapeStyle(Theme.color(token: "green")) : AnyShapeStyle(.secondary))
                        Text(step.title).foregroundStyle(step.done ? .secondary : .primary)
                        Spacer(minLength: 0)
                        if !step.done { Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary) }
                    }
                    .font(.system(size: 13))
                    .padding(.horizontal, 8)
                    .frame(height: 30)
                    .contentShape(Rectangle())
                }
                .buttonStyle(HoverRowStyle(isOn: !step.done))
                .disabled(step.done)
                .accessibilityValue(step.done ? "Done" : "")
            }
        }
        .padding(8)
        .frame(width: 270)
        .background {
            RoundedRectangle(cornerRadius: 10).fill(Theme.sidebarBackground).shadow(color: .black.opacity(0.25), radius: 10, y: 4)
        }
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.bannerBorder, lineWidth: 1) }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in refresh() }
        .onChange(of: steps.allSatisfy(\.done), initial: true) { _, done in if done { close() } }
    }

    private func refresh() {
        touchID = BiometricUnlock.isAvailable || BiometricUnlock.isOn ? BiometricUnlock.isOn : nil
        hasBrowser = !(appState.browserBridge?.pairedBrowsers.isEmpty ?? true)
    }

    private func show(_ tab: String) {
        settingsTab = tab
        openSettings()
    }
}
