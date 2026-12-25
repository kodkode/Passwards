import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// The item's former passwords, newest first.
struct PasswordHistorySheet: View {
    let store: VaultStore
    let item: VaultItem
    /// Those not as the setting says.
    @State private var toggled: Set<PasswordHistoryID> = []
    @AppStorage(SettingsKeys.alwaysShowPasswords) private var alwaysShowPasswords = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.interface) private var interface

    var body: some View {
        let passwords = item.details.previousPasswords
        TransferPage(title: "Password History", close: { dismiss() }) {
            if passwords.isEmpty {
                Text("There are no earlier passwords.").foregroundStyle(.secondary).frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(passwords.enumerated()), id: \.element.id) { index, password in
                            if index > 0 { Theme.fieldCardBorder.frame(height: 1) }
                            row(password.id, password.entry)
                        }
                    }
                    .detailCard()
                    .padding(18)
                }
            }
        } footer: {
            Button("Done") { dismiss() }.buttonStyle(.transferPrimary).keyboardShortcut(.defaultAction)
        }
        .frame(width: interface(480), height: interface(440))
        .overlay(alignment: .bottom) { ToastHost(store: store, itemWindow: true) }
    }

    private func row(_ id: PasswordHistoryID, _ entry: PasswordHistoryEntry) -> some View {
        let isRevealed = toggled.contains(id) != alwaysShowPasswords
        return DetailRow(label: "used until \(entry.replacedAt.formatted(date: .long, time: .shortened))") {
            ItemActions.copy(ItemField(label: "previous password", kind: .concealed, value: entry.value), of: item.id, store: store)
        } value: {
            ConcealedValue(value: entry.value, isRevealed: isRevealed)
        } menu: {
            Button(isRevealed ? "Conceal" : "Reveal") { toggled.formSymmetricDifference([id]) }
            Button("Show in Large Type") { LargeTypeWindow.open(LargeTypeTarget(itemID: item.id, source: .previousPassword(id))) }
        }
    }
}
