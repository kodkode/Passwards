import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// The page of one item, in the main window and in an item's own window. It keeps
/// up with every change to the item: edits, sync, moving, archiving, deleting.
struct ItemDetailView: View {
    let store: VaultStore
    let itemID: String

    @State private var item: VaultItem?
    @State private var isUnreadable = false
    @State private var reveal = RevealState()
    @State private var sheet: ItemSheet?
    @AppStorage(SettingsKeys.alwaysShowPasswords) private var alwaysShowPasswords = false
    @Environment(\.interface) private var interface

    /// nil once the item is gone for good or the vault is locked.
    private var summary: ItemSummary? { store.summary(itemID) }

    var body: some View {
        VStack(spacing: 0) {
            if let summary {
                ItemPageBar(summary: summary, store: store)
                if let item {
                    page(item, summary)
                } else {
                    placeholder
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.detailBackground)
        .task(id: summary) { await load() }
        .onChange(of: alwaysShowPasswords || store.revealedItemIDs.contains(itemID), initial: true) { _, all in reveal.all = all }
        .sheet(item: $sheet) { sheet in
            if let item { content(of: sheet, item) }
        }
        .onLock(store.appState) {
            sheet = nil
            item = nil
        }
    }

    private func page(_ item: VaultItem, _ summary: ItemSummary) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: interface(24)) {
                ItemBanners(summary: summary, store: store, fix: fix)
                ItemPageContent(item: item, store: store, reveal: $reveal) { sheet = $0 }
                ItemFooter(item: item) { sheet = $0 }
            }
            .padding(.horizontal, interface(24))
            .padding(.vertical, interface(22))
            .frame(maxWidth: interface(760), alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private var placeholder: some View {
        if isUnreadable {
            VStack(spacing: 12) {
                Text("This item couldn’t be opened").font(interface.font(15, .semibold))
                Button("Try Again") { Task { await load() } }.buttonStyle(.transferSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Color.clear // it takes a moment, too short for a spinner
        }
    }

    @ViewBuilder private func content(of sheet: ItemSheet, _ item: VaultItem) -> some View {
        switch sheet {
        case .history: ItemHistorySheet(store: store, item: item)
        case .passwordHistory: PasswordHistorySheet(store: store, item: item)
        case .token(let id):
            TokenSheet(field: item.details.field(id) ?? ItemField(label: "", kind: .text), itemID: item.id, store: store)
        case .exportKey(let id):
            ExportKeySheet(privateKey: item.details.field(id)?.value ?? "", itemID: item.id, title: item.overview.title, store: store)
        }
    }

    private func load() async {
        let fresh = summary == nil ? nil : await store.item(id: itemID)
        guard !Task.isCancelled else { return } // a newer load is on its way
        item = fresh
        isUnreadable = fresh == nil
        if fresh == nil { sheet = nil } // it would be empty
    }

    // MARK: Watchtower

    private func fix(_ action: WatchtowerAlert.Action) {
        guard let item else { return }
        switch action {
        case .changePassword(let website):
            edit(item, andOpen: website)
        case .addOneTimePassword(let guide):
            edit(item, andOpen: guide)
        case .useHTTPS:
            Task { await useHTTPS(item) }
        case .reviewDuplicates:
            AppWindows.shared.showMain()
            store.leavingEditor { store.apply(VaultStore.Place(filter: .watchtower, check: .duplicateItems)) }
        }
    }

    /// The website waits, like the editor, for the answer about another open edit.
    private func edit(_ item: VaultItem, andOpen website: URL?) {
        let begin = {
            store.beginEditing(item)
            if let website { ItemActions.open(website, store: store) }
        }
        if store.editorPrevious?.id == item.id { begin() } else { store.leavingEditor(begin) }
    }

    private func useHTTPS(_ item: VaultItem) async {
        var edited = item
        edited.details.useHTTPS()
        if await store.save(edited, previous: item) { store.showToast("Address changed to https") }
    }
}
