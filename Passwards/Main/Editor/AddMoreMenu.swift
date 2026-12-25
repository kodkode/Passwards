import PasswardsCore
import SwiftUI

/// What the editor can add to an item.
enum EditorAddition {
    case securityQuestion, field(FieldKind), signIn, location, section, files, link
}

/// The full-width row at the end of a section.
struct AddMoreMenu: View {
    /// For a section of security questions, which holds nothing else.
    var isForQuestions = false
    let hasLocation: Bool
    /// Items can only be linked once this one exists.
    let canLink: Bool
    let add: (EditorAddition) -> Void

    @State private var hovering = false
    @Environment(\.interface) private var interface

    private static let kinds: [FieldKind] = [.text, .url, .email, .address, .date, .monthYear, .otp, .concealed, .phone]

    var body: some View {
        Group {
            if isForQuestions {
                Button { add(.securityQuestion) } label: { row("Add another question", showsArrow: false) }
            } else {
                Menu { choices } label: { row("Add more", showsArrow: true) }
                    .menuStyle(.button)
                    .menuIndicator(.hidden)
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .padding(.leading, EditorMetrics.gutter)
    }

    @ViewBuilder
    private var choices: some View {
        Button { add(.securityQuestion) } label: {
            Text("Security Question")
            Text("With an answer nobody can guess")
        }
        Divider()
        ForEach(Self.kinds, id: \.self) { kind in
            Button(kind.displayName) { add(.field(kind)) }
        }
        Button("Sign in with…") { add(.signIn) }
        Button("Location") { add(.location) }.disabled(hasLocation)
        Divider()
        Button("Section") { add(.section) }
        Divider()
        Button("Attach a File…") { add(.files) }
        Button(canLink ? "Link a Related Item…" : "Link a Related Item (save first)") { add(.link) }.disabled(!canLink)
    }

    private func row(_ title: String, showsArrow: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "plus").font(interface.font(12, .semibold))
            Text(title).font(interface.font(13, .medium))
            Spacer()
            if showsArrow { Image(systemName: "chevron.down").font(interface.font(10, .semibold)).foregroundStyle(.secondary) }
        }
        .foregroundStyle(Theme.link)
        .padding(.horizontal, 14)
        .frame(height: interface(38))
        .background(hovering ? Theme.accent.opacity(0.12) : .clear)
        .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8))
        .contentShape(Rectangle())
    }
}
