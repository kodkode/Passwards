import SwiftUI
import PasswardsCore

/// Shared looks and small controls of the editor.
enum EditorMetrics {
    /// Left of the cards, for the drag handles.
    static let gutter: CGFloat = 24
}

/// One group of rows: the main fields in a bordered card, everything else on a plain
/// tint. Leaves the gutter free for the drag handles.
struct EditorBlock<Content: View>: View {
    var isCard = false
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .fill(isCard ? AnyShapeStyle(Theme.fieldCard) : AnyShapeStyle(Color.primary.opacity(0.055)))
                    .overlay { if isCard { RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.fieldCardBorder, lineWidth: 1) } }
                    .padding(.leading, EditorMetrics.gutter)
            }
    }
}

struct EditorDivider: View {
    var body: some View {
        Theme.fieldCardBorder.frame(height: 1).padding(.leading, EditorMetrics.gutter)
    }
}

/// Gray text in an empty field. Verbatim, or an example address turns into a link.
func editorPrompt(_ text: String) -> Text { Text(verbatim: text).foregroundStyle(.tertiary) }

/// The always-visible round minus.
struct RemoveButton: View {
    let name: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "minus.circle")
                .font(.system(size: 15))
                .foregroundStyle(Theme.color(token: "red"))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Remove")
        .accessibilityLabel("Remove \(name)")
    }
}

/// An icon button inside a row.
struct EditorIconLabel: View {
    let systemName: String
    var tint: Color = .secondary

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 14))
            .foregroundStyle(tint)
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
    }
}

struct EditorProblem: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.circle.fill")
            .font(.system(size: 12))
            .foregroundStyle(Theme.color(token: "red"))
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: text, initial: true) { AccessibilityNotification.Announcement(text).post() }
    }
}

/// A text box that grows with its text.
struct GrowingTextEditor: View {
    let label: String
    @Binding var text: String
    var prompt = ""
    var minHeight: CGFloat = 20
    @Environment(\.interface) private var interface

    var body: some View {
        // The text again, hidden, gives the box its height.
        Text(text.isEmpty || text.hasSuffix("\n") ? text + " " : text)
            .font(interface.font(14))
            .frame(maxWidth: .infinity, minHeight: interface(minHeight), alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .hidden()
            .overlay(alignment: .topLeading) {
                TextEditor(text: $text)
                    .font(interface.font(14))
                    .scrollContentBackground(.hidden)
                    .scrollDisabled(true)
                    .padding(.horizontal, -5) // the text view's own inset
                    .accessibilityLabel(label)
            }
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    editorPrompt(prompt).font(interface.font(14)).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
    }
}
