import Foundation

extension ItemLocation {
    /// Sets the address from what was typed or pasted. Coordinates ("52.37, 4.89") and
    /// map links that contain them are read, without contacting anyone.
    public mutating func setAddress(_ text: String) {
        address = text
        let found = Self.coordinates(in: text)
        latitude = found?.latitude
        longitude = found?.longitude
    }

    static func coordinates(in text: String) -> (latitude: Double, longitude: Double)? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let pair = pair(text) { return pair }
        guard let url = URLComponents(string: text), let scheme = url.scheme?.lowercased() else { return nil }
        if scheme == "geo" { return pair(String(url.path.prefix { $0 != ";" })) }
        guard ["http", "https", "maps"].contains(scheme) else { return nil }
        for name in ["ll", "coordinate", "q", "query", "center", "daddr"] {
            if let value = url.queryItems?.first(where: { $0.name == name })?.value, let pair = pair(value) { return pair }
        }
        // …/maps/@52.37,4.89,15z
        if let at = url.path.range(of: "/@") {
            return pair(url.path[at.upperBound...].split(separator: ",").prefix(2).joined(separator: ","))
        }
        return nil
    }

    private static func pair(_ text: String) -> (latitude: Double, longitude: Double)? {
        let parts = text.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2, let latitude = parts[0], let longitude = parts[1],
              abs(latitude) <= 90, abs(longitude) <= 180 else { return nil }
        return (latitude, longitude)
    }
}
