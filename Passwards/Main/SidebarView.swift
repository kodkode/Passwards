import AppKit
import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// The sidebar, laid out to 1P8's measurements. Hand-built rather than a
/// `.sidebar` List, which draws its own selection and spacing.
struct SidebarView: View {
    let store: VaultStore
    let appState: AppState
    let pane: FocusState<MainPane?>.Binding

    @State private var touchIDOff = false
    @State private var renamingTag: String?
    @State private var newTagName = ""
    @State private var deletingTag: String?
    @AppStorage("sidebarVaultsExpanded") private var vaultsExpanded = true
    @AppStorage("sidebarCategoriesExpanded") private var categoriesExpanded = true
    @AppStorage("sidebarTagsExpanded") private var tagsExpanded = true
    @AppStorage(SettingsKeys.sidebarShowsDeveloper) private var showsDeveloper = true
    @AppStorage(SettingsKeys.sidebarShowsCategories) private var showsCategories = false
    @AppStorage(SettingsKeys.sidebarShowsTags) private var showsTags = true
    @AppStorage("hideUnlockFaster") private var hideUnlockFaster = false
    @AppStorage(SettingsScene.tabKey) private var settingsTab = "general"
    @Environment(\.openSettings) private var openSettings
    @Environment(\.interface) private var interface

    var body: some View {
        let categories = showsCategories ? store.usedCategories : []
        let tags = showsTags ? store.tagTree : []
        let unsent = store.scopedUnsentIDs.count
        VStack(spacing: 0) {
            WindowDragArea().frame(height: WindowMetrics.topBarHeight)
            AccountHeader(store: store, appState: appState)
            if touchIDOff && !hideUnlockFaster {
                unlockFasterBanner
            } else {
                Color.clear.frame(height: 10)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 1) {
                        row(.allItems, "All Items") { AllItemsIcon() }
                        row(.favorites, "Favorites") {
                            Image(systemName: "star.fill").font(.system(size: 14.5)).foregroundStyle(Theme.favorite)
                        }
                        row(.watchtower, "Watchtower", count: store.watchtowerItemCount) { WatchtowerIcon() }
                        if showsDeveloper {
                            row(.developer, "Developer") {
                                Image(systemName: "chevron.left.forwardslash.chevron.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Color(.sRGB, red: 0.25, green: 0.64, blue: 0.66))
                            }
                        }
                        if unsent > 0 {
                            row(.unsent, "Offline Items", count: unsent, countMeaning: "not in iCloud yet") {
                                Image(systemName: "icloud.slash").font(.system(size: 12, weight: .semibold)).foregroundStyle(.orange)
                            }
                            .help("Changes that will be sent when iCloud works again")
                        }
                        vaultSection
                        if !categories.isEmpty { categorySection(categories) }
                        if !tags.isEmpty { tagSection(tags) }
                    }
                    .padding(.bottom, 8)
                }
                .scrollIndicators(.automatic)
                .focusable()
                .focused(pane, equals: .sidebar)
                .focusEffectDisabled()
                .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                    move(by: press.key == .downArrow ? 1 : -1, categories: categories, tags: tags)
                    return .handled
                }
                // Not Delete: the highlighted row is a vault or a list, not the item.
                .onCommand(#selector(NSText.copy(_:))) { ItemActions(store: store, items: store.commandItems).copyPrimary() }
                .onKeyPress(.leftArrow) { fold(true, tags) ? .handled : .ignored }
                .onKeyPress(keys: [.rightArrow, .return, .space], phases: .down) { press in
                    if press.key == .rightArrow, fold(false, tags) { return .handled }
                    return store.focusList() ? .handled : .ignored
                }
                .onChange(of: store.sidebarSelection, initial: true) { _, selected in
                    expandSection(of: selected)
                    proxy.scrollTo(selected)
                }
            }

            VStack(spacing: 1) {
                row(.archive, "Archive") {
                    Image(systemName: "archivebox.fill")
                        .font(.system(size: 13.5))
                        .foregroundStyle(Color(.sRGB, red: 0.72, green: 0.74, blue: 0.76))
                }
                row(.trash, "Recently Deleted") { RecentlyDeletedIcon() }
            }
            .padding(.top, 4)
            .padding(.bottom, 9)
        }
        .background(Theme.sidebarBackground)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sidebar")
        .alert("Rename Tag", isPresented: Binding(get: { renamingTag != nil }, set: { if !$0 { renamingTag = nil } })) {
            TextField("Name", text: $newTagName)
            Button("Rename") {
                guard let tag = renamingTag, let name = typedTagName else { return }
                Task { await store.renameTag(tag, to: name) }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(typedTagName == nil)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This changes the tag on every item that has it. A slash nests a tag, as in Travel/Japan.")
        }
        .confirmationDialog("Delete the tag “\(deletingTag ?? "")”?", isPresented: Binding(get: { deletingTag != nil }, set: { if !$0 { deletingTag = nil } }), titleVisibility: .visible) {
            Button("Delete Tag", role: .destructive) { [deletingTag] in
                if let deletingTag { Task { await store.deleteTag(deletingTag) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The items stay. They only lose this tag and the tags nested in it.")
        }
        .onChange(of: showsDeveloper) { _, isShown in
            if !isShown, store.sidebarSelection == .developer { store.show(.allItems) }
        }
        .onChange(of: appState.sync.status) { Task { await store.updateUnsent() } }
        // Touch ID is switched in Settings, so look again on return.
        .onAppear(perform: refreshTouchID)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in refreshTouchID() }
    }

    /// Tidied, nil if it can't be a tag. Commas separate tags in the editor.
    private var typedTagName: String? {
        let name = TagPath.normalized(newTagName)
        return name.isEmpty || name.contains(",") ? nil : name
    }

    private func refreshTouchID() {
        touchIDOff = !hideUnlockFaster && BiometricUnlock.isAvailable && !BiometricUnlock.isOn
    }

    // MARK: Sections

    @ViewBuilder
    private var vaultSection: some View {
        SidebarSectionHeader(title: "VAULTS", expanded: $vaultsExpanded, store: store) {
            Button {
                store.vaultSheet = .new
            } label: {
                Image(systemName: "plus")
                    .font(interface.font(13, .medium))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("New Vault")
            .accessibilityLabel("New Vault")
        }
        .padding(.top, 13.5)
        if vaultsExpanded {
            ForEach(store.scopedVaults) { vault in
                row(.vault(vault.id), vault.attributes.name) {
                    VaultBadge(symbolName: vault.attributes.symbolName, color: Theme.color(token: vault.attributes.colorToken))
                } menu: {
                    Button("Edit Vault…") { store.vaultSheet = .edit(vault) }
                    if store.canDelete(vault) {
                        Button("Delete Vault…", role: .destructive) { store.requestDelete(vault) }
                    }
                }
                .help(vault.attributes.description ?? "")
            }
        }
    }

    @ViewBuilder
    private func categorySection(_ categories: [PasswardsCore.Category]) -> some View {
        SidebarSectionHeader(title: "CATEGORIES", expanded: $categoriesExpanded, store: store)
            .padding(.top, 7)
        if categoriesExpanded {
            ForEach(categories) { category in
                row(.category(category), category.displayName) { CategoryIconView(category: category, size: 16) }
            }
        }
    }

    @ViewBuilder
    private func tagSection(_ tags: [TagNode]) -> some View {
        SidebarSectionHeader(title: "TAGS", expanded: $tagsExpanded, store: store)
            .padding(.top, 7)
        if tagsExpanded {
            ForEach(tags.flatMap { $0.flattened(folded: store.foldedTags) }) { node in
                row(.tag(node.path), node.name, indent: node.depth, fold: node.children.isEmpty ? nil : node) {
                    TagIcon()
                } menu: {
                    Button("Rename Tag…") {
                        newTagName = node.path
                        renamingTag = node.path
                    }
                    Button("Delete Tag…", role: .destructive) { deletingTag = node.path }
                }
            }
        }
    }

    private func row(
        _ filter: SidebarFilter, _ title: String, count: Int = 0, countMeaning: String = "to fix", indent: Int = 0, fold: TagNode? = nil,
        @ViewBuilder icon: () -> some View, @ViewBuilder menu: () -> some View = { EmptyView() }
    ) -> some View {
        SidebarRow(store: store, filter: filter, hasKeyboard: pane.wrappedValue == .sidebar, title: title, count: count, countMeaning: countMeaning, indent: indent, fold: fold, icon: icon(), menu: menu()) {
            pane.wrappedValue = .sidebar
            store.show(filter)
        }
        .id(filter)
    }

    // MARK: Keyboard

    /// Up/down arrows step through whatever is showing.
    private func move(by step: Int, categories: [PasswardsCore.Category], tags: [TagNode]) {
        var filters: [SidebarFilter] = [.allItems, .favorites, .watchtower]
        if showsDeveloper { filters.append(.developer) }
        if store.exists(.unsent) { filters.append(.unsent) }
        if vaultsExpanded { filters += store.scopedVaults.map { .vault($0.id) } }
        if categoriesExpanded { filters += categories.map { .category($0) } }
        if tagsExpanded { filters += tags.flatMap { $0.flattened(folded: store.foldedTags) }.map { .tag($0.path) } }
        filters += [.archive, .trash]
        guard let index = filters.firstIndex(of: store.sidebarSelection) else { return store.show(.allItems) }
        if filters.indices.contains(index + step) { store.show(filters[index + step]) }
    }

    /// ← and → on a tag that has nested ones. False if there was nothing to do.
    private func fold(_ folding: Bool, _ tags: [TagNode]) -> Bool {
        guard case .tag(let path) = store.sidebarSelection,
              let node = tags.lazy.flatMap({ $0.flattened() }).first(where: { $0.path == path }),
              !node.children.isEmpty, store.foldedTags.contains(path) != folding else { return false }
        store.fold(path, folding)
        return true
    }

    /// A list opened from elsewhere (search, Back) must be visible here.
    private func expandSection(of filter: SidebarFilter) {
        switch filter {
        case .vault: vaultsExpanded = true
        case .category: categoriesExpanded = true
        case .tag(let tag):
            tagsExpanded = true
            store.unfold(to: tag)
        default: break
        }
    }

    /// Shown until Touch ID unlock is on.
    private var unlockFasterBanner: some View {
        Button {
            settingsTab = "security"
            openSettings()
        } label: {
            HStack {
                Text("Unlock faster").font(interface.font(12, .semibold))
                Spacer()
                Text("1 step")
                    .font(interface.font(12))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .frame(height: interface(19))
                    .background(Theme.accent, in: Capsule())
            }
            .padding(.leading, 9)
            .padding(.trailing, 8)
            .frame(height: interface(35))
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.bannerBorder, lineWidth: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Turn on Touch ID unlock")
        .contextMenu { Button("Hide") { hideUnlockFaster = true } }
        .padding(.horizontal, 5)
        .padding(.top, 20)
        .padding(.bottom, 12.5)
    }
}

/// One sidebar row: a button that is also a place to drop items. `menu` is both its
/// context menu and what the "…" button opens.
private struct SidebarRow<Icon: View, MenuItems: View>: View {
    let store: VaultStore
    let filter: SidebarFilter
    /// The sidebar does; the row is where it is if it's also the selected one.
    let hasKeyboard: Bool
    let title: String
    /// Items that need attention; 0 shows nothing.
    let count: Int
    let countMeaning: String
    let indent: Int
    /// The tag, if others are nested in it.
    let fold: TagNode?
    let icon: Icon
    let menu: MenuItems
    let action: () -> Void

    @State private var hovering = false
    @State private var dropping = false
    @FocusState private var menuFocused: Bool
    @Environment(\.interface) private var interface

    private var selected: Bool { store.sidebarSelection == filter }
    private var showsMenu: Bool { MenuItems.self != EmptyView.self && (hovering || menuFocused || selected && hasKeyboard) }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                icon.scaleEffect(interface.zoom).frame(width: interface(16), height: interface(16)).accessibilityHidden(true)
                Text(title)
                    .font(interface.font(14, selected ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if count > 0 {
                    Text("\(count)")
                        .font(interface.font(12))
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("\(count == 1 ? "1 item" : "\(count) items") \(countMeaning)")
                }
            }
            .padding(.leading, 9 + interface(CGFloat(indent) * 17))
            .padding(.trailing, trailingWidth)
            .frame(height: interface.sidebarRowHeight)
            .background(selected ? Theme.sidebarSelection : .clear, in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                if dropping {
                    RoundedRectangle(cornerRadius: 6).fill(Theme.accent.opacity(0.22))
                    RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.accent, lineWidth: 2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityActions { menu }
        .accessibilityAction(.default, action) // last, or a menu action takes its place
        .overlay(alignment: .trailing) { trailingControls.padding(.trailing, 5) }
        .contextMenu { menu }
        .onHover { hovering = $0 }
        .onDrop(of: [VaultStore.dragType], delegate: SidebarDrop(store: store, filter: filter, targeted: $dropping))
        .padding(.horizontal, 5)
    }

    private var trailingWidth: CGFloat { (fold == nil ? 9 : 28) + (showsMenu ? 22 : 0) }

    @ViewBuilder
    private var trailingControls: some View {
        HStack(spacing: 0) {
            if showsMenu {
                Menu { menu } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12, weight: .bold))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .focused($menuFocused)
                .help("Manage \(title)")
                .accessibilityLabel("Manage \(title)")
            }
            if let fold {
                let isFolded = store.foldedTags.contains(fold.path)
                Button {
                    store.fold(fold.path, !isFolded)
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(isFolded ? -90 : 0))
                        .foregroundStyle(Theme.sidebarHeader)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isFolded ? "Show tags in \(title)" : "Hide tags in \(title)")
            }
        }
    }
}

/// "VAULTS ▾", with room for a button. Springs open when items are held over it.
private struct SidebarSectionHeader<Trailing: View>: View {
    let title: String
    @Binding var expanded: Bool
    let store: VaultStore
    @ViewBuilder let trailing: Trailing
    @State private var hovered = false
    @Environment(\.interface) private var interface

    var body: some View {
        HStack(spacing: 0) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 0) {
                    Image(systemName: "chevron.down")
                        .font(interface.font(10, .bold))
                        .rotationEffect(.degrees(expanded ? 0 : -90))
                        .frame(width: 16)
                        .padding(.trailing, 8)
                    Text(title).font(interface.font(12, .semibold))
                    Spacer(minLength: 0)
                }
                .frame(height: interface(24))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title.capitalized)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            trailing
        }
        .foregroundStyle(Theme.sidebarHeader)
        .padding(.leading, 13)
        .padding(.trailing, 12)
        .frame(height: interface.sidebarRowHeight)
        .onDrop(of: [VaultStore.dragType], isTargeted: $hovered) { _ in false }
        .task(id: hovered) {
            guard hovered, !expanded else { return }
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled { expanded = true }
        }
    }
}

extension SidebarSectionHeader where Trailing == EmptyView {
    init(title: String, expanded: Binding<Bool>, store: VaultStore) {
        self.init(title: title, expanded: expanded, store: store) { EmptyView() }
    }
}

private struct SidebarDrop: DropDelegate {
    let store: VaultStore
    let filter: SidebarFilter
    @Binding var targeted: Bool

    func validateDrop(info: DropInfo) -> Bool { store.canDrop(on: filter) }
    func dropEntered(info: DropInfo) { targeted = store.canDrop(on: filter) }
    func dropExited(info: DropInfo) { targeted = false }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: store.canDrop(on: filter) ? .move : .forbidden) }

    func performDrop(info: DropInfo) -> Bool {
        targeted = false
        guard store.canDrop(on: filter) else { return false }
        store.drop(on: filter)
        return true
    }
}
