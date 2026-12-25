import Foundation
import KeyboardShortcuts
import PasswardsOrchestration

extension KeyboardShortcuts.Name {
    /// Brings the main window to the front. Not set until the user picks keys.
    static let showApp = Self("showApp")

    static let configurable: [KeyboardShortcuts.Name] = [.toggleQuickAccess, .lockApp, .showApp]
}

/// The shortcuts that can't be changed, as listed in Settings.
enum ShortcutCatalog {
    typealias Group = (title: String, rows: [(action: String, keys: String)])

    static var fixed: [Group] {[
        ("Finding things", [
            ("Search all items", "⌘F"),
            ("Show all results", "⌘↩"),
            ("Find in this list", "⌥⌘F"),
            ("Back, forward", "⌘[  ⌘]"),
            ("Move between sidebar, list and item", "←  →"),
            ("Select more items", "⇧↑  ⇧↓"),
            ("Select all items", "⌘A"),
        ]),
        ("Items", [
            ("New item", "⌘N"),
            ("Edit", "⌘E"),
            ("Save, cancel", "⌘S  esc"),
            ("Open in new window", "⌘O"),
            ("Move to Archive", "⌫"),
            ("Delete", "⌘⌫"),
            ("Duplicate", "⌘D"),
        ]),
        ("Copy and fill", [
            ("Copy username", "⌘C"),
            ("Copy password", "⇧⌘C"),
            ("Copy one-time password", "⌥⌘C"),
            ("Reveal or conceal passwords", "⌘R"),
        ] + (UserDefaults.standard.bool(forKey: SettingsKeys.holdOptionToReveal) ? [("Reveal passwords while held", "⌥")] : []) + [
            ("Open website and fill", "⇧⌘F"),
        ]),
        ("View", [
            ("Show or hide sidebar", "⇧⌘D  ⌃⌘S"),
            ("Zoom in, out, actual size", "⌘+  ⌘−  ⌘0"),
            ("All vaults, collections", "⌘1  ⌘2 – ⌘9"),
            ("Quit", "⌘Q"),
            ("Quit completely, with the menu bar icon on", "⌥⌘Q"),
            ("Settings", "⌘,"),
            ("Shortcut list", "⌘/"),
        ]),
        ("Quick Access", [
            ("Search all vaults, a collection", "⌘1  ⌘2 – ⌘9"),
            ("Show an item’s actions", "→"),
            ("Copy username, password, one-time password", "⌘C  ⇧⌘C  ⌥⌘C"),
            ("Open website and fill", "⌥↩"),
            ("Open in new window", "⌘O"),
            ("Show in Passwards", "⇧⌘O"),
        ]),
    ]}
}
