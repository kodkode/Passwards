import AppKit
import KeyboardShortcuts
import PasswardsCore
import PasswardsOrchestration
import SwiftUI

/// The menu bar icon. While it's shown, ⌘Q only closes the windows, so Quick Access,
/// the browser and the SSH agent keep working; its own menu really quits.
final class StatusItemController: NSObject, NSMenuDelegate {
    enum Setting {
        static let isShown = "showMenuBarExtra"
        /// What a plain click does: "menu" (default) or "quickAccess". A right-click
        /// always opens the menu, and so does any click while a request waits.
        static let click = "menuBarClick"
    }

    /// Whether the icon is in the menu bar. The test app shows it only with
    /// `-testMenuBar YES`, so it can't be mistaken for the real one.
    static var isShown: Bool {
        if TestMode.isOn, !UserDefaults.standard.bool(forKey: "testMenuBar") { return false }
        return UserDefaults.standard.object(forKey: Setting.isShown) as? Bool ?? true
    }

    private let appState: AppState
    private let quickAccess: QuickAccessController
    private var item: NSStatusItem?
    private var observers: [NSObjectProtocol] = []

    init(appState: AppState, quickAccess: QuickAccessController) {
        self.appState = appState
        self.quickAccess = quickAccess
        super.init()
        update()
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.update() }
            },
            // Back in the Dock as soon as there is a window again.
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: nil) { note in
                let window = note.object as? NSWindow
                MainActor.assumeIsolated {
                    guard let window, Self.isAppWindow(window), NSApp.activationPolicy() != .regular else { return }
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate()
                }
            },
        ]
        followPhase()
    }

    // MARK: ⌘Q

    private static func isAppWindow(_ window: NSWindow) -> Bool {
        window.styleMask.contains(.titled) && !(window is NSPanel) && window.sheetParent == nil
    }

    /// Closes the windows and leaves the Dock. If one stays open (it has a sheet, say),
    /// so does the Dock icon.
    static func closeToMenuBar() {
        let windows = NSApp.windows.filter { isAppWindow($0) && ($0.isVisible || $0.isMiniaturized) }
        for window in windows { window.performClose(nil) }
        guard !windows.contains(where: { $0.isVisible || $0.isMiniaturized }) else { return }
        NSApp.setActivationPolicy(.accessory)
        NSApp.hide(nil) // gives the keyboard back to the app used before
    }

    // MARK: Icon

    private func update() {
        guard Self.isShown != (item != nil) else { return }
        if let item {
            appState.sshAgent?.held.release() // they would wait unseen
            NSStatusBar.system.removeStatusItem(item)
            self.item = nil
            // Without the icon there would be no way back to a windowless app.
            if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
            return
        }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        self.item = item
        showPhase()
    }

    private var heldRequests: [HeldSSHRequests.Request] { appState.sshAgent?.held.requests ?? [] }

    private func followPhase() {
        withObservationTracking { _ = (appState.phase, heldRequests.isEmpty) } onChange: { [weak self] in
            Task { @MainActor in self?.followPhase() }
        }
        showPhase()
    }

    private func showPhase() {
        let isUnlocked = appState.phase == .unlocked
        let isWaiting = !heldRequests.isEmpty
        let label = (isUnlocked ? "Passwards, unlocked" : "Passwards, locked") + (isWaiting ? ", an SSH request is waiting" : "")
        item?.button?.image = StatusIcon.image(isUnlocked: isUnlocked, isWaiting: isWaiting)
        item?.button?.toolTip = label
        item?.button?.setAccessibilityLabel(label)
    }

    @objc private func clicked() {
        let event = NSApp.currentEvent
        let wantsMenu = event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true
        if !wantsMenu, heldRequests.isEmpty, UserDefaults.standard.string(forKey: Setting.click) == "quickAccess" { return quickAccess.toggle() }
        // Attached only while open, or it would take every click.
        let menu = makeMenu()
        menu.delegate = self
        item?.menu = menu
        item?.button?.performClick(nil)
    }

    // MARK: Menu

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for request in heldRequests {
            let title = request.keyTitle.isEmpty ? "Untitled" : request.keyTitle.singleLine
            add("Waiting: \(request.app.name) wants to use “\(title)”…", #selector(answer), to: menu).representedObject = request.id
        }
        if !heldRequests.isEmpty { menu.addItem(.separator()) }
        add("Open Passwards", #selector(openMain), to: menu)
        add("Quick Access", #selector(openQuickAccess), to: menu).setShortcut(for: .toggleQuickAccess)
        menu.addItem(.separator())
        let lock = add("Lock", #selector(lock), to: menu)
        lock.setShortcut(for: .lockApp)
        lock.isEnabled = appState.phase == .unlocked
        add("Settings…", #selector(openSettings), to: menu)
        menu.addItem(.separator())
        add("Quit Passwards", #selector(quit), to: menu)
        return menu
    }

    @discardableResult
    private func add(_ title: String, _ action: Selector, to menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    // The global shortcuts can't run while a menu is open; they would all fire after it.
    func menuWillOpen(_ menu: NSMenu) { if !TestMode.isOn { KeyboardShortcuts.disable(.toggleQuickAccess, .lockApp, .showApp) } }
    func menuDidClose(_ menu: NSMenu) {
        item?.menu = nil
        if !TestMode.isOn { KeyboardShortcuts.enable(.toggleQuickAccess, .lockApp, .showApp) }
    }

    @objc private func answer(_ item: NSMenuItem) {
        guard let id = item.representedObject as? UUID else { return }
        appState.sshAgent?.held.release { $0.id == id }
    }
    @objc private func openMain() { AppWindows.shared.showMain() }
    @objc private func openQuickAccess() { quickAccess.show() }
    @objc private func lock() { appState.lock() }
    @objc private func openSettings() {
        NSApp.activate()
        Self.settingsOpener?()
    }
    @objc private func quit() { AppDelegate.quit() }

    /// SwiftUI's own way to open Settings, handed over by `QuitCommands`.
    static var settingsOpener: OpenSettingsAction?
}

/// The menu bar icon: a keyhole in a disc, solid when locked and open when unlocked.
/// A dot at the top right means that something waits for an answer.
enum StatusIcon {
    static func image(isUnlocked: Bool, isWaiting: Bool = false) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            let keyhole = NSBezierPath(ovalIn: NSRect(x: 7, y: 5.2, width: 4, height: 4))
            keyhole.move(to: NSPoint(x: 8.3, y: 8.4))
            keyhole.line(to: NSPoint(x: 9.7, y: 8.4))
            keyhole.line(to: NSPoint(x: 10.5, y: 12.8))
            keyhole.line(to: NSPoint(x: 7.5, y: 12.8))
            keyhole.close()
            NSColor.black.set()
            if isUnlocked {
                let ring = NSBezierPath(ovalIn: NSRect(x: 2.25, y: 2.25, width: 13.5, height: 13.5))
                ring.lineWidth = 1.5
                ring.stroke()
                keyhole.fill()
            } else {
                NSBezierPath(ovalIn: NSRect(x: 1.5, y: 1.5, width: 15, height: 15)).fill()
                NSGraphicsContext.current?.compositingOperation = .destinationOut
                keyhole.fill()
            }
            if isWaiting {
                NSGraphicsContext.current?.compositingOperation = .destinationOut
                NSBezierPath(ovalIn: NSRect(x: 10.3, y: 0, width: 7.7, height: 7.7)).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                NSBezierPath(ovalIn: NSRect(x: 11.3, y: 1, width: 5.7, height: 5.7)).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

/// ⌘Q in the app's own menu. Logging out, shutting down and "Quit" in the Dock don't
/// come through here, so they always end the app.
struct QuitCommands: Commands {
    @Environment(\.openSettings) private var openSettings
    @AppStorage(StatusItemController.Setting.isShown) private var showsIcon = true

    var body: some Commands {
        let _ = StatusItemController.settingsOpener = openSettings
        let keepsRunning = showsIcon && StatusItemController.isShown
        CommandGroup(replacing: .appTermination) {
            Button("Quit Passwards") {
                if keepsRunning { StatusItemController.closeToMenuBar() } else { AppDelegate.quit() }
            }
            .keyboardShortcut("q", modifiers: .command)
            if keepsRunning {
                Button("Quit Completely") { AppDelegate.quit() }
                    .keyboardShortcut("q", modifiers: [.command, .option])
            }
        }
    }
}
