import Foundation
import os
import PasswardsCore

/// The public half of the vault's SSH Key items, for the agent and the Developer page.
/// Each private key is read once to learn it, and again only for a signature or after a
/// change. Kept in memory only, and never beyond a lock.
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

    /// The item turned out to hold something else.
    public func forget(_ itemID: String) { entries[itemID] = nil }

    public func clear() {
        entries = [:]
        knownIn = nil
    }

    var knownCount: Int { entries.count }

    private static let log = Logger(subsystem: "com.michael.passwards", category: "ssh-agent")

    /// The private key itself, for a signature. Off the main actor: a large RSA key takes
    /// a noticeable moment.
    public static func privateKey(in item: VaultItem) async throws -> SSHKey {
        guard let text = item.details.firstField(ofKind: .sshKey)?.value, !text.isEmpty else { throw EmptyKey() }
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
        let items = summaries.filter { $0.overview.category == .sshKey && $0.trashedAt == nil && !$0.overview.isArchived }
        let ids = Set(items.map(\.id))
        entries = entries.filter { ids.contains($0.key) }
        return items.sorted { $0.overview.title.localizedStandardCompare($1.overview.title) == .orderedAscending }
    }

    /// nil if the item can't be read now, or the vault locks meanwhile.
    private func content(of summary: ItemSummary) async -> Content? {
        guard let started = knownIn, session() == started else { return nil }
        if let known = entries[summary.id], known.updatedAt == summary.updatedAt { return known.content }
        guard let item = await read(summary.id) else { return nil }
        let content: Content
        do {
            content = .key(PublicKey(try await Self.privateKey(in: item)))
        } catch {
            content = .problem(error.localizedDescription)
            Self.log.notice("item \(summary.id, privacy: .public) holds no usable key")
        }
        guard session() == started, knownIn == started else { return nil }
        // The date of what was read, which can be newer than the summary.
        entries[summary.id] = Entry(updatedAt: item.updatedAt, content: content)
        return content
    }
}
