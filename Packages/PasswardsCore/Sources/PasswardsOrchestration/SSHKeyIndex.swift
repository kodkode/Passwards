import Foundation
import os
import PasswardsCore

/// The public half of the vault's SSH Key items, for the agent and the Developer page.
/// Learning it takes reading the private key, so the first search after an unlock, or after
/// a change, reads private keys before any approval, and keeps only the public half. Later
/// searches read none of the keys known by then and unchanged; a search stops at the key it
/// looks for, so others may not be known yet. Kept in memory only, and never beyond a lock.
@MainActor
public final class SSHKeyIndex {
    /// What `ssh-add -L` shows of a key. No private material.
    public struct PublicKey: Sendable, Equatable {
        public let blob: Data
        public let comment: String
        public let type: String
        public let fingerprint: String
        public let authorizedKeyLine: String

        init(_ key: SSHKey) {
            blob = key.publicKeyBlob
            comment = key.comment
            type = key.typeDescription
            fingerprint = key.fingerprintSHA256
            authorizedKeyLine = key.authorizedKeyLine
        }
    }

    public enum Content: Sendable, Equatable {
        case key(PublicKey)
        /// Why it can't be used.
        case problem(String)
    }

    private struct Entry {
        let updatedAt: Date
        let content: Content
    }

    private struct EmptyKey: LocalizedError {
        var errorDescription: String? { "This item has no private key yet." }
    }

    private let read: @MainActor (String) async -> VaultItem?
    private let session: @MainActor () -> Int?
    private var entries: [String: Entry] = [:]
    private struct Reading: Hashable {
        let itemID: String
        let updatedAt: Date
        let session: Int
    }

    /// Going on now. Like `entries`, they hold only the public half.
    private var readings: [Reading: Task<Content?, Never>] = [:]
    /// The one `entries` belongs to.
    private var knownIn: Int?

    /// `read` decrypts an item. `session` is nil while the vault is locked, and another
    /// number after each lock.
    public init(session: @escaping @MainActor () -> Int?, read: @escaping @MainActor (String) async -> VaultItem?) {
        self.session = session
        self.read = read
    }

    /// Every SSH Key item that isn't archived or deleted, by title.
    public func keys(in summaries: [ItemSummary]) async -> [(item: ItemSummary, content: Content)] {
        var result: [(item: ItemSummary, content: Content)] = []
        for item in offered(summaries) {
            if let content = await content(of: item) { result.append((item, content)) }
        }
        return result
    }

    /// The first of them with this public key.
    public func item(with blob: Data, in summaries: [ItemSummary]) async -> (item: ItemSummary, key: PublicKey)? {
        for item in offered(summaries) {
            if case .key(let key) = await content(of: item), key.blob == blob { return (item, key) }
        }
        return nil
    }

    /// What became of a request for a signature.
    public struct Signing: Sendable, Equatable {
        public let item: ItemSummary
        public let outcome: DeveloperActivity.Outcome
        public let signature: Data?
    }

    /// Signs with the key `blob` if `approve` allows it. The private key is read for the
    /// signature only after that; finding it may have read private keys before, see above.
    /// nil if there is no such key, or the vault locks meanwhile.
    public func sign(_ data: Data, flags: UInt32, with blob: Data, in summaries: [ItemSummary],
                     approve: @MainActor (ItemSummary, PublicKey) async -> DeveloperActivity.Outcome) async -> Signing? {
        guard let started = session(), let (item, shown) = await item(with: blob, in: summaries) else { return nil }
        var outcome = await approve(item, shown)
        var signature: Data?
        switch outcome {
        case .approved, .remembered:
            // Looked at again last of all: the item may have been archived, deleted or changed
            // while the user was being asked, or while a large key was being read.
            if let text = await offeredKeyText(of: item.id), session() == started,
               let key = try? await Self.parse(text), key.publicKeyBlob == blob,
               await offeredKeyText(of: item.id) == text, session() == started {
                signature = await Task.detached { try? key.sign(data, flags: flags) }.value
            }
            if signature == nil {
                outcome = .failed
                forget(item.id)
            }
        case .denied: break
        case .allowed, .failed: outcome = .failed // neither is a yes
        }
        guard session() == started else { return nil }
        return Signing(item: item, outcome: outcome, signature: signature)
    }

    /// The item turned out to hold something else.
    func forget(_ itemID: String) { entries[itemID] = nil }

    public func clear() {
        entries = [:]
        knownIn = nil
    }

    var knownCount: Int { entries.count }

    private static let log = Logger(subsystem: "com.michael.passwards", category: "ssh-agent")

    /// The private key as it is stored now. nil if the item is no longer offered.
    private func offeredKeyText(of itemID: String) async -> String? {
        guard let item = await read(itemID), Self.isOffered(item.overview, trashedAt: item.trashedAt) else { return nil }
        return item.details.firstField(ofKind: .sshKey)?.value
    }

    private static func isOffered(_ overview: ItemOverview, trashedAt: Date?) -> Bool {
        overview.category == .sshKey && trashedAt == nil && !overview.isArchived
    }

    /// Off the main actor: a large RSA key takes a noticeable moment.
    private static func parse(_ text: String?) async throws -> SSHKey {
        guard let text, !text.isEmpty else { throw EmptyKey() }
        return try await Task.detached { try SSHKey.parse(text) }.value
    }

    /// By title. Also drops what is known of any other item, and of an earlier session.
    private func offered(_ summaries: [ItemSummary]) -> [ItemSummary] {
        guard let session = session() else {
            clear()
            return []
        }
        if knownIn != session { clear() }
        knownIn = session
        let items = summaries.filter { Self.isOffered($0.overview, trashedAt: $0.trashedAt) }
        let ids = Set(items.map(\.id))
        entries = entries.filter { ids.contains($0.key) }
        return items.sorted { $0.overview.title.localizedStandardCompare($1.overview.title) == .orderedAscending }
    }

    /// nil if the item can't be read now, or the vault locks meanwhile.
    private func content(of summary: ItemSummary) async -> Content? {
        guard let started = knownIn, session() == started else { return nil }
        if let known = entries[summary.id], known.updatedAt == summary.updatedAt { return known.content }
        // Several searches at once share one reading. It belongs to its session, so none
        // from before a lock is ever joined.
        let reading = Reading(itemID: summary.id, updatedAt: summary.updatedAt, session: started)
        let task = readings[reading] ?? Task {
            defer { readings[reading] = nil }
            return await readContent(of: summary.id, in: started)
        }
        readings[reading] = task
        let content = await task.value
        return session() == started ? content : nil
    }

    private func readContent(of itemID: String, in started: Int) async -> Content? {
        guard let item = await read(itemID) else { return nil }
        let content: Content
        do {
            content = .key(PublicKey(try await Self.parse(item.details.firstField(ofKind: .sshKey)?.value)))
        } catch {
            content = .problem(error.localizedDescription)
            Self.log.notice("item \(itemID, privacy: .public) holds no usable key")
        }
        guard session() == started, knownIn == started else { return nil }
        // The date of what was read, which can be newer than the summary.
        entries[itemID] = Entry(updatedAt: item.updatedAt, content: content)
        return content
    }
}
