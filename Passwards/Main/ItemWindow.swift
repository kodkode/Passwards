import AppKit
import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// One item in a window of its own (⌘O). Only the item's ID identifies the window,
/// and it closes when the vault locks.
struct ItemWindow: View {
    static let sceneID = "item"

    /// The windows about one item: its page, and one of its values in large type.
    @SceneBuilder static func scene(appState: AppState) -> some Scene {
        // Opening the same ID again brings its window forward instead of adding one.
        WindowGroup("Item", id: sceneID, for: String.self) { itemID in
            ItemWindow(appState: appState, itemID: itemID.wrappedValue)
                .interfaceSettings()
        }
        .defaultSize(width: 560, height: 680)
        .restorationBehavior(.disabled)
        .commandsRemoved()
        LargeTypeWindow.scene(appState: appState)
    }

    let appState: AppState
    let itemID: String?
    @AppStorage(SettingsKeys.itemWindowsOnTop) private var staysOnTop = true
    @FocusState private var pageFocused: Bool
    @Environment(\.dismiss) private var dismiss

    private var summary: ItemSummary? {
        guard appState.phase == .unlocked, let itemID else { return nil }
        return appState.vaultStore?.summary(itemID)
    }

    var body: some View {
        ZStack {
            Theme.detailBackground.ignoresSafeArea()
            if let summary, let store = appState.vaultStore {
                let actions = ItemActions(store: store, items: [summary])
                ItemDetailView(store: store, itemID: summary.id)
                    // Holds the keyboard until something on the page is tabbed to.
                    .background { Color.clear.focusable().focused($pageFocused).focusEffectDisabled().accessibilityHidden(true) }
                    .onAppear { pageFocused = true }
                    // As in the list. Selected text keeps ⌘C for itself.
                    .onCommand(#selector(NSText.copy(_:))) { actions.copyPrimary() }
                    .onDeleteCommand { if actions.canChange, !actions.areArchived { actions.toggleArchived() } }
                    .overlay(alignment: .bottom) { ToastHost(store: store, itemWindow: true) }
                    .environment(\.isItemWindow, true)
                    .background(ItemWindowRegistration(itemID: summary.id, staysOnTop: staysOnTop) { store.revealedItemIDs.remove(summary.id) })
                    .navigationTitle(summary.overview.title.isEmpty ? "Untitled" : summary.overview.title)
            }
        }
        .frame(minWidth: 420, minHeight: 360)
        .background(ClosesOnLock(appState: appState))
        // Locked, or the item was deleted for good.
        .onChange(of: summary == nil, initial: true) { _, isGone in if isGone { dismiss() } }
    }
}

/// Tells `AppWindows` which item a window shows, so menu commands act on it.
private struct ItemWindowRegistration: NSViewRepresentable {
    let itemID: String
    let staysOnTop: Bool
    let onClose: () -> Void

    final class RegistrationView: NSView {
        var itemID = ""
        var onClose: () -> Void = {}
        var staysOnTop = false { didSet { window?.level = staysOnTop ? .floating : .normal } }
        private weak var registered: NSWindow?

        override init(frame: NSRect) {
            super.init(frame: frame)
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(stepAside), name: NSWindow.willBeginSheetNotification, object: nil)
            center.addObserver(self, selector: #selector(comeBack), name: NSWindow.didEndSheetNotification, object: nil)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        /// A question in the main window, perhaps about this very item, must not be
        /// hidden behind a window that floats.
        @objc private func stepAside(_ note: Notification) {
            guard let window, window.isVisible, let asking = note.object as? NSWindow, asking !== window, asking.sheetParent == nil, asking.isVisible else { return }
            window.level = .normal
            window.order(.below, relativeTo: asking.windowNumber)
        }

        @objc private func comeBack(_ note: Notification) {
            guard let window, (note.object as? NSWindow)?.sheetParent == nil else { return }
            window.level = staysOnTop ? .floating : .normal
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let registered, registered !== window {
                AppWindows.shared.unregister(registered)
                onClose()
            }
            registered = window
            guard let window else { return }
            AppWindows.shared.register(window, itemID: itemID)
            window.level = staysOnTop ? .floating : .normal
        }
    }

    func makeNSView(context: Context) -> RegistrationView {
        let view = RegistrationView()
        view.itemID = itemID
        view.onClose = onClose
        view.staysOnTop = staysOnTop
        return view
    }
    func updateNSView(_ nsView: RegistrationView, context: Context) {
        if nsView.staysOnTop != staysOnTop { nsView.staysOnTop = staysOnTop }
    }
}
