import AppKit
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
    }
    private var pendingFill: PendingFill?

    init(appState: AppState) {
        self.appState = appState
    }

    /// Stage an Open & Fill for `urlString`, then open it in the browser.
    /// One-shot and short-lived: only a page on the same site (and never http
    /// when we opened https) loaded within the next minute receives the credentials.
    func openAndFill(itemID: String, urlString: String) {
        let candidate = urlString.hasPrefix("http") ? urlString : "https://\(urlString)"
        guard let url = URL(string: candidate),
              SiteMatcher.matches(saved: candidate, page: candidate) else { return }
        pendingFill = PendingFill(itemID: itemID, url: candidate, expires: Date().addingTimeInterval(60))
        NSWorkspace.shared.open(url)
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

    private func loadPairings() -> [String: String] {
        guard let blob = KeychainStore.loadBlob(service: Self.pairingService, account: "all"),
              let dict = try? JSONDecoder().decode([String: String].self, from: blob) else { return [:] }
        return dict
    }

    func pairingSecret(forExtensionKey key: Data) async -> Data? {
        loadPairings()[key.base64EncodedString()].flatMap { Data(base64Encoded: $0) }
    }

    func savePairing(extensionKey: Data, secret: Data) async {
        var pairings = loadPairings()
        pairings[extensionKey.base64EncodedString()] = secret.base64EncodedString()
        if let blob = try? JSONEncoder().encode(pairings) {
            try? KeychainStore.saveBlob(blob, service: Self.pairingService, account: "all")
        }
    }

    // MARK: BrowserBridgeDelegate

    func approveBrowserPairing(verificationCode: String) async -> Bool {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Connect Browser Extension?"
        alert.informativeText = """
        A browser extension is asking to connect to Passwards.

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
        return alert.runModal() == .alertFirstButtonReturn
    }

    func handleBrowserRequest(_ request: BrowserRequest) async -> BrowserResponse {
        guard appState.phase == .unlocked, let store = appState.vaultStore else {
            return BrowserResponse(id: request.id, locked: true)
        }
        switch request.method {
        case .status:
            return BrowserResponse(id: request.id, locked: false)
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
        }
    }

    private func servePendingFill(_ request: BrowserRequest, store: VaultStore) async -> BrowserResponse {
        guard let pending = pendingFill, Date() < pending.expires,
              let url = request.url,
              SiteMatcher.matches(saved: pending.url, page: url) else {
            return BrowserResponse(id: request.id) // nothing staged for this page
        }
        pendingFill = nil // one-shot
        guard let item = await store.item(id: pending.itemID) else {
            return BrowserResponse(id: request.id)
        }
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

    private func allLoginSummaries(in store: VaultStore) -> [ItemSummary] {
        store.summaries.filter {
            $0.trashedAt == nil && !$0.overview.isArchived && $0.overview.category == .login
        }
    }

    private func loginSummaries(matching url: String?, in store: VaultStore) -> [ItemSummary] {
        guard let url else { return [] }
        return allLoginSummaries(in: store).filter { summary in
            summary.overview.urls.contains { SiteMatcher.matches(saved: $0, page: url) }
        }
    }

    /// No URL = the extension popup (user-driven, may list everything).
    /// With a URL = a page-bound request, restricted to that page's domain.
    private func query(_ request: BrowserRequest, store: VaultStore) -> BrowserResponse {
        let summaries = request.url == nil
            ? allLoginSummaries(in: store).sorted { $0.overview.title.localizedCaseInsensitiveCompare($1.overview.title) == .orderedAscending }
            : loginSummaries(matching: request.url, in: store)
        let matches = summaries.map {
            BrowserResponse.Match(itemID: $0.id, title: $0.overview.title, username: $0.overview.subtitle)
        }
        return BrowserResponse(id: request.id, matches: matches)
    }

    private func fill(_ request: BrowserRequest, store: VaultStore) async -> BrowserResponse {
        // Always page-bound: the page URL must actually match the item, so a
        // hostile page can't ask for another site's credentials by ID.
        let allowed = loginSummaries(matching: request.url, in: store).contains { $0.id == request.itemID }
        guard allowed, let itemID = request.itemID, let title = store.summaries.first(where: { $0.id == itemID })?.overview.title,
              let site = request.url.flatMap({ URL(string: $0)?.host() }) else {
            return BrowserResponse(id: request.id, error: "no such credential")
        }
        guard let item = await withApproval(to: "fill “\(title)” on \(site) in your browser", { await store.item(id: itemID) }) else {
            return BrowserResponse(id: request.id, error: Self.denied)
        }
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
              let title = allLoginSummaries(in: store).first(where: { $0.id == itemID })?.overview.title else {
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

    private var recentChecks: [Date] = []

    /// Tells the "save this login?" banner whether there is anything to save,
    /// without handing out the saved password. Limited, or it could be used to
    /// guess that password.
    private func check(_ request: BrowserRequest, store: VaultStore) async -> BrowserResponse {
        guard let url = request.url, let username = request.username, let password = request.password else {
            return BrowserResponse(id: request.id, error: "missing fields")
        }
        recentChecks.removeAll { Date().timeIntervalSince($0) > 60 }
        guard recentChecks.count < 10 else {
            return BrowserResponse(id: request.id, error: "too many requests")
        }
        recentChecks.append(Date())
        guard let existing = loginSummaries(matching: url, in: store).first(where: { $0.overview.subtitle == username }) else {
            return BrowserResponse(id: request.id, matches: [])
        }
        guard let item = await store.item(id: existing.id) else {
            return BrowserResponse(id: request.id, error: "couldn't read item")
        }
        let match = BrowserResponse.Match(itemID: existing.id, title: existing.overview.title, username: username)
        return BrowserResponse(
            id: request.id, matches: [match],
            unchanged: item.details.firstField(withPurpose: .password)?.value == password)
    }

    private func save(_ request: BrowserRequest, store: VaultStore) async -> BrowserResponse {
        guard let url = request.url, let username = request.username, let password = request.password else {
            return BrowserResponse(id: request.id, error: "missing fields")
        }
        // Same site + same username → update the password (history kept by save).
        if let existing = loginSummaries(matching: url, in: store).first(where: { $0.overview.subtitle == username }),
           var item = await store.item(id: existing.id) {
            let previous = item
            if let index = item.details.indexOfFirstField(withPurpose: .password) {
                item.details.sections[index.section].fields[index.field].value = password
            }
            guard await store.save(item, previous: previous) else {
                return BrowserResponse(id: request.id, error: "save failed")
            }
            return BrowserResponse(id: request.id, savedItemID: item.id)
        }

        var item = store.newItem(category: .login)
        let domain = WatchtowerAuditor.registrableDomain(url)
        item.overview.title = request.title?.isEmpty == false ? request.title! : (domain ?? url)
        for (s, section) in item.details.sections.enumerated() {
            for (f, field) in section.fields.enumerated() {
                switch field.purpose {
                case .username: item.details.sections[s].fields[f].value = username
                case .password: item.details.sections[s].fields[f].value = password
                default:
                    if field.kind == .url { item.details.sections[s].fields[f].value = url }
                }
            }
        }
        guard await store.create(item) else {
            return BrowserResponse(id: request.id, error: "save failed")
        }
        return BrowserResponse(id: request.id, savedItemID: item.id)
    }
}

extension ItemDetails {
    /// Section/field index of the first field with the given purpose.
    func indexOfFirstField(withPurpose purpose: FieldPurpose) -> (section: Int, field: Int)? {
        for (s, section) in sections.enumerated() {
            for (f, field) in section.fields.enumerated() where field.purpose == purpose {
                return (s, f)
            }
        }
        return nil
    }
}
