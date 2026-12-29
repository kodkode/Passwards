import SwiftUI
import UniformTypeIdentifiers
import PasswardsCore
import PasswardsOrchestration

/// Creating, saving and changing items, one or many at a time.
extension VaultStore {
    /// Computes the derived overview bits (subtitle, strength, OTP flag) that
    /// keep list and Watchtower fast without decrypting details. Delegates to the
    /// shared, unit-tested `VaultQuery` so macOS and iOS derive identical overviews.
    static func reconcileOverview(_ item: inout VaultItem) {
        VaultQuery.reconcileOverview(&item)
    }

    /// The vault whose list is open, else the one chosen in Settings, else the first.
    var vaultForNewItems: String? {
        if case .vault(let id) = filter { return id }
        return SettingsKeys.defaultVaultID(among: scopedVaults) ?? scopedVaults.first?.id ?? vaults.first?.id
    }

    func newItem(category: PasswardsCore.Category, vaultID: String? = nil) -> VaultItem {
        var item = VaultItem(vaultID: vaultID ?? vaultForNewItems ?? "")
        item.overview.category = category
        item.details = ItemDetails(sections: CategoryTemplates.template(for: category))
        if case .tag(let tag) = filter {
            item.overview.tags = [tag]
        }
        return item
    }

    /// Runs a write and reports a failure instead of swallowing it. Returns whether
    /// it succeeded, so callers don't act as if a failed write had happened.
    ///
    /// One at a time, reload included: two quick changes to an item would otherwise
    /// both start from the old version, and the second would undo the first.
    @discardableResult
    func perform(_ message: (Error) -> String, _ write: () async throws -> Void) async -> Bool {
        if isWriting { await withCheckedContinuation { waitingWrites.append($0) } }
        isWriting = true
        defer {
            if waitingWrites.isEmpty { isWriting = false } else { waitingWrites.removeFirst().resume() }
        }
        do {
            try await write()
            await refresh()
            return true
        } catch {
            Self.logFailure("write", error)
            // Locking mid-write is expected; the draft is kept for the next unlock.
            if appState.phase == .unlocked { errorMessage = message(error) }
            await refresh() // a part of it may have been done
            return false
        }
    }

    @discardableResult
    func perform(_ action: String, _ write: () async throws -> Void) async -> Bool {
        await perform({ _ in "Couldn’t \(action). Try again." }, write)
    }

    private func saver() throws -> ItemSaver {
        guard let saver = appState.core.itemSaver else { throw ItemSaveError.locked }
        return saver
    }

    func openItems() throws -> ItemRepository {
        guard let items else { throw ItemSaveError.locked }
        return items
    }

    func openVaults() throws -> VaultRepository {
        guard let vaultRepo else { throw ItemSaveError.locked }
        return vaultRepo
    }

    // MARK: Reading

    func item(id: String) async -> VaultItem? {
        // nil if the vault locks meanwhile, so nothing is shown or copied after it.
        return try? await appState.core.whileUnlocked { try await items?.item(id: id) } ?? nil
    }

    /// nil if the vault locks meanwhile, so no plaintext is written after the lock.
    func decryptAttachment(id: String) async -> Data? {
        try? await appState.core.whileUnlocked { try await attachments?.decrypt(attachmentID: id) } ?? nil
    }

    /// 1P8's "Open & Fill": open the site and let the browser extension
    /// fill + submit the login automatically.
    func openAndFill(itemID: String, urlString: String) {
        recordUse(itemID)
        appState.browserBridge?.openAndFill(itemID: itemID, urlString: urlString)
    }

    /// Called whenever something of an item is copied, filled or opened.
    func recordUse(_ itemID: String) {
        guard appState.phase == .unlocked, summary(itemID) != nil, let stored = appState.core.itemUsage else { return }
        let now = Date()
        var used = usage[itemID] ?? ItemUsage(lastUsed: now, count: 0)
        used.lastUsed = now
        used.count += 1
        usage[itemID] = used
        Task { try? await stored.recordUse(itemID: itemID, at: now) }
    }

    // MARK: Creating and saving

    @discardableResult
    func create(_ item: VaultItem) async -> Bool {
        var createdID: String?
        let done = await perform(ItemSaver.message(for:)) {
            createdID = try await saver().create(item, files: readPendingFiles(for: item)).id
        }
        // Not when the browser saved a login: that must not change what's open here.
        if done, let createdID, editorDraft?.id == item.id { reveal(createdID) }
        return done
    }

    /// Clones an item into the same vault and opens the copy.
    func duplicate(itemID: String) async {
        await duplicate(itemIDs: [itemID], toVault: nil)
    }

    /// Clones items with their files: new ID, "(copy)" title, not a favorite.
    /// If one can't be copied, the copies already made go again.
    func duplicate(itemIDs: [String], toVault vaultID: String?) async {
        var copies: [String] = []
        let done = await perform("duplicate the \(Self.noun(itemIDs.count))") {
            let repository = try openItems()
            do {
                for id in itemIDs {
                    let title = summary(id).map(\.overview.title) ?? ""
                    copies.append(try await repository.duplicate(
                        itemID: id, toVault: vaultID, title: (title.isEmpty ? "Untitled" : title) + " (copy)").id)
                }
            } catch {
                try? await repository.deletePermanently(itemIDs: copies)
                throw error
            }
        }
        guard done, !copies.isEmpty else { return }
        if copies.count == 1 { open(copies[0]) }
        let made = copies
        showToast(made.count == 1 ? "Item duplicated" : "\(made.count) items duplicated") { [weak self] in
            await self?.undo { _ = try await $0.moveToTrash(itemIDs: made) }
        }
    }

    /// Reads every file picked in the editor before anything is written, so an
    /// unreadable file fails the save while the old attachment is still referenced.
    private func readPendingFiles(for item: VaultItem) throws -> [UUID: ItemRepository.NewFile] {
        var files: [UUID: ItemRepository.NewFile] = [:]
        for field in item.details.sections.flatMap(\.fields) where field.kind == .file {
            guard let url = pendingAttachments[field.id] else { continue }
            // Before reading it: a huge file would fill the memory.
            if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > AttachmentStore.maxFileSize {
                throw AttachmentStore.AttachmentError.fileTooLarge
            }
            let data = try Data(contentsOf: url)
            guard data.count <= AttachmentStore.maxFileSize else { throw AttachmentStore.AttachmentError.fileTooLarge }
            files[field.id] = .init(filename: url.lastPathComponent, data: data)
        }
        return files
    }

    /// Encrypts the files and writes their attachment IDs into the matching `.file` fields.
    private func attach(_ files: [UUID: ItemRepository.NewFile], to item: inout VaultItem) async throws {
        guard !files.isEmpty else { return }
        guard let attachments else { throw ItemSaveError.locked }
        for s in item.details.sections.indices {
            for f in item.details.sections[s].fields.indices {
                guard let file = files[item.details.sections[s].fields[f].id] else { continue }
                item.details.sections[s].fields[f].value = try await attachments.add(
                    data: file.data, filename: file.filename, itemID: item.id)
            }
        }
    }

    /// Saves an edit that started from `previous`, merging it over newer changes.
    @discardableResult
    func save(_ item: VaultItem, previous: VaultItem) async -> Bool {
        var copyID: String?
        let done = await perform(ItemSaver.message(for:)) {
            let files = try readPendingFiles(for: item)
            let stillExists = try await openItems().item(id: item.id) != nil
            if stillExists {
                var edited = item
                try await attach(files, to: &edited)
                try await saver().save(edited, base: previous)
            } else {
                // Deleted elsewhere: keep the edit (and its files) as a new item.
                copyID = try await saver().create(ItemSaver.copy(of: item), files: files).id
            }
        }
        if done, let copyID, editorDraft?.id == item.id { reveal(copyID) }
        return done
    }

    // MARK: Changing items

    //
    // Each is one transaction that reports which items it really changed; only
    // those are put back by Undo.

    private func undo(_ write: (ItemRepository) async throws -> Void) async {
        await perform("undo that") { try await write(try openItems()) }
        deselectMissing()
    }

    /// Runs a change and returns the items it changed, nil if it failed.
    private func change(_ action: String, _ write: (ItemRepository) async throws -> [String]) async -> [String]? {
        var changed: [String] = []
        let done = await perform(action) { changed = try await write(try openItems()) }
        return done ? changed : nil
    }

    func setFavorite(_ favorite: Bool, itemIDs: [String]) async {
        guard let changed = await change("update favorites", { try await $0.setFavorite(favorite, itemIDs: itemIDs) }),
              !changed.isEmpty else { return }
        showToast(favorite ? "Added to Favorites" : "Removed from Favorites") { [weak self] in
            await self?.undo { _ = try await $0.setFavorite(!favorite, itemIDs: changed) }
        }
    }

    func toggleFavorite(_ summary: ItemSummary) async {
        await setFavorite(!summary.overview.isFavorite, itemIDs: [summary.id])
    }

    func setArchived(_ archived: Bool, itemIDs: [String]) async {
        let action = "\(archived ? "archive" : "unarchive") the \(Self.noun(itemIDs.count))"
        guard let changed = await change(action, { try await $0.setArchived(archived, itemIDs: itemIDs) }),
              !changed.isEmpty else { return }
        deselectMissing()
        showToast("\(Self.count(changed.count)) \(archived ? "archived" : "moved out of the Archive")") { [weak self] in
            await self?.undo { _ = try await $0.setArchived(!archived, itemIDs: changed) }
        }
    }

    func setArchived(_ archived: Bool, summary: ItemSummary) async {
        await setArchived(archived, itemIDs: [summary.id])
    }

    func trash(itemIDs: [String]) async {
        guard let changed = await change("delete the \(Self.noun(itemIDs.count))", { try await $0.moveToTrash(itemIDs: itemIDs) }),
              !changed.isEmpty else { return }
        deselectMissing()
        showToast("\(Self.count(changed.count)) moved to Recently Deleted") { [weak self] in
            await self?.undo { _ = try await $0.restoreFromTrash(itemIDs: changed) }
        }
    }

    func moveToTrash(_ summary: ItemSummary) async { await trash(itemIDs: [summary.id]) }
    func moveToTrash(itemID: String) async { await trash(itemIDs: [itemID]) }

    func restore(itemIDs: [String]) async {
        guard let changed = await change("restore the \(Self.noun(itemIDs.count))", { try await $0.restoreFromTrash(itemIDs: itemIDs) }),
              !changed.isEmpty else { return }
        deselectMissing()
        showToast("\(Self.count(changed.count)) restored") { [weak self] in
            await self?.undo { _ = try await $0.moveToTrash(itemIDs: changed) }
        }
    }

    func restoreFromTrash(_ summary: ItemSummary) async { await restore(itemIDs: [summary.id]) }

    /// Can't be undone; ask first with `deleteConfirmation`.
    func deletePermanently(itemIDs: [String]) async {
        let done = await perform("delete the \(Self.noun(itemIDs.count))") {
            try await openItems().deletePermanently(itemIDs: itemIDs)
        }
        guard done else { return }
        deselectMissing()
        showToast("\(Self.count(itemIDs.count)) deleted permanently")
    }

    func deletePermanently(_ summary: ItemSummary) async { await deletePermanently(itemIDs: [summary.id]) }

    /// Only what the list shows: a collection leaves out other vaults' deleted items.
    func emptyTrash() async {
        let ids = trashedItems.map(\.id)
        let done = await perform("empty Recently Deleted") { try await openItems().deletePermanently(itemIDs: ids) }
        if done { deselectMissing() }
    }

    func move(itemIDs: [String], toVault vaultID: String) async {
        var origins: [String: [String]] = [:]
        guard let moved = await change("move the \(Self.noun(itemIDs.count))", {
            // Here, so after an earlier move that may still be running.
            origins = Dictionary(grouping: itemIDs.compactMap(summary), by: \.vaultID).mapValues { $0.map(\.id) }
            return try await $0.move(itemIDs: itemIDs, toVault: vaultID)
        }), !moved.isEmpty else { return }
        deselectMissing()
        showToast("\(Self.count(moved.count)) moved to \(vaultName(vaultID))", actions: [
            .init(title: "View") { [weak self] in self?.showMoved(moved, to: vaultID) },
            .undo { [weak self, origins] in
                await self?.undo { items in
                    for (origin, ids) in origins where origin != vaultID {
                        try await items.move(itemIDs: ids.filter(moved.contains), toVault: origin)
                    }
                }
            },
        ])
    }

    /// What was deleted here can come back with a sync, see `StaleDeletionTests`. Said
    /// once, and only while someone can see it.
    func tellAboutReturnedItems() async {
        guard appState.phase == .unlocked, NSApp.isActive, let ids = try? await items?.takeReturnedItems() else { return }
        let back = ids.compactMap(summary)
        guard let first = back.first else { return }
        showToast("\(Self.count(back.count)) came back: changed on another device", actions: [
            .init(title: "View") { [weak self] in
                guard let self else { return }
                if back.count == 1 { return showMoved([first.id], to: first.vaultID) }
                AppWindows.shared.showMain()
                show(back.allSatisfy { $0.vaultID == first.vaultID } ? .vault(first.vaultID) : .allItems)
            },
        ])
    }

    /// One item opens in its new vault, several get a list of their own.
    private func showMoved(_ ids: [String], to vaultID: String) {
        AppWindows.shared.showMain()
        leavingEditor { [self] in
            if ids.count == 1 {
                if scopeVaultIDs?.contains(vaultID) == false { useCollection(nil) }
                apply(Place(filter: summary(ids[0])?.overview.isArchived == true ? .archive : .vault(vaultID), itemID: ids[0]))
            } else {
                apply(Place(filter: .moved(ids)))
            }
            focusList()
        }
    }

    func move(itemID: String, toVault vaultID: String) async { await move(itemIDs: [itemID], toVault: vaultID) }

    // MARK: Tags

    /// Runs a change of tags. The Undo puts back exactly what each item lost or gained,
    /// so it also works after two tags were merged.
    private func changeTags(
        _ action: String, _ write: (ItemRepository) async throws -> [String]
    ) async -> (changed: [String], undo: () async -> Void)? {
        var before: [String: ItemSummary] = [:]
        guard let changed = await change(action, {
            before = summariesByID // here, so after an earlier change that may still be running
            return try await write($0)
        }) else { return nil }
        var lost: [String: [String]] = [:], gained: [String: [String]] = [:]
        for id in changed {
            guard let old = before[id]?.overview.tags, let new = summary(id)?.overview.tags else { continue }
            for tag in old where !new.contains(tag) { lost[tag, default: []].append(id) }
            for tag in new where !old.contains(tag) { gained[tag, default: []].append(id) }
        }
        return (changed, { [weak self, lost, gained] in
            await self?.undo { items in
                for (tag, ids) in gained { try await items.removeTag(tag, itemIDs: ids) }
                for (tag, ids) in lost { try await items.addTag(tag, itemIDs: ids) }
            }
        })
    }

    func addTag(_ tag: String, itemIDs: [String]) async {
        guard let result = await changeTags("add the tag", { try await $0.addTag(tag, itemIDs: itemIDs) }),
              !result.changed.isEmpty else { return }
        let count = result.changed.count
        showToast("\(tag) added to \(count == 1 ? "the item" : "\(count) items")", undo: result.undo)
    }

    /// Also covers the tags nested in it, and archived and deleted items. Merges with
    /// a tag that already has the new name.
    @discardableResult
    func renameTag(_ tag: String, to newName: String) async -> Bool {
        guard tag != newName else { return true }
        let wasOpen: String? = if case .tag(let open) = filter, TagPath.contains(tag, open) { open } else { nil }
        let openItem = selectedItemID
        guard let result = await changeTags("rename the tag", { try await $0.renameTag(tag, to: newName) }) else { return false }
        foldedTags = Set(TagPath.renaming(tag, to: newName, in: Array(foldedTags)))
        saveFoldedTags()
        if let wasOpen { apply(Place(filter: .tag(newName + wasOpen.dropFirst(tag.count)), itemID: openItem)) }
        showToast("Tag renamed", undo: result.undo)
        return true
    }

    func deleteTag(_ tag: String) async {
        guard let result = await changeTags("delete the tag", { try await $0.deleteTag(tag) }) else { return }
        showToast("Tag deleted", undo: result.undo)
    }

    static func noun(_ count: Int) -> String { count == 1 ? "item" : "items" }
    static func count(_ count: Int) -> String { count == 1 ? "Item" : "\(count) items" }

    // MARK: Dragging items to the sidebar

    /// Carries the items' IDs, and only within this app: never a title or a value.
    static let dragType = UTType(exportedAs: "com.michael.passwards.items")

    func dragProvider(for dragged: [ItemSummary]) -> NSItemProvider {
        let ids = dragged.map(\.id)
        draggedItemIDs = ids
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: Self.dragType.identifier, visibility: .ownProcess) { done in
            done(Data(ids.joined(separator: "\n").utf8), nil)
            return nil
        }
        return provider
    }

    /// Whether the dragged items can go to a sidebar row.
    func canDrop(on target: SidebarFilter) -> Bool {
        let dragged = draggedItemIDs.compactMap(summary)
        guard !dragged.isEmpty else { return false }
        let deleted = dragged.contains { $0.trashedAt != nil }
        switch target {
        case .vault(let id): return !deleted && dragged.contains { $0.vaultID != id }
        case .tag(let tag): return !deleted && dragged.contains { !$0.overview.tags.contains(tag) }
        case .favorites: return !deleted && dragged.contains { !$0.overview.isFavorite }
        case .archive: return !deleted && dragged.contains { !$0.overview.isArchived }
        case .trash: return !deleted
        case .allItems: return deleted || dragged.contains { $0.overview.isArchived } // brings them back
        case .watchtower, .developer, .category, .search, .moved, .unsent: return false
        }
    }

    func drop(on target: SidebarFilter) {
        let ids = draggedItemIDs
        draggedItemIDs = []
        floatingSidebarShown = false
        leavingEditor(of: ids) { [self] in
            Task {
                switch target {
                case .vault(let id): await move(itemIDs: ids, toVault: id)
                case .tag(let tag): await addTag(tag, itemIDs: ids)
                case .favorites: await setFavorite(true, itemIDs: ids)
                case .archive: await setArchived(true, itemIDs: ids)
                case .trash: await trash(itemIDs: ids)
                case .allItems:
                    let deleted = ids.filter { summary($0)?.trashedAt != nil }
                    if deleted.isEmpty { await setArchived(false, itemIDs: ids) } else { await restore(itemIDs: deleted) }
                case .watchtower, .developer, .category, .search, .moved, .unsent: break
                }
            }
        }
    }

    // MARK: History

    func versions(itemID: String) async -> [ItemRepository.DecryptedVersion] {
        let versions = try? await appState.core.whileUnlocked { try await items?.versions(itemID: itemID) ?? [] }
        return (versions ?? nil) ?? []
    }

    func restoreVersion(_ version: ItemRepository.DecryptedVersion, itemID: String) async {
        await perform("restore that version") { try await openItems().restoreVersion(version, itemID: itemID) }
    }
}
