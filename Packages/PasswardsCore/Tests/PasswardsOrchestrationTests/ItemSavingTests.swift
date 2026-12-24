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
}
