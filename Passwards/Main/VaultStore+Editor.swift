import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// The one open editor, its unsaved draft, and the question before leaving it.
extension VaultStore {
    var editorHasChanges: Bool {
        editorDraft != nil
            && (editorContentChanged || editorResumed || !pendingAttachments.isEmpty || EditorExtras.shared.hasChanges)
    }

    /// The item to build the editor from. Read `editorDraft` for whether there is one.
    var editorItem: VaultItem? { editorCurrent ?? editorDraft }

    func beginEditing(_ item: VaultItem) {
        guard draftChecked else { return afterDraftCheck { $0.beginEditing(item) } }
        guard editorPrevious?.id != item.id else { return AppWindows.shared.showMain() }
        leavingEditor { [self] in
            if selectedItemID != item.id { reveal(item.id) }
            openEditor(item, previous: item)
            AppWindows.shared.showMain() // it may come from an item window
        }
    }

    /// ⌘N: asks about an open edit, then shows the category chooser.
    func requestNewItem() {
        AppWindows.shared.showMain()
        leavingEditor { [self] in newItemShown = true }
    }

    func beginNewItem(category: PasswardsCore.Category) {
        guard draftChecked else { return afterDraftCheck { $0.beginNewItem(category: category) } }
        leavingEditor { [self] in openEditor(prefilled(newItem(category: category)), previous: nil) }
    }

    /// A login for a website picked, or a name typed, in the New Item window.
    func beginNewLogin(title: String, website: String?) {
        guard draftChecked else { return afterDraftCheck { $0.beginNewLogin(title: title, website: website) } }
        leavingEditor { [self] in
            var item = prefilled(newItem(category: .login))
            item.overview.title = title
            if let website, let field = item.details.firstField(ofKind: .url) {
                item.details.updateField(field.id) { $0.value = website }
            }
            openEditor(item, previous: nil)
        }
    }

    /// Most logins use the account's own email address. (Settings can turn this off.)
    private func prefilled(_ item: VaultItem) -> VaultItem {
        guard item.overview.category == .login, let email = appState.account?.email,
              UserDefaults.standard.object(forKey: SettingsKeys.editorPrefillsUsername) as? Bool ?? true,
              let username = item.details.firstField(withPurpose: .username) else { return item }
        var item = item
        item.details.updateField(username.id) { $0.value = email }
        return item
    }

    /// A file dropped on the list: a new document with it attached, ready to save.
    func beginNewDocument(from file: URL) { beginNewDocument(from: EditorFiles.usable([file], store: self)) }

    func beginNewDocument(from files: [URL]) {
        guard let first = files.first else { return }
        guard draftChecked else { return afterDraftCheck { $0.beginNewDocument(from: files) } }
        leavingEditor { [self] in
            var item = newItem(category: .document)
            item.overview.title = first.deletingPathExtension().lastPathComponent
            var pending: [UUID: URL] = [:]
            for file in files {
                pending[item.details.addFileField(to: nil, taken: Set(pending.keys))] = file
            }
            openEditor(item, previous: nil)
            pendingAttachments = pending
        }
    }

    func openEditor(_ draft: VaultItem, previous: VaultItem?, resumed: Bool = false) {
        switch filter {
        case .developer: apply(Place()) // has no item pane
        case .watchtower, .archive, .trash, .search, .moved, .unsent: if previous == nil { apply(Place()) } // can't hold a new item
        default: break
        }
        editorPrevious = previous
        editorDraft = draft
        editorCurrent = draft
        editorResumed = resumed
        editorContentChanged = false
        pendingAttachments = [:]
        EditorExtras.shared.clear()
    }

    /// Called by the editor on every change; keeps the encrypted draft current.
    func editorChanged(_ item: VaultItem, isModified _: Bool) {
        guard let opened = editorDraft, opened.id == item.id else { return }
        editorCurrent = item
        // Compared here, since a rebuilt editor would compare with its own start.
        editorContentChanged = item != opened
        if editorContentChanged || editorResumed {
            appState.core.editorDrafts.update(item, base: editorPrevious)
        } else {
            Task { await appState.core.editorDrafts.clear() } // typed, then undone
        }
    }

    func dropEditor() {
        editorDraft = nil
        editorPrevious = nil
        editorCurrent = nil
        editorResumed = false
        editorContentChanged = false
        pendingAttachments = [:]
        EditorExtras.shared.clear()
        EditorExtras.shared.waitingEditor = nil // it can hold an item, which a lock must drop
    }

    /// Closes the editor for good (saved or discarded) and deletes its draft.
    func endEditing() async {
        dropEditor()
        await appState.core.editorDrafts.clear()
    }

    /// Reopens the edit that a lock or quit interrupted. Runs once after every unlock.
    func resumeDraft() async {
        let session = appState.core.lockCount
        if editorDraft == nil, let draft = await appState.core.editorDrafts.load(),
           editorDraft == nil, appState.phase == .unlocked, appState.core.lockCount == session {
            if draft.base != nil, summary(draft.item.id) != nil { reveal(draft.item.id) }
            openEditor(draft.item, previous: draft.base, resumed: true)
        }
        guard appState.phase == .unlocked, appState.core.lockCount == session else { return }
        let extras = EditorExtras.shared, open = extras.waitingEditor
        extras.waitingEditor = nil
        extras.draftCheckedAt = session
        open?() // asks first if a draft is open now
    }

    /// Only one draft is stored, so a new editor would overwrite an interrupted edit
    /// that hasn't been reopened yet: right after an unlock, while the items load.
    private var draftChecked: Bool { EditorExtras.shared.draftCheckedAt == appState.core.lockCount }

    /// Opens an editor once that is settled. If several were asked for, the last one.
    private func afterDraftCheck(_ open: @escaping (VaultStore) -> Void) {
        EditorExtras.shared.waitingEditor = { [self] in open(self) }
    }

    /// Saves the open edit. False if it couldn't be; the editor then stays open.
    @discardableResult
    func saveEditor() async -> Bool {
        guard var item = editorCurrent, !isSavingEditor else { return false }
        let extras = EditorExtras.shared, icon = extras.icon
        guard !extras.isBusy else {
            showToast("Try again when the key or picture is ready")
            return false
        }
        isSavingEditor = true
        defer { isSavingEditor = false }
        item.overview.tags = TagEditing.adding(extras.typedTag, to: item.overview.tags, known: allTags)
        item.details.tidy()
        let saved = if let previous = editorPrevious {
            await save(item, previous: previous)
        } else {
            await create(item)
        }
        guard saved else { return false }
        // The picture is stored under the item, so that has to exist first.
        if let icon {
            // If it was deleted on another device meanwhile, the edit is a new item, now selected.
            let copyID = editorDraft?.id == item.id ? selectedItemID : nil
            if let id = summary(item.id)?.id ?? copyID, await !setIcon(icon, itemID: id) { return false }
        }
        // Another editor may have opened meanwhile, if this edit was discarded. Without one,
        // the vault locked: what it kept for the next unlock is saved already.
        if editorDraft == nil || editorDraft?.id == item.id { await endEditing() }
        return true
    }

    private func setIcon(_ picture: Data, itemID: String) async -> Bool {
        await perform(ItemSaver.message(for:)) {
            guard let attachments else { throw ItemSaveError.locked }
            guard var item = try await openItems().item(id: itemID) else { return }
            item.overview.iconAttachmentID = try await attachments.addIcon(imageData: picture, itemID: itemID)
            item.overview.iconSymbol = nil
            item.overview.iconColor = nil
            // Without a version of its own in the history: the save just made one.
            try await openItems().updateOverview(item.overview, itemID: itemID)
        }
    }

    // MARK: Leaving

    /// Runs `move` right away, or after the user has decided about unsaved changes.
    /// Moves made while the question is up join the first one.
    func leavingEditor(_ move: @escaping () -> Void) {
        guard editorDraft != nil else { return move() }
        if editorHasChanges {
            afterEditor.append(move)
            AppWindows.shared.showMain()
        } else {
            dropEditor()
            Task { await appState.core.editorDrafts.clear() }
            move()
        }
    }

    /// The same, for something done to items: only the one being edited matters.
    func leavingEditor(of itemIDs: [String], _ action: @escaping () -> Void) {
        if let id = editorPrevious?.id, itemIDs.contains(id) { leavingEditor(action) } else { action() }
    }

    enum LeaveChoice { case save, discard, keepEditing }

    func answerLeaveQuestion(_ choice: LeaveChoice, then moves: [() -> Void]) async {
        switch choice {
        case .keepEditing: return
        case .save:
            // ⌘S just before: the item may be on its way, or saved already.
            while isSavingEditor { try? await Task.sleep(for: .milliseconds(50)) }
            if editorDraft != nil { guard await saveEditor() else { return } }
        case .discard: await endEditing()
        }
        guard appState.phase == .unlocked else { return }
        moves.forEach { $0() }
    }
}
