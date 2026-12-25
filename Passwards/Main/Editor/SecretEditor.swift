import PasswardsCore
import PasswardsOrchestration
import SwiftUI

/// A hidden value with an eye to show it, and a generator where one makes sense.
struct SecretEditor: View {
    enum Generator { case password, answer }

    @Binding var field: ItemField
    let name: String
    let focus: EditorFocusBinding
    let generator: Generator?

    /// nil = as the setting says.
    @State private var isToggledOn: Bool?
    @AppStorage(SettingsKeys.alwaysShowPasswords) private var alwaysShows = false
    @State private var generatorShown = false
    @Environment(\.interface) private var interface

    var body: some View {
        HStack(spacing: 4) {
            SecretField(name: name, prompt: prompt, text: $field.value, revealed: revealed, focus: focus, fieldID: field.id)
            if generator == .password, !field.value.isEmpty {
                StrengthBar(score: PasswordStrength.score(field.value), showLabel: false)
                    .frame(width: 60)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Strength: \(PasswordStrength.score(field.value).label)")
            }
            if generator != nil {
                if field.value.isEmpty {
                    Button(generator == .answer ? "Suggest an Answer" : "Create a New Password") { generatorShown = true }
                        .buttonStyle(.plain)
                        .font(interface.font(13, .medium))
                        .foregroundStyle(Theme.link)
                } else {
                    Button { generatorShown = true } label: { EditorIconLabel(systemName: "dice", tint: Theme.accent) }
                        .buttonStyle(.plain)
                        .help(generator == .answer ? "Suggest an Answer" : "Create a New Password")
                        .accessibilityLabel(generator == .answer ? "Suggest an answer" : "Create a new password")
                }
            }
        }
        .popover(isPresented: $generatorShown, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
            if generator == .answer { AnswerGenerator(use: use) } else { GeneratorPopover(context: .filling(use)) }
        }
    }

    private var revealed: Binding<Bool> {
        Binding(get: { isToggledOn ?? alwaysShows }, set: { isToggledOn = $0 })
    }

    private var prompt: String {
        generator == .answer ? "Answer" : field.label.isEmpty ? "Hidden value" : "Add \(field.label)"
    }

    private func use(_ value: String) {
        field.value = value
        isToggledOn = true // a value nobody has seen yet
    }
}

/// The text field of a secret, hidden until its eye is pressed.
struct SecretField: View {
    let name: String
    let prompt: String
    @Binding var text: String
    @Binding var revealed: Bool
    let focus: EditorFocusBinding
    let fieldID: UUID
    @Environment(\.interface) private var interface

    var body: some View {
        HStack(spacing: 4) {
            Group {
                if revealed {
                    TextField(name, text: $text, prompt: editorPrompt(prompt)).autocorrectionDisabled()
                } else {
                    SecureField(name, text: $text, prompt: editorPrompt(prompt))
                }
            }
            .textFieldStyle(.plain)
            .font(text.isEmpty ? interface.font(14) : .system(size: interface(14), design: .monospaced))
            .focused(focus, equals: .value(fieldID))
            if !text.isEmpty {
                Button {
                    let wasTyping = focus.wrappedValue == .value(fieldID)
                    revealed.toggle()
                    if wasTyping { Task { focus.wrappedValue = .value(fieldID) } } // it's another field now
                } label: { EditorIconLabel(systemName: revealed ? "eye.slash" : "eye") }
                    .buttonStyle(.plain)
                    .help(revealed ? "Conceal" : "Reveal")
                    .accessibilityLabel(revealed ? "Conceal \(name)" : "Reveal \(name)")
            }
        }
    }
}
