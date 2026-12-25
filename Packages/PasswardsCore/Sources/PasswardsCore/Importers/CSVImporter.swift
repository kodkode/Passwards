import Foundation

/// What a CSV column holds.
public enum CSVColumn: String, CaseIterable, Identifiable, Sendable {
    case title, username, password, website, moreWebsites, oneTimePassword, notes
    case tags, folder, favorite, archived, type, created, edited
    /// Kept as an extra field named after the column.
    case extraField
    /// Bitwarden's "name: value" lines.
    case fieldList
    case ignore

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .title: "Title"
        case .username: "Username"
        case .password: "Password"
        case .website: "Website"
        case .moreWebsites: "More websites"
        case .oneTimePassword: "One-time password"
        case .notes: "Notes"
        case .tags: "Tags"
        case .folder: "Folder (becomes a tag)"
        case .favorite: "Favorite"
        case .archived: "Archived"
        case .type: "Kind of item"
        case .created: "Date created"
        case .edited: "Date edited"
        case .extraField: "Extra field"
        case .fieldList: "List of extra fields"
        case .ignore: "Don’t import"
        }
    }

    /// Whether a sample of the column may be shown on screen.
    public var isSafeToPreview: Bool {
        switch self {
        case .title, .username, .website, .tags, .folder: true
        default: false
        }
    }
}

/// Turns CSV rows into items. Columns are recognized by name, so one importer
/// covers every app's export; the user can correct the guess.
public struct CSVImporter: Sendable {
    public typealias ImportError = PasswardsCore.ImportError

    public init() {}

    public struct Result: Sendable {
        public var items: [VaultItem]
        public var issues: [ImportIssue]
        public var skippedRows: Int { issues.count }
    }

    /// Reads a file whose columns are all recognizable.
    public func importCSV(data: Data) throws -> Result {
        let table = try CSVTable(data: data)
        let columns = Self.columns(for: table.headers)
        guard Self.isUsable(columns) else { throw ImportError.noUsableColumns }
        return items(from: table, columns: columns)
    }

    // MARK: Columns

    private static let names: [CSVColumn: [String]] = [
        .title: ["title", "name", "account", "item name"],
        .username: ["username", "user name", "login_username", "login name", "user", "login", "email", "e-mail"],
        .password: ["password", "login_password", "pass"],
        .website: ["url", "website", "web site", "login_uri", "urls", "uri", "site"],
        .moreWebsites: ["more websites"],
        .oneTimePassword: ["otpauth", "totp", "login_totp", "one-time password", "otp", "otpurl", "otpsecret", "otp_secret", "2fa"],
        .notes: ["notes", "note", "extra", "comments", "comment"],
        .tags: ["tags", "tag", "labels"],
        .folder: ["folder", "group", "grouping", "category"],
        .favorite: ["favorite", "favourite", "fav", "starred"],
        .archived: ["archived"],
        .type: ["type"],
        .created: ["created", "timecreated"],
        .edited: ["last modified", "timepasswordchanged", "modified"],
        .fieldList: ["fields"],
        // Browser and app bookkeeping that means nothing outside that app.
        .ignore: ["httprealm", "formactionorigin", "guid", "timelastused", "reprompt", "icon"],
    ]

    /// The best guess for each column. Each kind is used once; a column that isn't
    /// recognized is kept as an extra field, so nothing is dropped unnoticed.
    public static func columns(for headers: [String]) -> [CSVColumn] {
        let headers = headers.map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }
        var columns = headers.map { _ in CSVColumn.extraField }
        for (column, names) in names {
            if column == .ignore {
                for index in headers.indices where names.contains(headers[index]) { columns[index] = .ignore }
            } else if let index = names.lazy.compactMap({ headers.firstIndex(of: $0) }).first {
                columns[index] = column
            }
        }
        return columns
    }

    /// Sets what one column holds. Only one column can be, say, the password: the
    /// one that was before becomes an extra field, so its values aren't lost.
    public static func assign(_ column: CSVColumn, to index: Int, in columns: inout [CSVColumn]) {
        if column != .extraField, column != .ignore {
            for other in columns.indices where columns[other] == column { columns[other] = .extraField }
        }
        columns[index] = column
    }

    /// Whether the columns are enough to make sensible items without asking.
    public static func isUsable(_ columns: [CSVColumn]) -> Bool {
        columns.contains(.password) || (columns.contains(.title) && columns.contains(.notes))
    }

    // MARK: Rows

    /// The header of our own exports before 2026-12. They had an apostrophe before
    /// anything a spreadsheet could take for a formula.
    private static let guardedHeader = ["Title", "Username", "Password", "OTPAuth", "URL", "Notes", "Tags"]

    private static func withoutGuard(_ cell: String) -> String {
        guard cell.first == "'", let second = cell.dropFirst().first, "=+-@\t\r".contains(second) else { return cell }
        return String(cell.dropFirst())
    }

    public func items(from table: CSVTable, columns: [CSVColumn]) -> Result {
        var result = Result(items: [], issues: [])
        let isGuarded = table.headers == Self.guardedHeader
        for (index, row) in table.rows.enumerated() {
            let row = isGuarded ? row.map(Self.withoutGuard) : row
            let name = "Row \(index + table.firstRowNumber)"
            if let item = item(from: row, columns: columns, headers: table.headers) {
                result.items.append(item)
                // Usually a value with a comma that the other app didn't put in quotes.
                if row.count > columns.count, row[columns.count...].contains(where: { !$0.isEmpty }) {
                    result.issues.append(ImportIssue(.incomplete, item: "\(name): \(item.overview.title)", reason:
                        "This row has more values than the file has columns, so some may be in the wrong place or missing. Check this item."))
                }
            } else {
                result.issues.append(ImportIssue(.skipped, item: name, reason: "There is nothing in this row to import."))
            }
        }
        return result
    }

    private func item(from row: [String], columns: [CSVColumn], headers: [String]) -> VaultItem? {
        /// Exactly what's in the file: spaces can be part of a password.
        func raw(_ column: CSVColumn) -> String {
            guard let index = columns.firstIndex(of: column), index < row.count else { return "" }
            return row[index]
        }
        func trimmed(_ column: CSVColumn) -> String { raw(column).trimmingCharacters(in: .whitespacesAndNewlines) }

        let title = raw(.title), username = raw(.username), password = raw(.password), notes = raw(.notes)
        let otp = trimmed(.oneTimePassword)
        var urls = Self.websites(trimmed(.website)) + Self.websites(trimmed(.moreWebsites))
        // LastPass marks notes with this address, and logins without a site with "http://".
        let isLastPassNote = urls.first == "http://sn"
        if isLastPassNote || urls == ["http://"] { urls = [] }

        var extra: [ItemField] = []
        for (index, column) in columns.enumerated() where index < row.count {
            if column == .extraField, !row[index].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                extra.append(Self.extraField(headers[index], row[index]))
            } else if column == .fieldList {
                extra += Self.fieldList(row[index])
            }
        }

        var fields: [ItemField] = []
        if !username.isEmpty { fields.append(ItemField(label: "username", kind: .text, value: username, purpose: .username)) }
        if !password.isEmpty { fields.append(ItemField(label: "password", kind: .concealed, value: password, purpose: .password)) }
        if !otp.isEmpty { fields.append(ItemField(label: "one-time password", kind: .otp, value: otp)) }
        fields += urls.map { ItemField(label: "website", kind: .url, value: $0) }

        let blankTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if blankTitle, fields.isEmpty, extra.isEmpty,
           notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }

        var item = VaultItem(vaultID: "")
        switch trimmed(.type).lowercased() {
        case "note", "secure note", "securenote": item.overview.category = .secureNote
        case "password": item.overview.category = .password
        default: item.overview.category = isLastPassNote || (fields.isEmpty && !notes.isEmpty) ? .secureNote : .login
        }
        item.overview.title = !blankTitle ? title
            : urls.first.flatMap { WatchtowerAuditor.registrableDomain($0) } ?? (username.isEmpty ? "Untitled" : username)
        item.overview.urls = urls
        item.overview.tags = Self.tags(raw(.tags))
        let folder = trimmed(.folder)
        if !folder.isEmpty, !item.overview.tags.contains(folder) { item.overview.tags.append(folder) }
        item.overview.isFavorite = Self.isTrue(trimmed(.favorite))
        item.overview.isArchived = Self.isTrue(trimmed(.archived))
        item.details.notes = notes
        if !fields.isEmpty { item.details.sections.append(ItemSection(fields: fields)) }
        if !extra.isEmpty { item.details.sections.append(ItemSection(title: "Other Details", fields: extra)) }
        if let edited = Self.date(trimmed(.edited)) {
            item.updatedAt = edited
            item.createdAt = edited
        }
        if let created = Self.date(trimmed(.created)) { item.createdAt = created }
        return item
    }

    // MARK: Values

    /// Several addresses can share a cell: one per line, or as Bitwarden writes
    /// them, separated by commas. A comma inside one address is left alone.
    static func websites(_ cell: String) -> [String] {
        cell.replacingOccurrences(of: ",(?=[A-Za-z][A-Za-z0-9+.-]*://)", with: "\n", options: .regularExpression)
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Our own export separates tags with semicolons and quotes any that contain one.
    static func tags(_ cell: String) -> [String] {
        let separator = cell.contains(";") || cell.contains("\"") ? ";" : ","
        let parts = (try? CSVTable.parse(cell, delimiter: UInt8(ascii: separator.unicodeScalars.first!)))?.flatMap(\.self) ?? [cell]
        return parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    static func isTrue(_ cell: String) -> Bool { ["1", "true", "yes", "y"].contains(cell.lowercased()) }

    /// ISO 8601, or seconds or milliseconds since 1970.
    static func date(_ cell: String) -> Date? {
        if let number = Double(cell), number > 0 { return StoredDate.fromTimestamp(number) }
        return (try? Date(cell, strategy: .iso8601)) ?? Exporters.parseDate(cell)
    }

    static func extraField(_ label: String, _ value: String) -> ItemField {
        let secret = ["pass", "pin", "secret", "key", "code", "cvv", "cvc", "token", "answer"].contains { label.lowercased().contains($0) }
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return ItemField(label: label.isEmpty ? "field" : label, kind: secret ? .concealed : .text, value: value)
    }

    static func fieldList(_ cell: String) -> [ItemField] {
        var fields: [ItemField] = []
        for line in cell.components(separatedBy: "\n") {
            if let colon = line.range(of: ": ") {
                fields.append(extraField(String(line[..<colon.lowerBound]), String(line[colon.upperBound...])))
            } else if !fields.isEmpty {
                fields[fields.count - 1].value += "\n" + line // a value with several lines
            } else if !line.isEmpty {
                fields.append(extraField("field", line))
            }
        }
        return fields
    }
}
