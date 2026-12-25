import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// The right side of the main window: the editor while one is open, otherwise the
/// selected item, a summary of several, or a full-width page.
struct DetailPane: View {
    let store: VaultStore
    let appState: AppState
    let scroll: ItemPageScroll

    var body: some View {
        if let draft = store.editorItem, store.editorDraft != nil {
            ItemEditView(store: store, draft: draft).id(draft.id)
                .disabled(store.isSavingEditor) // what is typed now wouldn't be saved
        } else if let id = store.selectedItemID {
            ItemDetailView(store: store, itemID: id).id(id)
                .modifier(ItemPageScrolling(scroll: scroll, itemID: id))
        } else if store.selection.ids.count > 1 {
            SelectionSummary(actions: ItemActions(store: store, items: store.selectedSummaries))
        } else if store.showsFullPage {
            if store.sidebarSelection == .developer {
                DeveloperView(appState: appState)
            } else {
                WatchtowerDashboardView(store: store)
            }
        } else if store.sidebarSelection == .watchtower {
            WatchtowerDashboardView(store: store)
        } else {
            LogoEmptyIllustration()
        }
    }
}

/// Scrolls the item page with ↑ and ↓ while the pane has the keyboard.
@Observable
final class ItemPageScroll {
    fileprivate var position = ScrollPosition()
    @ObservationIgnored fileprivate var offset: CGFloat = 0

    func move(by distance: CGFloat) { position.scrollTo(y: max(offset + distance, 0)) }
}

private struct ItemPageScrolling: ViewModifier {
    @Bindable var scroll: ItemPageScroll
    let itemID: String

    func body(content: Content) -> some View {
        content
            .scrollPosition($scroll.position)
            .onScrollGeometryChange(for: CGFloat.self, of: \.contentOffset.y) { scroll.offset = $1 }
            .onChange(of: itemID) { // the next page starts at its top
                scroll.position = ScrollPosition()
                scroll.offset = 0
            }
    }
}

/// What the detail pane shows while several items are selected.
private struct SelectionSummary: View {
    let actions: ItemActions
    @Environment(\.interface) private var interface

    var body: some View {
        VStack(spacing: interface(18)) {
            icons
            Text("\(actions.items.count) items selected")
                .font(interface.font(20, .bold))
                .accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { mainButtons; otherButtons }
                VStack(spacing: 8) {
                    HStack(spacing: 8) { mainButtons }
                    HStack(spacing: 8) { otherButtons }
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.detailBackground)
    }

    @ViewBuilder private var mainButtons: some View {
        if actions.areDeleted {
            button("Restore", "arrow.uturn.backward") { actions.restore() }
        } else if actions.canChange {
            button(actions.areFavorites ? "Unfavorite" : "Favorite", actions.areFavorites ? "star.slash" : "star") {
                actions.toggleFavorite()
            }
            button("Move…", "arrowshape.turn.up.right") { actions.move() }
            button("Duplicate", "plus.square.on.square") { actions.duplicate() }
        }
    }

    @ViewBuilder private var otherButtons: some View {
        if actions.areDeleted {
            button("Delete Permanently…", "trash", isDestructive: true) { actions.deletePermanently() }
        } else if actions.canChange {
            button(actions.areArchived ? "Unarchive" : "Archive", "archivebox") { actions.toggleArchived() }
            button("Delete", "trash", isDestructive: true) { actions.trash() }
        }
    }

    /// The first few items, fanned out.
    private var icons: some View {
        HStack(spacing: interface(-14)) {
            ForEach(Array(actions.items.prefix(5).enumerated()), id: \.element.id) { index, item in
                ItemIconView(summary: item, size: interface(46))
                    .background {
                        RoundedRectangle(cornerRadius: interface(13)).fill(Theme.detailBackground).padding(-3)
                    }
                    .zIndex(Double(-index))
            }
        }
        .accessibilityHidden(true)
    }

    private func button(_ title: String, _ symbol: String, isDestructive: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(interface.font(16)).frame(height: interface(20))
                Text(title.replacingOccurrences(of: " Permanently…", with: "…")).font(interface.font(12)).lineLimit(1).fixedSize()
            }
            .foregroundStyle(isDestructive ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
            .frame(minWidth: interface(68))
            .padding(.vertical, 10)
            .background(Theme.fieldCard, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.fieldCardBorder, lineWidth: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}
