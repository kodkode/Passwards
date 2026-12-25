import KeyboardShortcuts
import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// Where the account button is, so the main window can put the menu under it.
struct AccountHeaderBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

/// The menu under the account: what the window shows (everything or a collection),
/// sync status, settings and Lock. Drawn by the main window rather than as a popover,
/// whose own background blends into the sidebar.
struct AccountMenuPanel: View {
    let store: VaultStore
    let appState: AppState
    let header: CGRect
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { store.accountMenuShown = false }
                .accessibilityHidden(true)
            let menu = AccountMenu(store: store, appState: appState)
            ViewThatFits(in: .vertical) {
                menu
                ScrollView { menu }
            }
            .background {
                RoundedRectangle(cornerRadius: 9).fill(Theme.raisedBackground)
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.4 : 0.2), radius: 16, y: 7)
            }
            .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.bannerBorder, lineWidth: 1) }
            .frame(width: max(header.width, 250))
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(.bottom, header.maxY + 14)
            .offset(x: header.minX, y: header.maxY + 2)
        }
        // Another window or a sheet came up.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in store.accountMenuShown = false }
    }
}

struct AccountMenu: View {
    let store: VaultStore
    let appState: AppState
    /// The row under the pointer or picked with the arrow keys.
    @State private var highlighted: String?
    @AppStorage(SettingsScene.tabKey) private var settingsTab = "general"
    @FocusState private var focused: Bool
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    @Environment(\.interface) private var interface

    private struct Row {
        let title: String
        var id: String?
        var keys = ""
        let action: () -> Void
    }

    private var account: Row {
        Row(title: appState.accountDisplayName, id: "account", keys: store.collections.isEmpty ? "" : "⌘1") { store.showCollection(nil) }
    }

    private var collections: [Row] {
        store.collections.enumerated().map { index, collection in
            Row(title: collection.name, id: collection.id, keys: index < 8 ? "⌘\(index + 2)" : "") { store.showCollection(collection.id) }
        }
    }

    private var manage: Row {
        Row(title: store.collections.isEmpty ? "Create a Collection…" : "Manage Collections…") { store.collectionsSheet = CollectionsRequest() }
    }

    private var others: [(symbol: String, row: Row)] {
        [("person.crop.circle", Row(title: "Manage Account") {
            settingsTab = SettingsPane.account.rawValue
            openSettings()
        }),
         ("person.text.rectangle", Row(title: "Profile…") { store.profileShown = true }),
         ("laptopcomputer.and.iphone", Row(title: "Set Up Another Device…") { AccountSheet.present(.setUpDevice, appState: appState) }),
         ("dice", Row(title: "Password Generator") { store.generatorShown = true }),
         ("gearshape", Row(title: "Settings", keys: "⌘,") { openSettings() }),
         ("questionmark.circle", Row(title: "Passwards Help") { openWindow(id: "help") }),
         ("lock.fill", Row(title: "Lock", keys: KeyboardShortcuts.getShortcut(for: .lockApp)?.description ?? "") { appState.lock() })]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 1) {
                button(account, isCurrent: store.activeCollection == nil, height: 44) {
                    DefaultAvatarView(size: interface(28))
                } subtitle: {
                    appState.account?.email ?? ""
                }
                ForEach(Array(zip(store.collections, collections)), id: \.0.id) { collection, row in
                    button(row, isCurrent: collection.id == store.activeCollectionID, height: 38) {
                        CollectionIcon(vaults: store.vaults(in: collection), size: interface(28))
                    }
                }
            }
            .padding(5)
            divider
            button(manage) { symbol("square.stack") }.padding(5)
            divider
            syncStatus
            divider
            VStack(spacing: 1) {
                ForEach(others, id: \.symbol) { other in button(other.row) { symbol(other.symbol) } }
            }
            .padding(5)
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onAppear { focused = true }
        .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
            step(press.key == .downArrow ? 1 : -1)
            return .handled
        }
        .onKeyPress(keys: [.return, .space], phases: .down) { _ in
            guard let row = rows.first(where: { id($0) == highlighted }) else { return .ignored }
            choose(row)
            return .handled
        }
        .onExitCommand { store.accountMenuShown = false }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Account menu")
        .accessibilityAddTraits(.isModal)
    }

    private var rows: [Row] { [account] + collections + [manage] + others.map(\.row) }
    private func id(_ row: Row) -> String { row.id ?? row.title }

    private func step(_ step: Int) {
        let ids = rows.map(id)
        let next = highlighted.flatMap(ids.firstIndex).map { ($0 + step + ids.count) % ids.count } ?? (step > 0 ? 0 : ids.count - 1)
        highlighted = ids[next]
    }

    private func choose(_ row: Row) {
        store.accountMenuShown = false
        row.action()
    }

    private var divider: some View { Theme.bannerBorder.opacity(0.6).frame(height: 1) }

    private func symbol(_ name: String) -> some View { Image(systemName: name).font(interface.font(13)) }

    private var syncStatus: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: appState.syncNeedsAttention ? "exclamationmark.icloud" : appState.sync.status == .disabled ? "icloud.slash" : "checkmark.icloud")
                .foregroundStyle(appState.syncNeedsAttention ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                .font(interface.font(12))
                .frame(width: interface(28))
            VStack(alignment: .leading, spacing: 2) {
                Text("iCloud sync: \(appState.syncStatusText)").font(interface.font(12.5, .medium))
                Text(appState.syncExplanation).font(interface.font(12)).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func button(
        _ row: Row, isCurrent: Bool = false, height: CGFloat = 32,
        @ViewBuilder icon: () -> some View, subtitle: () -> String = { "" }
    ) -> some View {
        let isOn = highlighted == id(row)
        let faint = isOn ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.secondary)
        return Button { choose(row) } label: {
            HStack(spacing: 9) {
                icon().frame(width: interface(28)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.title).font(interface.font(13))
                    if !subtitle().isEmpty { Text(subtitle()).font(interface.font(11.5)).foregroundStyle(faint) }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                Text(row.keys).font(interface.font(12)).foregroundStyle(faint)
                if isCurrent {
                    Image(systemName: "checkmark").font(interface.font(12, .bold)).foregroundStyle(isOn ? .white : Theme.accent)
                }
            }
            .foregroundStyle(isOn ? .white : .primary)
            .padding(.horizontal, 8)
            .frame(height: interface(height))
            .background(isOn ? Theme.accent : .clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { if $0 { highlighted = id(row) } else if highlighted == id(row) { highlighted = nil } }
        .accessibilityLabel(row.title)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}
