import SwiftUI
import PasswardsOrchestration
import PasswardsCore

/// Runs the Watchtower audit and holds the latest report for the page, the
/// sidebar count, and per-item banners.
@Observable
final class WatchtowerState {
    private(set) var report = WatchtowerReport()
    private(set) var isRunning = false
    /// The last check ended in an error, so the report is missing or old.
    private(set) var failed = false
    /// The check whose items the list shows; nil shows the page itself.
    var focus: WatchtowerCheck?
    /// Opened inside the page.
    var subpage: Subpage?

    enum Subpage: Hashable {
        case ignored
        case strength(PasswordStrength.Score)
    }

    private let appState: AppState

    /// Set by the switches in Settings (`WatchtowerCheck.settingsKey`).
    private(set) var checks = WatchtowerCheck.enabled()

    private var hibp = HIBPClient()
    private let sites = SiteBreachClient()
    private var audit: Task<Void, Never>?
    private var runAgain = false
    /// Which items (and versions of them) the report covers.
    private var checkedItems: [String: Date]?
    /// Banners put off until tomorrow (`HiddenAlertsStore`); nil until loaded.
    private var hidden: [String: Date]?

    init(appState: AppState) {
        self.appState = appState
        GeneratorHistory.shared.attach(appState.core)
        // Posted for every settings change, so compare before doing anything.
        NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.settingsChanged() }
        }
    }

    /// Total number of alerts, for the sidebar.
    var issueCount: Int { report.totalIssues }

    private func settingsChanged() {
        let current = WatchtowerCheck.enabled()
        guard current != checks else { return }
        checks = current
        guard checkedItems != nil else { return }
        Task { await run() }
    }

    /// Called after every load of the vault, so the report never says "All clear"
    /// about items it hasn't seen.
    func itemsLoaded(_ summaries: [ItemSummary]) {
        let current = Dictionary(uniqueKeysWithValues: summaries.map { ($0.id, $0.updatedAt) })
        guard current != checkedItems else { return }
        checkedItems = current
        Task { await run() }
    }

    /// Checks everything, or once more if a check is already running.
    func run() async {
        if let audit {
            runAgain = true
            await audit.value
            return
        }
        isRunning = true
        let task = Task { await auditUntilCurrent() }
        audit = task
        await task.value
    }

    /// `clear` cancels this and resets the state itself, so nothing is written after that.
    private func auditUntilCurrent() async {
        await loadHidden()
        guard !Task.isCancelled else { return }
        repeat {
            runAgain = false
            let auditor = WatchtowerAuditor(hibp: hibp, sites: sites, checks: checks)
            let previous = report.generatedAt == .distantPast ? nil : report
            // nil if the vault locks meanwhile. On an error the last report stays.
            let new = try? await appState.core.whileUnlocked { [appState] in
                let items = try await appState.itemRepository?.allItems() ?? []
                return await auditor.audit(items: items, previous: previous) { [weak self] in await self?.showEarly($0) }
            }
            guard !Task.isCancelled else { return }
            if let new { report = new }
            failed = new == nil
        } while runAgain
        audit = nil
        isRunning = false
    }

    /// What's found before the network answers. Not after a lock, which cancels the check.
    private func showEarly(_ early: WatchtowerReport) {
        if !Task.isCancelled { report = early }
    }

    func runIfStale() async {
        if !isRunning, Date().timeIntervalSince(report.generatedAt) > 300 {
            await run()
        }
    }

    /// Stops a running check and discards the report (which item IDs are
    /// weak/breached/reused) on lock, so the locked app holds no derived view of
    /// the vault's contents.
    func clear() {
        audit?.cancel()
        audit = nil
        runAgain = false
        isRunning = false
        failed = false
        report = WatchtowerReport()
        focus = nil
        subpage = nil
        checkedItems = nil
        hidden = nil
        hibp = HIBPClient()
        GeneratorHistory.shared.clear()
    }

    // MARK: Ignoring

    /// Every alert the user ignored, on items still in use.
    static func ignored(in summaries: [ItemSummary]) -> [(item: ItemSummary, check: WatchtowerCheck)] {
        summaries.filter { $0.trashedAt == nil && !$0.overview.isArchived }.flatMap { item in
            WatchtowerCheck.allCases.filter { item.overview.watchtowerExclusions.contains($0.rawValue) }.map { (item, $0) }
        }
    }

    /// Ignore a specific check for an item ("not an issue").
    func exclude(check: WatchtowerCheck, summary: ItemSummary, store: VaultStore) async {
        await setIgnored(true, check: check, itemID: summary.id, store: store)
    }

    func restore(check: WatchtowerCheck, summary: ItemSummary, store: VaultStore) async {
        await setIgnored(false, check: check, itemID: summary.id, store: store)
    }

    private func setIgnored(_ ignored: Bool, check: WatchtowerCheck, itemID: String, store: VaultStore) async {
        do {
            guard let items = appState.itemRepository else { return }
            try await items.updateOverview(itemID: itemID) {
                if ignored { $0.watchtowerExclusions.insert(check.rawValue) } else { $0.watchtowerExclusions.remove(check.rawValue) }
            }
            if ignored { report.flagged[check]?.remove(itemID) } // at once; the check below may take a while
            await store.refresh() // checks again
        } catch {
            if appState.phase == .unlocked {
                store.errorMessage = "Couldn’t \(ignored ? "ignore" : "restore") the alert. Try again."
            }
        }
    }

    // MARK: Hiding a banner until tomorrow

    /// The alerts to show on an item's page.
    func alerts(for item: ItemSummary) -> [WatchtowerAlert] {
        let now = Date()
        return report.alerts(for: item, now: now).filter {
            (hidden?[HiddenAlertsStore.key($0.check, itemID: item.id)] ?? now) <= now
        }
    }

    func hideUntilTomorrow(check: WatchtowerCheck, itemID: String) async {
        await loadHidden()
        guard let hiddenStore, let hidden else { return }
        let new = HiddenAlertsStore.hiding(check, itemID: itemID, in: hidden)
        self.hidden = new
        try? await hiddenStore.save(new) // if that fails it just comes back sooner
    }

    private var hiddenStore: HiddenAlertsStore? {
        guard appState.phase == .unlocked, let database = appState.core.database else { return nil }
        return HiddenAlertsStore(database: database, keyStore: appState.core.keyStore)
    }

    private func loadHidden() async {
        guard hidden == nil, let hiddenStore else { return }
        let saved = await appState.core.whileUnlocked { (try? await hiddenStore.load()) ?? [:] }
        if hidden == nil { hidden = saved }
    }

    // MARK: Duplicates

    /// Moves the extra copies in scope to Recently Deleted. Looks them up again first,
    /// so a report from before an edit can't remove an item that's no longer a copy.
    func trashExtraCopies(store: VaultStore) async {
        do {
            guard let items = appState.itemRepository,
                  let extra = try await appState.core.whileUnlocked({
                      WatchtowerAuditor.extraCopies(in: try await items.allItems().filter { store.scopeVaultIDs?.contains($0.vaultID) ?? true })
                          .map(\.id)
                  }) else { return }
            await store.trash(itemIDs: extra)
        } catch {
            if appState.phase == .unlocked { store.errorMessage = "Couldn’t remove the copies. Try again." }
        }
    }
}
