import SwiftUI
import PasswardsCore

/// Settings: how far each browser is set up, and the paired extensions with a way
/// to cut one off. Works while the vault is locked; it shows nothing from it.
struct PairedBrowsersView: View {
    let appState: AppState

    @State private var snapshot = Snapshot()
    @State private var revoking: BrowserPairing?
    @State private var error: String?

    struct Snapshot: Equatable {
        struct Row: Equatable, Identifiable {
            let id: String
            let name: String
            let connection: BrowserIntegration.Connection
        }
        var rows: [Row] = []
        var pairings: [BrowserPairing] = []
        var connected: Set<String> = []
    }

    var body: some View {
        PairedBrowsersContent(
            snapshot: snapshot, error: error,
            install: install, remove: remove, revoke: { revoking = $0 })
        .task {
            while !Task.isCancelled {
                await reload()
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .confirmationDialog(
            "Disconnect “\(revoking.map(PairedBrowsersContent.name) ?? "")”?",
            isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }),
            presenting: revoking
        ) { pairing in
            Button("Disconnect", role: .destructive) { revoke(pairing) }
        } message: { _ in
            Text("Its extension stops working right away. To use it again, pair it with a new code.")
        }
    }

    private func reload() async {
        let bridge = appState.browserBridge
        let pairings = bridge?.pairedBrowsers ?? []
        let connected = await bridge?.connectedPairingIDs() ?? []
        let browsers = BrowserIntegration.detected.map { ($0, BrowserIntegration.status(for: $0)) }
        snapshot = Snapshot(
            rows: browsers.map { browser, helper in
                Snapshot.Row(id: browser.id, name: browser.name, connection: BrowserIntegration.connection(
                    for: browser, helper: helper,
                    otherHelpers: browsers.filter { $0.1 == .installed && $0.0.id != browser.id }.map(\.0),
                    pairings: pairings, connected: connected))
            },
            pairings: pairings, connected: connected)
    }

    private func install(_ id: String) {
        guard let browser = BrowserIntegration.known.first(where: { $0.id == id }) else { return }
        do {
            try BrowserIntegration.install(for: browser)
            error = nil
        } catch {
            self.error = "Couldn’t set up \(browser.name): \(error.localizedDescription)"
        }
        Task { await reload() }
    }

    private func remove(_ id: String) {
        guard let browser = BrowserIntegration.known.first(where: { $0.id == id }) else { return }
        do {
            try BrowserIntegration.uninstall(for: browser)
            error = nil
        } catch {
            self.error = "Couldn’t remove the helper for \(browser.name): \(error.localizedDescription)"
        }
        Task { await reload() }
    }

    private func revoke(_ pairing: BrowserPairing) {
        Task {
            do {
                try await appState.browserBridge?.revoke(pairing)
                error = nil
            } catch {
                self.error = "Couldn’t remove \(PairedBrowsersContent.name(pairing)) from the Keychain. Try again."
            }
            await reload()
        }
    }
}

/// The drawing part, apart from the bridge so it can be shown with made-up data.
struct PairedBrowsersContent: View {
    let snapshot: PairedBrowsersView.Snapshot
    let error: String?
    let install: (String) -> Void
    let remove: (String) -> Void
    let revoke: (BrowserPairing) -> Void

    static func name(_ pairing: BrowserPairing) -> String { pairing.name ?? "Unnamed browser" }

    var body: some View {
        SettingsSection("Browsers on this Mac") {
            card(snapshot.rows, empty: "No supported browser was found. Chrome (Beta, Dev and Canary too), Brave, Edge, Arc, Vivaldi and Chromium work.") { row in
                browserRow(row)
            }
            if let error { SettingsProblem(error) }
        }
        SettingsSection("Connected extensions") {
            card(snapshot.pairings, empty: "None yet. The steps below show how.") { pairing in
                pairingRow(pairing)
            }
            SettingsNote("Names come from the browsers themselves. Disconnect any you don’t recognize.")
        }
    }

    private func card<Row: Identifiable>(_ rows: [Row], empty: String, @ViewBuilder content: @escaping (Row) -> some View) -> some View {
        VStack(spacing: 0) {
            if rows.isEmpty {
                SettingsNote(empty)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            ForEach(rows) { row in
                if row.id != rows.first?.id { Theme.fieldCardBorder.frame(height: 1) }
                content(row).padding(.horizontal, 12).padding(.vertical, 9)
            }
        }
        .buttonStyle(FlatButtonStyle())
        .font(.system(size: 13))
        .transferCard()
    }

    private func browserRow(_ row: PairedBrowsersView.Snapshot.Row) -> some View {
        HStack(spacing: 10) {
            if let icon = BrowserIntegration.known.first(where: { $0.id == row.id })?.icon { Image(nsImage: icon).resizable().frame(width: 28, height: 28).accessibilityHidden(true) }
            dot(row.connection == .connected ? .green : row.connection == .stale ? .orange : nil)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name)
                SettingsNote(status(row.connection))
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            switch row.connection {
            case .notInstalled:
                Button("Install…") { install(row.id) }.accessibilityLabel("Install the helper for \(row.name)")
            case .stale:
                Button("Repair…") { install(row.id) }.accessibilityLabel("Repair the helper for \(row.name)")
            default:
                Button("Remove") { remove(row.id) }
                    .accessibilityLabel("Remove the helper for \(row.name)")
                    .help("Removes the helper file, so this browser can’t reach Passwards")
            }
        }
    }

    private func status(_ connection: BrowserIntegration.Connection) -> String {
        switch connection {
        case .notInstalled: "Not set up"
        case .stale: "The helper points to another copy of Passwards"
        case .installed: "Helper installed. See below whether its extension is paired."
        case .notPaired: "Helper installed. Extension not paired yet."
        case .paired: "Extension paired, not connected right now"
        case .connected: "Connected now"
        }
    }

    private func pairingRow(_ pairing: BrowserPairing) -> some View {
        let isConnected = snapshot.connected.contains(pairing.id)
        return HStack(spacing: 10) {
            dot(isConnected ? .green : nil)
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.name(pairing))
                SettingsNote(details(pairing, isConnected: isConnected))
            }
            .accessibilityElement(children: .combine)
            Spacer()
            Button("Disconnect…") { revoke(pairing) }
                .accessibilityLabel("Disconnect \(Self.name(pairing))")
        }
    }

    private func details(_ pairing: BrowserPairing, isConnected: Bool) -> String {
        var parts: [String] = []
        if isConnected {
            parts.append("Connected now")
        } else if let used = pairing.lastUsedAt {
            parts.append("Last used \(used.formatted(date: .abbreviated, time: .omitted))")
        }
        if let paired = pairing.pairedAt {
            parts.append("Paired \(paired.formatted(date: .abbreviated, time: .omitted))")
        }
        return parts.isEmpty ? "Paired before Passwards kept dates" : parts.joined(separator: " · ")
    }

    /// The text beside it says the same, for VoiceOver and color blindness.
    private func dot(_ color: Color?) -> some View {
        Circle()
            .fill(color ?? Color.secondary.opacity(0.35))
            .frame(width: 8, height: 8)
            .accessibilityHidden(true)
    }
}
