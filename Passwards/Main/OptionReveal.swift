import AppKit
import PasswardsCore
import PasswardsOrchestration

/// Shows an item's passwords while Option is held, if that is turned on in Settings.
/// The item page only has to read `VaultStore.revealedItemIDs`.
final class OptionReveal {
    static let settingKey = SettingsKeys.holdOptionToReveal

    private weak var store: VaultStore?
    private var monitor: Any?
    private var waiting: Task<Void, Never>?
    /// The item revealed by holding the key, and so concealed on letting go.
    private var shownID: String?

    /// Once; the events are only those sent to this app.
    func start(_ store: VaultStore) {
        guard monitor == nil else { return }
        self.store = store
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            // A key typed with it, such as ⌥E for an accent, isn't a request to see passwords.
            let isOption = event.type == .flagsChanged && event.modifierFlags.intersection([.command, .shift, .control, .option]) == .option
            MainActor.assumeIsolated { if isOption { self?.optionDown() } else { self?.stop() } }
            return event
        }
        // Letting go of the key isn't reported to an app or window in the background.
        for name in [NSApplication.didResignActiveNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.stop() }
            }
        }
    }

    private func optionDown() {
        guard UserDefaults.standard.bool(forKey: Self.settingKey), waiting == nil, shownID == nil else { return }
        // While typing, Option is for accents and for moving by words.
        if (NSApp.keyWindow?.firstResponder as? NSTextView)?.isEditable == true { return }
        waiting = Task { [weak self] in
            // Long enough not to flash passwords when a shortcut with Option is typed.
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            self?.reveal()
        }
    }

    private func reveal() {
        guard let store, store.appState.phase == .unlocked, let item = ItemActions(store: store, items: store.commandItems).single,
              store.editorPrevious?.id != item.id, store.revealedItemIDs.insert(item.id).inserted else { return }
        shownID = item.id
    }

    /// Let go, another key joined in, another window came up, or the vault locked.
    func stop() {
        waiting?.cancel()
        waiting = nil
        if let shownID { store?.revealedItemIDs.remove(shownID) }
        shownID = nil
    }
}
