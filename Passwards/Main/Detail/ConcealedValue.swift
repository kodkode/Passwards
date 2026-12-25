import SwiftUI
import PasswardsCore

/// A password: ten dots whatever its length, or its characters in color. Never
/// selectable, since a drag or a Service would skip the clipboard protection.
struct ConcealedValue: View {
    let value: String
    let isRevealed: Bool
    /// A private key keeps its lines and has no colors.
    var isKey = false
    @Environment(\.interface) private var interface

    var body: some View {
        if !isRevealed {
            Text(String(repeating: "•", count: 10))
                .font(interface.font(15, .medium))
                .kerning(1)
                .accessibilityLabel("Concealed")
        } else if isKey {
            Text(value)
                .font(.system(size: interface(11.5), design: .monospaced))
                .fixedSize(horizontal: false, vertical: true)
        } else {
            // The invisible spaces let it wrap anywhere, not only after a symbol. A
            // passphrase wraps between its words.
            Text(Theme.coloredPassword(value.contains(where: \.isWhitespace) ? value : value.map(String.init).joined(separator: "\u{200B}"),
                                       font: .system(size: interface(14), design: .monospaced)))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(value)
        }
    }
}

/// How strong the password is, in a word and a ring that fills up.
struct StrengthLabel: View {
    let score: PasswordStrength.Score
    @Environment(\.interface) private var interface

    var body: some View {
        HStack(spacing: 7) {
            Text(score.label)
                .font(interface.font(12.5))
                .foregroundStyle(.secondary)
                .fixedSize()
            ZStack {
                Circle().stroke(Color.primary.opacity(0.14), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: Double(score.rawValue + 1) / Double(PasswordStrength.Score.allCases.count))
                    .stroke(Theme.strengthColor(score), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: interface(13), height: interface(13))
        }
    }
}
