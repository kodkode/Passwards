import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// Create / edit an item. Edits a LOCAL `@State` copy (never a binding into the
/// shared store — mirrors the macOS force-unwrap-crash lesson). It closes only
/// after a successful save, and keeps an encrypted draft while there are unsaved
/// changes, because the app locks (and tears this view down) on every app switch.
struct IOSItemEditorView: View {
    let vault: IOSVaultModel
    var isNew = false
    var showsCancel = true
    var onClose: () -> Void

    @State private var draft: VaultItem
    /// The item the edit started from. Held in state because the parent re-creates
    /// this view with a fresher `original` when a sync arrives mid-edit.
    @State private var base: VaultItem
    @State private var resumed: Bool
    @State private var saving = false
    @State private var saveError: String?
    @State private var discardConfirmShown = false
    @Environment(\.scenePhase) private var scenePhase

    /// Pass `resuming` to reopen a draft that a lock interrupted.
    init(vault: IOSVaultModel, original: VaultItem, resuming: VaultItem? = nil, isNew: Bool = false,
         showsCancel: Bool = true, onClose: @escaping () -> Void) {
        self.vault = vault
        self.isNew = isNew
        self.showsCancel = showsCancel
        self.onClose = onClose
        _draft = State(initialValue: resuming ?? original)
        _base = State(initialValue: original)
        _resumed = State(initialValue: resuming != nil)
    }

    private var drafts: EditorDraftKeeper { vault.core.editorDrafts }
    private var hasChanges: Bool { resumed || draft != base }

    var body: some View {
        Form {
            if resumed {
                Label("Your unsaved changes were restored.", systemImage: "arrow.uturn.backward.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section {
                HStack(spacing: 12) {
                    ItemIcon(overview: draft.overview, size: 40)
                    TextField("Title", text: $draft.overview.title)
                        .font(.headline)
                }
            }

            ForEach($draft.details.sections) { $section in
                if !section.fields.isEmpty {
                    Section {
                        ForEach($section.fields) { $field in
                            EditorFieldRow(field: $field)
                        }
                    } header: {
                        if !section.title.isEmpty { Text(section.title) }
                    }
                }
            }

            Section("Notes") {
                TextField("Notes", text: $draft.details.notes, axis: .vertical)
                    .lineLimit(3...8)
            }
        }
        .disabled(saving) // what's typed now would be in neither the item nor the draft
        .navigationTitle("\(isNew ? "New" : "Edit") \(draft.overview.category.displayName)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }
                    .disabled(saving || draft.overview.title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if showsCancel || hasChanges {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if hasChanges { discardConfirmShown = true } else { onClose() }
                    }
                    .disabled(saving)
                }
            }
        }
        // With unsaved changes, the only ways out are Save and a confirmed discard.
        .navigationBarBackButtonHidden(hasChanges)
        .interactiveDismissDisabled(hasChanges || saving)
        .onChange(of: draft) {
            if hasChanges {
                drafts.update(draft, base: isNew ? nil : base)
            } else {
                Task { await drafts.clear() } // typed, then undone
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { Task { await drafts.flush() } }
        }
        .alert("Discard your changes?", isPresented: $discardConfirmShown) {
            Button("Discard Changes", role: .destructive) { close() }
            Button("Keep Editing", role: .cancel) {}
        }
        .alert("Not saved", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(saveError ?? "")
        }
    }

    private func save() {
        saving = true
        Task {
            do {
                try await vault.save(draft, base: isNew ? nil : base)
                close()
            } catch {
                saveError = ItemSaver.message(for: error)
            }
            saving = false
        }
    }

    private func close() {
        Task { await drafts.clear() }
        onClose()
    }
}

/// One editable field: label + a kind-appropriate input (secure for secrets with
/// a reveal toggle + a generate shortcut; multiline for addresses; plain otherwise).
private struct EditorFieldRow: View {
    @Binding var field: ItemField
    @State private var revealed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(field.label.isEmpty ? field.kind.displayName : field.label)
                .font(.caption)
                .foregroundStyle(.secondary)
            input
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private var input: some View {
        switch field.kind {
        case .file, .linkedItem:
            // The value is an internal ID: changing it would lose the file or link.
            Text("Change this on your Mac.").foregroundStyle(.secondary)
        case .concealed, .sshKey, .unknown:
            HStack(spacing: 8) {
                Group {
                    if revealed {
                        TextField(field.label, text: $field.value)
                    } else {
                        SecureField(field.label, text: $field.value)
                    }
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.body.monospaced())

                Button { revealed.toggle() } label: {
                    Image(systemName: revealed ? "eye.slash" : "eye")
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)

                if field.kind == .concealed {
                    Button {
                        field.value = PasswordGenerator.random()
                        revealed = true
                    } label: {
                        Image(systemName: "key.fill")
                    }
                    .buttonStyle(.plain).foregroundStyle(Theme.accent)
                }
            }
            if field.kind == .concealed && !field.value.isEmpty {
                StrengthBar(score: PasswordStrength.score(field.value))
                    .padding(.top, 4)
            }
        case .address:
            TextField(field.label, text: $field.value, axis: .vertical).lineLimit(2...5)
        case .email:
            TextField(field.label, text: $field.value)
                .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
        case .url:
            TextField(field.label, text: $field.value)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
        case .phone:
            TextField(field.label, text: $field.value).keyboardType(.phonePad)
        default:
            TextField(field.label, text: $field.value)
        }
    }
}
