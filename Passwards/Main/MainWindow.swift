import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// The three-pane main window: sidebar · item list · detail.
struct MainWindow: View {
    let appState: AppState
    @State private var store: VaultStore
    @State private var newItemCategoryPickerShown = false
    @State private var generatorShown = false
    @State private var emptyTrashConfirm = false
    @State private var discardEditConfirm = false
    @Environment(\.openWindow) private var openWindow

    init(appState: AppState) {
        self.appState = appState
        _store = State(initialValue: appState.ensureVaultStore())
    }

    var body: some View {
        NavigationSplitView {
            ZStack {
                // Frosted material fills the whole sidebar column FLUSH to the
                // window frame; the List (which macOS 26 insets) floats on top.
                // Putting it here, not as the List's background, avoids the
                // inset "floating card" look and matches 1P8's flush frame.
                SidebarMaterial().ignoresSafeArea()
                SidebarView(store: store, appState: appState)
            }
            .navigationSplitViewColumnWidth(min: 210, ideal: 245, max: 320)
        } content: {
            ItemListView(store: store)
                .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 400)
        } detail: {
            ItemDetailContainer(store: store)
        }
        .task {
            await store.load()
            await store.resumeDraft()
            appState.sync.onRemoteChanges = { [weak store] in
                Task { await store?.reloadFromRemote() }
            }
            appState.sync.kick()
            await store.watchtower.run()
        }
        .focusedSceneValue(\.vaultStore, store)
        .toolbar {
            ToolbarItem {
                Button {
                    generatorShown = true
                } label: {
                    Label("Password Generator", systemImage: "dice")
                }
                .help("Password Generator")
                .popover(isPresented: $generatorShown, arrowEdge: .bottom) {
                    GeneratorPopover(context: .standalone)
                }
            }
            if store.sidebarSelection == .trash {
                ToolbarItem {
                    Button(role: .destructive) {
                        emptyTrashConfirm = true
                    } label: {
                        Label("Empty Trash", systemImage: "trash")
                    }
                    .help("Empty Recently Deleted")
                }
            }
            // Wide search field, like 1P8's (system `.searchable` would pin a
            // small field to the trailing edge and crowd out the right cluster).
            ToolbarItem(placement: .principal) {
                ToolbarSearchField(text: $store.searchText)
            }
            // Right cluster, matching 1P8: a Help link, then the prominent blue
            // "+ New Item" button.
            ToolbarItem(placement: .primaryAction) {
                Button("Help") { openWindow(id: "help") }
                    .help("Passwards Help")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    if store.editorHasChanges {
                        discardEditConfirm = true
                    } else {
                        newItemCategoryPickerShown = true
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus")
                        Text("New Item")
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .keyboardShortcut("n", modifiers: .command)
                .help("New Item (⌘N)")
            }
        }
        .sheet(isPresented: $newItemCategoryPickerShown) {
            NewItemCategoryPicker(store: store)
        }
        .confirmationDialog("Discard your changes?", isPresented: $discardEditConfirm, titleVisibility: .visible) {
            Button("Discard Changes", role: .destructive) {
                Task {
                    await store.endEditing()
                    newItemCategoryPickerShown = true
                }
            }
            Button("Keep Editing", role: .cancel) {}
        } message: {
            Text("You’re still editing an item. Save it first to keep your changes.")
        }
        .alert("That didn’t work", isPresented: Binding(
            get: { store.errorMessage != nil },
            set: { if !$0 { store.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.errorMessage ?? "")
        }
        .confirmationDialog("Empty Recently Deleted?", isPresented: $emptyTrashConfirm, titleVisibility: .visible) {
            Button("Empty Trash", role: .destructive) {
                Task { await store.emptyTrash() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently deletes every item in Recently Deleted. This can’t be undone.")
        }
    }
}

/// A wide rounded search field for the toolbar, matching 1P8's prominent search
/// (the system `.searchable` field is small and pinned to the trailing edge).
struct ToolbarSearchField: View {
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            TextField("", text: $text, prompt: Text("Search items"))
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($focused)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .frame(width: 360)
        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(focused ? Theme.accent.opacity(0.8) : Color.primary.opacity(0.12),
                              lineWidth: focused ? 1.5 : 1)
        }
    }
}

/// Focus plumbing so menu commands can reach the store.
struct VaultStoreKey: FocusedValueKey {
    typealias Value = VaultStore
}

extension FocusedValues {
    var vaultStore: VaultStore? {
        get { self[VaultStoreKey.self] }
        set { self[VaultStoreKey.self] = newValue }
    }
}

/// "+ New Item" chooser, mirroring 1P8's "What would you like to add?" sheet:
/// search, a featured grid of the six everyday categories, then the rest in a
/// two-column list.
struct NewItemCategoryPicker: View {
    let store: VaultStore
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private static let featured: [PasswardsCore.Category] = [
        .login, .secureNote, .creditCard, .identity, .password, .document,
    ]
    private static let others: [PasswardsCore.Category] = {
        var rest = PasswardsCore.Category.allCases.filter { !featured.contains($0) }
        rest.sort { $0.displayName < $1.displayName }
        // 1P8 leads the secondary list with SSH Key.
        if let index = rest.firstIndex(of: .sshKey) {
            rest.remove(at: index)
            rest.insert(.sshKey, at: 0)
        }
        return rest
    }()

    private func matches(_ category: PasswardsCore.Category) -> Bool {
        query.isEmpty || category.displayName.localizedCaseInsensitiveContains(query)
    }

    private var filteredFeatured: [PasswardsCore.Category] { Self.featured.filter(matches) }
    private var filteredOthers: [PasswardsCore.Category] { Self.others.filter(matches) }

    var body: some View {
        VStack(spacing: 0) {
            Text("What would you like to add?")
                .font(.system(size: 17, weight: .bold))
                .padding(.top, 26)
                .padding(.bottom, 16)

            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                TextField("", text: $query, prompt: Text("Try searching anything"))
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($searchFocused)
                    .onSubmit(selectFirstMatch)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Theme.fieldCardBorder, lineWidth: 1)
            }
            .padding(.horizontal, 70)
            .padding(.bottom, 20)

            ScrollView {
                VStack(spacing: 0) {
                    if !filteredFeatured.isEmpty {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
                            ForEach(filteredFeatured) { category in
                                FeaturedCategoryCard(category: category) { choose(category) }
                            }
                        }
                        if !filteredOthers.isEmpty {
                            Divider()
                                .padding(.vertical, 18)
                        }
                    }
                    if !filteredOthers.isEmpty {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 2), spacing: 10) {
                            ForEach(filteredOthers) { category in
                                CompactCategoryRow(category: category) { choose(category) }
                            }
                        }
                    }
                    if filteredFeatured.isEmpty && filteredOthers.isEmpty {
                        Text("No categories match “\(query)”")
                            .foregroundStyle(.secondary)
                            .padding(.top, 40)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
        }
        .frame(width: 600, height: 620)
        .background(Theme.detailBackground)
        .onExitCommand { dismiss() }
        .onAppear { searchFocused = true }
    }

    private func selectFirstMatch() {
        if let first = filteredFeatured.first ?? filteredOthers.first {
            choose(first)
        }
    }

    private func choose(_ category: PasswardsCore.Category) {
        store.beginNewItem(category: category)
        dismiss()
    }
}

/// Large featured card: icon top-left, label bottom-left.
private struct FeaturedCategoryCard: View {
    let category: PasswardsCore.Category
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                CategoryIconView(category: category, size: 40)
                Spacer(minLength: 14)
                Text(category.displayName)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
            }
            .padding(13)
            .frame(maxWidth: .infinity, minHeight: 96, alignment: .leading)
            .background(hovering ? Color.primary.opacity(0.07) : Theme.fieldCard, in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Theme.fieldCardBorder, lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Compact row: small icon + label, two per line.
private struct CompactCategoryRow: View {
    let category: PasswardsCore.Category
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                CategoryIconView(category: category, size: 26)
                Text(category.displayName)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .background(hovering ? Color.primary.opacity(0.07) : Theme.fieldCard, in: RoundedRectangle(cornerRadius: 9))
            .overlay {
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(Theme.fieldCardBorder, lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
