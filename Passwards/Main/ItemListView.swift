import AppKit
import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// The middle column.
struct ItemListView: View {
    @Bindable var store: VaultStore
    let pane: FocusState<MainPane?>.Binding
    @State private var emptyTrashConfirm = false
    @State private var fileOver = false
    @FocusState private var findFocused: Bool
    @Environment(\.interface) private var interface

    /// Damaged items that would be in this list. Other lists can't know theirs.
    private var unreadableCount: Int {
        switch store.sidebarSelection {
        case .allItems: store.unreadableItems.values.count { store.scopeVaultIDs?.contains($0) ?? true }
        case .vault(let id): store.unreadableItems.values.count { $0 == id }
        default: 0
        }
    }

    private var unreadableNote: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
            Text((unreadableCount == 1 ? "1 item couldn’t be read." : "\(unreadableCount) items couldn’t be read.") + " Nothing was deleted, and a backup may still have \(unreadableCount == 1 ? "it" : "them").")
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .font(interface.font(12.5))
        .padding(.horizontal, interface(14))
        .padding(.vertical, interface(9))
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        let visible = store.visibleSummaries // worked out once per update
        VStack(spacing: 0) {
            header
            if store.sidebarSelection == .watchtower, let check = store.watchtower.focus { watchtowerHeader(check) }
            if store.listFilterShown { findField(count: visible.count) }
            if unreadableCount > 0 { unreadableNote }
            if visible.isEmpty {
                if store.isLoaded || store.loadFailed { emptyState } else { Spacer() }
            } else {
                list(visible)
            }
        }
        .background(Theme.listBackground)
        .dropDestination(for: URL.self) { urls, _ in
            let files = EditorFiles.usable(urls, store: store)
            guard !files.isEmpty else { return false }
            store.beginNewDocument(from: files)
            return true
        } isTargeted: { isOver in
            // Web links get here too, but only files can be dropped.
            let dragged = NSPasteboard(name: .drag)
            let isWebLink = dragged.canReadObject(forClasses: [NSURL.self])
                && !dragged.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            fileOver = isOver && !isWebLink
        }
        .overlay { if fileOver { FileDropHint() } }
        .confirmationDialog("Empty Recently Deleted?", isPresented: $emptyTrashConfirm, titleVisibility: .visible) {
            Button("Delete All Permanently", role: .destructive) {
                Task { await store.emptyTrash() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently deletes \(countText(store.trashedItems.count)). This can’t be undone.")
        }
        .onChange(of: store.findFocusRequests) { findFocused = true }
    }

    // MARK: Rows

    private struct ListIdentity: Equatable {
        let filter: SidebarFilter
        let check: WatchtowerCheck?
    }

    private func list(_ visible: [ItemSummary]) -> some View {
        let groups = store.grouped(visible)
        let details = store.searchDetails()
        let marked = store.markedWords
        let selected = visible.filter { store.selection.ids.contains($0.id) }
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    Color.clear.frame(height: 0).id("top")
                    // By position: a header can come twice ("A", "Æ", "A").
                    ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                        if let header = group.header { groupHeader(header) }
                        ForEach(group.items) { row($0, detail: details[$0.id], marked: marked, selected: selected) }
                    }
                    Text(countText(visible.count))
                        .font(interface.font(12))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
            }
            .focusable()
            .focused(pane, equals: .list)
            .focusEffectDisabled()
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Items, \(countText(visible.count))")
            .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                store.moveSelection(by: press.key == .downArrow ? 1 : -1, extending: press.modifiers.contains(.shift))
                return .handled
            }
            .onKeyPress(keys: [.home, .end], phases: .down) { press in
                store.moveSelection(by: press.key == .home ? -visible.count : visible.count, extending: press.modifiers.contains(.shift))
                return .handled
            }
            .onKeyPress(.leftArrow) { pane.wrappedValue = .sidebar; return .handled }
            .onKeyPress(keys: [.rightArrow, .return, .space], phases: .down) { _ in
                guard store.selectedItemID != nil else { return .ignored }
                pane.wrappedValue = .detail
                return .handled
            }
            .itemKeyCommands(store)
            .onCommand(#selector(NSResponder.selectAll(_:))) { store.selectAll() }
            // A new list starts at the top; an item opened from elsewhere is scrolled to.
            .onChange(of: ListIdentity(filter: store.sidebarSelection, check: store.watchtower.focus)) {
                proxy.scrollTo(store.selectedItemID ?? "top", anchor: store.selectedItemID == nil ? .top : .center)
            }
            .onChange(of: store.selection.cursor) { _, cursor in
                if let cursor, !store.selection.ids.isEmpty { proxy.scrollTo(cursor) }
            }
            .onAppear { if let id = store.selectedItemID { proxy.scrollTo(id, anchor: .center) } }
        }
    }

    private func groupHeader(_ title: String) -> some View {
        Text(title)
            .font(interface.font(11.5, .semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 21)
            .padding(.top, 8)
            .frame(height: interface.listHeaderHeight)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ summary: ItemSummary, detail: String?, marked: SearchQuery?, selected: [ItemSummary]) -> some View {
        let isSelected = store.selection.ids.contains(summary.id)
        let actions = ItemActions(store: store, items: isSelected && selected.count > 1 ? selected : [summary])
        return ItemListRow(summary: summary, detail: detail, marked: marked, isSelected: isSelected)
            .id(summary.id)
            .onTapGesture {
                let event = NSApp.currentEvent
                pane.wrappedValue = .list
                store.click(summary.id, modifiers: .init(clickFlags: event?.modifierFlags ?? []))
                if event?.clickCount == 2 { actions.openInWindow() }
            }
            .onDrag {
                store.dragProvider(for: actions.items)
            } preview: {
                dragPreview(actions.items)
            }
            .contextMenu { ItemActionsMenu(actions: actions) }
            .accessibilityActions { ItemActionsMenu(actions: actions) }
            .accessibilityAction { // VoiceOver doesn't use the tap gesture. Last, or a menu action takes its place.
                pane.wrappedValue = .list
                store.click(summary.id)
            }
    }

    private func dragPreview(_ items: [ItemSummary]) -> some View {
        HStack(spacing: 8) {
            if let first = items.first { ItemIconView(summary: first, size: 24) }
            Text(items.count == 1 ? items.first?.overview.title ?? "" : "\(items.count) items")
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
        }
        .padding(8)
        .background(Theme.sidebarBackground, in: RoundedRectangle(cornerRadius: 8))
    }

    private func countText(_ count: Int) -> String { count == 1 ? "1 item" : "\(count) items" }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 0) {
            categoryMenu
            Spacer(minLength: 8)

            if store.sidebarSelection == .trash && !store.trashedItems.isEmpty {
                Button {
                    emptyTrashConfirm = true
                } label: {
                    Image(systemName: "trash").headerIcon(interface)
                }
                .buttonStyle(.plain)
                .help("Empty Recently Deleted")
                .accessibilityLabel("Empty Recently Deleted")
            }

            Button {
                if store.listFilterShown { closeFind() } else { store.findInList() }
            } label: {
                FindInListIcon().zoomed(interface, width: 18).headerIcon(interface)
            }
            .buttonStyle(.plain)
            .help("Find in This List (⌥⌘F)")
            .accessibilityLabel("Find in This List")

            if !store.isSearchResults {
                Menu {
                    SortMenuItems(store: store)
                } label: {
                    SortIcon().zoomed(interface, width: 16).headerIcon(interface)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Sort")
                .accessibilityLabel("Sort")
            }
        }
        .padding(.leading, 21)
        .padding(.trailing, 6)
        .frame(height: interface(54))
    }

    @ViewBuilder
    private var categoryMenu: some View {
        if case .category(let category) = store.sidebarSelection {
            Text(category.displayName).font(interface.font(14.5)).lineLimit(1).accessibilityAddTraits(.isHeader)
        } else {
            Menu {
                Toggle("All Categories", isOn: Binding(get: { store.categoryFilter == nil }, set: { _ in store.categoryFilter = nil }))
                Divider()
                ForEach(store.listCategories) { category in
                    Toggle(isOn: Binding(
                        get: { store.categoryFilter == category },
                        set: { store.categoryFilter = $0 ? category : nil }
                    )) {
                        Label { Text(category.displayName) } icon: { CategoryTile.image(category) }
                    }
                }
            } label: {
                HStack(spacing: interface(5)) {
                    CategoriesIcon().zoomed(interface, width: 14)
                    Text(store.categoryFilter?.displayName ?? "All Categories")
                        .font(interface.font(14.5))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(interface.font(10, .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.leading, interface(9))
                }
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
        }
    }

    /// Which check the list belongs to, and the way back to the Watchtower page.
    private func watchtowerHeader(_ check: WatchtowerCheck) -> some View {
        Button {
            store.show(.watchtower)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "chevron.left").font(interface.font(10, .bold))
                Text(check.displayName).font(interface.font(13, .semibold)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: interface(30))
            .background(Theme.fieldCard, in: RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.fieldCardBorder, lineWidth: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Back to Watchtower")
        .accessibilityLabel("Back to Watchtower. Showing \(check.displayName)")
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }

    private func findField(count: Int) -> some View {
        HStack(spacing: 6) {
            TextField("", text: $store.listFilterText, prompt: Text("Find in \(store.listTitle)"))
                .textFieldStyle(.plain)
                .font(interface.font(13))
                .focused($findFocused)
                .accessibilityLabel("Find in \(store.listTitle)")
                .onExitCommand(perform: closeFind)
                .onKeyPress(.downArrow) {
                    store.focusList() ? .handled : .ignored
                }
            if !store.listFilterText.isEmpty {
                Text("\(count)")
                    .font(interface.font(12))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(countText(count))
            }
            Button(action: closeFind) {
                Image(systemName: "xmark.circle.fill").font(interface.font(12)).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close Find")
        }
        .padding(.horizontal, 9)
        .frame(height: interface(28))
        .background(Theme.searchField, in: RoundedRectangle(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.searchFieldBorder, lineWidth: 1) }
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
        .onAppear { findFocused = true }
    }

    private func closeFind() {
        store.listFilterText = ""
        store.listFilterShown = false
        pane.wrappedValue = .list
    }

    // MARK: Empty lists

    private var emptyState: some View {
        let reason = emptyReason
        return VStack(spacing: 12) {
            Spacer()
            Image(systemName: reason.symbol)
                .font(interface.font(34))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            Text(reason.text)
                .font(interface.font(13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let action = reason.action {
                Button(action.title, action: action.run)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .padding()
    }

    /// What really makes the list empty, and the way out where there is one.
    private var emptyReason: (symbol: String, text: String, action: (title: String, run: () -> Void)?) {
        if store.loadFailed {
            return ("exclamationmark.triangle", "Your items couldn’t be read. They are still on this Mac.", ("Try Again", { Task { await store.load() } }))
        }
        if !store.listFilterText.isEmpty {
            return ("magnifyingglass", "Nothing in this list matches “\(store.listFilterText)”.", ("Clear", closeFind))
        }
        if let category = store.categoryFilter {
            return ("square.grid.2x2", "No \(category.displayName) items in \(store.listTitle).",
                    ("Show All Categories", { store.categoryFilter = nil }))
        }
        let newItem = ("New Item", { store.requestNewItem() })
        switch store.sidebarSelection {
        case .search: return ("magnifyingglass", "No items match your search.\nArchived and deleted items aren’t searched.", nil)
        case .trash: return ("trash", "Nothing deleted recently.\nDeleted items stay here for 30 days.", nil)
        case .archive: return ("archivebox", "No archived items.\nArchived items are left out of lists and search.", nil)
        case .favorites: return ("star", "No favorites yet.\nDrag items to Favorites in the sidebar, or choose Add to Favorites in an item’s menu.", nil)
        case .watchtower: return ("checkmark.shield", "Nothing to fix here.", ("Back to Watchtower", { store.show(.watchtower) }))
        case .vault: return ("lock.square", "\(store.listTitle) is empty.", newItem)
        case .tag: return ("tag", "No items have this tag.", nil)
        case .category(let category): return (category.symbolName, "No \(category.displayName) items.", newItem)
        case .moved: return ("arrowshape.turn.up.right", "The moved items aren’t here any more.", ("Show All Items", { store.show(.allItems) }))
        case .unsent: return ("icloud", "Everything is in iCloud.", nil)
        case .allItems where store.activeCollection != nil:
            return ("square.stack", "No items in \(store.listTitle).", newItem)
        case .allItems, .developer: return ("square.grid.2x2", "No items yet.", newItem)
        }
    }
}

/// The sort choices, for the button above the list and the View menu.
struct SortMenuItems: View {
    @Bindable var store: VaultStore

    var body: some View {
        let count = store.visibleSummaries.count
        Picker(count == 1 ? "1 item" : "\(count) items", selection: $store.sortKey) {
            ForEach(SortKey.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.inline)
        let directions = store.sortKey.directions
        Picker("Order", selection: $store.sortAscending) {
            Text(directions.0).tag(true)
            Text(directions.1).tag(false)
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }
}

private extension View {
    func headerIcon(_ interface: InterfaceMetrics) -> some View {
        font(interface.font(14, .medium))
            .foregroundStyle(.primary.opacity(0.85))
            .frame(width: interface(32), height: interface(28))
            .contentShape(Rectangle())
    }

    /// For the drawn icons, all 14 points high.
    func zoomed(_ interface: InterfaceMetrics, width: CGFloat) -> some View {
        scaleEffect(interface.zoom).frame(width: interface(width), height: interface(14))
    }
}

extension EventModifiers {
    /// The modifiers that change what a click on a row selects.
    init(clickFlags flags: NSEvent.ModifierFlags) {
        self = []
        if flags.contains(.command) { insert(.command) }
        if flags.contains(.shift) { insert(.shift) }
    }
}

struct ItemListRow: View {
    let summary: ItemSummary
    /// Shown instead of the subtitle in search results.
    var detail: String?
    /// The words to mark in both lines.
    var marked: SearchQuery?
    let isSelected: Bool
    @Environment(\.interface) private var interface

    private var title: String { summary.overview.title.isEmpty ? "Untitled" : summary.overview.title }
    private var secondLine: String { detail ?? summary.overview.subtitle }

    var body: some View {
        HStack(spacing: interface(13)) {
            ItemIconView(summary: summary, size: interface.listIconSize)
                .overlay(alignment: .bottomTrailing) { if summary.overview.isFavorite { star } }
            VStack(alignment: .leading, spacing: interface.isCompact ? 0 : 1) {
                Text(marking(title))
                    .font(interface.font(interface.isCompact ? 14.5 : 16.5))
                    .foregroundStyle(isSelected ? .white : .primary)
                    .lineLimit(1)
                if !secondLine.isEmpty {
                    Text(marking(secondLine))
                        .font(interface.font(interface.isCompact ? 11.5 : 12.5))
                        .foregroundStyle(isSelected ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(height: interface.listRowHeight)
        .background(isSelected ? Theme.accent : .clear, in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
        .padding(.horizontal, 7.5)
        .accessibilityElement()
        .accessibilityLabel([title, secondLine, summary.overview.isFavorite ? "Favorite" : ""].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private func marking(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        guard let marked else { return result }
        for found in marked.matches(in: text) {
            guard let range = Range(found, in: result) else { continue }
            result[range].backgroundColor = isSelected ? .white.opacity(0.28) : Theme.foundText
        }
        return result
    }

    private var star: some View {
        Image(systemName: "star.fill")
            .font(interface.font(11))
            .foregroundStyle(Color(.sRGB, red: 1, green: 0.66, blue: 0.05))
            .background {
                Image(systemName: "star.fill")
                    .font(interface.font(15))
                    .foregroundStyle(isSelected ? Theme.accent : Theme.listBackground)
            }
            .offset(x: 3, y: 2)
    }
}

/// Over the list while a file is held above it.
private struct FileDropHint: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "doc.badge.plus").font(.system(size: 30))
            Text("Drop to create a Document").font(.system(size: 13, weight: .medium))
        }
        .foregroundStyle(Theme.link)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.listBackground.opacity(0.9))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [7, 5])).padding(8) }
        .allowsHitTesting(false)
    }
}

/// An item's icon: its own picture or symbol, else its website's, else its category's.
struct ItemIconView: View {
    let summary: ItemSummary
    var size: CGFloat = 32

    var body: some View {
        if let id = summary.overview.iconAttachmentID, let picture = ItemPictures.shared.picture(id) {
            Image(nsImage: picture)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.235, style: .continuous))
                .accessibilityHidden(true)
        } else if let symbol = summary.overview.iconSymbol, !symbol.isEmpty {
            CustomIconView(symbol: symbol, colorToken: summary.overview.iconColor ?? summary.overview.category.colorToken, size: size)
        } else if let url = summary.overview.allWebsites.first, !url.isEmpty {
            FaviconView(urlString: url, fallback: summary.overview.category, size: size, title: summary.overview.title)
        } else {
            CategoryIconView(category: summary.overview.category, size: size)
        }
    }
}
