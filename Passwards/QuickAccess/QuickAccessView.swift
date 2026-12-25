import PasswardsCore
import PasswardsOrchestration
import SwiftUI

/// Search field, rows and a strip of shortcuts, in one flat rounded panel.
struct QuickAccessView: View {
    let model: QuickAccessModel
    @Environment(\.interface) private var interface

    var body: some View {
        VStack(spacing: 0) {
            if model.store != nil, !model.isLoading {
                QuickAccessField(model: model).padding(interface(10))
                switch model.page {
                case .results: QuickAccessResults(model: model)
                case .actions: QuickAccessActions(model: model)
                case .largeType(let label, let value): QuickAccessLargeType(label: label, value: value, back: model.back)
                }
                QuickAccessFooter(model: model)
            } else {
                QuickAccessLocked(model: model)
            }
        }
        .frame(width: interface(550))
        .background(Theme.detailBackground)
        .clipShape(RoundedRectangle(cornerRadius: 11))
        .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(Theme.bannerBorder, lineWidth: 1) }
        .tint(Theme.accent)
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Quick Access")
    }
}

private struct QuickAccessField: View {
    @Bindable var model: QuickAccessModel
    @FocusState private var isFocused: Bool
    @Environment(\.interface) private var interface

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .font(interface.font(16, .semibold))
                .foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            TextField("Search Quick Access", text: $model.text, prompt: .hint("Search Passwards"))
                .labelsHidden()
                .textFieldStyle(.plain)
                .font(interface.font(17))
                .focused($isFocused)
            if !model.text.isEmpty {
                Button {
                    model.text = ""
                    isFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill").font(interface.font(14)).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Clear")
                .accessibilityLabel("Clear Quick Access Search")
            }
            if let store = model.store, !store.collections.isEmpty { QuickAccessScope(model: model, store: store) }
        }
        .padding(.horizontal, 11)
        .frame(height: interface(41))
        .background(Theme.searchField, in: RoundedRectangle(cornerRadius: 7))
        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.searchFieldBorder, lineWidth: 1) }
        .overlay { if isFocused { FocusRing(cornerRadius: 7) } }
        .onAppear { isFocused = true }
        .onChange(of: model.focusRequests) { isFocused = true }
    }
}

/// Which vaults are searched: all, or one collection.
struct QuickAccessScope: View {
    let model: QuickAccessModel
    let store: VaultStore
    @Environment(\.interface) private var interface

    var body: some View {
        let active = store.activeCollection
        Menu {
            choice("All Vaults", nil)
            ForEach(store.collections) { choice($0.name, $0.id) }
        } label: {
            HStack(spacing: 6) {
                if let active {
                    CollectionIcon(vaults: store.vaults(in: active), size: interface(20))
                    Text(active.name).font(interface.font(13, .medium)).lineLimit(1).frame(maxWidth: interface(150))
                } else {
                    Image(systemName: "square.stack").font(interface.font(14))
                }
                Image(systemName: "chevron.down").font(interface.font(9, .bold))
            }
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Choose which vaults to search (⌘1 to ⌘9)")
        .accessibilityLabel("Vaults to search")
        .accessibilityValue(active?.name ?? "All Vaults")
    }

    private func choice(_ title: String, _ id: String?) -> some View {
        Toggle(title, isOn: Binding(get: { store.activeCollection?.id == id }, set: { _ in model.showCollection(id) }))
    }
}

/// Asks to unlock right here, without the main window.
private struct QuickAccessLocked: View {
    let model: QuickAccessModel
    @Environment(\.interface) private var interface

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            AppIconImage(size: 46).accessibilityHidden(true)
            if model.appState.phase == .locked {
                VStack(alignment: .leading, spacing: 8) {
                    UnlockField(model: model.unlock)
                    if model.unlock.needsSecretKey { SecretKeyField(model: model.unlock) }
                    UnlockMessageLine(text: model.unlock.message ?? "Unlock Passwards to search your items.", reservesSpace: false)
                }
            } else if model.isLoading {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Opening your vault…").font(interface.font(14)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            } else {
                HStack {
                    Text(model.appState.phase == .databaseError ? "Your vault couldn’t be opened." : "Set up Passwards first.").font(interface.font(14)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Open Passwards") {
                        model.hide()
                        AppWindows.shared.showMain()
                    }
                    .buttonStyle(.transferPrimary)
                }
                .frame(minHeight: 46)
            }
        }
        .padding(16)
    }
}
