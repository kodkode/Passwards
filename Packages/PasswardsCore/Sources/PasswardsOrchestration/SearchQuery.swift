import Foundation
import PasswardsCore

/// What was typed in the search field: words, "exact phrases", and filters such as
/// `=favorite` or `=vault:"My Work"`. An item has to match all of them.
public struct SearchQuery: Equatable, Sendable {
    public enum Filter: Equatable, Sendable {
        case untagged
        case favorite
        case location
        case tag(String)
        case category(String)
        case vault(String)
    }

    /// The filters that take a value after a colon, and those that don't.
    public static let filterNames = ["=favorite", "=untagged", "=location", "=tag:", "=category:", "=vault:"]

    public private(set) var filters: [Filter] = []
    /// Folded for comparing (see `fold`).
    public private(set) var terms: [String] = []

    public var isEmpty: Bool { filters.isEmpty && terms.isEmpty }

    public init(_ text: String) {
        for token in Self.tokens(text) {
            let raw = token.text
            if token.quoted {
                let phrase = Self.fold(raw)
                if !phrase.isEmpty { terms.append(phrase) }
            } else if let filter = Self.filter(raw) {
                filters.append(filter)
            } else if !Self.isUnfinishedFilter(raw) {
                terms.append(Self.fold(raw))
            }
        }
    }

    /// Case and accents don't matter when searching.
    public static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// A filter as text, quoted so that a name with spaces stays in one piece.
    public static func text(for filter: Filter) -> String {
        func value(_ name: String) -> String { "\"\(name.replacingOccurrences(of: "\"", with: ""))\"" }
        return switch filter {
        case .untagged: "=untagged"
        case .favorite: "=favorite"
        case .location: "=location"
        case .tag(let name): "=tag:" + value(name)
        case .category(let name): "=category:" + value(name)
        case .vault(let name): "=vault:" + value(name)
        }
    }

    // MARK: Suggestions

    public struct Suggestion: Equatable, Sendable, Identifiable {
        /// What the row shows, e.g. "=vault:Work".
        public let title: String
        /// The whole field once the suggestion is taken.
        public let completed: String
        public var id: String { title }
    }

    /// Filters that would complete the word being typed, when it starts with "=".
    public static func suggestions(for text: String, tags: [String], categories: [String], vaults: [String]) -> [Suggestion] {
        guard let last = lastToken(text), last.text.hasPrefix("=") else { return [] }
        let before = String(text[..<last.start])
        let typed = last.text
        for (name, values) in [("=tag:", tags), ("=category:", categories), ("=vault:", vaults)] where fold(typed).hasPrefix(name) {
            let start = fold(String(typed.dropFirst(name.count)))
            var seen: Set<String> = [] // two vaults can have the same name
            return values.filter { fold($0).hasPrefix(start) && fold($0) != start && seen.insert($0).inserted }.prefix(8).map {
                let filter: Filter = name == "=tag:" ? .tag($0) : name == "=category:" ? .category($0) : .vault($0)
                return Suggestion(title: name + $0, completed: before + self.text(for: filter) + " ")
            }
        }
        return filterNames.filter { $0.hasPrefix(fold(typed)) && $0 != fold(typed) }.map {
            Suggestion(title: $0, completed: before + $0 + ($0.hasSuffix(":") ? "" : " "))
        }
    }

    // MARK: Parsing

    private struct Token {
        var text = ""
        var quoted = false
        var start: String.Index
    }

    private static func isQuote(_ character: Character) -> Bool { "\"“”".contains(character) }

    /// Splits at spaces outside quotes. A quote may also follow a filter's colon.
    private static func tokens(_ text: String) -> [Token] {
        var result: [Token] = []
        var current: Token?
        var insideQuotes = false
        for index in text.indices {
            let character = text[index]
            if isQuote(character) {
                if insideQuotes {
                    insideQuotes = false
                } else if current == nil {
                    current = Token(quoted: true, start: index)
                    insideQuotes = true
                    continue
                } else if current?.text.hasPrefix("=") == true, current?.text.last == ":" {
                    insideQuotes = true
                    continue
                } else {
                    current?.text.append(character) // an inch sign, as in 27"
                    continue
                }
                if let token = current { result.append(token) }
                current = nil
            } else if character.isWhitespace, !insideQuotes {
                if let token = current { result.append(token) }
                current = nil
            } else {
                if current == nil { current = Token(start: index) }
                current?.text.append(character)
            }
        }
        if let token = current { result.append(token) }
        return result
    }

    /// The word the cursor is in, assuming it's at the end.
    private static func lastToken(_ text: String) -> Token? {
        guard let end = text.last, !end.isWhitespace, let token = tokens(text).last, !token.quoted else { return nil }
        return token
    }

    private static func filter(_ token: String) -> Filter? {
        let folded = fold(token)
        if folded == "=untagged" { return .untagged }
        if folded == "=favorite" || folded == "=favorites" { return .favorite }
        if folded == "=location" { return .location }
        func value(after name: String) -> String? {
            guard folded.hasPrefix(name), token.count > name.count else { return nil }
            return String(token.dropFirst(name.count))
        }
        if let name = value(after: "=tag:") { return .tag(name) }
        if let name = value(after: "=category:") { return .category(name) }
        if let name = value(after: "=vault:") { return .vault(name) }
        return nil
    }

    /// "=fav" on the way to "=favorite" must not search for the text "=fav".
    private static func isUnfinishedFilter(_ token: String) -> Bool {
        token.hasPrefix("=") && filterNames.contains { $0.hasPrefix(fold(token)) }
    }
}
