import AppKit
import PasswardsCore

/// Installs Chrome native-messaging host manifests so Chromium browsers can
/// launch this binary in `--browser-host` mode. The sandbox grants write
/// access only to each browser's NativeMessagingHosts directory (see the
/// temporary-exception entitlements).
nonisolated enum BrowserIntegration {
    static let hostName = "com.michael.passwards"
    /// Pinned by the "key" entry in the extension's manifest.json.
    static let extensionID = "pijjbphhjoehicfedodffoboeidfgpcn"

    struct Browser: Identifiable {
        let id: String
        let name: String
        let bundleID: String
        /// NativeMessagingHosts directory, relative to home.
        let hostsPath: String
        /// The name its extension gives when it connects, or nil when the browser
        /// passes itself off as another one.
        var reportedName: String?

        var hostsDirectory: URL {
            // The *real* home, not the sandbox container's — the entitlement
            // exceptions are rooted there. homeDirectoryForCurrentUser would
            // resolve inside ~/Library/Containers/… and never match.
            let home = URL(fileURLWithPath: String(cString: getpwuid(getuid()).pointee.pw_dir))
            return home.appendingPathComponent(hostsPath, isDirectory: true)
        }

        var application: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) }

        var icon: NSImage? { application.map { NSWorkspace.shared.icon(forFile: $0.path) } }

        var manifestURL: URL {
            hostsDirectory.appendingPathComponent("\(BrowserIntegration.hostName).json")
        }
    }

    static let known: [Browser] = [
        Browser(id: "chrome", name: "Google Chrome", bundleID: "com.google.Chrome",
                hostsPath: "Library/Application Support/Google/Chrome/NativeMessagingHosts",
                reportedName: "Google Chrome"),
        // The test versions of Chrome give the same name as Chrome itself.
        Browser(id: "chrome-beta", name: "Chrome Beta", bundleID: "com.google.Chrome.beta",
                hostsPath: "Library/Application Support/Google/Chrome Beta/NativeMessagingHosts"),
        Browser(id: "chrome-dev", name: "Chrome Dev", bundleID: "com.google.Chrome.dev",
                hostsPath: "Library/Application Support/Google/Chrome Dev/NativeMessagingHosts"),
        Browser(id: "chrome-canary", name: "Chrome Canary", bundleID: "com.google.Chrome.canary",
                hostsPath: "Library/Application Support/Google/Chrome Canary/NativeMessagingHosts"),
        Browser(id: "brave", name: "Brave", bundleID: "com.brave.Browser",
                hostsPath: "Library/Application Support/BraveSoftware/Brave-Browser/NativeMessagingHosts",
                reportedName: "Brave"),
        Browser(id: "edge", name: "Microsoft Edge", bundleID: "com.microsoft.edgemac",
                hostsPath: "Library/Application Support/Microsoft Edge/NativeMessagingHosts",
                reportedName: "Microsoft Edge"),
        Browser(id: "arc", name: "Arc", bundleID: "company.thebrowser.Browser",
                hostsPath: "Library/Application Support/Arc/User Data/NativeMessagingHosts"),
        Browser(id: "vivaldi", name: "Vivaldi", bundleID: "com.vivaldi.Vivaldi",
                hostsPath: "Library/Application Support/Vivaldi/NativeMessagingHosts"),
        Browser(id: "chromium", name: "Chromium", bundleID: "org.chromium.Chromium",
                hostsPath: "Library/Application Support/Chromium/NativeMessagingHosts",
                reportedName: "Chromium"),
    ]

    /// Browsers that are installed, or were and left their folder behind.
    static var detected: [Browser] {
        TestMode.isOn ? [] : known.filter { $0.application != nil || FileManager.default.fileExists(atPath: $0.hostsDirectory.path) }
    }

    /// The sandbox lets us make the browser's own folder for helpers, but nothing above it.
    struct NeverOpened: LocalizedError {
        let name: String
        var errorDescription: String? { "\(name) hasn’t been opened on this Mac yet. Open it once, then try again." }
    }

    enum Status {
        case notInstalled
        /// Manifest exists but points at a different binary (e.g. the app moved).
        case stale
        case installed
    }

    static func status(for browser: Browser) -> Status {
        guard let data = try? Data(contentsOf: browser.manifestURL),
              let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .notInstalled
        }
        return manifest["path"] as? String == currentExecutablePath ? .installed : .stale
    }

    /// How far a browser is set up. The helper file alone doesn't mean the extension
    /// is there, or that the two have ever talked.
    enum Connection: Equatable {
        case notInstalled, stale
        /// The helper is in place; nothing is known about the extension.
        case installed
        case notPaired, paired, connected
    }

    /// `pairings` and `connected` come from `BrowserBridgeController`.
    static func connection(for browser: Browser, helper: Status, otherHelpers: [Browser],
                           pairings: [BrowserPairing], connected: Set<String>) -> Connection {
        switch helper {
        case .notInstalled: return .notInstalled
        case .stale: return .stale
        case .installed: break
        }
        // A browser in disguise could be behind any name, so don't guess.
        guard let name = browser.reportedName, otherHelpers.allSatisfy({ $0.reportedName != nil }) else { return .installed }
        let own = pairings.filter { $0.name == name }
        if own.contains(where: { connected.contains($0.id) }) { return .connected }
        return own.isEmpty ? .notPaired : .paired
    }

    private static var currentExecutablePath: String {
        Bundle.main.executableURL!.resolvingSymlinksInPath().path
    }

    static func install(for browser: Browser) throws {
        if TestMode.isOn { return } // these files belong to the real browsers
        let manifest: [String: Any] = [
            "name": hostName,
            "description": "Passwards browser integration",
            "path": currentExecutablePath,
            "type": "stdio",
            "allowed_origins": ["chrome-extension://\(extensionID)/"],
        ]
        let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
        if !FileManager.default.fileExists(atPath: browser.hostsDirectory.path) {
            do {
                try FileManager.default.createDirectory(at: browser.hostsDirectory, withIntermediateDirectories: false)
            } catch CocoaError.fileNoSuchFile {
                throw NeverOpened(name: browser.name)
            }
        }
        try data.write(to: browser.manifestURL)
    }

    static func uninstall(for browser: Browser) throws {
        if TestMode.isOn { return }
        try FileManager.default.removeItem(at: browser.manifestURL)
    }
}
