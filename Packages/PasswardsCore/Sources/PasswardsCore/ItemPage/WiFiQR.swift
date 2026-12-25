import Foundation

/// The text of a QR code that phones read as "join this Wi-Fi network".
public struct WiFiQR: Equatable, Sendable {
    public var network: String
    public var password: String
    /// As written in the item, e.g. "WPA2 Personal". Empty is fine.
    public var security: String

    public init(network: String, password: String, security: String = "") {
        self.network = network
        self.password = password
        self.security = security
    }

    /// From a Wireless Router item that has a network name. The fields are known by
    /// their label, since nothing else tells them apart.
    public init?(_ item: VaultItem) {
        guard item.overview.category == .wirelessRouter else { return nil }
        let fields = item.details.sections.flatMap(\.fields).filter { !$0.value.isEmpty }
        func value(_ labels: [String]) -> String? {
            for label in labels {
                if let field = fields.first(where: { $0.label.trimmingCharacters(in: .whitespaces).lowercased() == label }) { return field.value }
            }
            return nil
        }
        guard let network = value(["network name", "ssid", "wi-fi name", "wifi name"]) else { return nil }
        self.init(network: network,
                  password: value(["wireless network password", "network password", "wi-fi password", "wifi password"]) ?? "",
                  security: value(["wireless security", "security"]) ?? "")
    }

    public var text: String {
        guard !password.isEmpty else { return "WIFI:T:nopass;S:\(Self.escaped(network));;" }
        // Phones use "WPA" for every WPA version.
        let type = security.localizedCaseInsensitiveContains("wep") ? "WEP" : "WPA"
        return "WIFI:T:\(type);S:\(Self.escaped(network));P:\(Self.escaped(password));;"
    }

    private static func escaped(_ text: String) -> String {
        text.reduce(into: "") { result, character in
            if "\\;,:\"".contains(character) { result.append("\\") }
            result.append(character)
        }
    }
}
