import Foundation
import CryptoKit

/// RFC 6238 TOTP on top of CryptoKit HMAC.
public struct TOTPGenerator: Sendable, Equatable {
    public enum Algorithm: String, Sendable, Equatable {
        case sha1 = "SHA1"
        case sha256 = "SHA256"
        case sha512 = "SHA512"
    }

    public let secret: Data
    public let digits: Int
    public let period: Int
    public let algorithm: Algorithm
    /// Steam Guard: the same calculation, written with five letters and digits.
    public let isSteam: Bool

    public init(steamSecret secret: Data) {
        self.secret = secret
        (digits, period, algorithm, isSteam) = (5, 30, .sha1, true)
    }

    public init(secret: Data, digits: Int = 6, period: Int = 30, algorithm: Algorithm = .sha1) {
        isSteam = false
        self.secret = secret
        // Clamp to 4...9. 10^10 overflows the UInt32 used in `hotp` (the old
        // ceiling of 10 trapped at code-generation time on any otpauth URI with
        // digits=10); 10^9 < UInt32.max is the largest safe value, and dynamic
        // truncation only yields 31 bits anyway so >9 digits is meaningless.
        self.digits = max(min(digits, 9), 4)
        self.period = max(period, 1)
        self.algorithm = algorithm
    }

    /// Builds a generator from an otpauth:// URI, steam://<Base32 secret> or a bare
    /// Base32 secret.
    public init?(userInput: String) {
        let trimmed = userInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("otpauth://") {
            guard let parsed = OTPAuthURI.parse(trimmed) else { return nil }
            self = parsed.generator
        } else if trimmed.lowercased().hasPrefix("steam://") {
            guard let secret = Base32.decode(trimmed.dropFirst(8).trimmingCharacters(in: ["/"])) else { return nil }
            self.init(steamSecret: secret)
        } else {
            guard let secret = Base32.decode(trimmed) else { return nil }
            self.init(secret: secret)
        }
    }

    public func code(at date: Date = Date()) -> String {
        let counter = UInt64(floor(date.timeIntervalSince1970 / Double(period)))
        return hotp(counter: counter)
    }

    /// Seconds until the current code rolls over.
    public func secondsRemaining(at date: Date = Date()) -> Int {
        let interval = Int(date.timeIntervalSince1970)
        return period - (interval % period)
    }

    func hotp(counter: UInt64) -> String {
        var bigEndian = counter.bigEndian
        let message = Data(bytes: &bigEndian, count: 8)
        let key = SymmetricKey(data: secret)
        let mac: Data
        switch algorithm {
        case .sha1: mac = Data(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: key))
        case .sha256: mac = Data(HMAC<SHA256>.authenticationCode(for: message, using: key))
        case .sha512: mac = Data(HMAC<SHA512>.authenticationCode(for: message, using: key))
        }
        let offset = Int(mac[mac.count - 1] & 0x0F)
        let truncated = (UInt32(mac[offset] & 0x7F) << 24)
            | (UInt32(mac[offset + 1]) << 16)
            | (UInt32(mac[offset + 2]) << 8)
            | UInt32(mac[offset + 3])
        if isSteam {
            let alphabet = Array("23456789BCDFGHJKMNPQRTVWXY")
            var (rest, code) = (Int(truncated), "")
            for _ in 0..<digits {
                code.append(alphabet[rest % alphabet.count])
                rest /= alphabet.count
            }
            return code
        }
        // Integer power, not `UInt32(pow(10, Double(digits)))`: exact, and with
        // digits clamped to 4...9 the result is ≤ 10^9 < UInt32.max so it can
        // never overflow/trap.
        var modulo: UInt32 = 1
        for _ in 0..<digits { modulo *= 10 }
        return String(format: "%0\(digits)d", truncated % modulo)
    }
}

/// otpauth://totp/Label?secret=...&issuer=...&digits=6&period=30&algorithm=SHA1
public enum OTPAuthURI {
    public struct Parsed: Sendable {
        public let generator: TOTPGenerator
        public let label: String
        public let issuer: String?
    }

    public static func parse(_ uri: String) -> Parsed? {
        guard let components = URLComponents(string: uri),
              components.scheme?.lowercased() == "otpauth",
              components.host?.lowercased() == "totp" else { return nil }
        let queryItems = components.queryItems ?? []
        func query(_ name: String) -> String? {
            queryItems.first { $0.name.lowercased() == name }?.value
        }
        guard let secretParam = query("secret"), let secret = Base32.decode(secretParam) else { return nil }
        let label = String(components.path.dropFirst().removingPercentEncoding ?? "")
        let issuer = query("issuer")
        let names = [issuer ?? "", String(label.prefix { $0 != ":" }), query("encoder") ?? ""]
        if names.contains(where: { $0.trimmingCharacters(in: .whitespaces).lowercased() == "steam" }) {
            return Parsed(generator: TOTPGenerator(steamSecret: secret), label: label, issuer: issuer)
        }
        let algorithm = TOTPGenerator.Algorithm(rawValue: (query("algorithm") ?? "SHA1").uppercased()) ?? .sha1
        let generator = TOTPGenerator(
            secret: secret,
            digits: Int(query("digits") ?? "") ?? 6,
            period: Int(query("period") ?? "") ?? 30,
            algorithm: algorithm
        )
        return Parsed(generator: generator, label: label, issuer: issuer)
    }
}

/// RFC 4648 Base32 decoding (tolerant: case-insensitive, ignores spaces/padding).
public enum Base32 {
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
    private static let lookup: [Character: UInt8] = {
        var map: [Character: UInt8] = [:]
        for (index, char) in alphabet.enumerated() {
            map[char] = UInt8(index)
            map[Character(char.lowercased())] = UInt8(index)
        }
        return map
    }()

    public static func decode(_ string: String) -> Data? {
        let cleaned = string.filter { $0 != "=" && $0 != " " && $0 != "-" }
        guard !cleaned.isEmpty else { return nil }
        var bits = 0
        var buffer: UInt32 = 0
        var output = Data()
        for char in cleaned {
            guard let value = lookup[char] else { return nil }
            buffer = (buffer << 5) | UInt32(value)
            bits += 5
            if bits >= 8 {
                bits -= 8
                output.append(UInt8((buffer >> UInt32(bits)) & 0xFF))
            }
        }
        return output
    }
}
