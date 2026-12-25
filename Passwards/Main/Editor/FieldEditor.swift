import PasswardsCore
import PasswardsOrchestration
import SwiftUI

/// One field: its editable label above the value, with the value's editor chosen by kind.
struct FieldEditor: View {
    @Binding var item: VaultItem
    let fieldID: UUID
    let store: VaultStore
    let focus: EditorFocusBinding
    /// Question fields get a list of common questions beside the label.
    var isQuestion = false
    @Environment(\.interface) private var interface

    /// By ID, so a view still on its way out after a removal can't reach another field.
    private var field: Binding<ItemField> {
        Binding(
            get: { item.details.field(fieldID) ?? ItemField(label: "", kind: .text) },
            set: { new in item.details.updateField(fieldID) { $0 = new } }
        )
    }
    /// Worked out from the private key.
    private var isDerived: Bool { item.isDerivedFromSSHKey(field.wrappedValue) }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                label
                value
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if field.wrappedValue.purpose == nil, !isDerived {
                RemoveButton(name: name) {
                    item.details.removeField(fieldID)
                    store.pendingAttachments[fieldID] = nil
                }
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, interface(8))
    }

    private var name: String {
        let field = field.wrappedValue
        return field.label.isEmpty ? field.kind.displayName : field.label
    }

    @ViewBuilder
    private var label: some View {
        if isDerived {
            Text(field.wrappedValue.label).font(interface.font(12)).foregroundStyle(Theme.fieldLabel)
        } else {
            HStack(spacing: 4) {
                TextField(isQuestion ? "Question" : "Label", text: field.label, prompt: editorPrompt(isQuestion ? "Question" : "Label"))
                    .textFieldStyle(.plain)
                    .font(interface.font(12))
                    .foregroundStyle(Theme.fieldLabel)
                    .focused(focus, equals: .label(fieldID))
                    .onSubmit { focus.wrappedValue = .value(fieldID) }
                    .accessibilityLabel(isQuestion ? "Question" : "Label of \(name)")
                if isQuestion { questions }
            }
        }
    }

    private var questions: some View {
        Menu {
            ForEach(SecurityQuestions.common, id: \.self) { question in
                Button(question) {
                    field.wrappedValue.label = question
                    focus.wrappedValue = .value(fieldID)
                }
            }
        } label: {
            EditorIconLabel(systemName: "text.badge.plus", tint: Theme.accent)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Common Questions")
        .accessibilityLabel("Common questions")
    }

    @ViewBuilder
    private var value: some View {
        switch field.wrappedValue.kind {
        case .concealed,
             .text where field.wrappedValue.purpose == .password:
            SecretEditor(
                field: field, name: name, focus: focus,
                generator: isQuestion ? .answer : item.overview.category.offersGenerator(for: field.wrappedValue) ? .password : nil
            )
        case .otp:
            OneTimePasswordEditor(value: field.value, name: name, appState: store.appState, isCurrent: isStillOpen, focus: focus, fieldID: fieldID)
        case .sshKey:
            SSHKeyEditor(item: $item, fieldID: fieldID, store: store)
        case .date:
            DateEditor(value: field.value, name: name).padding(.top, 1)
            ExpiryReminderMenu(item: $item, field: field.wrappedValue)
        case .monthYear:
            MonthYearEditor(value: field.value, name: name).padding(.top, 1)
            ExpiryReminderMenu(item: $item, field: field.wrappedValue)
        case .address:
            GrowingTextEditor(label: name, text: field.value, prompt: "Address", minHeight: 36)
                .focused(focus, equals: .value(fieldID))
        case .url:
            // Only logins are filled in on websites, and a Password may become one.
            WebsiteEditor(field: field, name: name, focus: focus, hasRule: [.login, .password].contains(item.overview.category))
        case .file:
            FileEditor(field: field, item: $item, store: store)
        case .linkedItem:
            LinkedItemLabel(itemID: field.wrappedValue.value, store: store)
        case .signInWith:
            SignInEditor(field: field, itemID: item.id, store: store)
        case .unknown:
            Text("Made with a newer version of Passwards").font(interface.font(13)).foregroundStyle(.secondary)
        case .text where isDerived:
            Text(field.wrappedValue.value)
                .font(.system(size: interface(12), design: .monospaced))
                .lineLimit(3)
                .truncationMode(.middle)
                .foregroundStyle(.secondary)
        case .text, .email, .phone:
            TextField(name, text: field.value, prompt: editorPrompt(prompt))
                .textFieldStyle(.plain)
                .font(interface.font(14))
                .autocorrectionDisabled() // names, addresses and codes are not words
                .focused(focus, equals: .value(fieldID))
        }
    }

    private var prompt: String {
        if field.wrappedValue.kind == .email { return "name@example.com" }
        return field.wrappedValue.label.isEmpty ? field.wrappedValue.kind.displayName : "Add \(field.wrappedValue.label)"
    }

    /// False once the vault locked or the editor closed.
    private func isStillOpen() -> Bool { store.appState.phase == .unlocked && store.editorDraft?.id == item.id }
}
