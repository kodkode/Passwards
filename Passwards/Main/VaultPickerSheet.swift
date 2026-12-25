import AppKit
import SwiftUI
import PasswardsCore

/// Picks the vault to move or duplicate items to: type to filter, arrow keys and
/// Return to choose.
struct VaultPickerSheet: View {
    let store: VaultStore
    let request: VaultPickerRequest

    @State private var filter = ""
    @State private var chosen: String?
    @FocusState private var filterFocused: Bool
    @Environment(\.dismiss) private var dismiss

    private var isMove: Bool { request.purpose == .move }
    private var items: [ItemSummary] { request.itemIDs.compactMap(store.summary) }

    private var vaults: [Vault] {
        store.vaults.filter { filter.isEmpty || $0.attributes.name.localizedStandardContains(filter) }
    }

    /// The vault everything is already in.
    private func isCurrent(_ vault: Vault) -> Bool { items.allSatisfy { $0.vaultID == vault.id } }
    private func canChoose(_ vault: Vault) -> Bool { !isMove || !isCurrent(vault) }
    private var selected: Vault? {
        vaults.first { $0.id == chosen && canChoose($0) } ?? vaults.first(where: canChoose)
    }

    private var title: String {
        let what = items.count == 1 ? "“\(items[0].overview.title.isEmpty ? "Untitled" : items[0].overview.title)”" : "\(items.count) items"
        return "\(isMove ? "Move" : "Duplicate") \(what)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 15, weight: .bold))
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 14)
            TextField("", text: $filter, prompt: Text("Find a vault"))
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($filterFocused)
                .onSubmit(confirm)
                .onKeyPress(.downArrow) { step(1); return .handled }
                .onKeyPress(.upArrow) { step(-1); return .handled }
                .accessibilityLabel("Find a vault")
                .padding(.horizontal, 9)
                .frame(height: 30)
                .background(Theme.searchField, in: RoundedRectangle(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.searchFieldBorder, lineWidth: 1) }
                .padding(.bottom, 10)
            ScrollView {
                VStack(spacing: 1) {
                    ForEach(vaults) { row($0) }
                    if vaults.isEmpty {
                        Text("No vault with that name")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .padding(.top, 40)
                    }
                }
            }
            .frame(height: 220)
            if store.vaults.count == 1 {
                Text("You have one vault. Create another one from the File menu to move items there.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(.transferSecondary)
                Button(isMove ? "Move" : "Duplicate", action: confirm)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.transferPrimary)
                    .disabled(selected == nil)
            }
            .padding(.top, 14)
        }
        .padding(20)
        .frame(width: 380)
        .background(Theme.detailBackground)
        .onAppear {
            filterFocused = true
            if !isMove { chosen = store.vaults.first(where: isCurrent)?.id }
        }
    }

    private func row(_ vault: Vault) -> some View {
        let isSelected = selected?.id == vault.id
        return Button {
            chosen = vault.id
            if NSApp.currentEvent?.clickCount == 2 { confirm() }
        } label: {
            HStack(spacing: 10) {
                VaultBadge(symbolName: vault.attributes.symbolName, color: Theme.color(token: vault.attributes.colorToken), size: 22)
                Text(vault.attributes.name).font(.system(size: 13.5)).lineLimit(1)
                Spacer(minLength: 0)
                if isCurrent(vault) {
                    Text("Current vault")
                        .font(.system(size: 12))
                        .foregroundStyle(isSelected ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.secondary))
                }
            }
            .foregroundStyle(isSelected ? .white : .primary)
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background(isSelected ? Theme.accent : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canChoose(vault))
        .opacity(canChoose(vault) ? 1 : 0.5)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func step(_ step: Int) {
        let choices = vaults.filter(canChoose)
        guard !choices.isEmpty else { return }
        let index = choices.firstIndex { $0.id == selected?.id } ?? 0
        chosen = choices[min(max(index + step, 0), choices.count - 1)].id
    }

    private func confirm() {
        guard let vault = selected else { return }
        let ids = request.itemIDs
        dismiss()
        Task {
            if isMove { await store.move(itemIDs: ids, toVault: vault.id) } else { await store.duplicate(itemIDs: ids, toVault: vault.id) }
        }
    }
}
