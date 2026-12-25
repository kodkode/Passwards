import Foundation

/// The Markdown that notes understand: headings 1 to 3, bold, italic, strikethrough,
/// lists, quotes, code, dividers, https links and backslash escapes. Line breaks are
/// kept, and anything else stays as it was typed.
public struct MarkdownNote: Equatable, Sendable {
    public indirect enum Block: Equatable, Sendable {
        case heading(level: Int, [Span])
        case paragraph([Span])
        case list([ListItem])
        case quote([Block])
        case code(String)
        case divider
    }

    public struct ListItem: Equatable, Sendable {
        /// 0 for the outermost list.
        public var level: Int
        /// nil for a bullet.
        public var number: Int?
        public var spans: [Span]

        public init(level: Int = 0, number: Int? = nil, spans: [Span]) {
            self.level = level
            self.number = number
            self.spans = spans
        }
    }

    public struct Span: Equatable, Sendable {
        public var text: String
        public var style: Style
        public var link: URL?

        public init(_ text: String, _ style: Style = [], link: URL? = nil) {
            self.text = text
            self.style = style
            self.link = link
        }
    }

    public struct Style: OptionSet, Sendable, Hashable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let bold = Style(rawValue: 1)
        public static let italic = Style(rawValue: 2)
        public static let strikethrough = Style(rawValue: 4)
        public static let code = Style(rawValue: 8)
    }

    public let blocks: [Block]

    /// Longer notes (a pasted log file, say) are shown as they are.
    static let maxLength = 100_000

    public init(_ text: String) {
        guard text.utf8.count <= Self.maxLength else {
            blocks = [.paragraph([Span(text)])]
            return
        }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        blocks = Self.blocks(lines, depth: 0)
    }

    // MARK: Blocks

    private static let maxDepth = 6

    private static func blocks(_ lines: [String], depth: Int) -> [Block] {
        var result: [Block] = []
        var index = 0
        while index < lines.count {
            let line = lines[index]
            if isBlank(line) { index += 1; continue }

            if let fence = fence(line) {
                var code: [String] = []
                index += 1
                while index < lines.count, !closes(fence, lines[index]) { code.append(lines[index]); index += 1 }
                index += 1
                result.append(.code(code.joined(separator: "\n")))
            } else if isIndentedCode(line) {
                var code: [String] = []
                while index < lines.count, isIndentedCode(lines[index]) || isBlank(lines[index]) { code.append(unindented(lines[index])); index += 1 }
                while let last = code.last, isBlank(last) { code.removeLast() }
                result.append(.code(code.joined(separator: "\n")))
            } else if isDivider(line) {
                result.append(.divider)
                index += 1
            } else if let (level, text) = heading(line) {
                result.append(.heading(level: level, spans(text)))
                index += 1
            } else if depth < maxDepth, quoted(line) != nil {
                var inner: [String] = []
                while index < lines.count, let text = quoted(lines[index]) { inner.append(text); index += 1 }
                result.append(.quote(blocks(inner, depth: depth + 1)))
            } else if listMarker(line) != nil {
                result.append(.list(list(lines, &index)))
            } else {
                var text = [trimmed(line)]
                index += 1
                while index < lines.count, !isBlank(lines[index]), !startsBlock(lines[index]) { text.append(trimmed(lines[index])); index += 1 }
                result.append(.paragraph(spans(text.joined(separator: "\n"))))
            }
        }
        return result
    }

    private static func startsBlock(_ line: String) -> Bool {
        fence(line) != nil || isDivider(line) || heading(line) != nil || quoted(line) != nil || listMarker(line) != nil
    }

    private static func isBlank(_ line: String) -> Bool { line.allSatisfy(\.isWhitespace) }
    private static func trimmed(_ line: String) -> String { line.trimmingCharacters(in: .whitespaces) }

    private static func indent(_ line: String) -> Int {
        var width = 0
        for character in line {
            if character == " " { width += 1 } else if character == "\t" { width += 4 } else { break }
        }
        return width
    }

    private static func isIndentedCode(_ line: String) -> Bool { indent(line) >= 4 && !isBlank(line) }

    private static func unindented(_ line: String) -> String {
        if line.hasPrefix("\t") { return String(line.dropFirst()) }
        return String(line.dropFirst(min(4, line.prefix { $0 == " " }.count)))
    }

    private static func fence(_ line: String) -> (mark: Character, length: Int)? {
        let text = trimmed(line)
        guard let mark = text.first, mark == "`" || mark == "~" else { return nil }
        let length = text.prefix { $0 == mark }.count
        // "```code```" on one line is inline code.
        guard length >= 3, !text.dropFirst(length).contains(mark) else { return nil }
        return (mark, length)
    }

    private static func closes(_ fence: (mark: Character, length: Int), _ line: String) -> Bool {
        let text = trimmed(line)
        return text.count >= fence.length && text.allSatisfy { $0 == fence.mark }
    }

    private static func isDivider(_ line: String) -> Bool {
        let marks = line.filter { !$0.isWhitespace }
        guard marks.count >= 3, let first = marks.first, "-*_".contains(first) else { return false }
        return marks.allSatisfy { $0 == first }
    }

    private static func heading(_ line: String) -> (Int, String)? {
        let text = trimmed(line)
        let level = text.prefix { $0 == "#" }.count
        guard (1...3).contains(level), text.dropFirst(level).first == " " else { return nil }
        return (level, trimmed(String(text.dropFirst(level))))
    }

    private static func quoted(_ line: String) -> String? {
        let text = line.drop { $0 == " " }
        guard text.first == ">" else { return nil }
        let rest = text.dropFirst()
        return String(rest.first == " " ? rest.dropFirst() : rest)
    }

    private static func listMarker(_ line: String) -> (indent: Int, number: Int?, text: String)? {
        let text = line.drop { $0 == " " || $0 == "\t" }
        guard let first = text.first else { return nil }
        if "-*+".contains(first) {
            guard text.dropFirst().first == " " else { return nil }
            return (indent(line), nil, trimmed(String(text.dropFirst())))
        }
        let digits = text.prefix { $0.isASCII && $0.isNumber }
        guard (1...9).contains(digits.count), let number = Int(digits) else { return nil }
        let rest = text.dropFirst(digits.count)
        guard let end = rest.first, end == "." || end == ")", rest.dropFirst().first == " " else { return nil }
        return (indent(line), number, trimmed(String(rest.dropFirst())))
    }

    private static func list(_ lines: [String], _ index: inout Int) -> [ListItem] {
        var items: [(level: Int, number: Int?, text: String)] = []
        var indents: [Int] = []
        while index < lines.count {
            let line = lines[index]
            if isBlank(line) {
                // A blank line only ends the list if something else follows.
                guard let next = lines[index...].firstIndex(where: { !isBlank($0) }), listMarker(lines[next]) != nil,
                      !isDivider(lines[next]) else { break }
                index = next
            } else if !isDivider(line), let marker = listMarker(line) {
                while let last = indents.last, marker.indent < last { indents.removeLast() }
                if indents.last.map({ marker.indent >= $0 + 2 }) ?? true { indents.append(marker.indent) }
                items.append((indents.count - 1, marker.number, marker.text))
                index += 1
            } else if indent(line) >= 2, !items.isEmpty {
                items[items.count - 1].text += "\n" + trimmed(line)
                index += 1
            } else {
                break
            }
        }
        return items.map { ListItem(level: $0.level, number: $0.number, spans: spans($0.text)) }
    }

    // MARK: Inside a line

    static func spans(_ text: String) -> [Span] {
        var result: [Span] = []
        parse(Array(text)[...], style: [], depth: 0, into: &result)
        return result
    }

    private static func append(_ text: String, _ style: Style, link: URL? = nil, to result: inout [Span]) {
        guard !text.isEmpty else { return }
        if let last = result.last, last.style == style, last.link == link {
            result[result.count - 1].text += text
        } else {
            result.append(Span(text, style, link: link))
        }
    }

    private static let marks: [(mark: Character, length: Int, style: Style)] = [
        ("*", 2, .bold), ("_", 2, .bold), ("~", 2, .strikethrough), ("*", 1, .italic), ("_", 1, .italic),
    ]

    private static func parse(_ text: ArraySlice<Character>, style: Style, depth: Int, into result: inout [Span]) {
        var plain = ""
        var index = text.startIndex
        // Kinds of mark known to have no end further on, so a note full of them stays fast.
        var unclosed: Set<Int> = []
        var codeUnclosed = false, linkUnclosed = false
        func flush() { append(plain, style, to: &result); plain = "" }

        scan: while index < text.endIndex {
            let character = text[index]
            if let escaped = escape(text, at: index) {
                plain.append(escaped)
                index += 2
                continue
            }
            if character == "`", !codeUnclosed {
                let length = run(text, at: index)
                if let end = codeEnd(text, from: index + length, length: length) {
                    flush()
                    var code = String(text[(index + length)..<end])
                    if code.hasPrefix(" "), code.hasSuffix(" "), !isBlank(code) { code = String(code.dropFirst().dropLast()) }
                    append(code, style.union(.code), to: &result)
                    index = end + length
                    continue
                }
                codeUnclosed = length == 1
                plain += String(repeating: "`", count: length)
                index += length
                continue
            }
            if character == "[", !linkUnclosed {
                if let link = link(text, at: index) {
                    flush()
                    append(link.label, style, link: link.url, to: &result)
                    index = link.end
                    continue
                }
                linkUnclosed = !text[index...].contains("]")
            }
            if character == "h" || character == "<", let link = bareLink(text, at: index) {
                flush()
                append(link.url.absoluteString, style, link: link.url, to: &result)
                index = link.end
                continue
            }
            if depth < maxDepth {
                for (kind, mark) in marks.enumerated() where mark.mark == character && !unclosed.contains(kind) && !style.contains(mark.style) {
                    guard opens(text, at: index, length: mark.length, mark: mark.mark) else { continue }
                    guard let end = end(of: mark.mark, length: mark.length, in: text, from: index + mark.length) else {
                        unclosed.insert(kind)
                        continue
                    }
                    flush()
                    parse(text[(index + mark.length)..<end], style: style.union(mark.style), depth: depth + 1, into: &result)
                    index = end + mark.length
                    continue scan
                }
            }
            // The whole run, so the rest of "***" isn't tried again as something shorter.
            let length = "*_~".contains(character) ? run(text, at: index) : 1
            plain += String(repeating: character, count: length)
            index += length
        }
        flush()
    }

    private static func escape(_ text: ArraySlice<Character>, at index: Int) -> Character? {
        guard text[index] == "\\", index + 1 < text.endIndex else { return nil }
        let next = text[index + 1]
        return next.isASCII && (next.isPunctuation || next.isSymbol) ? next : nil
    }

    private static func run(_ text: ArraySlice<Character>, at index: Int) -> Int {
        text[index...].prefix { $0 == text[index] }.count
    }

    private static func isWordCharacter(_ text: ArraySlice<Character>, _ index: Int) -> Bool {
        text.indices.contains(index) && (text[index].isLetter || text[index].isNumber)
    }

    private static func opens(_ text: ArraySlice<Character>, at index: Int, length: Int, mark: Character) -> Bool {
        let after = index + length
        guard run(text, at: index) >= length, after < text.endIndex, !text[after].isWhitespace else { return false }
        return mark != "_" || !isWordCharacter(text, index - 1) // snake_case stays as it is
    }

    /// Where the closing mark starts.
    private static func end(of mark: Character, length: Int, in text: ArraySlice<Character>, from start: Int) -> Int? {
        var index = start
        while index < text.endIndex {
            if escape(text, at: index) != nil { index += 2; continue }
            guard text[index] == mark else { index += 1; continue }
            let count = run(text, at: index)
            let after = index + count
            // A run of two inside *…* is bold, not the end of it.
            if index > start, count >= length, !(length == 1 && count == 2), !text[index - 1].isWhitespace,
               mark != "_" || !isWordCharacter(text, after) {
                return after - length
            }
            index = after
        }
        return nil
    }

    private static func codeEnd(_ text: ArraySlice<Character>, from start: Int, length: Int) -> Int? {
        var index = start
        while index < text.endIndex {
            guard text[index] == "`" else { index += 1; continue }
            let count = run(text, at: index)
            if count == length, index > start { return index }
            index += count
        }
        return nil
    }

    private static let maxLinkLength = 2000

    /// `[label](https://…)`
    private static func link(_ text: ArraySlice<Character>, at index: Int) -> (label: String, url: URL, end: Int)? {
        let limit = min(text.endIndex, index + maxLinkLength)
        guard let close = text[index..<limit].firstIndex(of: "]"), close > index + 1, close + 1 < limit, text[close + 1] == "(" else { return nil }
        var depth = 0
        for end in (close + 2)..<limit {
            switch text[end] {
            case "(": depth += 1
            case ")" where depth > 0: depth -= 1
            case ")":
                guard let url = secureURL(String(text[(close + 2)..<end])) else { return nil }
                return (String(text[(index + 1)..<close]), url, end + 1)
            default: if text[end].isWhitespace || text[end] == "[" { return nil } // another link starts
            }
        }
        return nil
    }

    /// `https://…` or `<https://…>`
    private static func bareLink(_ text: ArraySlice<Character>, at index: Int) -> (url: URL, end: Int)? {
        let bracketed = text[index] == "<"
        let start = bracketed ? index + 1 : index
        guard text[start...].starts(with: "https://"), !isWordCharacter(text, index - 1) else { return nil }
        var end = text[start...].prefix(maxLinkLength).firstIndex { $0.isWhitespace || "<>[\"`".contains($0) }
            ?? min(text.endIndex, start + maxLinkLength)
        if bracketed {
            guard end < text.endIndex, text[end] == ">", let url = secureURL(String(text[start..<end])) else { return nil }
            return (url, end + 1)
        }
        while end > start, ".,;:!?'*_~)]".contains(text[end - 1]) {
            if text[end - 1] == ")", text[start..<end].contains("(") { break }
            end -= 1
        }
        return secureURL(String(text[start..<end])).map { ($0, end) }
    }

    private static func secureURL(_ text: String) -> URL? {
        guard let url = URL(string: text), url.scheme?.lowercased() == "https", url.host()?.isEmpty == false else { return nil }
        return url
    }
}
