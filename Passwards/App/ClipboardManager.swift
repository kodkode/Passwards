import AppKit
import PasswardsCore
import PasswardsOrchestration

/// Copies values to the pasteboard, marking secrets as concealed (so clipboard
/// managers skip them) and auto-clearing after a timeout if nothing else was
/// copied in the meantime. Secrets also stay on this Mac (no Universal Clipboard).
enum ClipboardManager {
    /// The test app gets its own board, so it can't replace what the user copied.
    static let board = TestMode.isOn ? NSPasteboard(name: .init(TestMode.bundleIdentifier)) : .general

    static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    /// `changeCount` of the most recent concealed (secret) copy we made. Lets
    /// `clearOnLock()` wipe a copied password/Secret Key without clobbering
    /// unrelated clipboard contents the user copied afterwards.
    /// Stored, so the next launch can clear it after a crash.
    private(set) static var lastConcealedChangeCount: Int? {
        get { UserDefaults.standard.object(forKey: changeCountKey) as? Int }
        set { UserDefaults.standard.set(newValue, forKey: changeCountKey) }
    }
    private static let changeCountKey = "lastConcealedChangeCount"

    static var clearAfterSeconds: Int {
        UserDefaults.standard.object(forKey: SettingsKeys.clipboardClearSeconds) as? Int ?? 90
    }

    static func copy(_ value: String, concealed: Bool = false) {
        let pasteboard = board
        pasteboard.prepareForNewContents(with: concealed ? .currentHostOnly : [])
        if concealed {
            pasteboard.setString(value, forType: concealedType)
        }
        pasteboard.setString(value, forType: .string)

        let changeCount = pasteboard.changeCount
        if concealed { lastConcealedChangeCount = changeCount }
        let seconds = clearAfterSeconds
        guard concealed, seconds > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(seconds)) {
            if board.changeCount == changeCount {
                board.clearContents()
            }
        }
    }

    /// Clears the pasteboard on lock or quit if it still holds the secret we last
    /// copied. Locking is the user's "make this machine safe now" action, so a
    /// copied password or Secret Key must not outlive it — independent of the
    /// auto-clear timeout (which may be set to "Never"). Unrelated clipboard
    /// contents copied since are left untouched.
    static func clearOnLock() {
        defer { lastConcealedChangeCount = nil }
        // The type check matters after a restart, when the count starts over.
        guard let changeCount = lastConcealedChangeCount,
              board.changeCount == changeCount,
              board.types?.contains(concealedType) == true else { return }
        board.clearContents()
    }

    /// Protects text the user selects and copies (⌘C, ⌘X, or a menu), such as a
    /// password in the editor. We can't tell what the text is, so all of it is
    /// treated as secret.
    static func protectManualCopies() {
        var countBefore: Int?
        func observe(_ name: Notification.Name, _ action: @escaping @MainActor () -> Void) {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { note in
                guard let selector = (note.userInfo?["MenuItem"] as? NSMenuItem)?.action,
                      selector == #selector(NSText.copy(_:)) || selector == #selector(NSText.cut(_:)) else { return }
                MainActor.assumeIsolated(action) // menus only run on the main thread
            }
        }
        observe(NSMenu.willSendActionNotification) { countBefore = board.changeCount }
        observe(NSMenu.didSendActionNotification) {
            defer { countBefore = nil }
            let pasteboard = board
            guard let before = countBefore, pasteboard.changeCount != before,
                  pasteboard.types?.contains(concealedType) != true,
                  let text = pasteboard.string(forType: .string) else { return }
            copy(text, concealed: true)
        }
    }
}
