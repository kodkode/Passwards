import PasswardsOrchestration
import SwiftUI

/// The account password field: Touch ID button while empty, reveal eye and arrow
/// once something is typed.
struct UnlockField: View {
    @Bindable var model: UnlockModel
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 10) {
            // Two fields, because only a secure one keeps the text from other apps.
            Group {
                if model.isRevealed {
                    TextField("Enter your password", text: $model.password, prompt: .hint("Enter your password"))
                } else {
                    SecureField("Enter your password", text: $model.password, prompt: .hint("Enter your password"))
                }
            }
            .labelsHidden()
            .textFieldStyle(.plain)
            .font(.system(size: 14))
            .focused($isFocused)
            .onSubmit(model.unlock)
            .disabled(model.isWorking)

            if !model.password.isEmpty {
                button(model.isRevealed ? "eye.slash" : "eye", model.isRevealed ? "Hide password" : "Show password", color: .secondary) {
                    model.isRevealed.toggle()
                    model.requestFocus()
                }
                divider
                if model.isWorking {
                    ProgressView().controlSize(.small).frame(width: 24)
                } else {
                    button("arrow.right", "Unlock", color: model.canUnlock ? Theme.accent : .secondary, action: model.unlock)
                        .disabled(!model.canUnlock)
                }
            } else if model.touchID == .ready {
                divider
                button("touchid", "Unlock with Touch ID", color: Theme.accent, action: model.useTouchID)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .frame(height: 46)
        .modifier(UnlockFieldFrame(isFocused: isFocused))
        .task { isFocused = true }
        // Next turn: the revealed field doesn't exist yet when this is asked for.
        .onChange(of: model.focusRequests) { Task { isFocused = true } }
        .onChange(of: model.isWorking) { _, working in if !working { Task { isFocused = true } } }
    }

    private var divider: some View { Theme.bannerBorder.frame(width: 1, height: 22) }

    private func button(_ symbol: String, _ label: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: symbol == "touchid" ? 20 : 14, weight: symbol == "arrow.right" ? .bold : .regular))
                .foregroundStyle(color)
                .frame(width: 24, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// The Secret Key, asked for only when this Mac doesn't have it.
struct SecretKeyField: View {
    @Bindable var model: UnlockModel
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField("Secret Key", text: $model.secretKey, prompt: .hint("Secret Key (A3-…)"))
            .labelsHidden()
            .textFieldStyle(.plain)
            .font(.system(size: 13, design: .monospaced))
            .focused($isFocused)
            .onSubmit(model.unlock)
            .padding(.horizontal, 14)
            .frame(height: 46)
            .modifier(UnlockFieldFrame(isFocused: isFocused))
    }
}

private struct UnlockFieldFrame: ViewModifier {
    let isFocused: Bool

    func body(content: Content) -> some View {
        content
            .background(Theme.searchField, in: RoundedRectangle(cornerRadius: 9))
            .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.searchFieldBorder, lineWidth: 1) }
            .overlay { if isFocused { FocusRing(cornerRadius: 9) } }
    }
}

/// The pale blue ring around the field that has the keyboard, as in the search field.
struct FocusRing: View {
    let cornerRadius: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius + 3)
            .strokeBorder(Color(.sRGB, red: 0x8F / 255, green: 0xB9 / 255, blue: 0xF6 / 255), lineWidth: 2.5)
            .padding(-3.5)
            .allowsHitTesting(false)
    }
}

extension Text {
    /// Placeholder text, never turned into a link.
    static func hint(_ text: String) -> Text { Text(verbatim: text).foregroundStyle(.secondary) }
}

/// The small grey line under the field.
struct UnlockMessageLine: View {
    let text: String?
    /// Keeps its place, so the field doesn't jump when it appears.
    var reservesSpace = true

    var body: some View {
        Text(text ?? " ")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .lineLimit(2, reservesSpace: reservesSpace)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityHidden(text == nil)
    }
}
