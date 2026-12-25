import SwiftUI

/// A label over a value. A click anywhere does the row's action; under the mouse
/// (or with the keyboard on it) the right end says which, next to a menu with more.
struct DetailRow<Value: View, Accessory: View, MenuItems: View>: View {
    let label: String
    var actionTitle = "Copy"
    /// Rows outside a card have round corners of their own.
    var isInCard = true
    /// Read with the row's button, for what `accessory` shows: that goes away while the
    /// row has the keyboard.
    var spokenValue = ""
    let action: () -> Void
    @ViewBuilder let value: Value
    /// At the right end while the row isn't in use.
    @ViewBuilder let accessory: Accessory
    @ViewBuilder let menu: MenuItems

    @State private var hovering = false
    @FocusState private var rowIsFocused: Bool
    @FocusState private var menuIsFocused: Bool
    @Environment(\.interface) private var interface
    @Environment(\.isEnabled) private var isEnabled

    private var isActive: Bool { isEnabled && (hovering || rowIsFocused || menuIsFocused) }

    var body: some View {
        VStack(alignment: .leading, spacing: interface(3)) {
            Text(label)
                .font(interface.font(11.5))
                .foregroundStyle(Theme.fieldLabel)
            value.font(interface.font(14))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .allowsHitTesting(false)
        .padding(.leading, interface(14))
        // Kept free for what appears there, so it never covers a long value.
        .padding(.trailing, interface(114))
        .padding(.vertical, interface(9))
        .frame(minHeight: interface(52))
        // A real button behind the text, so the keyboard and VoiceOver can use it
        // and the value stays readable by itself.
        .background {
            Button(action: action) {
                (isActive ? Theme.rowHover : .clear).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($rowIsFocused)
            .focusEffectDisabled()
            .accessibilityLabel("\(actionTitle) \(label)")
            .accessibilityValue(spokenValue)
        }
        .overlay(alignment: .trailing) {
            accessory
                .padding(.trailing, interface(16))
                .opacity(isActive ? 0 : 1)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .trailing) { controls }
        .clipShape(RoundedRectangle(cornerRadius: isInCard ? 0 : 8))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            Button(actionTitle, action: action)
            menu
        }
    }

    private var controls: some View {
        HStack(spacing: 0) {
            Text(actionTitle)
                .font(interface.font(12.5, .bold))
                .padding(.horizontal, interface(12))
                .opacity(isActive ? 1 : 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            Menu { menu } label: {
                Image(systemName: "chevron.down")
                    .font(interface.font(10, .bold))
                    // Not opacity: that would hide the menu from VoiceOver.
                    .foregroundStyle(isActive ? Color.primary : .clear)
                    .frame(width: interface(32))
                    .frame(maxHeight: .infinity)
                    .background(isActive ? Theme.rowMenu : .clear)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .focused($menuIsFocused)
            .focusEffectDisabled()
            .accessibilityLabel("\(label) options")
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

extension DetailRow where Accessory == EmptyView {
    init(label: String, actionTitle: String = "Copy", isInCard: Bool = true, action: @escaping () -> Void,
         @ViewBuilder value: () -> Value, @ViewBuilder menu: () -> MenuItems) {
        self.init(label: label, actionTitle: actionTitle, isInCard: isInCard, action: action, value: value, accessory: { EmptyView() }, menu: menu)
    }
}
