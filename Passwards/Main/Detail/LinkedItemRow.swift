import SwiftUI
import PasswardsCore

extension EnvironmentValues {
    /// The page is in an item's own window, so going elsewhere needs another one.
    @Entry var isItemWindow = false
}

extension VaultStore {
    /// Shows another item from an item page: in the main window, or in a second
    /// window when the page has one of its own.
    func openLinked(_ summary: ItemSummary, fromItemWindow: Bool) {
        if fromItemWindow { ItemActions(store: self, items: [summary]).openInWindow() } else { open(summary.id) }
    }

    /// Goes to a list from an item page.
    func showList(_ filter: SidebarFilter, fromItemWindow: Bool) {
        if fromItemWindow { AppWindows.shared.showMain() }
        show(filter)
    }
}

/// A link to another item: its icon and title, and a click opens it.
struct LinkedItemRow: View {
    let label: String
    let itemID: String
    let store: VaultStore
    var isInCard = true
    @Environment(\.isItemWindow) private var isItemWindow
    @Environment(\.interface) private var interface

    var body: some View {
        if let summary = store.summary(itemID) {
            DetailRow(label: label, actionTitle: "Open", isInCard: isInCard) {
                store.openLinked(summary, fromItemWindow: isItemWindow)
            } value: {
                LinkedRowLabel(summary: summary)
            } menu: {
                Button("Open in New Window") { ItemActions(store: store, items: [summary]).openInWindow() }
            }
        } else {
            VStack(alignment: .leading, spacing: 3) {
                Text(label).font(interface.font(11.5)).foregroundStyle(Theme.fieldLabel)
                Text("Item not found").font(interface.font(14)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, interface(14))
            .padding(.vertical, interface(9))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct LinkedRowLabel: View {
    let summary: ItemSummary
    @Environment(\.interface) private var interface

    var body: some View {
        HStack(spacing: interface(9)) {
            ItemIconView(summary: summary, size: interface(22))
                .accessibilityHidden(true)
            Text(summary.overview.title.isEmpty ? "Untitled" : summary.overview.title).lineLimit(1)
            if summary.trashedAt != nil {
                Text("Deleted").font(interface.font(11.5)).foregroundStyle(.secondary)
            }
        }
    }
}

/// "Sign in with Google": the provider, and the login used there if one is linked.
struct SignInWithRow: View {
    let field: ItemField
    let label: String
    let store: VaultStore
    var isInCard = true
    let copy: () -> Void
    @Environment(\.isItemWindow) private var isItemWindow
    @Environment(\.interface) private var interface

    var body: some View {
        if let summary = field.linkedItemID.flatMap(store.summary) {
            DetailRow(label: label, actionTitle: "Open", isInCard: isInCard) {
                store.openLinked(summary, fromItemWindow: isItemWindow)
            } value: {
                VStack(alignment: .leading, spacing: interface(5)) {
                    Text(field.value)
                    LinkedRowLabel(summary: summary)
                }
            } menu: {
                Button("Open in New Window") { ItemActions(store: store, items: [summary]).openInWindow() }
                Button("Copy Name", action: copy)
            }
        } else {
            DetailRow(label: label, isInCard: isInCard, action: copy) { Text(field.value) } menu: { Button("Copy Name", action: copy) }
        }
    }
}
