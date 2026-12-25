import Foundation

/// The rows of a CSV file, before anything is known about its columns.
public struct CSVTable: Sendable, Equatable {
    public var headers: [String]
    public var rows: [[String]]
    /// Where `rows` starts in the file, for messages.
    var firstRowNumber = 2

    public init(headers: [String], rows: [[String]]) {
        self.headers = headers
        self.rows = rows
    }

    public init(data: Data) throws {
        let text = Self.decode(data)
        var rows = try Self.parse(text, delimiter: Self.delimiter(of: text))
        guard rows.count > 1 else { throw ImportError.empty }
        headers = rows.removeFirst() // exact: it may turn out to be an item
        self.rows = rows
    }

    /// The same file when its first line is already an item, not column names.
    public var withoutHeaders: CSVTable {
        var table = CSVTable(headers: headers.indices.map { "Column \($0 + 1)" }, rows: [headers] + rows)
        table.firstRowNumber = 1
        return table
    }

    // MARK: Text encoding

    static func withoutByteOrderMark(_ data: Data) -> Data {
        data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data
    }

    /// UTF-8 with or without a byte-order mark, UTF-16 (Excel's "Unicode text"), or
    /// the Windows encoding older apps use. Never replaces characters it can't read,
    /// which would quietly change passwords.
    static func decode(_ data: Data) -> String {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]),
           let text = String(data: data, encoding: .utf16) { return text }
        let body = withoutByteOrderMark(data)
        return String(data: body, encoding: .utf8)
            ?? String(data: body, encoding: .windowsCP1252)
            ?? String(data: body, encoding: .isoLatin1) ?? ""
    }

    /// Spreadsheets in many languages save "CSV" with semicolons or tabs.
    static func delimiter(of text: String) -> UInt8 {
        var counts: [UInt8: Int] = [:]
        var inQuotes = false
        for byte in text.utf8 {
            if byte == UInt8(ascii: "\"") { inQuotes.toggle() }
            if inQuotes { continue }
            if byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\r") { break }
            counts[byte, default: 0] += 1
        }
        let comma = UInt8(ascii: ",")
        let best = [comma, UInt8(ascii: ";"), UInt8(ascii: "\t")].max { counts[$0, default: 0] < counts[$1, default: 0] }
        return best.flatMap { counts[$0, default: 0] > counts[comma, default: 0] ? $0 : nil } ?? comma
    }

    // MARK: Rows

    /// RFC 4180 parser: quoted fields, doubled quotes, any line ending. Works on
    /// bytes so accents and emoji next to a quote can't hide it, and keeps the text
    /// inside quotes exactly as it is. Blank lines are left out.
    static func parse(_ text: String, delimiter: UInt8 = UInt8(ascii: ",")) throws -> [[String]] {
        let quote = UInt8(ascii: "\""), lf = UInt8(ascii: "\n"), cr = UInt8(ascii: "\r")
        let bytes = Array(text.utf8)
        var rows: [[String]] = []
        var row: [String] = []
        var field: [UInt8] = []
        var inQuotes = false
        var i = 0

        func endField() {
            row.append(String(decoding: field, as: UTF8.self))
            field.removeAll(keepingCapacity: true)
        }
        func endRow() {
            endField()
            if row != [""] { rows.append(row) }
            row = []
        }

        while i < bytes.count {
            let byte = bytes[i]
            if inQuotes {
                if byte != quote {
                    field.append(byte)
                } else if i + 1 < bytes.count, bytes[i + 1] == quote {
                    field.append(quote)
                    i += 1
                } else {
                    inQuotes = false
                }
            } else if byte == quote, field.isEmpty {
                inQuotes = true
            } else if byte == delimiter {
                endField()
            } else if byte == lf || byte == cr {
                if byte == cr, i + 1 < bytes.count, bytes[i + 1] == lf { i += 1 }
                endRow()
            } else {
                field.append(byte)
            }
            i += 1
        }
        guard !inQuotes else { throw ImportError.unfinishedQuote }
        if !field.isEmpty || !row.isEmpty { endRow() }
        return rows
    }

    /// One field, quoted when it needs to be to read back unchanged.
    static func escape(_ field: String, delimiter: Unicode.Scalar = ",") -> String {
        let special = field.unicodeScalars.contains { $0 == delimiter || $0 == "\"" || $0 == "," || $0 == "\n" || $0 == "\r" }
        let padded = field.first?.isWhitespace == true || field.last?.isWhitespace == true
        guard special || padded else { return field }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"", options: .literal) + "\""
    }
}
