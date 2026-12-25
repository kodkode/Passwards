import SwiftUI
import PasswardsCore

/// Creates a vault, or edits one.
struct NewVaultSheet: View {
    let store: VaultStore
    /// nil = create a new vault; non-nil = edit this existing vault.
    var vault: Vault?
    @Environment(\.dismiss) private var dismiss
    @State private var attributes: VaultAttributes
    @State private var isSaving = false
    @FocusState private var nameFocused: Bool

    init(store: VaultStore, vault: Vault? = nil) {
        self.store = store
        self.vault = vault
        // Edited as a whole, so values this sheet doesn't show are kept.
        _attributes = State(initialValue: vault?.attributes ?? VaultAttributes(name: ""))
    }

    private static let symbols = [
        "lock.fill", "person.fill", "person.2.fill", "house.fill", "briefcase.fill", "building.2.fill", "creditcard.fill", "banknote.fill",
        "cart.fill", "airplane", "car.fill", "heart.fill", "cross.case.fill", "pawprint.fill", "graduationcap.fill", "book.fill",
        "folder.fill", "doc.text.fill", "envelope.fill", "phone.fill", "desktopcomputer", "server.rack", "wifi", "globe",
        "gamecontroller.fill", "music.note", "camera.fill", "star.fill", "flag.fill", "leaf.fill", "bolt.fill", "wrench.and.screwdriver.fill",
    ]
    private static let colors = ["blue", "sky", "teal", "green", "yellow", "orange", "red", "pink", "purple", "indigo", "steel", "gray"]

    private var name: String { attributes.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            Text(vault == nil ? "New Vault" : "Edit Vault")
                .font(.system(size: 15, weight: .bold))
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 16)
            VaultBadge(symbolName: attributes.symbolName, color: Theme.color(token: attributes.colorToken), size: 72)
                .accessibilityHidden(true)
                .padding(.bottom, 16)
            TextField("", text: $attributes.name, prompt: Text("Vault name"))
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .focused($nameFocused)
                .accessibilityLabel("Vault name")
                .onSubmit(save)
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(Theme.searchField, in: RoundedRectangle(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.searchFieldBorder, lineWidth: 1) }
                .padding(.bottom, 8)
            TextField("", text: Binding(get: { attributes.description ?? "" }, set: { attributes.description = $0 }),
                      prompt: Text("Description (optional)"), axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .lineLimit(2...4)
                .accessibilityLabel("Description")
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Theme.searchField, in: RoundedRectangle(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.searchFieldBorder, lineWidth: 1) }
                .padding(.bottom, 16)
            grid(columns: 12, spacing: 6) {
                ForEach(Self.colors, id: \.self) { token in
                    Button { attributes.colorToken = token } label: {
                        Circle()
                            .fill(Theme.color(token: token))
                            .frame(width: 20, height: 20)
                            .overlay {
                                if attributes.colorToken == token {
                                    Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(token.capitalized)
                    .accessibilityAddTraits(attributes.colorToken == token ? .isSelected : [])
                }
            }
            .padding(.bottom, 12)
            grid(columns: 8, spacing: 4) {
                ForEach(Self.symbols, id: \.self) { symbol in
                    let isChosen = attributes.symbolName == symbol
                    Button { attributes.symbolName = symbol } label: {
                        Image(systemName: symbol)
                            .font(.system(size: 14))
                            .foregroundStyle(isChosen ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .background(isChosen ? Theme.color(token: attributes.colorToken) : Theme.fieldCard, in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(symbol.replacingOccurrences(of: ".fill", with: "").replacingOccurrences(of: ".", with: " "))
                    .accessibilityAddTraits(isChosen ? .isSelected : [])
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(.transferSecondary)
                Button(vault == nil ? "Create" : "Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.transferPrimary)
                    .disabled(name.isEmpty || isSaving)
            }
            .padding(.top, 20)
        }
        .padding(20)
        .frame(width: 394)
        .background(Theme.detailBackground)
        .onAppear { nameFocused = true }
    }

    private func grid(columns: Int, spacing: CGFloat, @ViewBuilder content: () -> some View) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: spacing), count: columns), spacing: spacing, content: content)
    }

    private func save() {
        guard !name.isEmpty, !isSaving else { return }
        isSaving = true
        Task {
            attributes.name = name
            // "" removes it; nil would keep the old one.
            attributes.description = (attributes.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if await store.saveVault(id: vault?.id, attributes) { dismiss() }
            isSaving = false
        }
    }
}

/// Deleting a vault takes everything in it along, so its name has to be typed.
struct DeleteVaultSheet: View {
    let store: VaultStore
    let vault: Vault
    @Environment(\.dismiss) private var dismiss
    @State private var typedName = ""
    @State private var isDeleting = false
    @FocusState private var focused: Bool

    private var name: String { vault.attributes.name }
    private var isConfirmed: Bool { typedName.trimmingCharacters(in: .whitespaces) == name.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        let count = store.itemCount(inVault: vault.id)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                VaultBadge(symbolName: vault.attributes.symbolName, color: Theme.color(token: vault.attributes.colorToken), size: 36)
                Text("Delete “\(name)”?").font(.system(size: 15, weight: .bold)).lineLimit(2)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Text(count == 0
                 ? "The vault is empty. It is removed from all your devices."
                 : "This permanently deletes the vault and \(count == 1 ? "the item" : "the \(count) items") in it, on all your devices. It can’t be undone. Move the items you want to keep first.")
                .font(.system(size: 13))
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                Text("Type the vault’s name to confirm").font(.system(size: 12)).foregroundStyle(.secondary)
                TextField("", text: $typedName, prompt: Text(name))
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($focused)
                    .accessibilityLabel("Vault name")
                    .padding(.horizontal, 9)
                    .frame(height: 30)
                    .background(Theme.searchField, in: RoundedRectangle(cornerRadius: 6))
                    .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.searchFieldBorder, lineWidth: 1) }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(.transferSecondary)
                Button("Delete Vault", role: .destructive) {
                    isDeleting = true
                    Task {
                        if await store.deleteVault(vault) { dismiss() }
                        isDeleting = false
                    }
                }
                .buttonStyle(OutlinedDeleteStyle())
                .disabled(!isConfirmed || isDeleting)
            }
        }
        .padding(20)
        .frame(width: 394)
        .background(Theme.detailBackground)
        .onAppear { focused = true }
    }
}

/// The red-outlined button of a dialog that deletes something.
struct OutlinedDeleteStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        configuration.label
            .font(.system(size: 13))
            .foregroundStyle(.red)
            .padding(.horizontal, 14)
            .frame(minWidth: 76, minHeight: 30)
            .overlay { shape.strokeBorder(.red.opacity(0.8), lineWidth: 1) }
            .opacity(!isEnabled ? 0.45 : configuration.isPressed ? 0.7 : 1)
            .contentShape(shape)
    }
}
