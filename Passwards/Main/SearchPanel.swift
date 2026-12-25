import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// Where the search field is, so the main window can put the panel under it.
struct SearchFieldBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

/// The wide search field, with 1P8's pale-blue focus ring.
struct SearchField: View {
    let store: VaultStore
    let prompt: String
    let pane: FocusState<MainPane?>.Binding

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary.opacity(0.75))
                .accessibilityHidden(true)
            TextField("", text: Binding(get: { store.searchText }, set: store.typeSearch), prompt: Text(prompt).foregroundStyle(.primary.opacity(0.7)))
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .focused(pane, equals: .search)
                .accessibilityLabel(prompt)
                .onSubmit { store.submitSearch() }
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.contains(.command) else { return .ignored }
                    store.showSearchResults()
                    return .handled
                }
                .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                    if store.searchPanelShown, !store.searchRows.isEmpty {
                        store.moveSearchHighlight(by: press.key == .downArrow ? 1 : -1)
                    } else {
                        return press.key == .downArrow && store.focusList() ? .handled : .ignored
                    }
                    return .handled
                }
                .onExitCommand { if !store.cancelSearch() { store.focusList() } }
            if !store.searchText.isEmpty {
                Button {
                    store.clearSearch()
                    pane.wrappedValue = .search
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Clear Search")
                .accessibilityLabel("Clear Search")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Theme.searchField, in: RoundedRectangle(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.searchFieldBorder, lineWidth: 1)
        }
        .overlay {
            if pane.wrappedValue == .search {
                RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.focusRing, lineWidth: 2.5).padding(-3.5)
            }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded {
            pane.wrappedValue = .search
            store.searchPanelShown = true
        })
        .anchorPreference(key: SearchFieldBounds.self, value: .bounds) { $0 }
        .onChange(of: pane.wrappedValue) { _, now in if now != .search { store.searchPanelShown = false } }
        .onAppear { pane.wrappedValue = .search }
    }
}

/// The results under the search field. The field keeps the keyboard; ↑ ↓ and
/// Return work on this panel from there.
struct SearchPanel: View {
    let store: VaultStore
    let field: CGRect
    @Environment(\.interface) private var interface

    var body: some View {
        let rows = store.searchRows
        let highlighted = store.highlightedRow(in: rows)
        let isEmpty = store.searchText.trimmingCharacters(in: .whitespaces).isEmpty
        ZStack(alignment: .topLeading) {
            // A click anywhere else closes the panel; the top bar stays clickable.
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { store.searchPanelShown = false }
                .padding(.top, WindowMetrics.topBarHeight)
                .accessibilityHidden(true)
            if !rows.isEmpty || !isEmpty {
                let content = VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        if index == 0 || heading(rows[index - 1]) != heading(row), let heading = heading(row) { caption(heading, isFirst: index == 0) }
                        rowButton(row, isHighlighted: index == highlighted)
                    }
                    if rows.isEmpty { noMatches }
                    if isEmpty { clearRecents }
                }
                .padding(6)
                ViewThatFits(in: .vertical) {
                    content
                    ScrollView { content }
                }
                .background {
                    RoundedRectangle(cornerRadius: 9).fill(Theme.raisedBackground)
                        .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
                }
                .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.bannerBorder, lineWidth: 1) }
                .frame(width: max(field.width, 360), alignment: .top)
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(.bottom, 12)
                .offset(x: field.minX, y: field.maxY + 7)
                .padding(.bottom, field.maxY + 7)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Search results")
            }
        }
        .onChange(of: rows.count, initial: true) {
            guard !isEmpty else { return }
            let count = store.searchHits(for: store.searchText.trimmingCharacters(in: .whitespaces)).count
            AccessibilityNotification.Announcement(count == 1 ? "1 result" : "\(count) results").post()
        }
    }

    private var separator: some View {
        Theme.bannerBorder.opacity(0.6).frame(height: 1).padding(.vertical, 5).padding(.horizontal, 6)
    }

    /// What a group of rows is called; the items found speak for themselves.
    private func heading(_ row: VaultStore.SearchRow) -> String? {
        switch row {
        case .suggestion: "Filters"
        case .item: store.searchText.trimmingCharacters(in: .whitespaces).isEmpty ? "Recently found" : nil
        case .recent: "Recent searches"
        case .list: "Tags, vaults and categories"
        case .showAll: nil
        }
    }

    @ViewBuilder
    private func caption(_ text: String, isFirst: Bool) -> some View {
        if !isFirst { separator }
        Text(text)
            .font(interface.font(11.5, .semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 9)
            .padding(.top, isFirst ? 5 : 2)
            .padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }

    private var clearRecents: some View {
        Button("Clear Recents") {
            store.clearRecents()
            store.searchPanelShown = false
        }
        .buttonStyle(.plain)
        .font(interface.font(12))
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
    }

    private var noMatches: some View {
        Text("Nothing in your vaults matches that.")
            .font(interface.font(13))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 9)
            .frame(height: interface(34))
    }

    private func rowButton(_ row: VaultStore.SearchRow, isHighlighted: Bool) -> some View {
        Button {
            store.choose(row)
        } label: {
            label(row, faint: isHighlighted ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.secondary))
                .foregroundStyle(isHighlighted ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .padding(.horizontal, 9)
                .frame(height: interface(34))
                .background(isHighlighted ? Theme.accent : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(HoverRowStyle(isOn: !isHighlighted))
        .accessibilityAddTraits(isHighlighted ? .isSelected : [])
    }

    private func label(_ row: VaultStore.SearchRow, faint: AnyShapeStyle) -> some View {
        HStack(spacing: 9) {
            icon(row).frame(width: interface(20), height: interface(20)).accessibilityHidden(true)
            switch row {
            case .suggestion(let suggestion):
                Text(suggestion.title).font(interface.font(13.5)).lineLimit(1)
            case .item(let hit):
                Text(hit.summary.overview.title.isEmpty ? "Untitled" : hit.summary.overview.title)
                    .font(interface.font(13.5, .semibold)).lineLimit(1).layoutPriority(1)
                if !hit.detail.isEmpty {
                    Text("— \(hit.detail)").font(interface.font(13)).foregroundStyle(faint).lineLimit(1)
                }
            case .recent(let text):
                Text(text).font(interface.font(13.5)).lineLimit(1)
            case .list(_, let name, let kind):
                Text(name).font(interface.font(13.5, .semibold)).lineLimit(1)
                Text("— \(kind)").font(interface.font(13)).foregroundStyle(faint)
            case .showAll(let count):
                Text(count == 1 ? "Show the only match in the list" : "Show all \(count) matches in the list").font(interface.font(13.5)).lineLimit(1)
            }
            Spacer(minLength: 0)
            if case .showAll = row { Text("⌘↩").font(interface.font(12)).foregroundStyle(faint) }
        }
    }

    @ViewBuilder
    private func icon(_ row: VaultStore.SearchRow) -> some View {
        switch row {
        case .suggestion:
            Image(systemName: "line.3.horizontal.decrease").font(interface.font(12, .semibold))
        case .item(let hit):
            ItemIconView(summary: hit.summary, size: interface(20))
        case .list(.vault(let id), _, _):
            if let vault = store.vaults.first(where: { $0.id == id }) {
                VaultBadge(symbolName: vault.attributes.symbolName, color: Theme.color(token: vault.attributes.colorToken))
            }
        case .list(.category(let category), _, _): CategoryIconView(category: category, size: interface(20))
        case .list: TagIcon()
        case .recent:
            Image(systemName: "clock.arrow.circlepath").font(interface.font(12, .semibold))
        case .showAll:
            Image(systemName: "magnifyingglass").font(interface.font(12, .semibold))
        }
    }
}

/// A faint fill under the pointer, for rows that aren't highlighted already.
struct HoverRowStyle: ButtonStyle {
    var isOn = true
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(isOn && hovering ? Color.primary.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .onHover { hovering = $0 }
    }
}
