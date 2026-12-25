import PasswardsCore
import PasswardsOrchestration
import SwiftUI

struct QuickAccessResults: View {
    let model: QuickAccessModel
    @Environment(\.interface) private var interface

    private static let visibleRows = 9

    private var emptyText: String {
        if let name = model.store?.activeCollection?.name {
            return model.text.isEmpty ? "There are no items in “\(name)”." : "No items in “\(name)” match that. Press ⌘1 to search all vaults."
        }
        return model.text.isEmpty ? "Nothing here yet. Add an item in Passwards first." : "No items match that."
    }

    var body: some View {
        let rows = model.rows
        if rows.isEmpty {
            Text(emptyText)
                .font(interface.font(13))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 4)
                .padding(.bottom, 14)
        } else {
            ScrollViewReader { scroll in
                ScrollView {
                    // Lazy: there can be thousands of matches.
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { row in
                            QuickAccessRow(row: row, isSelected: row.id == model.selected?.id, model: model).id(row.id)
                        }
                    }
                }
                .scrollIndicators(rows.count > Self.visibleRows ? .automatic : .never)
                .frame(height: interface(33) * CGFloat(min(rows.count, Self.visibleRows)))
                .onChange(of: model.selected?.id) { _, id in if let id { scroll.scrollTo(id) } }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Quick Access results")
        }
    }
}

struct QuickAccessRow: View {
    let row: QuickAccessModel.Row
    let isSelected: Bool
    let model: QuickAccessModel
    @Environment(\.interface) private var interface

    var body: some View {
        HStack(spacing: 4) {
            Button {
                model.select(row)
                model.submit()
            } label: {
                HStack(spacing: 9) {
                    ItemIconView(summary: row.summary, size: interface(20)).accessibilityHidden(true)
                    let title = Text(row.title).font(interface.font(13.5, .semibold)).lineLimit(1)
                    if row.detail.isEmpty {
                        title
                    } else {
                        // The detail goes when there is no room for a few letters of it.
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 9) {
                                title.fixedSize()
                                Text("— \(row.detail)")
                                    .font(interface.font(13))
                                    .foregroundStyle(isSelected ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.secondary))
                                    .lineLimit(1)
                                    .frame(minWidth: interface(60), idealWidth: interface(60), maxWidth: .infinity, alignment: .leading)
                            }
                            title
                        }
                    }
                    Spacer(minLength: 8)
                    if isSelected {
                        Text(QuickAccessModel.fills(row.summary) ? "Open and Fill" : "Show Item")
                            .font(interface.font(12.5, .semibold))
                            .fixedSize()
                    }
                }
                .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .padding(.horizontal, 9)
                .frame(height: interface(33))
                .background(isSelected ? Theme.accent : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
            }
            .buttonStyle(HoverRowStyle(isOn: !isSelected))
            .accessibilityLabel(row.detail.isEmpty ? row.title : "\(row.title), \(row.detail)")
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            if isSelected {
                Button(action: model.showActions) {
                    Image(systemName: "ellipsis")
                        .rotationEffect(.degrees(90))
                        .font(interface.font(13, .bold))
                        .frame(width: interface(26), height: interface(33))
                        .background(Theme.sidebarSelection, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("All Actions (→)")
                .accessibilityLabel("All Actions")
            }
        }
    }
}
