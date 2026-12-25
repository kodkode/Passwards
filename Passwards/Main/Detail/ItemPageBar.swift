import SwiftUI
import PasswardsCore

/// Along the top of an item: whose account and which vault it's in, and what can be
/// done with it.
struct ItemPageBar: View {
    let summary: ItemSummary
    let store: VaultStore
    @State private var locationShown = false
    @Environment(\.isItemWindow) private var isItemWindow
    @Environment(\.interface) private var interface

    private var actions: ItemActions { ItemActions(store: store, items: [summary]) }

    var body: some View {
        HStack(spacing: interface(8)) {
            if let vault = store.vaults.first(where: { $0.id == summary.vaultID }) {
                Button { locationShown = true } label: { location(vault) }
                    .buttonStyle(QuietButtonStyle(padding: 6))
                    .layoutPriority(1)
                    .accessibilityLabel("Location: vault \(vault.attributes.name)")
                    .popover(isPresented: $locationShown, arrowEdge: .bottom) {
                        LocationPopover(vault: vault, account: store.appState.accountDisplayName, move: actions.canChange ? {
                            locationShown = false
                            actions.move()
                        } : nil) {
                            locationShown = false
                            store.showList(.vault(vault.id), fromItemWindow: isItemWindow)
                        }
                    }
                    .onLock(store.appState) { locationShown = false }
            }
            Spacer(minLength: interface(8))
            HStack(spacing: 2) {
                if !actions.areDeleted {
                    Button { actions.edit() } label: { Label("Edit", systemImage: "pencil") }
                        .buttonStyle(QuietButtonStyle(padding: 10))
                        .disabled(!actions.canEdit)
                        .help("Edit (⌘E)")
                }
                Menu { ItemActionsMenu(actions: actions) } label: {
                    Image(systemName: "ellipsis")
                        .rotationEffect(.degrees(90))
                        .font(interface.font(14, .bold))
                        .frame(width: interface(16), height: interface(16))
                }
                .menuStyle(.button)
                .buttonStyle(QuietButtonStyle(padding: 6))
                .menuIndicator(.hidden)
                .help("More actions")
                .accessibilityLabel("More actions")
            }
            .fixedSize()
            .layoutPriority(2)
        }
        .font(interface.font(13))
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .frame(height: interface(54))
        .background(Theme.detailBackground)
        .overlay(alignment: .bottom) { Theme.contentEdge.frame(height: 1) }
    }

    private func location(_ vault: Vault) -> some View {
        HStack(spacing: interface(8)) {
            DefaultAvatarView(size: interface(20))
            // In a narrow window the account's name gets shorter, and then goes.
            ViewThatFits(in: .horizontal) {
                account
                account.frame(idealWidth: interface(70))
                Color.clear.frame(width: 0, height: 0)
            }
            VaultBadge(symbolName: vault.attributes.symbolName, color: Theme.color(token: vault.attributes.colorToken), size: interface(18))
            Text(vault.attributes.name).lineLimit(1).layoutPriority(1)
            Image(systemName: "chevron.down").font(interface.font(9.5, .bold)).foregroundStyle(.secondary)
        }
    }

    private var account: some View {
        HStack(spacing: interface(10)) {
            Text(store.appState.accountDisplayName).lineLimit(1).foregroundStyle(.secondary)
            Theme.bannerBorder.frame(width: 1, height: interface(16))
        }
    }
}

/// Where the item is, in full, and the way to another vault.
struct LocationPopover: View {
    let vault: Vault
    let account: String
    /// nil for an item that can't be moved.
    let move: (() -> Void)?
    let showVault: () -> Void
    @Environment(\.interface) private var interface

    var body: some View {
        VStack(alignment: .leading, spacing: interface(10)) {
            Text("Location").font(interface.font(11.5)).foregroundStyle(.secondary)
            HStack(spacing: interface(8)) {
                DefaultAvatarView(size: interface(22)).accessibilityHidden(true)
                Text(account).font(interface.font(13, .bold)).lineLimit(1)
            }
            HStack(spacing: interface(10)) {
                VaultBadge(symbolName: vault.attributes.symbolName, color: Theme.color(token: vault.attributes.colorToken), size: interface(28))
                    .accessibilityHidden(true)
                Text(vault.attributes.name).font(interface.font(14)).lineLimit(2)
                Spacer(minLength: interface(20))
                if let move { Button("Move…", action: move).buttonStyle(FlatButtonStyle()) }
            }
            .padding(.leading, interface(30))
            Theme.fieldCardBorder.frame(height: 1)
            Button("Show Vault", action: showVault)
                .buttonStyle(QuietButtonStyle(height: 26))
                .font(interface.font(13))
                .foregroundStyle(Theme.link)
                .padding(.leading, -8)
                .help("Show everything in this vault")
        }
        .padding(interface(16))
        .frame(width: interface(300))
    }
}
