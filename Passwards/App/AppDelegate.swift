import AppKit
import SwiftUI
import PasswardsOrchestration

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Lives here rather than in a window, so the vault, Quick Access and the
    /// browser connection don't depend on one being open.
    let appState = AppState()
    private(set) lazy var quickAccess = QuickAccessController(appState: appState)

    private var statusItem: StatusItemController?
    private var themeObserver: NSObjectProtocol?
    private var sheetObserver: NSObjectProtocol?

    /// An open sheet must not stop the Mac from logging out or shutting down. Unsaved
    /// edits are kept as a draft.
    static func letSheetsQuit() -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: NSWindow.willBeginSheetNotification, object: nil, queue: .main) { note in
            let window = note.object as? NSWindow
            Task { @MainActor in
                for sheet in window?.sheets ?? [] { sheet.preventsApplicationTerminationWhenModal = false }
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        applyTheme()
        themeObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.applyTheme() } }

        sheetObserver = Self.letSheetsQuit()

        // Left behind if the last run crashed.
        AccountController.purgePreviews()
        ClipboardManager.clearOnLock()
        ClipboardManager.protectManualCopies()
        // CKSyncEngine listens for CloudKit pushes once the app registers.
        if SyncController.hasCloudKitEntitlement {
            NSApplication.shared.registerForRemoteNotifications()
        }

        let startsQuietly = Self.wasOpenedAtLogin && StatusItemController.isShown
        Task {
            // Before the vault opens, so it doesn't ask for a finger either.
            if startsQuietly { StatusItemController.closeToMenuBar() }
            #if DEBUG
            TestDriver.prepare()
            #endif
            await appState.bootstrap()
            #if DEBUG
            await TestDriver.start(appState)
            #endif
            // Quick Access's shortcuts work from here on, too.
            statusItem = StatusItemController(appState: appState, quickAccess: quickAccess)
        }
    }

    /// Opened by macOS as a login item. Only known while the app finishes launching.
    private static var wasOpenedAtLogin: Bool {
        let event = NSAppleEventManager.shared().currentAppleEvent
        return event?.eventID == AEEventID(kAEOpenApplication)
            && event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
    }

    /// The theme setting covers every window, panel and sheet of the app.
    private func applyTheme() {
        let name: NSAppearance.Name? = switch UserDefaults.standard.string(forKey: SettingsKeys.theme) {
        case "light": .aqua
        case "dark": .darkAqua
        default: nil
        }
        if NSApp.appearance?.name != name { NSApp.appearance = name.flatMap(NSAppearance.init(named:)) }
    }

    /// Quick Access, the menu bar icon and the browser connection keep running.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    private static var isQuitting = false

    /// Quits. AppKit ends the app at once when it is asked a second time while the first
    /// quit is still waiting, so always quit through this.
    static func quit() { if !isQuitting { NSApp.terminate(nil) } }

    /// Quitting waits for a save or lock that is still running, and for the last
    /// moments of typing to reach the draft. Not for long: logging out waits too.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard appState.phase == .unlocked || appState.phase == .locked else { return .terminateNow }
        guard !Self.isQuitting else { return .terminateLater }
        Self.isQuitting = true
        // A timer, since it also fires when the tasks below are stuck.
        let limit = Timer(timeInterval: 3, repeats: false) { _ in
            MainActor.assumeIsolated { sender.reply(toApplicationShouldTerminate: true) }
        }
        RunLoop.main.add(limit, forMode: .common)
        Task {
            while appState.vaultStore?.isSavingEditor == true || appState.vaultStore?.isWriting == true {
                try? await Task.sleep(for: .milliseconds(20))
            }
            await appState.core.waitForKeyRemoval()
            await appState.core.editorDrafts.flush()
            guard limit.isValid else { return }
            limit.invalidate()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// Quitting while unlocked doesn't lock, and it cancels the clipboard timer.
    func applicationWillTerminate(_ notification: Notification) {
        AccountController.purgePreviews()
        ClipboardManager.clearOnLock()
    }

    /// A click on the Dock icon, or opening the app again in Finder.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { AppWindows.shared.showMain() }
        return true
    }
}
