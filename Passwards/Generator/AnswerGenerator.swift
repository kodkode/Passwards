import PasswardsCore
import SwiftUI

/// Suggests a few random words as the answer to a security question: impossible to
/// look up, and still easy to read out on the phone.
struct AnswerGenerator: View {
    let use: (String) -> Void

    @State private var wordCount = 3
    @State private var answer = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                HStack {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Use") {
                        use(answer)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .keyboardShortcut(.defaultAction)
                }
                Button(action: regenerate) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 30, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut("r", modifiers: .command)
                .help("New Answer (⌘R)")
                .accessibilityLabel("New answer")
            }
            Text(answer)
                .font(.system(size: 15))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                .padding(11)
                .background(Theme.searchField, in: RoundedRectangle(cornerRadius: 7))
                .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.searchFieldBorder, lineWidth: 1) }
                .accessibilityLabel("Suggested answer")
                .accessibilityValue(answer)
            HStack(spacing: 10) {
                Text("Words").font(.system(size: 13))
                Slider(value: Binding(get: { Double(wordCount) }, set: { wordCount = Int($0.rounded()) }), in: 3...8)
                    .controlSize(.small)
                    .tint(Theme.accent)
                    .accessibilityLabel("Words")
                    .accessibilityValue("\(wordCount)")
                Text("\(wordCount)").font(.system(size: 13).monospacedDigit()).frame(width: 16)
            }
        }
        .padding(14)
        .frame(width: 300)
        .onAppear(perform: regenerate)
        .onChange(of: wordCount) { regenerate() }
    }

    private func regenerate() {
        answer = PasswordGenerator.memorable(.init(wordCount: wordCount, separator: .spaces, capitalize: false, fullWords: true))
    }
}
