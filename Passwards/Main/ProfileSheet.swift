import SwiftUI
import PasswardsCore

/// Picks the identity and payment card that are the user's own, to have them at hand.
struct ProfileSheet: View {
    let store: VaultStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        TransferPage(title: "Profile", close: { dismiss() }) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Choose the identity and the payment card you use most, and open them from here. Your choice stays on this Mac.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 0) {
                    ForEach(VaultStore.profileCategories) { category in
                        if category != VaultStore.profileCategories.first { Theme.fieldCardBorder.frame(height: 1) }
                        row(category)
                    }
                }
                .transferCard()
            }
            .padding(.horizontal, 20)
            .padding(.top, 4)
        } footer: {
            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.transferPrimary)
        }
        .frame(width: 480, height: 300)
    }

    private func row(_ category: PasswardsCore.Category) -> some View {
        let name = category == .creditCard ? "Payment Card" : category.displayName
        let chosen = store.profileItem(category)
        let choices = store.profileChoices(category)
        return HStack(spacing: 12) {
            Group {
                if let chosen { ItemIconView(summary: chosen, size: 32) } else { CategoryIconView(category: category, size: 32).opacity(0.45) }
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 11.5)).foregroundStyle(Theme.fieldLabel)
                Text(chosen.map(title) ?? "None").font(.system(size: 14)).foregroundStyle(chosen == nil ? .secondary : .primary).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            if let chosen {
                Button("Show") {
                    dismiss()
                    store.open(chosen.id)
                }
                .accessibilityLabel("Show \(title(chosen))")
            }
            Menu(chosen == nil ? "Select…" : "Change…") {
                Picker(name, selection: Binding(get: { chosen?.id }, set: { store.setProfile($0, for: category) })) {
                    Text("None").tag(String?.none)
                    ForEach(choices) { Text(title($0)).tag(String?.some($0.id)) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(choices.isEmpty && chosen == nil)
            .help(choices.isEmpty && chosen == nil ? "You have no item of this kind yet" : "")
            .accessibilityLabel("Select \(name)")
        }
        .buttonStyle(.transferSecondary)
        .padding(.horizontal, 14)
        .frame(height: 64)
    }

    private func title(_ item: ItemSummary) -> String { item.overview.title.isEmpty ? "Untitled" : item.overview.title }
}
