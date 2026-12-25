import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// The parts of the main window the keyboard can be in. ← and → move between them.
enum MainPane: Hashable {
    case search, sidebar, list, detail
}

/// The three-pane main window: sidebar · item list · detail, with a flat top bar
/// over the last two. Column widths and colors follow 1P8 (see `WindowMetrics`).
struct MainWindow: View {
    let appState: AppState
    @State private var store: VaultStore
    @FocusState private var pane: MainPane?
    /// The pane with a ring: only when the keyboard went there, as a click shows by itself.
    @State private var ringed: MainPane?
    @State private var itemPageScroll = ItemPageScroll()
    @AppStorage("sidebarShown") private var sidebarShown = true
    @AppStorage("sidebarWidth") private var sidebarWidth = 257.0
    @AppStorage("listWidth") private var listWidth = 301.0
    @Environment(\.interface) private var interface

    init(appState: AppState) {
        self.appState = appState
        _store = State(initialValue: appState.ensureVaultStore())
    }

    var body: some View {
        GeometryReader { window in
            let columns = ColumnLayout(window: window.size.width, sidebar: sidebarWidth, list: listWidth, zoom: interface.zoom)
            layout(columns)
                .onChange(of: columns.isNarrow, initial: true) { _, isNarrow in
                    store.sidebarFloats = isNarrow
                    store.floatingSidebarShown = false
                    store.accountMenuShown = false
                }
        }
        .overlay(alignment: .topLeading) { sidebarToggle }
        .overlay(alignment: .bottom) { ToastHost(store: store, itemWindow: false) }
        .overlayPreferenceValue(AccountHeaderBounds.self) { bounds in
            if store.accountMenuShown, let bounds {
                GeometryReader { AccountMenuPanel(store: store, appState: appState, header: $0[bounds]) }
            }
        }
        .background(Theme.sidebarBackground)
        .ignoresSafeArea()
        .onChange(of: store.place) { store.recordPlace() }
        .onChange(of: store.searchFocusRequests) { pane = .search }
        .onChange(of: pane) { _, new in
            let event = NSApp.currentEvent?.type
            ringed = event == .keyDown || event == .keyUp ? new : nil
            if new != nil { store.accountMenuShown = false } // e.g. ⌘F
        }
        // Archiving or going back replaces the item page, which would lose the keyboard.
        .onChange(of: store.selectedItemID) { if pane == .detail, store.editorDraft == nil { Task { if pane == nil || pane == .detail { pane = .list } } } }
        .onChange(of: store.editorDraft == nil) { _, isClosed in if isClosed { Task { if pane == nil { pane = .list } } } }
        .onChange(of: store.selection) { if NSApp.currentEvent?.type != .keyDown { ringed = nil } }
        .onChange(of: store.accountMenuShown) { _, isShown in if !isShown, pane == nil { pane = .sidebar } }
        // Later, as the list may only just be appearing.
        .onChange(of: store.listFocusRequests) { Task { pane = .list } }
        .modifier(MainWindowDialogs(store: store))
    }

    private func layout(_ columns: ColumnLayout) -> some View {
        let docked = sidebarShown && !columns.isNarrow
        return HStack(spacing: 0) {
            if docked { sidebar(columns).zIndex(1) }
            VStack(spacing: 0) {
                TopBar(store: store, scopeName: store.activeCollection?.name ?? appState.accountDisplayName, pane: $pane)
                    .padding(.leading, docked ? 0 : WindowMetrics.windowControlsWidth)
                    .background(Theme.sidebarBackground)
                content(columns, docked: docked)
            }
        }
        .overlayPreferenceValue(SearchFieldBounds.self) { bounds in
            if store.searchPanelShown, let bounds {
                GeometryReader { SearchPanel(store: store, field: $0[bounds]) }
            }
        }
        .overlay(alignment: .leading) {
            if !docked, !store.floatingSidebarShown, !store.draggedItemIDs.isEmpty {
                // Items dragged to the edge bring out the hidden sidebar.
                Color.clear
                    .frame(width: 12)
                    .onDrop(of: [VaultStore.dragType], isTargeted: Binding(get: { false }, set: { if $0 { store.floatingSidebarShown = true } })) { _ in false }
                    .accessibilityHidden(true)
            }
            if store.floatingSidebarShown {
                ZStack(alignment: .leading) {
                    Color.black.opacity(0.35)
                        .onTapGesture { store.floatingSidebarShown = false }
                        .accessibilityHidden(true)
                    sidebar(columns).onExitCommand { store.floatingSidebarShown = false }
                }
            }
        }
    }

    private func sidebar(_ columns: ColumnLayout) -> some View {
        SidebarView(store: store, appState: appState, pane: $pane)
            .overlay { PaneRing(isShown: ringed == .sidebar) }
            .frame(width: columns.sidebar)
            .overlay(alignment: .trailing) {
                ColumnResizer(width: $sidebarWidth, shown: columns.sidebar, zoom: interface.zoom, range: ColumnLayout.sidebarRange)
                    .offset(x: 4)
            }
    }

    private func content(_ columns: ColumnLayout, docked: Bool) -> some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: docked ? 8 : 0)
        return HStack(spacing: 0) {
            if !store.showsFullPage {
                ItemListView(store: store, pane: $pane)
                    .overlay { PaneRing(isShown: ringed == .list) }
                    .frame(width: columns.list)
                Theme.columnDivider
                    .frame(width: 1)
                    .overlay {
                        ColumnResizer(width: $listWidth, shown: columns.list, zoom: interface.zoom, range: ColumnLayout.listRange)
                    }
                    .zIndex(1)
            }
            DetailPane(store: store, appState: appState, scroll: itemPageScroll)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .focusEffectDisabled(false)
                .focusable(store.selectedItemID != nil && store.editorDraft == nil)
                .focused($pane, equals: .detail)
                .focusEffectDisabled()
                .overlay { PaneRing(isShown: ringed == .detail) }
                .onMoveCommand(perform: store.editorDraft != nil ? nil : { direction in
                    switch direction {
                    case .left: pane = .list
                    case .up: itemPageScroll.move(by: -interface(60))
                    case .down: itemPageScroll.move(by: interface(60))
                    default: break
                    }
                })
                .itemKeyCommands(store, isOn: store.editorDraft == nil)
        }
        .background(Theme.listBackground)
        .clipShape(shape)
        .overlay {
            // Only the top and left edges show; the others fall outside the window.
            shape.strokeBorder(Theme.contentEdge, lineWidth: 1)
                .padding([.trailing, .bottom], -1)
                .allowsHitTesting(false)
        }
        .clipped()
    }

    private var sidebarToggle: some View {
        let isShown = store.sidebarFloats ? store.floatingSidebarShown : sidebarShown
        return Button {
            store.toggleSidebar()
        } label: {
            Image(systemName: "sidebar.left")
                .font(.system(size: 14))
                .foregroundStyle(.primary.opacity(0.75))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isShown ? "Hide Sidebar (⇧⌘D)" : "Show Sidebar (⇧⌘D)")
        .accessibilityLabel(isShown ? "Hide Sidebar" : "Show Sidebar")
        // The account button shows it when the sidebar is there.
        .popover(isPresented: Binding(get: { store.generatorShown && !isShown }, set: { store.generatorShown = $0 }), arrowEdge: .bottom) {
            GeneratorPopover(context: .standalone)
        }
        .offset(x: 89, y: WindowMetrics.topBarCenter - 14)
    }
}

/// Shows which pane the keyboard is in.
private struct PaneRing: View {
    let isShown: Bool

    var body: some View {
        if isShown {
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(Theme.focusRing, lineWidth: 2.5)
                .padding(2)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// Every sheet, question and alert of the main window.
private struct MainWindowDialogs: ViewModifier {
    @Bindable var store: VaultStore
    /// The moves that waited for the question being closed. Its buttons and its
    /// closing may come in either order.
    @State private var closedMoves: [() -> Void] = []

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $store.newItemShown) { NewItemCategoryPicker(store: store) }
            .sheet(item: $store.vaultPicker) { VaultPickerSheet(store: store, request: $0) }
            .sheet(item: $store.collectionsSheet) { CollectionsSheet(store: store, request: $0) }
            .sheet(isPresented: $store.profileShown) { ProfileSheet(store: store) }
            .sheet(item: $store.vaultSheet) { sheet in
                switch sheet {
                case .new: NewVaultSheet(store: store)
                case .edit(let vault): NewVaultSheet(store: store, vault: vault)
                case .delete(let vault): DeleteVaultSheet(store: store, vault: vault)
                }
            }
            .confirmationDialog("Save your changes first?", isPresented: isShown { !store.afterEditor.isEmpty } hide: {
                closedMoves = store.afterEditor
                store.afterEditor = []
            }, titleVisibility: .visible) {
                Button("Save") { answer(.save) }
                Button("Discard Changes", role: .destructive) { answer(.discard) }
                Button("Keep Editing", role: .cancel) { answer(.keepEditing) }
            } message: {
                Text("You’re still editing \(editedTitle).")
            }
            .confirmationDialog(deleteQuestion, isPresented: isShown { !store.deleteConfirmation.isEmpty } hide: {
                store.deleteConfirmation = []
            }, titleVisibility: .visible) {
                let ids = store.deleteConfirmation.map(\.id)
                Button("Delete Permanently", role: .destructive) { Task { await store.deletePermanently(itemIDs: ids) } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This can’t be undone.")
            }
            .alert("That didn’t work", isPresented: isShown { store.errorMessage != nil } hide: { store.errorMessage = nil }) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(store.errorMessage ?? "")
            }
    }

    private func isShown(_ shown: @escaping @MainActor () -> Bool, hide: @escaping @MainActor () -> Void) -> Binding<Bool> {
        Binding(get: shown, set: { if !$0 { hide() } })
    }

    private func answer(_ choice: VaultStore.LeaveChoice) {
        let moves = store.afterEditor.isEmpty ? closedMoves : store.afterEditor
        store.afterEditor = []
        closedMoves = []
        Task { await store.answerLeaveQuestion(choice, then: moves) }
    }

    private var editedTitle: String {
        let title = store.editorItem?.overview.title ?? ""
        return title.isEmpty ? "an item" : "“\(title)”"
    }

    private var deleteQuestion: String {
        let items = store.deleteConfirmation
        guard let first = items.first, items.count == 1 else { return "Delete \(items.count) items permanently?" }
        return "Delete “\(first.overview.title.isEmpty ? "Untitled" : first.overview.title)” permanently?"
    }
}
