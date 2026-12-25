import KeyboardShortcuts
import PasswardsCore
import SwiftUI

/// The shortcuts that work on the selected item; its vault while its actions show;
/// or why something couldn't be done.
struct QuickAccessFooter: View {
    let model: QuickAccessModel
    @Environment(\.interface) private var interface

    var body: some View {
        HStack(spacing: interface(12)) {
            if let notice = model.notice {
                Label(notice, systemImage: "info.circle.fill")
                    .font(interface.font(12.5, .medium))
                    .onAppear { AccessibilityNotification.Announcement(notice).post() }
                    .id(notice)
            } else if model.isShowingItem {
                vault
            } else if let summary = model.selected?.summary {
                ForEach(hints(for: summary), id: \.label) { hint($0.keys, $0.label) }
            } else if let shortcut = KeyboardShortcuts.getShortcut(for: .toggleQuickAccess)?.description {
                hint(keys(shortcut), "Quick Access")
            }
            Spacer(minLength: 0)
        }
        .lineLimit(1)
        .padding(.horizontal, interface(14))
        .frame(height: interface(42))
        .background(Theme.sidebarBackground)
        .overlay(alignment: .top) { Theme.contentEdge.frame(height: 1) }
    }

    private struct Hint { let keys: [String]; let label: String }

    /// Only what the item really has.
    private func hints(for summary: ItemSummary) -> [Hint] {
        let overview = summary.overview
        var hints: [Hint] = []
        if overview.category != .login {
            if overview.strengthBucket == nil { hints.append(Hint(keys: ["⌘", "C"], label: "Copy")) }
        } else if !overview.subtitle.isEmpty {
            hints.append(Hint(keys: ["⌘", "C"], label: "Copy username"))
        }
        if overview.strengthBucket != nil { hints.append(Hint(keys: ["⇧", "⌘", "C"], label: "Copy password")) }
        if overview.hasOTP { hints.append(Hint(keys: ["⌥", "⌘", "C"], label: "Copy code")) }
        hints.append(Hint(keys: ["→"], label: "More"))
        return hints
    }

    /// "⇧⌘Space" is three keys.
    private func keys(_ shortcut: String) -> [String] {
        let modifiers = shortcut.prefix { "⌃⌥⇧⌘".contains($0) }
        return modifiers.map(String.init) + [String(shortcut.dropFirst(modifiers.count))]
    }

    private func hint(_ keys: [String], _ label: String) -> some View {
        HStack(spacing: 2) {
            ForEach(keys, id: \.self) { key in
                Text(key)
                    .font(interface.font(11.5, .medium))
                    .frame(minWidth: interface(19), minHeight: interface(19))
                    .padding(.horizontal, key.count > 1 ? 4 : 0)
                    .background(Theme.fieldCard, in: RoundedRectangle(cornerRadius: 4))
                    .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.searchFieldBorder, lineWidth: 1) }
            }
            Text(label).font(interface.font(12.5)).foregroundStyle(.secondary).padding(.leading, 3)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var vault: some View {
        if let id = model.item?.vaultID, let vault = model.store?.vaults.first(where: { $0.id == id }) {
            HStack(spacing: 7) {
                VaultBadge(symbolName: vault.attributes.symbolName, color: Theme.color(token: vault.attributes.colorToken))
                    .frame(width: interface(18), height: interface(18))
                Text(vault.attributes.name).font(interface.font(12.5)).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
    }
}
