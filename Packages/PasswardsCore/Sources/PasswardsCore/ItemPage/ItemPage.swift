import Foundation

/// How the fields of an item are spread over its page: the main ones in a card,
/// websites under it, then the other sections. Empty fields are left out.
public struct ItemPageLayout: Equatable, Sendable {
    /// Heading of the card, for the categories whose first section has a name.
    public var mainTitle = ""
    public var main: [ItemField] = []
    public var websites: [ItemField] = []
    public var sections: [ItemSection] = []
    /// Links to other items that aren't in a named section.
    public var related: [ItemField] = []

    public init(category: Category, details: ItemDetails) {
        var rest = details.sections[...]
        if let template = CategoryTemplates.template(for: category).first, let first = rest.first,
           first.kind == nil, first.title.isEmpty || first.title == template.title {
            mainTitle = first.title
            for field in first.fields where !field.value.isEmpty {
                switch field.kind {
                case .url: websites.append(field)
                case .linkedItem: related.append(field)
                default: main.append(field)
                }
            }
            rest = rest.dropFirst()
        }
        for var section in rest {
            section.fields.removeAll { $0.value.isEmpty }
            if section.title.isEmpty, section.kind == nil {
                related += section.fields.filter { $0.kind == .linkedItem }
                section.fields.removeAll { $0.kind == .linkedItem }
            }
            if !section.fields.isEmpty { sections.append(section) }
        }
    }

    public var isEmpty: Bool { main.isEmpty && websites.isEmpty && sections.isEmpty && related.isEmpty }
}

/// A web address cut in three, so the host can stand out. Together they are always
/// the whole address as it was saved.
public struct AddressParts: Equatable, Sendable {
    public let scheme: String
    public let host: String
    public let rest: String

    public init(_ address: String) {
        var remaining = Substring(address)
        if let separator = address.range(of: "://") {
            scheme = String(address[..<separator.upperBound])
            remaining = address[separator.upperBound...]
        } else {
            scheme = ""
        }
        let end = remaining.firstIndex { "/?#".contains($0) } ?? remaining.endIndex
        host = String(remaining[..<end])
        rest = String(remaining[end...])
    }
}

/// Dates are stored as "2027-05-01" or "2027-05", without a time or time zone.
public enum FieldDate {
    /// In the format chosen in System Settings; the stored text if it isn't a date.
    public static func display(_ value: String, locale: Locale = .current) -> String {
        let parts = value.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 2 || parts.count == 3, let year = parts[0], let month = parts[1],
              (1...9999).contains(year), (1...12).contains(month) else { return value }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let day = parts.count == 3 ? parts[2] : 1
        guard let day, let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
              calendar.component(.day, from: date) == day else { return value } // not February 30
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: .gmt)
        style = parts.count == 3 ? style.year().month(.wide).day() : style.year().month(.twoDigits)
        return date.formatted(style)
    }
}

/// Names one entry of a password history without holding the password. The date alone
/// isn't enough: imported entries can share one.
public struct PasswordHistoryID: Codable, Hashable, Sendable {
    public let replacedAt: Date
    /// 0 for the first entry with that date, 1 for the next…
    public let number: Int
}

extension ItemDetails {
    /// Former passwords, newest first.
    public var previousPasswords: [(id: PasswordHistoryID, entry: PasswordHistoryEntry)] {
        var seen: [Date: Int] = [:]
        let numbered = passwordHistory.map { entry in
            defer { seen[entry.replacedAt, default: 0] += 1 }
            return (id: PasswordHistoryID(replacedAt: entry.replacedAt, number: seen[entry.replacedAt, default: 0]), entry: entry)
        }
        return numbered.enumerated().sorted {
            ($0.element.entry.replacedAt, $0.offset) > ($1.element.entry.replacedAt, $1.offset)
        }.map(\.element)
    }
}

/// What a Large Type window shows. Windows are identified (and could be saved by the
/// system) with this, so it says where the value is and never what it is.
public struct LargeTypeTarget: Codable, Hashable, Sendable {
    public enum Source: Codable, Hashable, Sendable {
        case field(UUID)
        case previousPassword(PasswordHistoryID)
    }

    public enum Content: Equatable, Sendable {
        case text(String)
        /// The code changes with time; the setup key is never shown.
        case oneTimePassword(TOTPGenerator)
    }

    public let itemID: String
    public let source: Source

    public init(itemID: String, source: Source) {
        self.itemID = itemID
        self.source = source
    }

    /// The label and the current content; nil when it's gone or can't be shown.
    public func resolve(in details: ItemDetails) -> (label: String, content: Content)? {
        switch source {
        case .field(let id):
            guard let field = details.sections.lazy.flatMap(\.fields).first(where: { $0.id == id }), !field.value.isEmpty else { return nil }
            let label = field.label.isEmpty ? field.kind.displayName : field.label
            switch field.kind {
            case .otp: return TOTPGenerator(userInput: field.value).map { (label, .oneTimePassword($0)) }
            case .date, .monthYear: return (label, .text(FieldDate.display(field.value)))
            case .file, .linkedItem, .signInWith: return nil
            default: return (label, .text(field.value))
            }
        case .previousPassword(let id):
            return details.previousPasswords.first { $0.id == id }.map { ("previous password", .text($0.entry.value)) }
        }
    }
}

extension ItemDetails {
    /// Switches the websites that Watchtower calls unsecured to https. Routers and
    /// other devices at home keep http: most have nothing else.
    public mutating func useHTTPS() {
        for section in sections.indices {
            for index in sections[section].fields.indices where sections[section].fields[index].kind == .url {
                let address = sections[section].fields[index].value
                guard let url = SiteMatcher.webURL(address), url.scheme?.lowercased() == "http",
                      !WatchtowerAuditor.isLocal(url.host() ?? ""),
                      let scheme = address.range(of: "http", options: .caseInsensitive) else { continue }
                sections[section].fields[index].value = address.replacingCharacters(in: scheme, with: "https")
            }
        }
    }
}

/// An attachment's name comes with the file, perhaps from an import, so it must not
/// lead to another folder or be too long for the disk.
public enum SafeFilename {
    public static func of(_ name: String) -> String {
        var safe = name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "\u{0}", with: "_")
        if safe.isEmpty || safe == "." || safe == ".." { return "file" }
        // The limit is 255 bytes, and an emoji can take 25. The end has the file type.
        while safe.utf8.count > 200 { safe.removeFirst() }
        return safe.isEmpty ? "file" : safe
    }
}
