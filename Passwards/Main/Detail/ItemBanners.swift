import SwiftUI
import PasswardsCore

/// What there is to know before using the item: deleted, archived, or a problem
/// Watchtower found.
struct ItemBanners: View {
    let summary: ItemSummary
    let store: VaultStore
    /// Does what an alert suggests.
    let fix: (WatchtowerAlert.Action) -> Void

    private var actions: ItemActions { ItemActions(store: store, items: [summary]) }

    var body: some View {
        if let deleted = summary.trashedAt {
            let end = Calendar.current.date(byAdding: .day, value: 30, to: deleted) ?? deleted
            StatusBanner(symbol: "trash", title: "Deleted on \(deleted.formatted(date: .long, time: .omitted))",
                         message: "It will be removed for good after \(end.formatted(date: .long, time: .omitted)).") {
                Button("Restore") { actions.restore() }.buttonStyle(.transferSecondary)
                Button("Delete Permanently…") { actions.deletePermanently() }.buttonStyle(.transferSecondary)
            }
        } else {
            if summary.overview.isArchived {
                StatusBanner(symbol: "archivebox", title: "Archived",
                             message: "It’s left out of your lists and isn’t suggested in the browser.") {
                    Button("Unarchive") { actions.toggleArchived() }.buttonStyle(.transferSecondary)
                }
            }
            ForEach(store.watchtower.alerts(for: summary)) { alert in
                WatchtowerBanner(alert: alert, action: fix) {
                    Task { await store.watchtower.hideUntilTomorrow(check: alert.check, itemID: summary.id) }
                } onIgnore: {
                    Task { await store.watchtower.exclude(check: alert.check, summary: summary, store: store) }
                }
            }
        }
    }
}

private struct StatusBanner<Buttons: View>: View {
    let symbol: String
    let title: String
    let message: String
    @ViewBuilder let buttons: Buttons
    @Environment(\.interface) private var interface

    var body: some View {
        VStack(alignment: .leading, spacing: interface(10)) {
            HStack(alignment: .firstTextBaseline, spacing: interface(10)) {
                Image(systemName: symbol).font(interface.font(14, .semibold)).foregroundStyle(.secondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(interface.font(13.5, .semibold))
                    Text(message).font(interface.font(12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 8) { buttons }.padding(.leading, interface(26))
        }
        .padding(interface(14))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.fieldCardBorder, lineWidth: 1) }
    }
}
