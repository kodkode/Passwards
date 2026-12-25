import AppKit
import CryptoKit
import PasswardsOrchestration
import SwiftUI
import PasswardsCore

/// Owns the Unix-socket bridge the browser extension connects through.
/// Pairings are approved by the user (verification code alert) and stored
/// in the Keychain; RPCs are served only while the vault is unlocked.
@MainActor
final class BrowserBridgeController: BrowserBridgeDelegate, BrowserPairingStore {
    private unowned let appState: AppState
    private var server: BrowserBridgeServer?

    /// Open & Fill: staged when the user clicks a website field in the app;
    /// served once to the extension when that page loads, then cleared.
    private struct PendingFill {
        let itemID: String
        let url: String
        let expires: Date
        let lockCount: Int
    }
    private var pendingFill: PendingFill?

    init(appState: AppState) {
        self.appState = appState
    }

    /// Stage an Open & Fill for `urlString`, then open it in the browser.
    /// One-shot and short-lived: only a page on the same site (and never http
    /// when we opened https) loaded within the next minute receives the credentials, and
    /// only if the vault hasn't locked since.
    func openAndFill(itemID: String, urlString: String) {
        let candidate = BrowserLogins.address(urlString)
        guard let url = URL(string: candidate), mayFill(itemID, on: candidate) else { return }
        pendingFill = PendingFill(itemID: itemID, url: candidate, expires: Date().addingTimeInterval(60),
                                  lockCount: appState.core.lockCount)
        NSWorkspace.shared.open(url)
    }

    /// Whether the item's own websites and their autofill rules allow `page`.
    private func mayFill(_ itemID: String, on page: String) -> Bool {
        appState.vaultStore?.summaries.first { $0.id == itemID }?.overview.allowsAutofill(on: page) ?? false
    }

    func start() {
        guard server == nil else { return }
        let server = BrowserBridgeServer(
            socketPath: BrowserBridgeServer.defaultSocketPath(),
            delegate: self,
            pairings: self
        )
        self.server = server
        Task {
            do {
                try await server.start()
            } catch {
                assertionFailure("browser bridge failed to start: \(error)")
            }
        }
    }

    // MARK: BrowserPairingStore (Keychain-backed)

    private static let pairingService = "com.michael.passwards.browser-pairings"

    private func loadPairings() -> BrowserPairingList {
        BrowserPairingList(
            secrets: KeychainStore.loadBlob(service: Self.pairingService, account: "all"),
            info: KeychainStore.loadBlob(service: Self.pairingService, account: "info"))
    }

    func pairingSecret(forExtensionKey key: Data) async -> Data? {
        loadPairings().secret(forExtensionKey: key)
    }

    func savePairing(extensionKey: Data, secret: Data, client: String?) async {
        var list = loadPairings()
        list.add(extensionKey: extensionKey, secret: secret, client: client)
        try? KeychainStore.saveBlob(list.secretsBlob, service: Self.pairingService, account: "all")
        saveInfo(list)
    }

    func notePairingUse(extensionKey: Data, client: String?) async {
        var list = loadPairings()
        if list.noteUse(extensionKey: extensionKey, client: client) { saveInfo(list) }
    }

    /// Names and dates only; losing them does no harm.
    private func saveInfo(_ list: BrowserPairingList) {
        try? KeychainStore.saveBlob(list.infoBlob, service: Self.pairingService, account: "info")
    }

    // MARK: Paired browsers (Settings)

    var pairedBrowsers: [BrowserPairing] { loadPairings().pairings }

    /// IDs of the pairings whose browser is connected right now.
    func connectedPairingIDs() async -> Set<String> {
        guard let server else { return [] }
        return Set(await server.connectedExtensionKeys().map { $0.base64EncodedString() })
    }

    /// The browser is cut off at once and has to be paired again. Throws if the
    /// Keychain keeps the pairing; its open connections end either way.
    func revoke(_ pairing: BrowserPairing) async throws {
        var list = loadPairings()
        list.remove(id: pairing.id)
        let saved = Result { try KeychainStore.saveBlob(list.secretsBlob, service: Self.pairingService, account: "all") }
        if case .success = saved { saveInfo(list) }
        if let key = Data(base64Encoded: pairing.id) { await server?.revoke(extensionKey: key) }
        try saved.get()
    }

    // MARK: BrowserBridgeDelegate

    func approveBrowserPairing(verificationCode: String, client: String?) async -> Bool {
        let alert = NSAlert()
        alert.messageText = "Connect Browser Extension?"
        alert.informativeText = """
        A browser extension\(client.map { " calling itself “\($0)”" } ?? "") is asking to connect to Passwards.

        Approve only if you just installed or re-paired the Passwards \
        extension, and the code below matches the one in your browser.
        """
        let codeLabel = NSTextField(labelWithString: verificationCode)
        codeLabel.font = .monospacedSystemFont(ofSize: 28, weight: .bold)
        codeLabel.alignment = .center
        codeLabel.frame = NSRect(x: 0, y: 0, width: 220, height: 36)
        alert.accessoryView = codeLabel
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Cancel")
        return await FloatingAlert.ask(alert)
    }

    func handleBrowserRequest(_ request: BrowserRequest) async -> BrowserResponse {
        if request.method == .appOpen, !["fill", "favorite", "unfavorite"].contains(request.action ?? "") {
            return await open(request)
        }
        guard appState.phase == .unlocked, let store = appState.vaultStore else {
            return BrowserResponse(id: request.id, locked: true, version: BrowserResponse.currentVersion)
        }
        switch request.method {
        case .status:
            return BrowserResponse(id: request.id, locked: false, version: BrowserResponse.currentVersion)
        case .credentialsQuery:
            return query(request, store: store)
        case .credentialsFill:
            return await fill(request, store: store)
        case .credentialsCopy:
            return await copy(request, store: store)
        case .loginCheck:
            return await check(request, store: store)
        case .loginSave:
            return await save(request, store: store)
        case .fillPending:
            return await servePendingFill(request, store: store)
        case .codeFill:
            return await fillCode(request, store: store)
        case .codeCopy:
            return await copyCode(request, store: store)
        case .itemIcons:
            return await icons(request, store: store)
        case .generate:
            return generate(request)
        case .generatedCopy:
            return copyGenerated(request)
        case .generatedUsed:
            guard let password = generated(in: request) else {
                return BrowserResponse(id: request.id, error: "not generated by Passwards")
            }
            GeneratorHistory.shared.add(password)
            return BrowserResponse(id: request.id)
        case .appLock:
            appState.lock()
            return BrowserResponse(id: request.id, locked: true)
        case .appOpen:
            return await itemAction(request, store: store)
        case .unsupported:
            return BrowserResponse(id: request.id, error: BrowserResponse.unsupported)
        }
    }

    private func servePendingFill(_ request: BrowserRequest, store: VaultStore) async -> BrowserResponse {
        guard let pending = pendingFill, Date() < pending.expires, pending.lockCount == appState.core.lockCount,
              let url = request.url,
              SiteMatcher.matches(saved: pending.url, page: url), mayFill(pending.itemID, on: url) else {
            return BrowserResponse(id: request.id) // nothing staged for this page
        }
        pendingFill = nil // one-shot
        guard let item = await store.item(id: pending.itemID) else {
            return BrowserResponse(id: request.id)
        }
        if Self.copiesCode { copyCode(of: item) }
        return BrowserResponse(
            id: request.id,
            username: item.details.firstField(withPurpose: .username)?.value ?? "",
            password: item.details.firstField(withPurpose: .password)?.value ?? "",
            submit: true
        )
    }

    // MARK: Touch ID

    private var isAsking = false

    /// Every password the browser asks for needs the user's OK: another program
    /// running as this user can read the extension's pairing key and pose as it.
    /// No remembered approvals and no off switch, since that program could use
    /// both. One question at a time, so a request can't hide behind another.
    private func withApproval<T>(to reason: String, _ read: () async -> T?) async -> T? {
        guard !isAsking else { return nil }
        isAsking = true
        defer { isAsking = false }
        return await appState.core.whileUnlocked {
            guard await LocalAuthorization.request(reason: reason) else { return nil }
            return await read()
        } ?? nil
    }

    private static let denied = "not approved in Passwards"

    // MARK: Handlers

    /// Logins that may be offered on the request's page.
    private func siteLogins(_ request: BrowserRequest, in store: VaultStore) -> [ItemSummary] {
        request.url.map { BrowserLogins.logins(in: store.summaries, matching: $0) } ?? []
    }

    private func vaultNames(in store: VaultStore) -> [BrowserResponse.VaultName] {
        store.vaults.map { .init(id: $0.id, name: $0.attributes.name) }
    }

    /// No URL = the extension popup (user-driven, may list everything).
    /// With a URL = a page-bound request, restricted to that page's domain.
    private func query(_ request: BrowserRequest, store: VaultStore) -> BrowserResponse {
        if request.url == nil, request.detail == true {
            let logins = BrowserLogins.logins(in: store.summaries)
            var alerts: [String: [String]] = [:]
            for login in logins {
                let titles = store.watchtower.alerts(for: login).map { $0.check.title(count: 1) }
                if !titles.isEmpty { alerts[login.id] = titles }
            }
            let page = BrowserLogins.popupPage(of: logins, from: request.offset ?? 0, alerts: alerts)
            return BrowserResponse(id: request.id, matches: page.matches, next: page.next, vaults: vaultNames(in: store))
        }
        let summaries = request.url == nil
            ? BrowserLogins.logins(in: store.summaries).sorted { $0.overview.title.localizedCaseInsensitiveCompare($1.overview.title) == .orderedAscending }
            : siteLogins(request, in: store)
        return BrowserResponse(id: request.id, matches: summaries.map(BrowserLogins.match))
    }

    private func fill(_ request: BrowserRequest, store: VaultStore) async -> BrowserResponse {
        // Always page-bound: the page URL must actually match the item, so a
        // hostile page can't ask for another site's credentials by ID.
        guard let itemID = request.itemID, let site = request.url.flatMap({ URL(string: $0)?.host() }),
              let login = siteLogins(request, in: store).first(where: { $0.id == itemID })?.overview else {
            return BrowserResponse(id: request.id, error: "no such credential")
        }
        let copiesCode = login.hasOTP && Self.copiesCode
        let reason = "fill “\(login.title)” on \(site) in your browser" + (copiesCode ? " and copy its one-time password" : "")
        guard let item = await withApproval(to: reason, { await store.item(id: itemID) }) else {
            return BrowserResponse(id: request.id, error: Self.denied)
        }
        if copiesCode { copyCode(of: item) }
        return BrowserResponse(
            id: request.id,
            username: item.details.firstField(withPurpose: .username)?.value ?? "",
            password: item.details.firstField(withPurpose: .password)?.value ?? ""
        )
    }

    /// The popup's Copy: user-driven, any login. The password goes to the
    /// clipboard from here and never to the browser.
    private func copy(_ request: BrowserRequest, store: VaultStore) async -> BrowserResponse {
        guard let itemID = request.itemID,
              let title = BrowserLogins.logins(in: store.summaries).first(where: { $0.id == itemID })?.overview.title else {
            return BrowserResponse(id: request.id, error: "no such credential")
        }
        guard let password = await withApproval(to: "copy the password for “\(title)” for your browser", {
            await store.item(id: itemID)?.details.firstField(withPurpose: .password)?.value
        }) else {
            return BrowserResponse(id: request.id, error: Self.denied)
        }
        ClipboardManager.copy(password, concealed: true)
        return BrowserResponse(id: request.id)
    }

    /// Like `fill`, for the item's current one-time code.
    private func fillCode(_ request: BrowserRequest, store: VaultStore) async -> BrowserResponse {
        guard let itemID = request.itemID, let site = request.url.flatMap({ URL(string: $0)?.host() }),
              let title = siteLogins(request, in: store).first(where: { $0.id == itemID })?.overview.title else {
            return BrowserResponse(id: request.id, error: "no such credential")
        }
        guard let code = await withApproval(to: "fill the one-time password for “\(title)” on \(site) in your browser", {
            await oneTimeCode(itemID: itemID, store: store)
        }) else {
            return BrowserResponse(id: request.id, error: Self.denied)
        }
        return BrowserResponse(id: request.id, code: code)
    }

    private func copyCode(_ request: BrowserRequest, store: VaultStore) async -> BrowserResponse {
        guard let itemID = request.itemID,
              let title = BrowserLogins.logins(in: store.summaries).first(where: { $0.id == itemID })?.overview.title else {
            return BrowserResponse(id: request.id, error: "no such credential")
        }
        guard let code = await withApproval(to: "copy the one-time password for “\(title)” for your browser", {
            await oneTimeCode(itemID: itemID, store: store)
        }) else {
            return BrowserResponse(id: request.id, error: Self.denied)
        }
        ClipboardManager.copy(code, concealed: true)
        return BrowserResponse(id: request.id)
    }

    private func oneTimeCode(itemID: String, store: VaultStore) async -> String? {
        await store.item(id: itemID).flatMap(Self.oneTimeCode)
    }

    private static func oneTimeCode(of item: VaultItem) -> String? {
        item.details.sections.flatMap(\.fields)
            .first { $0.kind == .otp && !$0.value.isEmpty }
            .flatMap { TOTPGenerator(userInput: $0.value)?.code() }
    }

    /// Off unless turned on, because it replaces what was copied before.
    static let copiesCodeKey = SettingsKeys.copiesCodeAfterFill
    private static var copiesCode: Bool { UserDefaults.standard.bool(forKey: copiesCodeKey) }

    /// After a fill, for the page that comes next. The browser never gets it from this.
    private func copyCode(of item: VaultItem) {
        if let code = Self.oneTimeCode(of: item) { ClipboardManager.copy(code, concealed: true) }
    }

    private var recentChecks: [Date] = []

    /// Tells the "save this login?" banner whether there is anything to save,
    /// without handing out the saved password. Limited, or it could be used to
    /// guess that password.
    private func check(_ request: BrowserRequest, store: VaultStore) async -> BrowserResponse {
        guard request.url != nil, let username = request.username, let password = request.password else {
            return BrowserResponse(id: request.id, error: "missing fields")
        }
        recentChecks.removeAll { Date().timeIntervalSince($0) > 60 }
        guard recentChecks.count < 10 else {
            return BrowserResponse(id: request.id, error: "too many requests")
        }
        recentChecks.append(Date())
        let candidates = siteLogins(request, in: store)
        let base = BrowserResponse(
            id: request.id, matches: [], candidates: candidates.prefix(50).map(BrowserLogins.match), vaults: vaultNames(in: store))
        guard let existing = BrowserLogins.existing(username: username, among: candidates) else { return base }
        guard let item = await store.item(id: existing.id) else {
            return BrowserResponse(id: request.id, error: "couldn't read item")
        }
        var response = base
        response.matches = [BrowserLogins.match(existing)]
        response.unchanged = item.details.firstField(withPurpose: .password)?.value == password
        return response
    }

    private func save(_ request: BrowserRequest, store: VaultStore) async -> BrowserResponse {
        guard let url = request.url, let username = request.username, let password = request.password else {
            return BrowserResponse(id: request.id, error: "missing fields")
        }
        switch BrowserLogins.target(for: request, among: siteLogins(request, in: store)) {
        case .notAllowed:
            return BrowserResponse(id: request.id, error: "no such credential")
        case .update(let itemID):
            // The old password stays in the item's history.
            guard let previous = await store.item(id: itemID) else {
                return BrowserResponse(id: request.id, error: "couldn't read item")
            }
            var item = previous
            BrowserLogins.setPassword(password, in: &item.details)
            guard await store.save(item, previous: previous) else {
                return BrowserResponse(id: request.id, error: "save failed")
            }
            return BrowserResponse(id: request.id, savedItemID: item.id)
        case .new:
            guard let vault = store.vaults.first(where: { $0.id == request.vaultID ?? SettingsKeys.defaultVaultID(among: store.vaults) }) ?? store.vaults.first else {
                return BrowserResponse(id: request.id, error: "save failed")
            }
            let item = BrowserLogins.newLogin(
                title: request.title, username: username, password: password, url: url, vaultID: vault.id)
            guard await store.create(item) else {
                return BrowserResponse(id: request.id, error: "save failed")
            }
            return BrowserResponse(id: request.id, savedItemID: item.id)
        }
    }

    // MARK: Popup helpers (no secrets of the vault)

    private final class SiteIcons {
        var images: [String: NSImage] = [:]
        var loading = 0
    }

    /// The icons the app itself shows. The browser draws its own tile for the rest.
    /// Waits only a moment for icons that come from a website: until this returns,
    /// the browser can't send its next request, such as a fill.
    private func icons(_ request: BrowserRequest, store: VaultStore) async -> BrowserResponse {
        let ids = Set((request.itemIDs ?? []).prefix(30))
        var icons: [String: String] = [:]
        let sites = SiteIcons()
        for summary in store.summaries where ids.contains(summary.id) {
            let overview = summary.overview
            if let symbol = overview.iconSymbol, !symbol.isEmpty {
                icons[summary.id] = Self.png(CustomIconView(
                    symbol: symbol, colorToken: overview.iconColor ?? overview.category.colorToken, size: 32))
            } else if let url = overview.allWebsites.first {
                sites.loading += 1
                Task {
                    sites.images[summary.id] = await FaviconLoader.shared.icon(forURLString: url)
                    sites.loading -= 1
                }
            }
        }
        let deadline = ContinuousClock.now + .milliseconds(400)
        while sites.loading > 0, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        guard appState.phase == .unlocked else { return BrowserResponse(id: request.id, locked: true) }
        for (id, image) in sites.images {
            icons[id] = Self.png(Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).frame(width: 32, height: 32))
        }
        return BrowserResponse(id: request.id, icons: icons)
    }

    private static func png(_ view: some View) -> String? {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return renderer.cgImage.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:])?.base64EncodedString() }
    }

    /// Hashes of the last generated passwords, so that no other text gets on the
    /// clipboard or into the generator's history. The passwords themselves aren't kept
    /// until one is used.
    private var recentlyGenerated: [SHA256Digest] = []

    private func generated(in request: BrowserRequest) -> String? {
        request.password.flatMap { recentlyGenerated.contains(SHA256.hash(data: Data($0.utf8))) ? $0 : nil }
    }

    private func generate(_ request: BrowserRequest) -> BrowserResponse {
        guard let password = BrowserLogins.generate(request.recipe) else {
            return BrowserResponse(id: request.id, error: "the page allows too few characters")
        }
        recentlyGenerated = recentlyGenerated.suffix(4) + [SHA256.hash(data: Data(password.utf8))]
        return BrowserResponse(id: request.id, generated: password, strength: PasswordStrength.score(password).rawValue)
    }

    private func copyGenerated(_ request: BrowserRequest) -> BrowserResponse {
        guard let password = generated(in: request) else {
            return BrowserResponse(id: request.id, error: "not generated by Passwards")
        }
        ClipboardManager.copy(password, concealed: true)
        GeneratorHistory.shared.add(password)
        return BrowserResponse(id: request.id)
    }

    /// The popup's Open & Fill and star. Neither brings the app forward.
    private func itemAction(_ request: BrowserRequest, store: VaultStore) async -> BrowserResponse {
        guard let itemID = request.itemID,
              let login = BrowserLogins.logins(in: store.summaries).first(where: { $0.id == itemID })?.overview else {
            return BrowserResponse(id: request.id, error: "no such credential")
        }
        guard request.action == "fill" else {
            let isFavorite = request.action == "favorite"
            let saved = await store.perform(isFavorite ? "add to Favorites" : "remove from Favorites") {
                try await self.appState.itemRepository?.setFavorite(isFavorite, itemIDs: [itemID])
            }
            return BrowserResponse(id: request.id, error: saved ? nil : "save failed", locked: appState.phase != .unlocked)
        }
        guard let url = request.url, let site = URL(string: url)?.host(), mayFill(itemID, on: url) else {
            return BrowserResponse(id: request.id, error: "no such credential")
        }
        let reason = "open \(site) and fill “\(login.title)” in your browser"
            + (login.hasOTP && Self.copiesCode ? " and copy its one-time password" : "")
        let session = appState.core.lockCount // before asking, so a lock meanwhile drops it
        let staged: Bool? = await withApproval(to: reason) {
            self.pendingFill = PendingFill(itemID: itemID, url: url, expires: Date().addingTimeInterval(60), lockCount: session)
            return true
        }
        guard staged == true else { return BrowserResponse(id: request.id, error: Self.denied) }
        return BrowserResponse(id: request.id, locked: false)
    }

    private var lastOpened = Date.distantPast

    /// Brings the app forward; while locked, that offers Touch ID as usual. Going
    /// through Launch Services also reopens a closed window.
    private func open(_ request: BrowserRequest) async -> BrowserResponse {
        let isUnlocked = appState.phase == .unlocked
        guard Date().timeIntervalSince(lastOpened) > 1 else { return BrowserResponse(id: request.id, locked: !isUnlocked) }
        lastOpened = Date()
        _ = try? await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: .init())
        // An edit in progress stays on screen.
        guard appState.phase == .unlocked, let store = appState.vaultStore, !store.editorHasChanges else {
            return BrowserResponse(id: request.id, locked: appState.phase != .unlocked)
        }
        if let itemID = request.itemID, store.summaries.contains(where: { $0.id == itemID }) {
            await store.endEditing()
            guard appState.phase == .unlocked else { return BrowserResponse(id: request.id, locked: true) }
            store.searchText = ""
            store.listFilterText = ""
            store.categoryFilter = nil
            store.show(.allItems)
            store.selectedItemID = itemID
            if request.action == "edit", let item = await store.item(id: itemID) { store.beginEditing(item) }
        } else if request.action == "new" {
            store.beginNewItem(category: .login)
        }
        return BrowserResponse(id: request.id, locked: false)
    }
}
