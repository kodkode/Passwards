import Foundation
import UIKit
import os
import PasswardsCore
import PasswardsOrchestration

/// iOS vault view-model: the unlock-time summary cache + CRUD + list navigation
/// state. The genuinely-shared, complex bits (filter/sort, overview derivation)
/// come from `VaultQuery`; the repositories come from the shared `AccountController`.
/// This is the iOS analog of the macOS `VaultStore` (navigation is platform-shaped).
@MainActor
@Observable
final class IOSVaultModel {
    let core: AccountController

    private(set) var vaults: [Vault] = []
    private(set) var summaries: [ItemSummary] = []
    /// Items left out of `summaries` because their stored data is damaged.
    private(set) var unreadableCount = 0
    /// Items that were deleted here and came back, until the vault is locked: another
    /// device had changed them.
    private(set) var returnedCount = 0

    /// Resolved website icons, keyed by host. A tracked `@Observable` property on the
    /// same object the tabs already observe — mutating it invalidates exactly the rows
    /// that read `favicon(for:)`, via the proven `summaries` refresh path.
    private(set) var favicons: [String: UIImage] = [:]
    @ObservationIgnored private var faviconTasks: Set<String> = []      // in-flight hosts
    @ObservationIgnored private var faviconAttempted: Set<String> = []  // finished (incl. misses)

    /// A failed write, shown as an alert by the screen that triggered it.
    var errorMessage: String?

    var searchText = ""
    var sortKey: VaultSortKey = .dateEdited
    var sortAscending = true
    var filter: VaultFilter = .allItems

    #if DEBUG
    /// Sample items for screenshot/design previews (no live repository).
    var seededItems: [String: VaultItem] = [:]

    /// Populates the model with sample data for `-uiPreview` screenshots.
    func seedPreview() {
        let samples: [(id: String, title: String, sub: String, cat: PasswardsCore.Category, fav: Bool, day: Double, tags: [String], archived: Bool, trashed: Bool, url: String)] = [
            ("1", "GitHub", "octocat", .login, true, 0, ["work", "dev"], false, false, "https://github.com"),
            ("2", "Personal Email", "me@example.com", .emailAccount, true, 1, ["personal"], false, false, "https://gmail.com"),
            ("3", "Visa", "•••• 4242", .creditCard, false, 2, ["finance"], false, false, ""),
            ("4", "AWS Production", "AKIA…", .apiCredential, true, 9, ["work"], false, false, "https://aws.amazon.com"),
            ("5", "Home Wi-Fi", "Living room", .wirelessRouter, false, 12, [], false, false, ""),
            ("6", "Old Dropbox", "user@old.com", .login, false, 40, [], true, false, "https://dropbox.com"),   // archived
            ("7", "Deleted Note", "scratch pad", .secureNote, false, 30, [], false, true, ""),                 // trashed
            ("8", "Cloudflare", "admin", .login, true, 3, ["work"], false, false, "https://cloudflare.com"),
            ("9", "Stripe", "acct", .login, true, 4, ["finance"], false, false, "https://stripe.com"),
            ("10", "Reddit", "u/me", .login, false, 5, [], false, false, "https://reddit.com"),
            ("11", "Netflix", "me@home", .login, false, 6, [], false, false, "https://netflix.com"),
            ("12", "Amazon", "me@home", .login, true, 7, [], false, false, "https://amazon.com"),
        ]
        let base = Date(timeIntervalSince1970: 1_717_200_000) // 2024-06
        summaries = samples.map { s in
            var ov = ItemOverview(title: s.title, subtitle: s.sub,
                                  urls: s.url.isEmpty ? [] : [s.url],
                                  isFavorite: s.fav, category: s.cat)
            ov.tags = s.tags
            ov.isArchived = s.archived
            return ItemSummary(
                id: s.id, vaultID: "v", overview: ov,
                createdAt: base, updatedAt: base.addingTimeInterval(-s.day * 86_400),
                trashedAt: s.trashed ? base.addingTimeInterval(-s.day * 86_400) : nil
            )
        }
        var gh = VaultItem(id: "1", vaultID: "v")
        gh.overview = ItemOverview(title: "GitHub", subtitle: "octocat", isFavorite: true, category: .login)
        gh.details = ItemDetails(sections: [
            ItemSection(fields: [
                ItemField(label: "username", kind: .text, value: "octocat", purpose: .username),
                ItemField(label: "password", kind: .concealed, value: "h0rse-Battery-9!", purpose: .password),
                ItemField(label: "one-time password", kind: .otp, value: "otpauth://totp/GitHub:octocat?secret=JBSWY3DPEHPK3PXP&issuer=GitHub"),
                ItemField(label: "website", kind: .url, value: "https://github.com"),
            ])
        ], notes: "Personal account.")
        seededItems["1"] = gh
        returnedCount = UserDefaults.standard.integer(forKey: "testCameBack")
        Task { resolveFavicons() }   // preview: defer past construction (real app kicks from load()/.task)
    }

    /// The seeded detail item (call `seedPreview()` first). For editor previews.
    var seededDetailItem: VaultItem { seededItems["1"] ?? newItem(category: .login) }
    #endif

    init(core: AccountController) { self.core = core }

    private var items: ItemRepository? { core.itemRepository }
    private var vaultRepo: VaultRepository? { core.vaultRepository }
    var attachments: AttachmentStore? { core.attachmentStore }

    func load() async {
        guard core.phase == .unlocked else { return }
        do {
            let loadedVaults = try await vaultRepo?.allVaults() ?? []
            let loaded = try await items?.readSummaries()
            guard core.phase == .unlocked else { return } // locked meanwhile
            vaults = loadedVaults
            summaries = loaded?.values ?? []
            unreadableCount = loaded?.unreadable.count ?? 0
            let returned = try await items?.takeReturnedItems().count ?? 0
            if core.phase == .unlocked { returnedCount += returned }
        } catch {
            // A lock/unlock race: keep prior state.
            Logger(subsystem: "com.michael.passwards", category: "ios-vault")
                .error("load failed: \(error.kindForLog, privacy: .public) \(String(describing: error), privacy: .private)")
        }
        resolveFavicons()
    }

    func refresh() async {
        await load()
        core.sync.kick()
    }

    func clearSecrets() {
        vaults = []
        summaries = []
        unreadableCount = 0
        returnedCount = 0
        favicons = [:]
        faviconTasks = []
        faviconAttempted = []
        searchText = ""
        filter = .allItems
        errorMessage = nil
    }

    // MARK: Favicons

    /// The resolved icon for an overview, or nil (custom-symbol / no-URL / not-yet-
    /// loaded). Reading `favicons` here registers the Observation dependency for the
    /// calling view's body — the same mechanism `visibleSummaries` uses for `summaries`.
    func favicon(for overview: ItemOverview) -> UIImage? {
        guard overview.iconSymbol?.isEmpty ?? true,
              let url = overview.allWebsites.first, !url.isEmpty,
              let host = IOSFaviconLoader.host(from: url) else { return nil }
        return favicons[host]
    }

    /// Kick off resolution for every summary that would use a favicon. Cheap to call
    /// repeatedly — deduped per host; the loader adds memory/disk caching.
    func resolveFavicons() {
        guard IOSFaviconLoader.enabled else { return }
        for s in summaries { kickFavicon(for: s.overview) }
    }

    /// Resolve one overview's icon on demand (e.g. a just-created item not yet batched).
    func ensureFavicon(for overview: ItemOverview) { kickFavicon(for: overview) }

    private func kickFavicon(for overview: ItemOverview) {
        guard IOSFaviconLoader.enabled,
              overview.iconSymbol?.isEmpty ?? true,
              let url = overview.allWebsites.first, !url.isEmpty,
              let host = IOSFaviconLoader.host(from: url),
              favicons[host] == nil,
              !faviconTasks.contains(host),
              !faviconAttempted.contains(host) else { return }
        faviconTasks.insert(host)
        Task { [weak self] in                     // inherits @MainActor; resumes on main after the actor hop
            let img = await IOSFaviconLoader.shared.icon(forURLString: url)
            guard let self else { return }
            guard self.faviconTasks.remove(host) != nil else { return } // locked meanwhile
            self.faviconAttempted.insert(host)
            if let img { self.favicons[host] = img }
        }
    }

    // MARK: Derived

    var visibleSummaries: [ItemSummary] {
        VaultQuery.filteredSorted(
            summaries, filter: filter, search: searchText,
            categoryFilter: nil, sortKey: sortKey, ascending: sortAscending
        )
    }

    var grouped: [(header: String?, items: [ItemSummary])] {
        VaultQuery.grouped(visibleSummaries, sortKey: sortKey)
    }

    var trashCount: Int { summaries.lazy.filter { $0.trashedAt != nil }.count }

    // MARK: CRUD

    func item(id: String) async -> VaultItem? {
        #if DEBUG
        if let seeded = seededItems[id] { return seeded }
        #endif
        let item = try? await items?.item(id: id)
        return core.phase == .unlocked ? item : nil // may have locked meanwhile
    }

    func newItem(category: PasswardsCore.Category) -> VaultItem {
        var item = VaultItem(vaultID: vaults.first?.id ?? "")
        item.overview.category = category
        item.details = ItemDetails(sections: CategoryTemplates.template(for: category))
        return item
    }

    /// Creates or saves an edited item. Throws, so the editor stays open on failure.
    /// `base` is what the edit started from (nil = new item).
    func save(_ item: VaultItem, base: VaultItem?) async throws {
        guard let saver = core.itemSaver else { throw ItemSaveError.locked }
        if let base {
            try await saver.save(item, base: base)
        } else {
            try await saver.create(item)
        }
        await refresh()
    }

    /// Runs a write and reports a failure instead of swallowing it.
    @discardableResult
    private func perform(_ action: String, _ write: (ItemRepository) async throws -> Void) async -> Bool {
        do {
            guard let items else { throw ItemSaveError.locked }
            try await write(items)
            await refresh()
            return true
        } catch {
            Logger(subsystem: "com.michael.passwards", category: "ios-vault")
                .error("write failed: \(error.kindForLog, privacy: .public) \(String(describing: error), privacy: .private)")
            if core.phase == .unlocked { errorMessage = "Couldn’t \(action). Try again." }
            return false
        }
    }

    func toggleFavorite(_ summary: ItemSummary) async {
        await perform("update favorites") { try await $0.setFavorite(!summary.overview.isFavorite, itemIDs: [summary.id]) }
    }

    func moveToTrash(_ summary: ItemSummary) async -> Bool {
        await perform("delete the item") { try await $0.moveToTrash(itemID: summary.id) }
    }

    func restoreFromTrash(_ summary: ItemSummary) async -> Bool {
        await perform("restore the item") { try await $0.restoreFromTrash(itemID: summary.id) }
    }

    func deletePermanently(_ summary: ItemSummary) async -> Bool {
        await perform("delete the item") { try await $0.deletePermanently(itemID: summary.id) }
    }

    func setArchived(_ summary: ItemSummary, _ archived: Bool) async -> Bool {
        await perform(archived ? "archive the item" : "unarchive the item") { try await $0.setArchived(archived, itemIDs: [summary.id]) }
    }

    // MARK: Browse (favorites / categories / tags / archive / trash)

    var activeSummaries: [ItemSummary] {
        VaultQuery.filteredSorted(summaries, filter: .allItems, search: "",
                                  categoryFilter: nil, sortKey: .title, ascending: true)
    }
    var archivedSummaries: [ItemSummary] {
        VaultQuery.filteredSorted(summaries, filter: .archive, search: "",
                                  categoryFilter: nil, sortKey: .title, ascending: true)
    }
    var trashedSummaries: [ItemSummary] {
        VaultQuery.filteredSorted(summaries, filter: .trash, search: "",
                                  categoryFilter: nil, sortKey: .dateEdited, ascending: false)
    }
    var archiveCount: Int { summaries.lazy.filter { $0.trashedAt == nil && $0.overview.isArchived }.count }

    func items(in category: PasswardsCore.Category) -> [ItemSummary] {
        VaultQuery.filteredSorted(summaries, filter: .category(category), search: "",
                                  categoryFilter: nil, sortKey: .title, ascending: true)
    }
    func items(taggedWith tag: String) -> [ItemSummary] {
        VaultQuery.filteredSorted(summaries, filter: .tag(tag), search: "",
                                  categoryFilter: nil, sortKey: .title, ascending: true)
    }

    /// Active-item category counts (sorted by count desc, then name).
    var categoryCounts: [(category: PasswardsCore.Category, count: Int)] {
        var counts: [PasswardsCore.Category: Int] = [:]
        for s in activeSummaries { counts[s.overview.category, default: 0] += 1 }
        return counts.map { (category: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count
                                           : $0.category.displayName < $1.category.displayName }
    }

    /// Active-item tag counts (sorted by count desc, then name).
    var tagCounts: [(tag: String, count: Int)] {
        var counts: [String: Int] = [:]
        for s in activeSummaries { for t in s.overview.tags { counts[t, default: 0] += 1 } }
        return counts.map { (tag: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.tag < $1.tag }
    }
}
