import SwiftUI
import UIKit
import PasswardsCore
import PasswardsOrchestration

/// Owns the shared `AccountController` for the iOS app and translates SwiftUI
/// scene-phase changes into the auto-lock / biometric-prompt behavior the macOS
/// app gets from AppKit notifications.
@MainActor
final class IOSAppModel {
    let core: AccountController
    let vault: IOSVaultModel
    let watchtower: IOSWatchtowerModel
    private let autoLock = IOSAutoLockService()
    private let privacyWindow = PrivacyWindow()
    private var backgroundedAt: Date?
    /// The app locked while in the background or on the way back, so its sheets are being taken down.
    private var justLocked = false

    init() {
        let core = AccountController(
            sync: SyncController(),
            autoLock: autoLock,
            pasteboard: IOSPasteboardService(),
            appGroupIdentifier: IOSAppGroup.identifier
        )
        self.core = core
        let vault = IOSVaultModel(core: core)
        self.vault = vault
        self.watchtower = IOSWatchtowerModel(core: core)
        // The decrypted summary cache lives in the vault model, so the controller
        // sheds/refreshes it on lock/restore.
        core.onVaultShouldClearSecrets = { [weak vault, weak watchtower] in
            vault?.clearSecrets(); watchtower?.clear()
        }
        core.onVaultShouldRefresh = { [weak vault] in await vault?.refresh() }
        observeAppState()
    }

    // MARK: App switcher

    private func observeAppState() {
        observe(UIApplication.willResignActiveNotification) { model in
            // Not over the lock screen: Face ID's own prompt also resigns active.
            if model.core.phase != .locked { model.privacyWindow.show() }
        }
        observe(UIApplication.didEnterBackgroundNotification) { model in
            model.backgroundedAt = Date()
            model.justLocked = false
            model.privacyWindow.show()
            model.lockInBackgroundIfImmediate()
        }
        // Lock on the way in, while still covered. Uncovering waits for the lock to
        // reach the screen, or the unlocked vault would flash.
        observe(UIApplication.willEnterForegroundNotification) { $0.lockIfDue() }
        observe(UIApplication.didBecomeActiveNotification) { model in
            model.lockIfDue()
            model.privacyWindow.hide { !model.justLocked || !model.hasOpenSheets }
        }
    }

    private func observe(_ name: Notification.Name, _ action: @escaping @MainActor (IOSAppModel) -> Void) {
        // UIKit posts these on the main thread, and the cover has to be up before
        // the call returns, so run in place instead of hopping queues.
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self { action(self) }
            }
        }
    }

    /// Takes down every open sheet at once after a lock. SwiftUI would animate them
    /// away, leaving a revealed secret on screen meanwhile.
    func dismissSheets() {
        for root in rootControllers where root.presentedViewController != nil {
            root.dismiss(animated: false)
        }
    }

    private var hasOpenSheets: Bool { rootControllers.contains { $0.presentedViewController != nil } }

    private var rootControllers: [UIViewController] {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .compactMap(\.rootViewController)
    }

    func boot() async {
        // CKSyncEngine hears of changes on other devices only once the app is registered.
        if SyncController.hasCloudKitEntitlement { UIApplication.shared.registerForRemoteNotifications() }
        await core.boot()
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active:
            lockIfDue()
            core.promptBiometricIfAppropriate()
            core.sync.kick() // a push can get lost while the app is away
        default:
            break
        }
    }

    private var lockDelayMinutes: Int {
        UserDefaults.standard.object(forKey: SettingsKeys.lockWhenBackgroundMinutes) as? Int ?? 0
    }

    /// "Immediately" drops the keys as the app leaves the screen, so they aren't
    /// in memory while it is suspended. A copied password stays until the user
    /// returns (or it expires), since they may be on their way to paste it.
    private func lockInBackgroundIfImmediate() {
        guard lockDelayMinutes == 0, core.phase == .unlocked else { return }
        // Keeps the app running until the open draft is saved and the keys are gone.
        let task = UIApplication.shared.beginBackgroundTask(withName: "Lock")
        // An editor taken down with its keyboard open would leave the lock screen without one.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        core.lock(keepingClipboard: true)
        justLocked = true
        dismissSheets()
        Task {
            await core.waitForKeyRemoval()
            UIApplication.shared.endBackgroundTask(task)
        }
    }

    private func lockIfDue() {
        guard let since = backgroundedAt else { return }
        backgroundedAt = nil
        if justLocked { // in the background
            IOSPasteboardService().clearSecret()
            dismissSheets()
        }
        let wasUnlocked = core.phase == .unlocked
        let minutes = lockDelayMinutes
        if minutes == 0 || Date().timeIntervalSince(since) >= Double(minutes) * 60 {
            autoLock.lockNow()
        }
        // Only on a fresh lock: a sheet opened from the lock screen stays.
        if wasUnlocked, core.phase == .locked {
            justLocked = true
            dismissSheets()
        }
    }
}

/// Covers the app in the app switcher. A separate window, because sheets are
/// presented above anything the root view could overlay.
@MainActor
final class PrivacyWindow {
    private var window: UIWindow?
    private var hiding: Task<Void, Never>?

    func show() {
        hiding?.cancel()
        guard window == nil,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        let window = UIWindow(windowScene: scene)
        window.windowLevel = UIWindow.Level(rawValue: .greatestFiniteMagnitude) // above alerts and the keyboard
        let stored = UserDefaults.standard.string(forKey: IOSAppearance.storageKey) ?? ""
        switch IOSAppearance(rawValue: stored)?.colorScheme {
        case .light: window.overrideUserInterfaceStyle = .light
        case .dark: window.overrideUserInterfaceStyle = .dark
        default: break
        }
        window.rootViewController = UIHostingController(rootView: PrivacyCover())
        window.isHidden = false // not made key, so the keyboard focus stays put
        window.layoutIfNeeded()
        self.window = window
    }

    /// Uncovers the app once `isReady`, or after a second in any case.
    func hide(when isReady: @escaping @MainActor () -> Bool) {
        hiding?.cancel()
        hiding = Task {
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled else { return }
                if isReady() { break }
            }
            try? await Task.sleep(for: .milliseconds(50)) // let that state be drawn
            guard !Task.isCancelled else { return }
            window?.isHidden = true
            window = nil
        }
    }
}

@main
struct PasswardsiOSApp: App {
    @State private var model = IOSAppModel()
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(IOSAppearance.storageKey) private var appearanceRaw = IOSAppearance.system.rawValue

    private var appearance: IOSAppearance { IOSAppearance(rawValue: appearanceRaw) ?? .system }

    init() { Theme.configureAppearance() }

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                if let preview = Self.screenshotPreview(model: model) {
                    preview   // renders one screen directly (no bootstrap) for capture
                } else {
                    liveRoot
                }
                #else
                liveRoot
                #endif
            }
            .preferredColorScheme(appearance.colorScheme)   // Light / Dark / System (Settings)
            .tint(Theme.accent)
        }
    }

    private var liveRoot: some View {
        IOSRootView(model: model)
            .task { await model.boot() }
            .onChange(of: scenePhase) { _, phase in
                model.scenePhaseChanged(phase)
            }
            .onChange(of: model.core.phase) { _, phase in
                if phase == .locked { model.dismissSheets() }
            }
    }

    #if DEBUG
    /// Renders a single screen for screenshot/design review when launched with
    /// `-uiPreview <name>`. Bypasses bootstrap so screens render with a fresh,
    /// empty controller. Debug-only.
    static func screenshotPreview(model: IOSAppModel) -> AnyView? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-uiPreview"), i + 1 < args.count else { return nil }
        let core = model.core
        let vault = model.vault
        let watchtower = model.watchtower
        let seeded = { vault.seedPreview(); return vault }
        let seededWt = { watchtower.seedPreview(); return watchtower }
        switch args[i + 1] {
        case "welcome": return AnyView(IOSOnboardingView(core: core, initialStep: .welcome))
        case "credentials": return AnyView(IOSOnboardingView(core: core, initialStep: .credentials))
        case "signin": return AnyView(IOSOnboardingView(core: core, initialStep: .signIn))
        case "lock": return AnyView(IOSLockView(core: core))
        case "home": return AnyView(IOSHomeView(vault: seeded(), watchtower: seededWt()))
        case "items": return AnyView(IOSItemsTab(vault: seeded(), present: { _ in }))
        case "sentinel": return AnyView(IOSSentinelTab(vault: seeded(), watchtower: seededWt(), present: { _ in }))
        case "search": return AnyView(IOSSearchTab(vault: seeded(), present: { _ in }))
        case "add": return AnyView(IOSAddSheet(vault: seeded()))
        case "settings": return AnyView(IOSSettingsSheet(vault: seeded()))
        case "collection": return AnyView(IOSCollectionSheet(vault: seeded(), kind: .all, watchtower: seededWt()))
        case "detail": return AnyView(NavigationStack { IOSItemDetailView(vault: seeded(), itemID: "1", watchtower: seededWt()) })
        case "editor": return AnyView(NavigationStack {
            IOSItemEditorView(vault: seeded(), original: vault.seededDetailItem, isNew: false, showsCancel: true, onClose: {})
        })
        default: return nil
        }
    }
    #endif
}
