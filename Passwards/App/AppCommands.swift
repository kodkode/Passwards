import AppKit
import KeyboardShortcuts
import PasswardsCore
import PasswardsOrchestration
import SwiftUI

/// The menu bar. Item commands act on `VaultStore.commandItems`: the item window in
/// front, or whatever is selected in the main window's list.
struct AppCommands: Commands {
    let appDelegate: AppDelegate

    @Environment(\.openWindow) private var openWindow

    private var appState: AppState { appDelegate.appState }

    var body: some Commands {
        // From here it's there even when the app starts without a window.
        let _ = AppWindows.shared.openWindow = openWindow
        CommandGroup(after: .appSettings) {
            Button("Lock Passwards") { appState.lock() }
                .globalKeyboardShortcut(.lockApp)
                .disabled(appState.phase != .unlocked)
            Button("Quick Access") { appDelegate.quickAccess.toggle() }
                .globalKeyboardShortcut(.toggleQuickAccess)
            Button("Command-Line Tool…") {
                guard let store = appState.openStore else { return }
                AppWindows.shared.showMain()
                store.leavingEditor { store.apply(.init(filter: .developer, developerPage: .commandLine)) }
            }
            .disabled(appState.phase != .unlocked)
        }

        // File items must always be present (disabled when locked), never behind an
        // `if`: a group that starts empty at launch makes SwiftUI skip the File menu
        // of a single-`Window` app for good.
        CommandGroup(replacing: .newItem) { FileItems(appState: appState) }
        CommandGroup(replacing: .saveItem) { SaveItem(appState: appState) }
        CommandGroup(replacing: .importExport) { TransferItems(appState: appState) }

        CommandGroup(after: .textEditing) { FindItems(appState: appState) }
        CommandGroup(replacing: .sidebar) { ViewItems(appState: appState) }
        CommandGroup(replacing: .toolbar) {}
        CommandMenu("Item") { ItemItems(appState: appState) }
        CommandMenu("Account") { AccountItems(appState: appState) }
        // SwiftUI's own entry for the main window, or there would be two.
        CommandGroup(replacing: .singleWindowList) {
            Button("Passwards") { AppWindows.shared.showMain() }
        }
        CommandGroup(replacing: .help) { HelpItems() }
    }
}

/// The store, once the vault is open.
private extension AppState {
    var openStore: VaultStore? { phase == .unlocked ? vaultStore : nil }
}

private struct FileItems: View {
    let appState: AppState

    var body: some View {
        let store = appState.openStore
        Button("New Item…") { store?.requestNewItem() }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(store == nil)
        Button("New Vault…") {
            AppWindows.shared.showMain()
            store?.vaultSheet = .new
        }
        .disabled(store == nil)
        Divider()
        Button("Password Generator…") {
            AppWindows.shared.showMain()
            store?.generatorShown = true
        }
        .disabled(store == nil)
    }
}

private struct SaveItem: View {
    let appState: AppState
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        // Replacing this group also removes the standard Close item.
        Button("Close Window") { NSApp.keyWindow?.performClose(nil) }
            .keyboardShortcut("w", modifiers: .command)
        Button("Save") {
            guard let store = appState.openStore else { return }
            Task { await store.saveEditor() }
        }
        .keyboardShortcut("s", modifiers: .command)
        .disabled(appState.openStore?.editorDraft == nil || AppWindows.shared.front != .main)
    }
}

private struct TransferItems: View {
    let appState: AppState

    var body: some View {
        Group {
            Button("Import…") { act { ImportExport.showImport(appState: appState, store: $0) } }
            Button("Export…") { act { ImportExport.showExport(appState: appState, store: $0) } }
            Divider()
            Button("Save Encrypted Backup…") { Backup.saveBackup(appState: appState) }
        }
        .disabled(appState.phase != .unlocked)
    }

    private func act(_ action: (VaultStore) -> Void) {
        if let store = appState.openStore { action(store) }
    }
}

private struct FindItems: View {
    let appState: AppState

    var body: some View {
        let store = appState.openStore
        Divider()
        Button("Search…") { store?.startSearch() }
            .keyboardShortcut("f", modifiers: .command)
            .disabled(store == nil)
        Button("Find in This List…") { store?.findInList() }
            .keyboardShortcut("f", modifiers: [.command, .option])
            .disabled(store == nil || store?.showsFullPage == true)
    }
}

private struct ViewItems: View {
    let appState: AppState
    @AppStorage("sidebarShown") private var sidebarShown = true
    @AppStorage(SettingsKeys.sidebarShowsCategories) private var showsCategories = false
    @AppStorage(SettingsKeys.sidebarShowsTags) private var showsTags = true
    @AppStorage(SettingsKeys.sidebarShowsDeveloper) private var showsDeveloper = true
    @AppStorage(SettingsKeys.density) private var density = "comfortable"
    @AppStorage(SettingsKeys.interfaceZoom) private var zoom = 1.0

    var body: some View {
        let store = appState.openStore
        Button("Back") { store?.goBack() }
            .keyboardShortcut("[", modifiers: .command)
            .disabled(store?.canGoBack != true)
        Button("Forward") { store?.goForward() }
            .keyboardShortcut("]", modifiers: .command)
            .disabled(store?.canGoForward != true)
        Divider()
        Button(store?.sidebarFloats != true && sidebarShown ? "Hide Sidebar" : "Show Sidebar") { store?.toggleSidebar() }
            .keyboardShortcut("d", modifiers: [.command, .shift])
            .disabled(store == nil)
        Menu("Show in Sidebar") {
            Toggle("Developer", isOn: $showsDeveloper)
            Toggle("Categories", isOn: $showsCategories)
            Toggle("Tags", isOn: $showsTags)
        }
        Menu("Sort By") { if let store { SortMenuItems(store: store) } }
            .disabled(store == nil || store?.isSearchResults == true || store?.showsFullPage == true)
        Divider()
        Picker("Density", selection: $density) {
            Text("Comfortable").tag("comfortable")
            Text("Compact").tag("compact")
        }
        Button("Zoom In") { zoom = InterfaceMetrics.step(from: zoom, up: true) }
            .keyboardShortcut("+", modifiers: .command)
            .disabled(zoom >= InterfaceMetrics.zoomSteps.last!)
        Button("Zoom Out") { zoom = InterfaceMetrics.step(from: zoom, up: false) }
            .keyboardShortcut("-", modifiers: .command)
            .disabled(zoom <= InterfaceMetrics.zoomSteps.first!)
        Button("Actual Size") { zoom = 1 }
            .keyboardShortcut("0", modifiers: .command)
            .disabled(zoom == 1)
        Divider()
    }
}

/// What the main window shows: everything, or one collection.
private struct AccountItems: View {
    let appState: AppState

    var body: some View {
        let store = appState.openStore
        Toggle(store == nil ? "All Vaults" : "All Vaults of \(appState.accountDisplayName)",
               isOn: scope(store, isOn: store?.activeCollection == nil) { $0.selectScope(index: 0) })
            .keyboardShortcut("1", modifiers: .command)
            .disabled(store == nil)
        ForEach(Array((store?.collections ?? []).enumerated()), id: \.element.id) { index, collection in
            Toggle(collection.name, isOn: scope(store, isOn: store?.activeCollectionID == collection.id) { $0.selectScope(index: index + 1) })
                .keyboardShortcut(index < 8 ? KeyboardShortcut(KeyEquivalent(Character("\(index + 2)")), modifiers: .command) : nil)
        }
        Divider()
        Button(store?.collections.isEmpty == false ? "Manage Collections…" : "Create a Collection…") {
            AppWindows.shared.showMain()
            store?.collectionsSheet = CollectionsRequest()
        }
        .disabled(store == nil)
    }

    /// A menu item with a check mark that never turns itself off.
    private func scope(_ store: VaultStore?, isOn: Bool, choose: @escaping (VaultStore) -> Void) -> Binding<Bool> {
        Binding(get: { store != nil && isOn }, set: { _ in
            guard let store else { return }
            AppWindows.shared.showMain()
            choose(store)
        })
    }
}

private struct ItemItems: View {
    let appState: AppState

    var body: some View {
        if let store = appState.openStore {
            items(ItemActions(store: store, items: store.commandItems))
        } else {
            Button("No Item Selected") {}.disabled(true)
        }
    }

    @ViewBuilder
    private func items(_ actions: ItemActions) -> some View {
        let changeable = actions.canChange
        Button("Open in New Window") { actions.openInWindow() }
            .keyboardShortcut("o", modifiers: .command)
            .disabled(actions.single == nil)
        Button("Edit") { actions.edit() }
            .keyboardShortcut("e", modifiers: .command)
            .disabled(!actions.canEdit)
        Divider()
        // ⌘C comes from `itemKeyCommands`, so it still copies text elsewhere.
        Button(actions.copyPrimaryTitle) { actions.copyPrimary() }
            .disabled(actions.single == nil)
        Button("Copy Password") { actions.copyPassword() }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .disabled(!actions.hasPassword)
        Button("Copy One-Time Password") { actions.copyOneTimePassword() }
            .keyboardShortcut("c", modifiers: [.command, .option])
            .disabled(!actions.hasOneTimePassword)
        Button(actions.isRevealed ? "Conceal Passwords" : "Reveal Passwords") { actions.toggleReveal() }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(actions.single == nil)
        Divider()
        Button("Open in Browser") { actions.openWebsite() }
            .disabled(actions.website == nil)
        Button("Open and Fill") { actions.openAndFill() }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(!actions.canOpenAndFill)
        Divider()
        Button(changeable && actions.areFavorites ? "Remove from Favorites" : "Add to Favorites") { actions.toggleFavorite() }
            .disabled(!changeable)
        Button("Move…") { actions.move() }
            .disabled(!changeable)
        Button("Duplicate…") { actions.duplicate() }
            .keyboardShortcut("d", modifiers: .command)
            .disabled(!changeable)
        Divider()
        if actions.areDeleted {
            Button("Restore") { actions.restore() }
        } else {
            Button(actions.areArchived ? "Unarchive" : "Archive") { actions.toggleArchived() }
                .disabled(!changeable)
        }
        let canDelete = changeable || actions.areDeleted
        Button(actions.areDeleted ? "Delete Permanently…" : "Delete") { delete(actions) }
            // Without an item, ⌘⌫ stays free for text fields.
            .keyboardShortcut(canDelete ? KeyboardShortcut(.delete, modifiers: .command) : nil)
            .disabled(!canDelete)
    }

    /// In a text field ⌘⌫ deletes to the start of the line, never the item.
    private func delete(_ actions: ItemActions) {
        if NSApp.currentEvent?.type == .keyDown, let text = NSApp.keyWindow?.firstResponder as? NSTextView, text.isEditable {
            text.doCommand(by: #selector(NSResponder.deleteToBeginningOfLine(_:)))
        } else {
            actions.delete()
        }
    }
}

private struct HelpItems: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Passwards Help") { openWindow(id: "help") }
            .keyboardShortcut("?", modifiers: .command)
        Button("Keyboard Shortcuts") { openWindow(id: ShortcutListView.windowID) }
            .keyboardShortcut("/", modifiers: .command)
    }
}
