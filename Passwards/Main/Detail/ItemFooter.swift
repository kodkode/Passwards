import SwiftUI
import PasswardsCore

/// When the item was last edited; unfolds to when it was made and its history.
struct ItemFooter: View {
    let item: VaultItem
    let present: (ItemSheet) -> Void
    @State private var isOpen = false
    @Environment(\.interface) private var interface
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: interface(4)) {
            Button { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { isOpen.toggle() } } label: {
                HStack(spacing: interface(7)) {
                    Image(systemName: "chevron.right")
                        .font(interface.font(9.5, .bold))
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                    Text("Last edited \(Self.date(item.updatedAt))")
                }
            }
            .buttonStyle(QuietButtonStyle())
            .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
            if isOpen {
                VStack(alignment: .leading, spacing: interface(2)) {
                    Text("Created \(Self.date(item.createdAt))")
                        .padding(.horizontal, 8)
                        .frame(minHeight: interface(26))
                    Button("View item history") { present(.history) }
                        .buttonStyle(QuietButtonStyle(height: 26))
                        .foregroundStyle(Theme.link)
                    // Also here, for when the password itself is gone.
                    if !item.details.passwordHistory.isEmpty {
                        Button("View password history") { present(.passwordHistory) }
                            .buttonStyle(QuietButtonStyle(height: 26))
                            .foregroundStyle(Theme.link)
                    }
                }
                .padding(.leading, interface(16))
            }
        }
        .font(interface.font(12.5))
        .foregroundStyle(.secondary)
        .padding(.leading, interface(6))
    }

    private static func date(_ date: Date) -> String { date.formatted(date: .complete, time: .standard) }
}
