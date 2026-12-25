import Foundation
import PasswardsCore

extension SecretKey {
    /// The first Secret Key somewhere in `text`, such as the words of an Emergency Kit
    /// or a setup code. Line breaks and spaces inside it don't matter.
    public init?(foundIn text: String) {
        let pattern = "(?<![A-Za-z0-9])A3(?:[\\s\\-\u{2010}-\u{2015}]*[2-9A-HJKMNP-TV-Z]){32}(?![A-Za-z0-9])"
        guard let match = text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else { return nil }
        self.init(parsing: String(text[match]))
    }
}
