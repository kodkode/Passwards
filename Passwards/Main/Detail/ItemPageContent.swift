import SwiftUI
import PasswardsCore

/// Everything on an item's page from its icon to its tags. The history window shows
/// old versions with it too (`present` is nil there).
struct ItemPageContent: View {
    let item: VaultItem
    let store: VaultStore
    @Binding var reveal: RevealState
    var present: ((ItemSheet) -> Void)?
    @Environment(\.interface) private var interface
    @Environment(\.isItemWindow) private var isItemWindow

    var body: some View {
        let layout = ItemPageLayout(category: item.overview.category, details: item.details)
        VStack(alignment: .leading, spacing: interface(24)) {
            ItemHeader(overview: item.overview, store: store)
            if item.overview.category == .secureNote, !item.details.notes.isEmpty {
                NotesText(item.details.notes)
                    .padding(interface(16))
                    .detailCard()
            }
            if !layout.main.isEmpty { mainCard(layout) }
            if !layout.websites.isEmpty { group(layout.websites) }
            if let network = WiFiQR(item) {
                WiFiQRView(network: network, store: store).id(network.text)
            }
            ForEach(layout.sections) { section in
                group(section.fields, title: section.title.isEmpty && section.kind == .securityQuestions ? "Security Questions" : section.title)
            }
            if !layout.related.isEmpty { group(layout.related, title: "Related Items") }
            if let location = item.details.location, !(location.address.isEmpty && location.label.isEmpty && location.latitude == nil) {
                LocationRow(location: location, itemID: item.id, store: store)
            }
            if item.overview.category != .secureNote, !item.details.notes.isEmpty { notes }
            if !item.overview.tags.isEmpty {
                TagChips(tags: item.overview.tags) { tag in
                    if present != nil { store.showList(.tag(tag), fromItemWindow: isItemWindow) }
                }
                .padding(.horizontal, interface(14))
                .disabled(present == nil)
            }
        }
        // Old versions and item windows have nothing to do with the list's search.
        .environment(\.foundWords, present == nil || isItemWindow ? nil : store.markedWords)
        // Links in notes.
        .environment(\.openURL, OpenURLAction { url in
            ItemActions.open(url, store: store)
            return .handled
        })
    }

    private func mainCard(_ layout: ItemPageLayout) -> some View {
        VStack(alignment: .leading, spacing: interface(4)) {
            if !layout.mainTitle.isEmpty { DetailHeading(text: layout.mainTitle) }
            VStack(spacing: 0) {
                ForEach(Array(layout.main.enumerated()), id: \.element.id) { index, field in
                    if index > 0 { Theme.fieldCardBorder.frame(height: 1) }
                    row(field, isInCard: true)
                }
            }
            .detailCard()
        }
    }

    /// Fields without a frame, lined up with the text in the card.
    private func group(_ fields: [ItemField], title: String = "") -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if !title.isEmpty { DetailHeading(text: title) }
            ForEach(fields) { row($0, isInCard: false) }
        }
    }

    private func row(_ field: ItemField, isInCard: Bool) -> some View {
        FieldRow(field: field, item: item, store: store, reveal: $reveal, isInCard: isInCard, present: present)
    }

    private var notes: some View {
        VStack(alignment: .leading, spacing: interface(5)) {
            Text("notes").font(interface.font(11.5)).foregroundStyle(Theme.fieldLabel)
            NotesText(item.details.notes)
        }
        .padding(.horizontal, interface(14))
    }
}
