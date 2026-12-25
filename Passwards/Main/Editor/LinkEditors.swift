import PasswardsCore
import PasswardsOrchestration
import SwiftUI

/// "Sign in with Google": the provider, and the login of that account if it's saved.
struct SignInEditor: View {
    @Binding var field: ItemField
    let itemID: String
    let store: VaultStore
    @Environment(\.interface) private var interface

    private var linked: ItemSummary? { field.linkedItemID.flatMap(store.summary) }

    private func logins(_ provider: SignInProvider) -> [ItemSummary] {
        store.summaries.filter {
            $0.id != itemID && $0.trashedAt == nil && !$0.overview.isArchived && provider.owns($0.overview)
        }
    }

    private static func title(_ login: ItemSummary) -> String {
        login.overview.subtitle.isEmpty ? login.overview.title : "\(login.overview.title) (\(login.overview.subtitle))"
    }

    var body: some View {
        Menu {
            ForEach(SignInProvider.all.filter { !logins($0).isEmpty }) { provider in
                Section(provider.name) {
                    ForEach(logins(provider)) { login in
                        Button(Self.title(login)) { set(provider, login: login.id) }
                    }
                }
            }
            Menu("Without a saved login") {
                ForEach(SignInProvider.all) { provider in Button(provider.name) { set(provider, login: nil) } }
            }
        } label: {
            HStack(spacing: 8) {
                if let linked { ItemIconView(summary: linked, size: interface(20)) }
                if field.value.isEmpty {
                    Text("Choose an account").foregroundStyle(Theme.link)
                } else {
                    Text(chosen).lineLimit(1)
                }
                Image(systemName: "chevron.down").font(interface.font(9, .semibold)).foregroundStyle(.secondary)
            }
            .font(interface.font(14))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Sign in with")
        .accessibilityValue(chosen)
    }

    private var chosen: String {
        guard let linked else { return field.value }
        let title = Self.title(linked)
        return title.localizedCaseInsensitiveContains(field.value) ? title : "\(field.value): \(title)"
    }

    private func set(_ provider: SignInProvider, login: String?) {
        field.value = provider.name
        field.linkedItemID = login
    }
}

struct LinkedItemLabel: View {
    let itemID: String
    let store: VaultStore
    @Environment(\.interface) private var interface

    var body: some View {
        if let summary = store.summary(itemID) {
            HStack(spacing: 8) {
                ItemIconView(summary: summary, size: interface(22))
                Text(summary.overview.title).font(interface.font(14)).lineLimit(1)
            }
        } else {
            Text("This item no longer exists").font(interface.font(14)).foregroundStyle(.secondary)
        }
    }
}

/// Picks an item to link, from the same vault only.
struct LinkedItemPicker: View {
    let item: VaultItem
    let store: VaultStore
    let pick: (ItemSummary) -> Void

    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @Environment(\.dismiss) private var dismiss

    private var matches: [ItemSummary] {
        let linked = Set(item.details.sections.flatMap(\.fields).filter { $0.kind == .linkedItem }.map(\.value))
        return store.summaries.filter {
            $0.vaultID == item.vaultID && $0.id != item.id && !linked.contains($0.id)
                && $0.trashedAt == nil && !$0.overview.isArchived
                && (query.isEmpty || $0.overview.title.localizedStandardContains(query) || $0.overview.subtitle.localizedStandardContains(query))
        }
        .sorted { $0.overview.title.localizedStandardCompare($1.overview.title) == .orderedAscending }
    }

    var body: some View {
        VStack(spacing: 10) {
            TextField("Search items", text: $query, prompt: Text("Search items"))
                .transferField()
                .focused($searchFocused)
                .onSubmit { if let first = matches.first { choose(first) } }
            if matches.isEmpty {
                Text(query.isEmpty ? "No other items in this vault" : "No matching items in this vault")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(matches) { match in
                            Button { choose(match) } label: { LinkChoice(summary: match) }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 320, height: 320)
        .onAppear { searchFocused = true }
    }

    private func choose(_ summary: ItemSummary) {
        pick(summary)
        dismiss()
    }
}

private struct LinkChoice: View {
    let summary: ItemSummary
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            ItemIconView(summary: summary, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(summary.overview.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                if !summary.overview.subtitle.isEmpty {
                    Text(summary.overview.subtitle).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(height: 44)
        .background(hovering ? Color.primary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}
