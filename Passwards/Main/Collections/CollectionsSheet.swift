import SwiftUI
import PasswardsCore

/// Creates, changes and deletes collections: the list at the left, the chosen one at
/// the right. Everything is changed on copies until Save.
struct CollectionsSheet: View {
    let store: VaultStore
    /// One that arrives from iCloud while this is open was never offered here.
    @State private var shownVaults: [Vault]
    @Environment(\.dismiss) private var dismiss
    @State private var drafts: [VaultCollection]
    @State private var chosenID: String?
    @State private var isSaving = false
    @State private var confirmsDelete = false
    @FocusState private var nameFocused: Bool

    init(store: VaultStore, request: CollectionsRequest) {
        self.store = store
        var drafts = store.collections.map { collection in
            // Vaults it covers because they are new count as chosen from here on.
            var draft = collection
            draft.vaultIDs = Set(store.vaults(in: collection).map(\.id))
            return draft
        }
        if drafts.isEmpty { drafts = [VaultCollection(name: "")] }
        _shownVaults = State(initialValue: store.vaults)
        _drafts = State(initialValue: drafts)
        _chosenID = State(initialValue: request.collectionID ?? store.activeCollectionID ?? drafts.first?.id)
    }

    private func isNew(_ id: String?) -> Bool { !store.collections.contains { $0.id == id } }
    private var index: Int? { drafts.firstIndex { $0.id == chosenID } }

    private var changed: [VaultCollection] {
        drafts.filter { draft in
            guard let stored = store.collections.first(where: { $0.id == draft.id }) else {
                return !draft.name.isEmpty || !draft.vaultIDs.isEmpty // an untouched new one is left out
            }
            return draft.name != stored.name || draft.includesNewVaults != stored.includesNewVaults
                || draft.vaultIDs != Set(store.vaults(in: stored).map(\.id))
        }
    }

    private func isComplete(_ draft: VaultCollection) -> Bool {
        !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (!draft.vaultIDs.isEmpty || draft.includesNewVaults)
    }

    private var canSave: Bool { !isSaving && !changed.isEmpty && changed.allSatisfy(isComplete) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Theme.fieldCardBorder.frame(height: 1)
            HStack(spacing: 0) {
                list.frame(width: 210).background(Theme.sidebarBackground)
                Theme.fieldCardBorder.frame(width: 1)
                if let index { CollectionForm(store: store, vaults: shownVaults, collection: $drafts[index], nameFocused: $nameFocused) }
            }
            .frame(maxHeight: .infinity)
            Theme.fieldCardBorder.frame(height: 1)
            footer
        }
        .frame(width: 660, height: 480)
        .background(Theme.detailBackground)
        .tint(Theme.accent)
        .onAppear { nameFocused = true }
        .confirmationDialog("Delete the collection “\(index.map { drafts[$0].name } ?? "")”?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete Collection", role: .destructive, action: delete)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its vaults and their items stay.")
        }
    }

    private var header: some View {
        ZStack {
            Text("Vault Collections").font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
            HStack {
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Close")
                .accessibilityLabel("Close")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 50)
    }

    private var list: some View {
        ScrollView {
            VStack(spacing: 1) {
                ForEach(drafts) { row($0) }
                Button(action: add) {
                    HStack(spacing: 10) {
                        Image(systemName: "plus").font(.system(size: 13, weight: .medium)).frame(width: 28)
                        Text("New Collection").font(.system(size: 13))
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(HoverRowStyle())
            }
            .padding(6)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Collections")
    }

    private func row(_ draft: VaultCollection) -> some View {
        let isChosen = draft.id == chosenID
        let count = draft.vaultIDs.count
        return Button { chosenID = draft.id } label: {
            HStack(spacing: 10) {
                CollectionIcon(vaults: store.vaults.filter { draft.vaultIDs.contains($0.id) }, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(draft.name.isEmpty ? "New Collection" : draft.name).font(.system(size: 13, weight: isChosen ? .semibold : .regular))
                    Text(count == 1 ? "1 vault" : "\(count) vaults").font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 44)
            .background(isChosen ? Theme.sidebarSelection : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(HoverRowStyle(isOn: !isChosen))
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if index != nil, !isNew(chosenID) || drafts.count > 1 {
                Button("Delete") { if isNew(chosenID) { delete() } else { confirmsDelete = true } }
                    .buttonStyle(OutlinedDeleteStyle())
                    .accessibilityLabel("Delete Collection")
            }
            Spacer()
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.transferSecondary)
            Button("Save", action: save)
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.transferPrimary)
                .disabled(!canSave)
        }
        .padding(.horizontal, 18)
        .frame(height: 58)
    }

    private func add() {
        let new = drafts.first { isNew($0.id) && $0.name.isEmpty } ?? VaultCollection(name: "")
        if !drafts.contains(where: { $0.id == new.id }) { drafts.append(new) }
        chosenID = new.id
        nameFocused = true
    }

    private func delete() {
        guard let index else { return }
        let id = drafts[index].id
        Task {
            if !isNew(id) { guard await store.deleteCollection(id: id) else { return } }
            drafts.removeAll { $0.id == id }
            if drafts.isEmpty { return dismiss() }
            chosenID = drafts[min(index, drafts.count - 1)].id
        }
    }

    private func save() {
        guard canSave else { return }
        isSaving = true
        let created = changed.last { isNew($0.id) }?.id
        Task {
            defer { isSaving = false }
            for var draft in changed {
                draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard await store.saveCollection(draft, shownVaultIDs: Set(shownVaults.map(\.id))) else { return }
            }
            dismiss()
            if let created { store.showCollection(created) }
        }
    }
}

/// The right side: the name, and which vaults belong to it.
private struct CollectionForm: View {
    let store: VaultStore
    let vaults: [Vault]
    @Binding var collection: VaultCollection
    let nameFocused: FocusState<Bool>.Binding

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Name").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary).padding(.bottom, 6)
            TextField("", text: $collection.name, prompt: Text("Collection name"))
                .focused(nameFocused)
                .font(.system(size: 14))
                .transferField()
                .accessibilityLabel("Collection name")
                .padding(.bottom, 16)
            Text("Vaults").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary).padding(.bottom, 6)
            ScrollView {
                VStack(spacing: 0) {
                    Toggle(sources: vaults.map { includes($0.id) }, isOn: \.self) {
                        HStack(spacing: 9) {
                            DefaultAvatarView(size: 22).accessibilityHidden(true)
                            Text(store.appState.accountDisplayName).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        }
                    }
                    .toggleStyle(CheckRowStyle(indent: 0))
                    ForEach(Array(vaults.enumerated()), id: \.element.id) { index, vault in
                        Toggle(isOn: includes(vault.id)) {
                            HStack(spacing: 9) {
                                VaultBadge(symbolName: vault.attributes.symbolName, color: Theme.color(token: vault.attributes.colorToken), size: 20)
                                    .accessibilityHidden(true)
                                Text(vault.attributes.name).font(.system(size: 13)).lineLimit(1)
                            }
                        }
                        .toggleStyle(CheckRowStyle(indent: 24))
                        .background(index.isMultiple(of: 2) ? Color.primary.opacity(0.045) : .clear)
                    }
                }
            }
            .background(Theme.searchField)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.fieldCardBorder, lineWidth: 1) }
            .padding(.bottom, 12)
            Toggle(isOn: $collection.includesNewVaults) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Include future vaults").font(.system(size: 13))
                    Text("Vaults you add later join this collection by themselves.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
        }
        .padding(18)
    }

    private func includes(_ id: String) -> Binding<Bool> {
        Binding(get: { collection.vaultIDs.contains(id) }, set: { isIn in
            if isIn { collection.vaultIDs.insert(id) } else { collection.vaultIDs.remove(id) }
        })
    }
}

/// A row that is one checkbox, with a dash when only some of what it stands for is on.
private struct CheckRowStyle: ToggleStyle {
    let indent: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        let isMarked = configuration.isOn || configuration.isMixed
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(isMarked ? Theme.accent : Theme.fieldCard)
                    .overlay {
                        if isMarked {
                            Image(systemName: configuration.isMixed ? "minus" : "checkmark").font(.system(size: 10, weight: .heavy)).foregroundStyle(.white)
                        } else {
                            RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.searchFieldBorder, lineWidth: 1)
                        }
                    }
                    .frame(width: 16, height: 16)
                configuration.label
                Spacer(minLength: 0)
            }
            .padding(.leading, 11 + indent)
            .padding(.trailing, 11)
            .frame(height: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}
