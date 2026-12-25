import Foundation

/// The readable parts of a JSON Web Token. The signature is NOT checked.
public struct DecodedJWT: Equatable, Sendable {
    /// Indented JSON, with keys and numbers exactly as in the token.
    public let header: String
    public let payload: String
    public let issuedAt: Date?
    public let expiresAt: Date?

    /// nil when the text isn't a token.
    public init?(_ text: String) {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, let (header, headerValues) = Self.json(parts[0]), headerValues["alg"] is String,
              let (payload, claims) = Self.json(parts[1]) else { return nil }
        self.header = header
        self.payload = payload
        issuedAt = Self.date(claims["iat"])
        expiresAt = Self.date(claims["exp"])
    }

    private static func date(_ value: Any?) -> Date? {
        // A year past 9999 is nonsense, and more than a date can show.
        guard let seconds = (value as? NSNumber)?.doubleValue, (0..<253_402_300_800).contains(seconds) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    private static func json(_ part: Substring) -> (text: String, values: [String: Any])? {
        var base64 = part.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let data = Data(base64Encoded: base64),
              let values = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = String(data: data, encoding: .utf8) else { return nil }
        return (indented(text), values)
    }

    /// Lays out JSON that is known to be valid. (`JSONSerialization` would sort the
    /// keys and rewrite the numbers.)
    private static func indented(_ json: String) -> String {
        var result = "", depth = 0, inString = false, escaped = false
        var emptySoFar = false // just after an opening bracket
        func newLine() { result += "\n" + String(repeating: "  ", count: min(depth, 40)) }
        for character in json.unicodeScalars {
            if inString {
                result.unicodeScalars.append(character)
                if escaped { escaped = false } else if character == "\\" { escaped = true } else if character == "\"" { inString = false }
                continue
            }
            switch character {
            case " ", "\t", "\n", "\r": continue
            case "}", "]":
                depth -= 1
                if !emptySoFar { newLine() }
                emptySoFar = false
                result.unicodeScalars.append(character)
                continue
            default: break
            }
            if emptySoFar { newLine() }
            emptySoFar = false
            result.unicodeScalars.append(character)
            switch character {
            case "\"": inString = true
            case "{", "[": depth += 1; emptySoFar = true
            case ",": newLine()
            case ":": result += " "
            default: break
            }
        }
        return result
    }
}
