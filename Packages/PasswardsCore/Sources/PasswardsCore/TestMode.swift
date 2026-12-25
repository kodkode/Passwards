import Foundation

/// The separate "Passwards Test" app (`scripts/build-test-app.sh`), used to try
/// every feature with a made-up account. Its own bundle ID gives it its own
/// sandbox container, so its vault and settings can't be the real ones. On top of
/// that, the shared system services (Keychain, sockets, clipboard, Touch ID) are
/// swapped for private stand-ins wherever `isOn` is checked.
///
/// The bundle ID is the only switch: no argument or setting can turn this on in
/// the real app, and Release builds don't contain it.
public enum TestMode {
    public static let bundleIdentifier = "com.michael.passwards.uitest"

    public static let isOn: Bool = {
        #if DEBUG && os(macOS)
        guard Bundle.main.bundleIdentifier == bundleIdentifier else { return false }
        // Without the sandbox, "Application Support" would be the real one.
        precondition(NSHomeDirectory().contains("/Library/Containers/\(bundleIdentifier)/"),
                     "Passwards Test must run sandboxed")
        return true
        #else
        return false
        #endif
    }()

    /// Private location for a socket that normally lives in the App Group.
    static func socketPath(_ name: String) -> String? {
        isOn ? NSHomeDirectory() + "/tmp/" + name : nil
    }
}

/// Stands in for the Keychain in `TestMode`: a plain dictionary in the test app's
/// own defaults. Holds made-up secrets only.
enum TestKeychain {
    private static func key(_ service: String, _ account: String) -> String { "testKeychain|\(service)|\(account)" }

    static func save(_ data: Data, service: String, account: String) {
        UserDefaults.standard.set(data, forKey: key(service, account))
    }
    static func load(service: String, account: String) -> Data? {
        UserDefaults.standard.data(forKey: key(service, account))
    }
    static func deleteAll(service: String) {
        for name in UserDefaults.standard.dictionaryRepresentation().keys where name.hasPrefix(key(service, "")) {
            UserDefaults.standard.removeObject(forKey: name)
        }
    }

    static func delete(service: String, account: String) {
        UserDefaults.standard.removeObject(forKey: key(service, account))
    }
}
