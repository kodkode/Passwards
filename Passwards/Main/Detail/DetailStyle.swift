import SwiftUI

extension Theme {
    /// Behind a row under the mouse, and the darker end of it that opens the menu.
    static let rowHover = fieldLabel.opacity(0.13)
    static let rowMenu = fieldLabel.opacity(0.2)

    /// The accent, light enough to read as text on the dark background.
    static let link = Color(light: NSColor(srgbRed: 0x05 / 255, green: 0x72 / 255, blue: 0xEC / 255, alpha: 1),
                            dark: NSColor(srgbRed: 0x5A / 255, green: 0xA9 / 255, blue: 1, alpha: 1))

    /// Digits blue, symbols red, as in `coloredPassword`.
    static func characterColor(_ character: Character) -> Color {
        coloredPassword(String(character)).runs.first?.foregroundColor ?? .primary
    }
}

/// Text buttons without a frame, tinted under the mouse: the bar and the footer.
struct QuietButtonStyle: ButtonStyle {
    var padding: CGFloat = 8
    var height: CGFloat = 28

    func makeBody(configuration: Configuration) -> some View {
        QuietButton(configuration: configuration, padding: padding, height: height)
    }

    private struct QuietButton: View {
        let configuration: Configuration
        let padding: CGFloat
        let height: CGFloat
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.interface) private var interface

        var body: some View {
            configuration.label
                .padding(.horizontal, padding)
                .frame(minHeight: interface(height))
                .background(configuration.isPressed ? Theme.rowMenu : hovering && isEnabled ? Theme.rowHover : .clear,
                            in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
                .opacity(isEnabled ? 1 : 0.5)
                .onHover { hovering = $0 }
        }
    }
}

/// A group title inside the page.
struct DetailHeading: View {
    let text: String
    @Environment(\.interface) private var interface

    var body: some View {
        Text(text)
            .font(interface.font(11, .bold))
            .textCase(.uppercase)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, interface(14))
            .padding(.bottom, interface(4))
    }
}

extension View {
    /// The outline around the main fields and around a secure note.
    func detailCard() -> some View {
        clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.fieldCardBorder, lineWidth: 1) }
    }
}
