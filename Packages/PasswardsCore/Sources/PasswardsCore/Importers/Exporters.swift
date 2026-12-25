import Foundation

/// A vault picked for export, with its decrypted items.
public struct ExportedVault: Sendable {
    public var vault: Vault
    public var items: [VaultItem]

    public init(vault: Vault, items: [VaultItem]) {
        self.vault = vault
        self.items = items
    }
}

/// Unencrypted exports. The caller must check the account password first, and
/// leave out deleted items.
public enum Exporters {
    // MARK: CSV (Logins and Passwords only)

    static let csvHeader = "Title,URL,Username,Password,OTPAuth,Favorite,Archived,Tags,Notes,Type,More Websites"

    public static func fitsCSV(_ item: VaultItem) -> Bool {
        item.overview.category == .login || item.overview.category == .password
    }

    /// Values are written exactly as they are. Altering ones that a spreadsheet
    /// might run as a formula would store wrong passwords wherever the file is
    /// imported, so the export dialog warns about those instead (`looksLikeFormula`).
    public static func csv(items: [VaultItem]) -> Data {
        var lines = [csvHeader]
        for item in items where fitsCSV(item) {
            lines.append(cells(item).map { CSVTable.escape($0) }.joined(separator: ","))
        }
        return Data(lines.joined(separator: "\r\n").utf8)
    }

    private static func cells(_ item: VaultItem) -> [String] {
        [
            item.overview.title,
            item.overview.allWebsites.first ?? "",
            item.details.firstField(withPurpose: .username)?.value ?? "",
            item.details.firstField(withPurpose: .password)?.value ?? "",
            item.details.firstField(ofKind: .otp)?.value ?? "",
            item.overview.isFavorite ? "true" : "false",
            item.overview.isArchived ? "true" : "false",
            item.overview.tags.map { CSVTable.escape($0, delimiter: ";") }.joined(separator: ";"),
            item.details.notes,
            item.overview.category.displayName,
            item.overview.allWebsites.dropFirst().joined(separator: "\n"),
        ]
    }

    /// Whether a spreadsheet app could treat one of the item's cells as a formula.
    public static func looksLikeFormula(_ item: VaultItem) -> Bool {
        fitsCSV(item) && cells(item).contains { $0.first.map("=+-@\t\r".contains) ?? false }
    }

    // MARK: JSON (everything except the attached files themselves)

    struct Document: Codable {
        var format = "passwards-export"
        var version = 1
        var exportedAt: Date
        var vaults: [DocumentVault]
    }

    struct DocumentVault: Codable {
        var name: String
        var attributes: VaultAttributes? // not in files from older versions
        var items: [DocumentItem]
    }

    struct DocumentItem: Codable {
        var id: String
        var overview: ItemOverview
        var details: ItemDetails
        var createdAt: Date
        var updatedAt: Date
        /// Name of each attached file, by attachment ID.
        var files: [String: String]?
    }

    /// `fileNames`: the names of attached files, by attachment ID.
    public static func json(vaults: [ExportedVault], fileNames: [String: String] = [:]) throws -> Data {
        let document = Document(
            exportedAt: Date(),
            vaults: vaults.map { exported in
                DocumentVault(name: exported.vault.attributes.name, attributes: exported.vault.attributes, items: exported.items.map { item in
                    let ids = item.details.sections.flatMap(\.fields).filter { $0.kind == .file }.map(\.value)
                    let names = fileNames.filter { ids.contains($0.key) }
                    return DocumentItem(id: item.id, overview: item.overview, details: item.details,
                                        createdAt: item.createdAt, updatedAt: item.updatedAt, files: names.isEmpty ? nil : names)
                })
            }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.formatted(preciseDates))
        }
        return try encoder.encode(document)
    }

    private static let preciseDates = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    /// ISO 8601 with or without fractions of a second.
    static func parseDate(_ text: String) -> Date? {
        (try? preciseDates.parse(text)) ?? (try? Date.ISO8601FormatStyle().parse(text))
    }
}
