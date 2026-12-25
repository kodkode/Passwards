import SwiftUI
import AppKit
import PasswardsCore
import PasswardsOrchestration

/// Entry point: the same binary is either the GUI app or a headless
/// native-messaging host. Chromium browsers launch the manifest's binary
/// with the extension origin as the argument (a manifest cannot pass custom
/// flags), so the origin IS the host-mode signal; `--browser-host` remains
/// for manual testing.
@main
enum Boot {
    static func main() {
        let arguments = CommandLine.arguments.dropFirst()
        if arguments.contains("--browser-host")
            || arguments.contains(where: { $0.hasPrefix("chrome-extension://") }) {
            BrowserHostMode.run()
        }
        // A recognized first-argument subcommand runs the CLI instead of the GUI.
        if let first = arguments.first, CLIMode.commands.contains(first) {
            CLIMode.run(Array(arguments))
        }
        PasswardsApp.main()
    }
}

struct PasswardsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    private var appState: AppState { appDelegate.appState }

    var body: some Scene {
        Window("Passwards", id: "main") {
            RootView(appState: appState)
                .background(WindowConfigurator())
                .background(SecondKeys(appState: appState))
                .interfaceSettings()
                .modifier(OpenWindowProvider())
        }
        // No system title bar or toolbar: the main window draws its own flat top
        // bar like 1P8, and WindowConfigurator lines the traffic lights up with it.
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1278, height: 857)
        .commands {
            AppCommands(appDelegate: appDelegate)
            QuitCommands()
        }

        ItemWindow.scene(appState: appState)

        Window("Passwards Help", id: "help") {
            HelpView()
        }
        .defaultSize(width: 960, height: 700)
        .windowResizability(.contentMinSize)
        .commandsRemoved() // the Help menu opens it

        Window("Keyboard Shortcuts", id: ShortcutListView.windowID) {
            ShortcutListView()
        }
        .windowResizability(.contentSize)
        .commandsRemoved()

        Settings {
            SettingsScene(appState: appState)
        }
    }
}

/// Hands SwiftUI's window opener to code outside the views.
private struct OpenWindowProvider: ViewModifier {
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onAppear { AppWindows.shared.openWindow = openWindow }
    }
}

/// Second keys for menu commands, which can have only one: ⌘= zooms in like ⌘+, which
/// needs Shift on many keyboards, and ⌃⌘S is the Mac's usual key for the sidebar.
private struct SecondKeys: View {
    let appState: AppState
    @AppStorage(SettingsKeys.interfaceZoom) private var zoom = 1.0

    var body: some View {
        Group {
            Button("") { zoom = InterfaceMetrics.step(from: zoom, up: true) }
                .keyboardShortcut("=", modifiers: .command)
            Button("") { appState.vaultStore?.toggleSidebar() }
                .keyboardShortcut("s", modifiers: [.command, .control])
                .disabled(appState.phase != .unlocked)
        }
        .opacity(0)
        .accessibilityHidden(true)
    }
}

struct RootView: View {
    let appState: AppState
    @Environment(\.interface) private var interface

    var body: some View {
        page
            .modifier(UnlockTick(phase: phaseKind))
            .modifier(FirstUnlock(appState: appState))
    }

    private var phaseKind: UnlockTick.AppPhaseKind {
        switch appState.phase {
        case .locked: .locked
        case .unlocked: .unlocked
        default: .other
        }
    }

    @ViewBuilder
    private var page: some View {
        switch appState.phase {
        case .loading:
            SplitScreen { ProgressView().controlSize(.small) }
        case .onboarding:
            #if DEBUG
            if TestDriver.showsDatabaseError {
                DatabaseErrorView(appState: appState)
            } else {
                OnboardingFlow(appState: appState, step: TestDriver.onboardingStep)
            }
            #else
            OnboardingFlow(appState: appState)
            #endif
        case .databaseError:
            DatabaseErrorView(appState: appState)
        case .locked:
            LockScreenView(appState: appState)
        case .unlocked:
            MainWindow(appState: appState)
                // Zoomed columns need more room, but the window must still fit a small screen.
                .frame(minWidth: min(680 * max(interface.zoom, 1), 1000), minHeight: 480)
        }
    }
}

/// Lines the traffic lights up with the custom top bar. AppKit puts them back on
/// every title-bar layout, so this repeats after each one. `window` is nil while
/// `makeNSView` runs, hence `viewDidMoveToWindow`.
private struct WindowConfigurator: NSViewRepresentable {
    final class ConfiguratorView: NSView {
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            window.backgroundColor = NSColor(Theme.sidebarBackground)
            AppWindows.shared.register(main: window)
            let names = [NSWindow.didResizeNotification, NSWindow.didBecomeKeyNotification,
                         NSWindow.didResignKeyNotification, NSWindow.didExitFullScreenNotification]
            observers = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { [weak self] _ in
                    MainActor.assumeIsolated { self?.placeTrafficLights() }
                }
            }
            placeTrafficLights()
            DispatchQueue.main.async { [weak self] in self?.placeTrafficLights() }
        }

        func placeTrafficLights() {
            guard let window, !window.styleMask.contains(.fullScreen),
                  let close = window.standardWindowButton(.closeButton),
                  let container = close.superview?.superview else { return }
            let height = WindowMetrics.topBarCenter * 2
            container.frame = NSRect(x: 0, y: window.frame.height - height, width: window.frame.width, height: height)
            for (index, type) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
                guard let button = window.standardWindowButton(type) else { continue }
                button.setFrameOrigin(NSPoint(x: 24 + CGFloat(index) * 23 - button.frame.width / 2,
                                              y: (height - button.frame.height) / 2))
            }
        }
    }

    func makeNSView(context: Context) -> ConfiguratorView { ConfiguratorView() }
    func updateNSView(_ nsView: ConfiguratorView, context: Context) { nsView.placeTrafficLights() }
}
