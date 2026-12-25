import AppKit
import SwiftUI

/// Knows the app's windows by what they are rather than by their order, so "open
/// the main window" can't bring up Help, and an item command can tell whether it's
/// for the main window or for an item's own window.
@Observable
final class AppWindows {
    static let shared = AppWindows()

    enum Kind: Equatable {
        case main
        case item(String)
        /// Settings, Help, Quick Access, or a sheet: item commands are off there.
        case other
    }

    /// The window that has the keyboard, or had it last.
    private(set) var front = Kind.main

    @ObservationIgnored private weak var main: NSWindow?
    @ObservationIgnored private var itemWindows: [ObjectIdentifier: String] = [:]
    /// SwiftUI's own way to open a window, handed over by the main window and `AppCommands`.
    @ObservationIgnored var openWindow: OpenWindowAction?

    private init() {
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: nil) { note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated { AppWindows.shared.becameKey(window) }
        }
        // macOS doesn't always announce that a window has the keyboard back: its password
        // suggestions take it on the lock screen and vanish with the field after a quick
        // Touch ID. So also look after every event.
        NotificationCenter.default.addObserver(forName: NSApplication.didUpdateNotification, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated { AppWindows.shared.becameKey(NSApp.keyWindow) }
        }
        // Nothing may be done to an item in a window that is no longer on screen.
        for name in [NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { note in
                let window = note.object as? NSWindow
                MainActor.assumeIsolated { AppWindows.shared.left(window) }
            }
        }
    }

    private func becameKey(_ window: NSWindow?) {
        guard let window else { return }
        let kind = kind(of: window)
        if front != kind { front = kind }
    }

    private func left(_ window: NSWindow?) {
        guard let window, front != .other, front == kind(of: window) else { return }
        front = .other
    }

    private func kind(of window: NSWindow) -> Kind {
        window === main ? .main : itemWindows[ObjectIdentifier(window)].map(Kind.item) ?? .other
    }

    func register(main window: NSWindow) {
        main = window
        if window.isKeyWindow { front = .main }
    }

    func register(_ window: NSWindow, itemID: String) {
        itemWindows[ObjectIdentifier(window)] = itemID
        if window.isKeyWindow { front = .item(itemID) }
    }

    func unregister(_ window: NSWindow) {
        left(window)
        itemWindows[ObjectIdentifier(window)] = nil
    }

    /// Brings the main window to the front, reopening it if it was closed.
    func showMain() {
        if let main, main.isKeyWindow { return }
        NSApp.activate()
        if let main, main.isVisible || main.isMiniaturized {
            if main.isMiniaturized { main.deminiaturize(nil) }
            main.makeKeyAndOrderFront(nil)
        } else {
            openWindow?(id: "main")
        }
    }
}
