import CryptoKit
import Foundation
import Testing
@testable import PasswardsCore
@testable import PasswardsOrchestration

/// PW-09: the SSH agent read every private key for every signature.
@MainActor
@Suite("The list of public SSH keys")
struct SSHKeyIndexTests {
    /// A vault in memory that notes which items were decrypted.
    @MainActor
    private final class Vault {
        var items: [VaultItem] = []
        var read: [String] = []
        var session: Int? = 1
        /// Runs while an item is being read.
        var meanwhile: () -> Void = {}
        /// Lets others run while an item is being read.
        var isSlow = false
        private(set) lazy var index = SSHKeyIndex(session: { [unowned self] in session },
                                                  read: { [unowned self] id in await item(id) })

        private func item(_ id: String) async -> VaultItem? {
            guard session != nil else { return nil }
            read.append(id)
            let item = items.first { $0.id == id }
            meanwhile()
            if isSlow { for _ in 1...20 { await Task.yield() } }
            return item
        }

        var summaries: [ItemSummary] {
            items.map { ItemSummary(id: $0.id, vaultID: $0.vaultID, overview: $0.overview, createdAt: $0.createdAt,
                                    updatedAt: $0.updatedAt, trashedAt: $0.trashedAt) }
        }

        func add(_ id: String, _ key: SSHKey?, title: String? = nil, category: PasswardsCore.Category = .sshKey) throws {
            items.append(VaultItem(id: id, vaultID: "V", overview: ItemOverview(title: title ?? id, category: category),
                                   details: Self.details(try key?.openSSHPrivateKey() ?? "")))
        }

        /// Like every write, a later one.
        func change(_ id: String, _ edit: (inout VaultItem) -> Void) {
            let n = items.firstIndex { $0.id == id }!
            edit(&items[n])
            items[n].updatedAt += 1
        }

        static func details(_ text: String) -> ItemDetails {
            ItemDetails(sections: [ItemSection(fields: [ItemField(label: "private key", kind: .sshKey, value: text)])])
        }

        func find(_ key: SSHKey) async -> String? { await index.item(with: key.publicKeyBlob, in: summaries)?.item.id }

        /// What it finds, and which items it decrypts for that.
        func search(_ key: SSHKey) async -> Search {
            read = []
            let found = await find(key)
            return Search(found: found, read: read)
        }
    }

    private struct Search: Equatable {
        let found: String?
        let read: [String]
    }

    private let a = try! SSHKey.generate(.ed25519, comment: "a@example.com")
    private let b = try! SSHKey.generate(.ed25519), c = try! SSHKey.generate(.ed25519)

    private func vault() throws -> Vault {
        let vault = Vault()
        for (id, key) in [("A", a), ("B", b), ("C", c)] { try vault.add(id, key) }
        return vault
    }

    @Test("A signature reads no other private key once the keys are known")
    func readsOnce() async throws {
        let vault = try vault()
        #expect(await vault.index.keys(in: vault.summaries).map(\.item.id) == ["A", "B", "C"])
        #expect(vault.read == ["A", "B", "C"])
        #expect(await vault.search(b) == Search(found: "B", read: []))
        #expect(await vault.index.keys(in: vault.summaries).count == 3)
        #expect(vault.read.isEmpty)
        // Nor does a request for a key that isn't in the vault.
        let unknown = try SSHKey.generate(.ed25519)
        #expect(await vault.search(unknown) == Search(found: nil, read: []))
    }

    @Test("The first search stops at the key")
    func stopsAtTheKey() async throws {
        let vault = try vault()
        #expect(await vault.search(b) == Search(found: "B", read: ["A", "B"]))
        #expect(await vault.search(c) == Search(found: "C", read: ["C"]))
    }

    @Test("Shows what the key itself says")
    func content() async throws {
        let vault = try vault()
        try vault.add("D", nil)
        vault.items[1].details = Vault.details("not a key")
        for _ in 1...2 { // read, and remembered
            let keys = await vault.index.keys(in: vault.summaries).map(\.content)
            guard case .key(let key) = keys[0], case .problem(let broken) = keys[1], case .problem(let empty) = keys[3] else {
                Issue.record("\(keys)")
                return
            }
            #expect(key.blob == a.publicKeyBlob && key.comment == "a@example.com" && key.type == "Ed25519")
            #expect(key.fingerprint == a.fingerprintSHA256 && key.authorizedKeyLine == a.authorizedKeyLine)
            #expect(!broken.isEmpty && empty == "This item has no private key yet.")
        }
        #expect(vault.read == ["A", "B", "C", "D"])
    }

    @Test("A changed key counts at once, and only that item is read again")
    func changed() async throws {
        let vault = try vault()
        _ = await vault.index.keys(in: vault.summaries)
        let new = try SSHKey.generate(.ed25519), text = try new.openSSHPrivateKey()
        vault.change("B") { $0.details = Vault.details(text) }
        #expect(await vault.search(new) == Search(found: "B", read: ["B"]))
        #expect(await vault.search(b) == Search(found: nil, read: []))
        // A new item, and a new name.
        try vault.add("AA", b)
        #expect(await vault.search(b) == Search(found: "AA", read: ["AA"]))
        vault.change("AA") { $0.overview.title = "Z" }
        #expect(await vault.index.item(with: b.publicKeyBlob, in: vault.summaries)?.item.overview.title == "Z")
    }

    @Test("Archived and deleted items are not offered, though they were known")
    func archivedAndDeleted() async throws {
        let vault = try vault()
        try vault.add("N", a, title: "0", category: .secureNote)
        _ = await vault.index.keys(in: vault.summaries)
        #expect(!vault.read.contains("N"))
        vault.change("A") { $0.overview.isArchived = true }
        vault.change("B") { $0.trashedAt = .now }
        vault.items.removeAll { $0.id == "C" }
        for key in [a, b, c] { #expect(await vault.find(key) == nil) }
        #expect(await vault.index.keys(in: vault.summaries).isEmpty)
        vault.change("A") { $0.overview.isArchived = false }
        #expect(await vault.find(a) == "A")
    }

    @Test("Of two items with the same key, the first by title is used")
    func sameKeyTwice() async throws {
        let vault = try vault()
        try vault.add("X", b, title: "0")
        #expect(await vault.find(b) == "X")
        _ = await vault.index.keys(in: vault.summaries)
        #expect(await vault.find(b) == "X")
        vault.change("X") { $0.overview.isArchived = true }
        #expect(await vault.find(b) == "B")
    }

    @Test("Nothing is kept over a lock")
    func lock() async throws {
        // Cleared by the app, or only recognized by the new session.
        for clears in [true, false] {
            let vault = try vault()
            _ = await vault.index.keys(in: vault.summaries)
            #expect(vault.index.knownCount == 3)
            let summaries = vault.summaries
            vault.session = nil
            if clears { vault.index.clear() }
            #expect(await vault.index.keys(in: summaries).isEmpty)
            #expect(await vault.index.item(with: a.publicKeyBlob, in: summaries) == nil)
            #expect(vault.index.knownCount == 0)
            vault.session = 2
            #expect(await vault.search(c) == Search(found: "C", read: ["A", "B", "C"]))
        }
        // Without a call in between.
        let vault = try vault()
        _ = await vault.index.keys(in: vault.summaries)
        vault.session = 2
        #expect(await vault.search(a) == Search(found: "A", read: ["A"]))
        #expect(vault.index.knownCount == 1)
    }

    @Test("What was being read during a lock isn't kept")
    func lockWhileReading() async throws {
        for next in [nil, 2] as [Int?] { // still locked, or already unlocked again
            let vault = try vault()
            vault.meanwhile = {
                vault.session = next
                vault.index.clear()
                vault.meanwhile = {}
            }
            #expect(await vault.find(a) == nil)
            #expect(vault.index.knownCount == 0)
        }
    }

    @Test("An item that can't be read now is tried again; one that changed meanwhile is read again")
    func unreadable() async throws {
        let vault = try vault()
        let summaries = vault.summaries, item = vault.items.remove(at: 0)
        #expect(await vault.index.keys(in: summaries).map(\.item.id) == ["B", "C"])
        vault.items.insert(item, at: 0)
        #expect(await vault.find(a) == "A")

        // The list on screen is a moment older than the item: what counts is the date of what was read.
        let old = vault.summaries, new = try SSHKey.generate(.ed25519), text = try new.openSSHPrivateKey()
        vault.index.clear()
        vault.change("A") { $0.details = Vault.details(text) }
        #expect(await vault.index.item(with: new.publicKeyBlob, in: old)?.item.id == "A")
        #expect(await vault.search(new) == Search(found: "A", read: []))
        #expect(await vault.index.item(with: a.publicKeyBlob, in: vault.summaries) == nil)
    }

    // MARK: Signing

    private let data = Data("challenge".utf8)

    private func isValid(_ signature: Data?, by key: SSHKey) throws -> Bool {
        guard let signature else { return false }
        var reader = SSHWireReader(signature), blob = SSHWireReader(key.publicKeyBlob)
        _ = try (reader.readString(), blob.readString())
        return try Curve25519.Signing.PublicKey(rawRepresentation: blob.readString())
            .isValidSignature(reader.readString(), for: data)
    }

    /// Asks for a signature with `b`. `pending` runs while the approval is open.
    private func sign(_ vault: Vault, answer: DeveloperActivity.Outcome = .approved,
                      pending: @MainActor () -> Void = {}) async -> SSHKeyIndex.Signing? {
        await vault.index.sign(data, flags: 0, with: b.publicKeyBlob, in: vault.summaries) { item, key in
            #expect(item.id == "B" && key.fingerprint == b.fingerprintSHA256)
            vault.read = []
            await Task.yield()
            pending()
            return answer
        }
    }

    @Test("Signs after an approval, and reads no private key before it")
    func signs() async throws {
        let vault = try vault()
        _ = await vault.index.keys(in: vault.summaries)
        for answer in [DeveloperActivity.Outcome.approved, .remembered] {
            let signing = await sign(vault, answer: answer) { #expect(vault.read.isEmpty) }
            #expect(signing?.item.id == "B" && signing?.outcome == answer)
            #expect(try isValid(signing?.signature, by: b))
            #expect(Set(vault.read) == ["B"])
        }
        // Changes that have nothing to do with the key.
        func rename() {
            vault.change("B") { $0.overview.title += "!"; $0.overview.isFavorite = true; $0.details.notes = "x" }
        }
        let moments: [@MainActor () -> Void] = [rename, { vault.meanwhile = { vault.meanwhile = {}; rename() } }]
        for pending in moments {
            let signing = await sign(vault, pending: pending)
            #expect(try signing?.outcome == .approved && isValid(signing?.signature, by: b))
        }

        let denied = await sign(vault, answer: .denied)
        #expect(denied?.outcome == .denied && denied?.signature == nil && vault.read.isEmpty)
        let unknown = try SSHKey.generate(.ed25519).publicKeyBlob
        #expect(await vault.index.sign(data, flags: 0, with: unknown, in: vault.summaries) { _, _ in
            Issue.record("asked for an unknown key")
            return .approved
        } == nil)
    }

    @Test("Private keys are read before the approval only while they aren't known yet")
    func readBeforeTheApproval() async throws {
        let vault = try vault()
        for expected in [["A", "B"], []] {
            vault.read = []
            let signing = await vault.index.sign(data, flags: 0, with: b.publicKeyBlob, in: vault.summaries) { _, _ in
                #expect(vault.read == expected)
                return .denied
            }
            #expect(signing?.signature == nil && vault.read == expected)
        }
    }

    @Test("Only a yes signs, whatever else the approval answers",
          arguments: [DeveloperActivity.Outcome.denied, .failed, .allowed])
    func onlyApprovalsSign(answer: DeveloperActivity.Outcome) async throws {
        let vault = try vault()
        let signing = await sign(vault, answer: answer)
        #expect(signing?.signature == nil && signing?.outcome == (answer == .denied ? .denied : .failed))
        #expect(vault.read.isEmpty)
    }

    /// What can happen to the item while the user is being asked.
    enum Change: CaseIterable { case archived, deleted, gone, otherKind, otherKey, noKey }

    private func apply(_ change: Change, to vault: Vault, newKey: String) {
        switch change {
        case .archived: vault.change("B") { $0.overview.isArchived = true }
        case .deleted: vault.change("B") { $0.trashedAt = .now }
        case .gone: vault.items.removeAll { $0.id == "B" }
        case .otherKind: vault.change("B") { $0.overview.category = .secureNote }
        case .otherKey: vault.change("B") { $0.details = Vault.details(newKey) }
        case .noKey: vault.change("B") { $0.details = Vault.details("") }
        }
    }

    @Test("No signature if the item is no longer offered when the approval comes (PW-09A)",
          arguments: Change.allCases, [DeveloperActivity.Outcome.approved, .remembered])
    func changedWhilePending(change: Change, answer: DeveloperActivity.Outcome) async throws {
        let vault = try vault(), newKey = try SSHKey.generate(.ed25519).openSSHPrivateKey()
        let signing = await sign(vault, answer: answer) { apply(change, to: vault, newKey: newKey) }
        #expect(signing?.signature == nil && signing?.outcome == .failed)
    }

    @Test("Nor if that happens while the private key is being read", arguments: Change.allCases)
    func changedWhileReading(change: Change) async throws {
        let vault = try vault(), newKey = try SSHKey.generate(.ed25519).openSSHPrivateKey()
        let signing = await sign(vault) {
            vault.meanwhile = {
                vault.meanwhile = {}
                apply(change, to: vault, newKey: newKey)
            }
        }
        #expect(signing?.signature == nil && signing?.outcome == .failed)
    }

    @Test("Nothing is signed over a lock, even if the vault is open again", arguments: [nil, 2] as [Int?])
    func lockWhilePending(next: Int?) async throws {
        var vault = try vault()
        #expect(await sign(vault) { vault.session = next; vault.index.clear() } == nil)
        vault = try self.vault()
        let signing = await sign(vault) { vault.meanwhile = { vault.session = next; vault.index.clear() } }
        #expect(signing == nil)
        #expect(vault.index.knownCount == 0)
    }

    // MARK: Several at once

    @Test("Searches at the same time read each key once (PW-09B)")
    func atTheSameTime() async throws {
        let vault = try vault()
        vault.isSlow = true
        async let first = vault.find(c), second = vault.find(c), third = vault.find(c), fourth = vault.find(b)
        #expect(await [first, second, third, fourth] == ["C", "C", "C", "B"])
        #expect(vault.read.sorted() == ["A", "B", "C"])
    }

    @Test("A read from before a lock isn't shared after it, nor one of an earlier version")
    func onlyTheSameReadIsShared() async throws {
        let vault = try vault()
        vault.isSlow = true
        async let before = vault.find(a)
        while vault.read.isEmpty { await Task.yield() }
        vault.session = nil
        vault.index.clear()
        vault.session = 2
        async let after = vault.find(a)
        #expect(await [before, after] == [nil, "A"])
        #expect(vault.read.filter { $0 == "A" }.count == 2)

        vault.read = []
        let new = try SSHKey.generate(.ed25519), text = try new.openSSHPrivateKey()
        vault.change("A") { $0.overview.title = "a" }
        async let old = vault.find(a)
        while vault.read.isEmpty { await Task.yield() }
        vault.change("A") { $0.details = Vault.details(text) }
        async let changed = vault.find(new)
        _ = await old
        #expect(await changed == "A")
    }

    @Test("Forgets what is gone, and what turned out to be wrong")
    func forgets() async throws {
        let vault = try vault()
        _ = await vault.index.keys(in: vault.summaries)
        vault.items.removeAll { $0.id == "C" }
        _ = await vault.find(a)
        #expect(vault.index.knownCount == 2)
        vault.index.forget("A")
        #expect(await vault.search(a) == Search(found: "A", read: ["A"]))
    }
}
