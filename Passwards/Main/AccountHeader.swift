import SwiftUI
import PasswardsCore

/// The account at the top of the sidebar, or the collection the window is limited to.
/// Opens `AccountMenu`.
struct AccountHeader: View {
    @Bindable var store: VaultStore
    let appState: AppState
    @Environment(\.interface) private var interface

    var body: some View {
        Button {
            store.accountMenuShown.toggle()
        } label: {
            HStack(spacing: 14) {
                if let collection = store.activeCollection {
                    CollectionIcon(vaults: store.vaults(in: collection), size: interface(30))
                } else {
                    DefaultAvatarView(size: interface(30))
                }
                Text(store.activeCollection?.name ?? appState.accountDisplayName)
                    .font(interface.font(14))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                // Only when sync needs attention; the status is in the menu.
                if appState.syncNeedsAttention {
                    Image(systemName: "exclamationmark.icloud")
                        .font(interface.font(13))
                        .foregroundStyle(.orange)
                        .help("iCloud sync: \(appState.syncStatusText)")
                }
                Image(systemName: "chevron.down")
                    .font(interface.font(11, .semibold))
                    .foregroundStyle(.primary.opacity(0.8))
            }
            .padding(.leading, 9)
            .padding(.trailing, 13)
            .frame(height: interface(47))
            .background(store.accountMenuShown ? Color.primary.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .anchorPreference(key: AccountHeaderBounds.self, value: .bounds) { $0 }
        .padding(.horizontal, 5)
        .frame(height: interface(57))
        .accessibilityLabel("Account, \(appState.accountDisplayName)" + (store.activeCollection.map { ", collection \($0.name)" } ?? ""))
        .accessibilityHint(appState.syncNeedsAttention ? "iCloud sync needs attention" : "")
        .popover(isPresented: $store.generatorShown, arrowEdge: .bottom) {
            GeneratorPopover(context: .standalone)
        }
    }
}
