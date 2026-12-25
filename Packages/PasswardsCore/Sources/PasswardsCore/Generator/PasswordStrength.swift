import Foundation

/// Local password strength estimation (zxcvbn-style, simplified):
/// charset entropy with penalties for dictionary hits, repeats, sequences,
/// and keyboard runs. Passwords made of words count by word, since that is how
/// they'd be guessed. Used by the generator meter, onboarding, and Watchtower.
public enum PasswordStrength {
    public enum Score: Int, Sendable, Comparable, CaseIterable {
        case terrible = 0
        case weak = 1
        case fair = 2
        case good = 3
        case excellent = 4

        public static func < (lhs: Score, rhs: Score) -> Bool { lhs.rawValue < rhs.rawValue }

        /// The only place the strength words are written; every screen uses these.
        public var label: String {
            switch self {
            case .terrible: "Terrible"
            case .weak: "Weak"
            case .fair: "Fair"
            case .good: "Good"
            case .excellent: "Fantastic"
            }
        }
    }

    /// Top-100k breached password list, lowercased, loaded once.
    static let commonPasswords: Set<String> = {
        guard let url = Bundle.module.url(forResource: "top100k_passwords", withExtension: "txt"),
              let content = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return Set(content.split(separator: "\n").map { $0.lowercased() })
    }()

    public static func entropy(of password: String) -> Double {
        guard !password.isEmpty else { return 0 }
        var charsetSize = 0
        if password.contains(where: { $0.isLowercase }) { charsetSize += 26 }
        if password.contains(where: { $0.isUppercase }) { charsetSize += 26 }
        if password.contains(where: { $0.isNumber }) { charsetSize += 10 }
        if password.contains(where: { !$0.isLetter && !$0.isNumber }) { charsetSize += 25 }
        var bits = Double(password.count) * log2(Double(max(charsetSize, 2)))

        // Penalties
        bits -= repetitionPenalty(password)
        bits -= sequencePenalty(password)
        return max(min(bits, wordEntropy(of: password) ?? .infinity), 0)
    }

    /// Entropy of a password made only of word-list words (or the generator's
    /// shortened words) with digits or symbols around them; nil for anything else.
    static func wordEntropy(of password: String) -> Double? {
        let parts = password.lowercased().split { !$0.isLetter }.map(String.init)
        guard !parts.isEmpty, !Words.full.isEmpty else { return nil }
        let bitsPerPart: Double
        if parts.allSatisfy(Words.full.contains) {
            bitsPerPart = log2(Double(Wordlist.words.count))
        } else if parts.allSatisfy(Words.short.contains) {
            bitsPerPart = Words.shortBits
        } else {
            return nil
        }
        // Words glued together with the same mark throughout add nothing.
        let others = password.filter { !$0.isLetter }
        let symbols = others.contains { !$0.isNumber }
        let perOther = symbols ? (Set(others).count > 1 ? log2(35.0) : 0) : log2(10.0)
        return Double(parts.count) * bitsPerPart + Double(others.count) * perOther
    }

    private enum Words {
        /// A few list entries contain a hyphen, so their halves count too.
        static let full = Set(Wordlist.words.flatMap { $0.split(separator: "-").map(String.init) })
        /// The generator's shortened words: the first 3 or 4 letters.
        private static let shortCounts = Wordlist.words.reduce(into: [String: Int]()) { counts, word in
            for length in 3...4 { counts[String(word.prefix(length)), default: 0] += 1 }
        }
        static let short = Set(shortCounts.keys)
        /// Shannon entropy of picking one, since some beginnings are common.
        static let shortBits: Double = {
            let total = Double(shortCounts.values.reduce(0, +))
            return shortCounts.values.reduce(0) { $0 - Double($1) / total * log2(Double($1) / total) }
        }()
    }

    public static func score(_ password: String) -> Score {
        guard !password.isEmpty else { return .terrible }
        let lower = password.lowercased()
        if commonPasswords.contains(lower) { return .terrible }
        // Common password with trivial decoration (suffix digits / leading cap)
        let stripped = lower.trimmingCharacters(in: .decimalDigits)
        if stripped.count >= 4 && commonPasswords.contains(stripped) { return .weak }

        switch entropy(of: password) {
        case ..<28: return .terrible
        case ..<40: return .weak
        case ..<60: return .fair
        case ..<80: return .good
        default: return .excellent
        }
    }

    private static func repetitionPenalty(_ password: String) -> Double {
        var penalty = 0.0
        var previous: Character?
        var runLength = 1
        for char in password {
            if char == previous {
                runLength += 1
                if runLength > 2 { penalty += 4 }
            } else {
                runLength = 1
            }
            previous = char
        }
        // Distinct-character collapse: "abcabcabc" style
        let distinct = Set(password).count
        if distinct < password.count / 2 {
            penalty += Double(password.count - distinct * 2) * 2
        }
        return penalty
    }

    private static let sequences = [
        "abcdefghijklmnopqrstuvwxyz",
        "qwertyuiop", "asdfghjkl", "zxcvbnm",
        "0123456789",
    ]

    private static func sequencePenalty(_ password: String) -> Double {
        let lower = password.lowercased()
        var penalty = 0.0
        for seq in sequences {
            for length in stride(from: min(lower.count, 8), through: 3, by: -1) {
                for start in seq.indices.dropLast(length - 1) {
                    let end = seq.index(start, offsetBy: length)
                    let chunk = String(seq[start..<end])
                    if lower.contains(chunk) || lower.contains(String(chunk.reversed())) {
                        penalty += Double(length) * 3
                    }
                }
                if penalty > 0 { break }
            }
        }
        return penalty
    }
}
