import Foundation

/// The in-app Help, parsed from the bundled `PasswardsHelp.md`: a small Markdown
/// subset. Articles are split on `#` headings and grouped by `<!-- GROUP: name -->`
/// comments. Inline styling is left to `AttributedString`.
public struct HelpLibrary: Sendable {
    public enum Block: Equatable, Sendable {
        case heading(level: Int, text: AttributedString)
        case paragraph(AttributedString)
        case bullet(AttributedString)
        case numbered(number: Int, text: AttributedString)
        case code(String)
        case callout(AttributedString)
        case divider
        case table(headers: [AttributedString], rows: [[AttributedString]])
    }

    public struct Item: Identifiable, Sendable {
        /// Its position in the article.
        public let id: Int
        /// Part of the list item above it.
        public let isIndented: Bool
        public let block: Block
    }

    public struct Article: Identifiable, Sendable {
        /// The title as a link target, unique within the library.
        public let id: String
        public let title: String
        public let items: [Item]
        /// Everything in it as plain text, for searching.
        public let text: String
    }

    public struct Group: Identifiable, Sendable {
        public let name: String
        public internal(set) var articles: [Article]
        public var id: String { name }
    }

    public private(set) var groups: [Group] = []

    public var articles: [Article] { groups.flatMap(\.articles) }

    public func article(_ id: String?) -> Article? { articles.first { $0.id == id } }

    // MARK: Search

    public struct Hit: Identifiable, Sendable {
        public let article: Article
        /// The words around the first match, or the start of the article.
        public let snippet: String
        public var id: String { article.id }
    }

    /// Articles holding every word of `query`, matching titles first.
    public func search(_ query: String) -> [Hit] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        let hits = articles.filter { article in
            words.allSatisfy { article.title.localizedStandardContains($0) || article.text.localizedStandardContains($0) }
        }
        let isTitleHit = { (article: Article) in words.allSatisfy(article.title.localizedStandardContains) }
        return (hits.filter(isTitleHit) + hits.filter { !isTitleHit($0) }).map { article in
            Hit(article: article, snippet: Self.snippet(of: article.text, around: [words.joined(separator: " ")] + words))
        }
    }

    private static func snippet(of text: String, around words: [String]) -> String {
        guard let match = words.lazy.compactMap({ text.localizedStandardRange(of: $0) }).first else {
            return text.count > 90 ? text.prefix(90) + "…" : text
        }
        var start = text.index(match.lowerBound, offsetBy: -30, limitedBy: text.startIndex) ?? text.startIndex
        // Start on a whole word.
        if start > text.startIndex, let space = text[start..<match.lowerBound].firstIndex(of: " ") { start = text.index(after: space) }
        let end = text.index(match.upperBound, offsetBy: 60, limitedBy: text.endIndex) ?? text.endIndex
        return (start > text.startIndex ? "…" : "") + text[start..<end] + (end < text.endIndex ? "…" : "")
    }

    /// Where a link within the file leads: an article, or a heading in one.
    public func target(ofLink fragment: String) -> (article: String, item: Int?)? {
        if article(fragment) != nil { return (fragment, nil) }
        for article in articles {
            for item in article.items {
                if case .heading(_, let text) = item.block, Self.slug(String(text.characters)) == fragment { return (article.id, item.id) }
            }
        }
        return nil
    }

    // MARK: Parsing

    public init(markdown: String) {
        var group = "Help"
        var title: String?
        var body: [String] = []
        var usedIDs = Set<String>()

        func finishArticle() {
            defer { title = nil; body = [] }
            guard let title else { return }
            var id = Self.slug(title)
            var number = 2
            while !usedIDs.insert(id).inserted { id = "\(Self.slug(title))-\(number)"; number += 1 }
            let items = Self.parse(body)
            let article = Article(id: id, title: title, items: items, text: items.map { Self.plainText($0.block) }.joined(separator: " "))
            if let index = groups.firstIndex(where: { $0.name == group }) {
                groups[index].articles.append(article)
            } else {
                groups.append(Group(name: group, articles: [article]))
            }
        }

        var isInCode = false
        for raw in markdown.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") { isInCode.toggle() }
            if !isInCode, let marker = Self.groupMarker(line) {
                finishArticle()
                group = marker
            } else if !isInCode, line.hasPrefix("# ") { // in code it's a shell comment
                finishArticle()
                title = String(line.dropFirst(2))
            } else {
                body.append(raw)
            }
        }
        finishArticle()
    }

    static func parse(_ lines: [String]) -> [Item] {
        var items: [Item] = []
        var paragraph: [String] = []
        var callout: [String] = []
        var paragraphIsIndented = false

        func add(_ block: Block, indented: Bool = false) {
            items.append(Item(id: items.count, isIndented: indented, block: block))
        }
        func flush() {
            if !paragraph.isEmpty { add(.paragraph(inline(paragraph.joined(separator: " "))), indented: paragraphIsIndented) }
            if !callout.isEmpty { add(.callout(inline(callout.joined(separator: " ")))) }
            paragraph = []
            callout = []
        }

        var index = 0
        while index < lines.count {
            let raw = lines[index]
            let line = raw.trimmingCharacters(in: .whitespaces)
            let indent = raw.prefix { $0 == " " }.count
            index += 1

            if line.hasPrefix(">") {
                if !paragraph.isEmpty { flush() }
                callout.append(line.dropFirst().trimmingCharacters(in: .whitespaces))
                continue
            }
            if !callout.isEmpty { flush() }

            if line.isEmpty {
                flush()
            } else if line.hasPrefix("```") {
                flush()
                var code: [String] = []
                while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    // The fence's own indentation isn't part of the code.
                    code.append(String(lines[index].dropFirst(min(indent, lines[index].prefix { $0 == " " }.count))))
                    index += 1
                }
                index += 1
                add(.code(code.joined(separator: "\n")), indented: indent >= 2)
            } else if line == "---" || line == "***" {
                flush()
                add(.divider)
            } else if line.hasPrefix("|") {
                flush()
                var table = [line]
                while index < lines.count, lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    table.append(lines[index].trimmingCharacters(in: .whitespaces))
                    index += 1
                }
                if let block = parseTable(table) { add(block) }
            } else if let level = [3, 2, 1].first(where: { line.hasPrefix(String(repeating: "#", count: $0) + " ") }) {
                flush()
                add(.heading(level: max(level, 2), text: inline(String(line.dropFirst(level + 1)))))
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                flush()
                add(.bullet(inline(String(line.dropFirst(2)))), indented: indent >= 2)
            } else if let dot = line.firstIndex(of: "."), let number = Int(line[..<dot]), line[dot...].hasPrefix(". ") {
                flush()
                add(.numbered(number: number, text: inline(String(line[dot...].dropFirst(2)))), indented: indent >= 2)
            } else {
                if paragraph.isEmpty { paragraphIsIndented = indent >= 2 }
                paragraph.append(line)
            }
        }
        flush()
        return items
    }

    private static func groupMarker(_ line: String) -> String? {
        guard line.hasPrefix("<!--"), line.hasSuffix("-->"), let range = line.range(of: "GROUP:") else { return nil }
        return line[range.upperBound...].dropLast(3).trimmingCharacters(in: .whitespaces)
    }

    private static func inline(_ string: String) -> AttributedString {
        (try? AttributedString(markdown: string, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(string)
    }

    private static func parseTable(_ lines: [String]) -> Block? {
        func cells(_ line: String) -> [AttributedString] {
            line.trimmingCharacters(in: CharacterSet(charactersIn: "|")).components(separatedBy: "|")
                .map { inline($0.trimmingCharacters(in: .whitespaces)) }
        }
        guard lines.count >= 2 else { return nil }
        return .table(headers: cells(lines[0]), rows: lines.dropFirst(2).map(cells))
    }

    private static func plainText(_ block: Block) -> String {
        switch block {
        case .code(let text): text
        case .heading(_, let text), .paragraph(let text), .bullet(let text), .numbered(_, let text), .callout(let text): String(text.characters)
        case .table(let headers, let rows): ([headers] + rows).joined().map { String($0.characters) }.joined(separator: " ")
        case .divider: ""
        }
    }

    /// The same rule as GitHub's heading links.
    static func slug(_ text: String) -> String {
        String(text.lowercased().compactMap { $0.isLetter || $0.isNumber ? $0 : $0 == " " || $0 == "-" ? "-" : nil })
    }
}
