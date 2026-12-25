import Foundation

/// A browser the user connected, as shown in Settings.
public struct BrowserPairing: Codable, Sendable, Equatable, Identifiable {
    /// Base64 of the extension's public key.
    public let id: String
    /// What the browser called itself, or nil for pairings made before it did.
    /// Only a label: any program could have sent it.
    public var name: String?
    public var pairedAt: Date?
    public var lastUsedAt: Date?
}

/// The approved pairings in the two blobs the app keeps in the Keychain. The
/// secrets keep the format they always had, so an older build still reads them;
/// everything else is in the second blob.
public struct BrowserPairingList: Sendable {
    private var secrets: [String: String]
    private var info: [String: BrowserPairing]

    public init(secrets: Data?, info: Data?) {
        self.secrets = secrets.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        self.info = info.flatMap { try? JSONDecoder().decode([String: BrowserPairing].self, from: $0) } ?? [:]
    }

    public var secretsBlob: Data { get throws { try JSONEncoder().encode(secrets) } }
    public var infoBlob: Data { get throws { try JSONEncoder().encode(info) } }

    /// Newest first; those without a date last.
    public var pairings: [BrowserPairing] {
        secrets.keys.map { info[$0] ?? BrowserPairing(id: $0) }.sorted {
            ($0.pairedAt ?? .distantPast, $0.id) > ($1.pairedAt ?? .distantPast, $1.id)
        }
    }

    public func secret(forExtensionKey key: Data) -> Data? {
        secrets[key.base64EncodedString()].flatMap { Data(base64Encoded: $0) }
    }

    public mutating func add(extensionKey: Data, secret: Data, client: String?, at date: Date = Date()) {
        let id = extensionKey.base64EncodedString()
        secrets[id] = secret.base64EncodedString()
        info[id] = BrowserPairing(id: id, name: client, pairedAt: date, lastUsedAt: date)
    }

    /// Returns whether anything worth saving changed. A day is precise enough for
    /// "last used", and saves a Keychain write per connection.
    public mutating func noteUse(extensionKey: Data, client: String?, at date: Date = Date()) -> Bool {
        let id = extensionKey.base64EncodedString()
        guard secrets[id] != nil else { return false }
        let old = info[id] ?? BrowserPairing(id: id)
        var new = old
        new.name = client ?? old.name
        if old.lastUsedAt.map({ !Calendar.current.isDate($0, inSameDayAs: date) }) ?? true { new.lastUsedAt = date }
        info[id] = new
        return new != old
    }

    public mutating func remove(id: String) {
        secrets[id] = nil
        info[id] = nil
    }
}
