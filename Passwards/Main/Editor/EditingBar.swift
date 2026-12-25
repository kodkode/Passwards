import SwiftUI
import PasswardsCore

/// Replaces the detail pane's action bar while editing: what is being edited, its
/// vault, Cancel and Save, on a faintly striped tint.
struct EditingBar: View {
    @Binding var item: VaultItem
    let store: VaultStore
    let isNew: Bool
    /// Off while Esc has something smaller to close.
    let cancelsWithEscape: Bool

    var body: some View {
        HStack(spacing: 10) {
            Text(isNew ? "New \(item.overview.category.displayName)" : "Editing")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Theme.fieldLabel)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            vault
            Spacer(minLength: 8)
            Button("Cancel") { store.leavingEditor {} }
                .buttonStyle(.transferSecondary)
                .keyboardShortcut(cancelsWithEscape ? .cancelAction : nil)
            Button("Save") { Task { await store.saveEditor() } }
                .buttonStyle(.transferPrimary)
                .disabled(store.isSavingEditor || EditorExtras.shared.isBusy)
                .help("Save (⌘S)")
        }
        .padding(.horizontal, 14)
        .frame(height: 54)
        .background { EditingStripes() }
        .overlay(alignment: .bottom) { Theme.contentEdge.frame(height: 1) }
    }

    /// A menu for a new item. Moving an existing item is a separate action, since its
    /// links don't move along.
    @ViewBuilder
    private var vault: some View {
        if store.vaults.count > 1, let current = store.vaults.first(where: { $0.id == item.vaultID }) {
            if isNew {
                Menu {
                    Picker("Vault", selection: $item.vaultID) {
                        ForEach(store.vaults) { Text($0.attributes.name).tag($0.id) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    pill(current, showsArrow: true)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Vault")
                .accessibilityValue(current.attributes.name)
            } else {
                pill(current, showsArrow: false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Vault: \(current.attributes.name)")
            }
        }
    }

    private func pill(_ vault: Vault, showsArrow: Bool) -> some View {
        HStack(spacing: 6) {
            VaultBadge(symbolName: vault.attributes.symbolName, color: Theme.color(token: vault.attributes.colorToken), size: 16)
            Text(vault.attributes.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
            if showsArrow { Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary) }
        }
        .padding(.leading, 5)
        .padding(.trailing, 9)
        .frame(height: 26)
        .background(showsArrow ? Color.primary.opacity(0.08) : .clear, in: Capsule())
        .contentShape(Capsule())
    }
}

private struct EditingStripes: View {
    var body: some View {
        ZStack {
            Theme.detailBackground
            Theme.fieldLabel.opacity(0.10)
            Canvas { context, size in
                var stripes = Path()
                for x in stride(from: -size.height, to: size.width, by: 14) {
                    stripes.move(to: CGPoint(x: x, y: size.height))
                    stripes.addLine(to: CGPoint(x: x + size.height, y: 0))
                }
                context.stroke(stripes, with: .color(Theme.fieldLabel.opacity(0.09)), lineWidth: 5)
            }
        }
        .clipped()
        .accessibilityHidden(true)
    }
}
