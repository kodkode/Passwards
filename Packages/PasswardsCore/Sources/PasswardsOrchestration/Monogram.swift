import Foundation

/// The one or two letters that stand in for a missing website icon, and a number to
/// pick a color with that is the same every time.
public struct Monogram: Equatable, Sendable {
    public let letters: String
    public let number: Int

    /// For a website without a title. Its ending says nothing: example.com is E, not EC.
    public init?(domain: String) {
        self.init(String(domain.prefix { $0 != "." }))
    }

    /// The initials of the first two words. nil if there is no letter or digit.
    public init?(_ title: String) {
        let words = title.split { !$0.isLetter && !$0.isNumber }
        guard let first = words.first?.first else { return nil }
        // "Router 2" is better off as R than as R2.
        let second = words.dropFirst().first?.first.flatMap { $0.isLetter && first.isLetter ? $0 : nil }
        letters = String([first] + [second].compactMap(\.self)).uppercased()
        // Not hashValue, which differs at every launch.
        number = title.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
    }
}
