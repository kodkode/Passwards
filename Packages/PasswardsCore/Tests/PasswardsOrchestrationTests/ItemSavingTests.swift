import Foundation
import Testing
@testable import PasswardsCore
@testable import PasswardsOrchestration

@Suite("Item saving") @MainActor
struct ItemSavingTests {
    private struct Env {
        let db: AppDatabase, keys: KeyStore, vaults: VaultRepository, items: ItemRepository, vault: Vault
        var saver: ItemSaver { ItemSaver(items: items, vaults: vaults) }
        var drafts: DraftStore { DraftStore(database: db, keyStore: keys) }
    }

    private func makeEnv() async throws -> Env {
        let db = try AppDatabase.inMemory(), keys = KeyStore()
        let account = try AccountCrypto.createAccount(email: "t@example.com", password: "pw", iterations: 1000)
        await keys.setMasterKey(account.masterKey)
        let vaults = VaultRepository(database: db, keyStore: keys)
        try await vaults.saveAccount(account.record)
        let vault = try await vaults.createVault(attributes: VaultAttributes(name: "Personal"))
        return Env(db: db, keys: keys, vaults: vaults, items: ItemRepository(database: db, keyStore: keys), vault: vault)
    }

    private func login(_ vaultID: String) -> VaultItem {
        VaultItem(vaultID: vaultID, overview: ItemOverview(title: "GitHub"), details: ItemDetails(sections: [
            ItemSection(title: "Login", fields: [
                ItemField(label: "username", kind: .text, value: "octocat", purpose: .username),
                ItemField(label: "password", kind: .concealed, value: "old", purpose: .password),
            ]),
        ]))
    }

    private func password(_ item: VaultItem) -> String? { item.details.firstField(withPurpose: .password)?.value }

    @Test("Editing a note doesn't bring an old password or star back")
    func staleEditKeepsNewerPassword() async throws {
        let env = try await makeEnv()
        let base = try await env.saver.create(login(env.vault.id))
        var remote = base
        remote.details.sections[0].fields[1].value = "new"
        remote.overview.isFavorite = true
        try await env.items.update(remote)

        var edited = base
        edited.details.notes = "a note"
        edited.details.sections[0].fields[1].label = "pass phrase"
        try await env.saver.save(edited, base: base)

        let stored = try #require(try await env.items.item(id: base.id))
        #expect(password(stored) == "new")
        #expect(stored.overview.isFavorite)
        #expect(stored.details.notes == "a note")
        #expect(stored.details.sections[0].fields[1].label == "pass phrase")
        #expect(stored.details.passwordHistory.isEmpty)
    }

    @Test("When both sides change the password, the edit wins and the other goes to history")
    func bothChangedPassword() async throws {
        let env = try await makeEnv()
        let base = try await env.saver.create(login(env.vault.id))
        var remote = base, edited = base
        remote.details.sections[0].fields[1].value = "theirs"
        edited.details.sections[0].fields[1].value = "mine"
        try await env.items.update(remote)
        let saved = try await env.saver.save(edited, base: base)
        #expect(password(saved) == "mine")
        #expect(saved.details.passwordHistory.map(\.value) == ["theirs"])
    }

    @Test("Fields added, removed and reordered on both sides all merge")
    func structuralMerge() {
        let base = login("v")
        var edited = base, current = base
        let mine = ItemField(label: "pin", kind: .concealed, value: "1"), theirs = ItemField(label: "site", kind: .url, value: "x")
        edited.details.sections[0].fields = [base.details.sections[0].fields[1], mine]           // removed username
        current.details.sections[0].fields.append(theirs)
        current.details.sections.append(ItemSection(title: "Extra", fields: [ItemField(label: "k", kind: .text, value: "v")]))

        let merged = ItemMerge.merge(edited: edited, base: base, current: current)
        #expect(merged.details.sections.map(\.title) == ["Login", "Extra"])
        #expect(merged.details.sections[0].fields.map(\.label) == ["password", "pin", "site"])

        // A field deleted elsewhere stays deleted, unless it was edited here.
        var trimmed = base
        trimmed.details.sections[0].fields = []
        var touched = base
        touched.details.sections[0].fields[1].value = "edited"
        let kept = ItemMerge.merge(edited: touched, base: base, current: trimmed)
        #expect(kept.details.sections[0].fields.map(\.value) == ["edited"])
    }

    @Test("An edit to an item deleted elsewhere is kept as a new item")
    func deletedItemEditSurvives() async throws {
        let env = try await makeEnv()
        let base = try await env.saver.create(login(env.vault.id))
        try await env.items.deletePermanently(itemID: base.id)
        var edited = base
        edited.details.notes = "keep me"
        let saved = try await env.saver.save(edited, base: base)
        #expect(saved.id != base.id)
        #expect(try await env.items.item(id: saved.id)?.details.notes == "keep me")
    }

    @Test("Creating before the vault has synced fails loudly, then works")
    func createWithoutVault() async throws {
        let db = try AppDatabase.inMemory(), keys = KeyStore()
        await keys.setMasterKey(EncryptedBlob.generateKey())
        let vaults = VaultRepository(database: db, keyStore: keys), items = ItemRepository(database: db, keyStore: keys)
        let saver = ItemSaver(items: items, vaults: vaults), item = login("")
        await #expect(throws: ItemSaveError.self) { try await saver.create(item) }

        let vault = try await vaults.createVault(attributes: VaultAttributes(name: "Personal"))
        #expect(try await saver.create(item).vaultID == vault.id)
        try await saver.create(item) // a retry updates instead of failing on the same ID
        #expect(try await items.allSummaries().count == 1)
    }

    @Test("Saving while locked throws")
    func lockedSaveThrows() async throws {
        let env = try await makeEnv()
        let base = try await env.saver.create(login(env.vault.id))
        await env.keys.lock()
        await #expect(throws: CryptoError.self) { try await env.saver.save(base, base: base) }
    }

    @Test("A draft survives a lock, encrypted, and is unreadable until unlock")
    func draftSurvivesLock() async throws {
        let env = try await makeEnv()
        let key = try #require(await env.keys.masterKey)
        let keeper = EditorDraftKeeper(delay: .milliseconds(1))
        keeper.attach(env.drafts)
        let base = login(env.vault.id)
        var edited = base
        edited.details.sections[0].fields[1].value = "generated-secret"
        keeper.update(edited, base: base)
        await keeper.flush()
        await env.keys.lock()

        let blob = try #require(try await env.db.syncMetaValue(key: DraftStore.key))
        #expect(blob.range(of: Data("generated-secret".utf8)) == nil)
        #expect(await keeper.load() == nil)

        await env.keys.setMasterKey(key)
        let draft = try #require(await keeper.load())
        #expect(password(draft.item) == "generated-secret")
        #expect(draft.base?.details == base.details)
    }

    @Test("Clearing right after typing leaves no draft behind")
    func clearBeatsPendingWrite() async throws {
        let env = try await makeEnv()
        let keeper = EditorDraftKeeper(delay: .milliseconds(5))
        keeper.attach(env.drafts)
        for _ in 0..<20 { keeper.update(login(env.vault.id), base: nil) }
        await keeper.clear()
        try await Task.sleep(for: .milliseconds(30))
        #expect(await keeper.load() == nil)
    }

    @Test("A new edit started right after discarding one keeps its draft")
    func editAfterClear() async throws {
        let env = try await makeEnv()
        let keeper = EditorDraftKeeper(delay: .milliseconds(20))
        keeper.attach(env.drafts)
        keeper.update(login(env.vault.id), base: nil)
        let next = login(env.vault.id)
        async let cleared: Void = keeper.clear()
        await Task.yield()
        keeper.update(next, base: nil)
        await cleared
        try await Task.sleep(for: .milliseconds(80))
        #expect(await keeper.load()?.item.id == next.id)
    }

    @Test("Every added field merges: the edit's change wins, an untouched one takes the stored value")
    func mergeAdditions() throws {
        let url = ItemField(label: "website", kind: .url, value: "https://a.com")
        let date = ItemField(label: "expires", kind: .date, value: "2030-01-01")
        var base = VaultItem(vaultID: "v")
        base.details.sections = [ItemSection(title: "S", fields: [url, date])]
        func changed(_ item: VaultItem, _ tag: String, days: Int) -> VaultItem {
            var item = item
            item.overview.iconAttachmentID = tag
            item.details.location = ItemLocation(label: tag)
            item.details.expiryAlert = ExpiryAlert(fieldID: date.id, leadDays: days)
            item.details.sections[0].kind = SectionKind(rawValue: tag)
            item.details.sections[0].fields[0].autofillRule = AutofillRule(rawValue: tag)
            item.details.sections[0].fields[0].linkedItemID = tag
            return item
        }
        func check(_ item: VaultItem, _ tag: String, days: Int) {
            #expect(item.overview.iconAttachmentID == tag)
            #expect(item.details.location?.label == tag)
            #expect(item.details.expiryAlert?.leadDays == days)
            #expect(item.details.sections[0].kind?.rawValue == tag)
            #expect(item.details.sections[0].fields[0].autofillRule?.rawValue == tag)
            #expect(item.details.sections[0].fields[0].linkedItemID == tag)
        }
        let mine = changed(base, "mine", days: 1), theirs = changed(base, "theirs", days: 2)
        check(ItemMerge.merge(edited: mine, base: base, current: theirs), "mine", days: 1)
        check(ItemMerge.merge(edited: base, base: base, current: theirs), "theirs", days: 2)
        check(ItemMerge.merge(edited: mine, base: base, current: base), "mine", days: 1)

        // Without its date field the reminder has nothing to count from.
        var removed = mine
        removed.details.sections[0].fields.removeLast()
        #expect(ItemMerge.merge(edited: removed, base: mine, current: mine).details.expiryAlert == nil)
    }

    @Test("A Password item with a username becomes a Login")
    func passwordBecomesLogin() async throws {
        let env = try await makeEnv()
        var item = login(env.vault.id)
        item.overview.category = .password
        #expect(try await env.saver.create(item).overview.category == .login)
        item = login(env.vault.id)
        item.overview.category = .password
        item.details.sections[0].fields[0].value = ""
        #expect(try await env.saver.create(item).overview.category == .password)
    }

    @Test("An item saved without a title is named after its category")
    func untitled() async throws {
        let env = try await makeEnv()
        var item = login(env.vault.id)
        item.overview.title = "  "
        let created = try await env.saver.create(item)
        #expect(created.overview.title == PasswardsCore.Category.login.displayName)
        var edited = created
        edited.overview.title = ""
        #expect(try await env.saver.save(edited, base: created).overview.title == PasswardsCore.Category.login.displayName)
    }

    @Test("What a save returns already leaves websites with a rule out of the plain ones")
    func savedItemHasRules() async throws {
        let env = try await makeEnv()
        var item = login(env.vault.id)
        item.details.sections[0].fields.append(
            ItemField(label: "website", kind: .url, value: "https://never.com", autofillRule: .never))
        let created = try await env.saver.create(item)
        #expect(!created.overview.urls.contains("https://never.com"))
        #expect(created.overview.allWebsites.contains("https://never.com"))
        var edited = created
        edited.details.notes = "n"
        #expect(try await !env.saver.save(edited, base: created).overview.urls.contains("https://never.com"))
    }

    @Test("Creating an item again with its files keeps the ones already stored")
    func createTwiceWithFiles() async throws {
        let env = try await makeEnv()
        let field = ItemField(label: "Scan", kind: .file)
        let item = VaultItem(vaultID: env.vault.id, details: ItemDetails(sections: [ItemSection(fields: [field])]))
        let files = [field.id: ItemRepository.NewFile(filename: "a.txt", data: Data("a".utf8))]
        let first = try await env.saver.create(item, files: files)
        let second = try await env.saver.create(item, files: files)
        #expect(!first.details.sections[0].fields[0].value.isEmpty)
        #expect(second.details.sections[0].fields[0].value == first.details.sections[0].fields[0].value)
    }

    @Test("Touch ID is kept only for the account that was already on this device")
    @MainActor func touchIDAfterRecovery() {
        #expect(!AccountController.touchIDIsStale(localAccountID: "a", recoveredAccountID: "a"))
        #expect(AccountController.touchIDIsStale(localAccountID: nil, recoveredAccountID: "a"))
        #expect(AccountController.touchIDIsStale(localAccountID: "b", recoveredAccountID: "a"))
    }

    @Test("Tags merge one by one")
    func tagMerge() {
        func tags(_ base: [String], edited: [String], current: [String]) -> [String] {
            var items = (0..<3).map { _ in login("v") }
            for (i, tags) in [edited, base, current].enumerated() { items[i].overview.tags = tags }
            return ItemMerge.merge(edited: items[0], base: items[1], current: items[2]).overview.tags
        }
        #expect(tags(["Work"], edited: ["Work", "new"], current: ["Job"]) == ["Job", "new"])
        #expect(tags(["a", "b"], edited: ["b"], current: ["a", "b", "c"]) == ["b", "c"])
        #expect(tags(["a", "b"], edited: ["b", "a"], current: ["a", "b"]) == ["b", "a"])
        #expect(tags(["a"], edited: ["a", "x"], current: ["a", "x"]) == ["a", "x"])
        #expect(tags(["a"], edited: ["a"], current: []) == [])
    }
}
