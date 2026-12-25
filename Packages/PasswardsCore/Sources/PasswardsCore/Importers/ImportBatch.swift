import Foundation

/// Everything read from an import file, decoded in memory. Nothing is stored
/// until `ImportWriter` writes it in one go.
public struct ImportBatch: Sendable {
    public var vaults: [ImportedVault]
    public var issues: [ImportIssue]

    public init(vaults: [ImportedVault] = [], issues: [ImportIssue] = []) {
        self.vaults = vaults
        self.issues = issues
    }

    public var itemCount: Int { vaults.reduce(0) { $0 + $1.items.count } }
    public var skippedItems: Int { issues.lazy.filter { $0.kind == .skipped }.count }
}

/// Items keep the ID they had in the file, so links between them can be followed;
/// the writer gives each a new one.
public struct ImportedVault: Sendable {
    public var attributes: VaultAttributes
    public var items: [VaultItem]
    /// Attached files, by the item's ID in the file, then by field ID.
    public var files: [String: [UUID: ImportedFile]] = [:]
    /// Custom icon images, by the item's ID in the file.
    public var icons: [String: ImportedFile] = [:]

    public var name: String { attributes.name }

    public init(attributes: VaultAttributes, items: [VaultItem] = []) {
        self.attributes = attributes
        self.items = items
    }
}

/// A file inside a ZIP. It stays there until it's encrypted, so a big export
/// never has to fit in memory.
public struct ImportedFile: Sendable, Equatable {
    public var name: String
    var archive: URL
    var path: String
}

/// One thing that didn't come across, with a reason the user can read.
public struct ImportIssue: Sendable, Identifiable, Equatable {
    public enum Kind: Sendable {
        /// The whole item is missing.
        case skipped
        /// The item came across without some part of it.
        case incomplete
    }

    public let id = UUID()
    public var kind: Kind
    public var item: String
    public var reason: String

    public init(_ kind: Kind, item: String, reason: String) {
        self.kind = kind
        self.item = item
        self.reason = reason
    }
}

public enum ImportError: LocalizedError, Equatable {
    case empty
    case noUsableColumns
    case unfinishedQuote
    case missingExportData
    case malformed
    case archiveTooLarge
    case encryptedExport
    case unknownFormat
    case locked
    case vaultMissing

    public var errorDescription: String? {
        switch self {
        case .empty: "This file has no items in it."
        case .noUsableColumns: "None of the columns in this file look like logins."
        case .unfinishedQuote: "This CSV file is damaged or incomplete: a quotation mark is never closed. Export it again and retry."
        case .missingExportData: "This isn’t a complete 1PUX file. Export it again and retry."
        case .malformed: "This file is damaged, or it isn’t the kind of export expected here."
        case .archiveTooLarge: "This file is larger than Passwards can import."
        case .encryptedExport: "This export is protected with a password. Export it again and choose the unencrypted JSON format."
        case .unknownFormat: "Passwards doesn’t recognize this file."
        case .locked: "Passwards was locked before this was finished."
        case .vaultMissing: "The vault you picked no longer exists. Pick another one."
        }
    }
}

/// Where the user's data comes from. The file's contents decide how it is read;
/// this only picks the instructions and the files offered.
public enum ImportSource: String, CaseIterable, Identifiable, Sendable {
    case onePassword, applePasswords, chrome, edge, brave, firefox
    case bitwarden, lastPass, dashlane, keePass, passwards, otherCSV

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .onePassword: "1Password"
        case .applePasswords: "Apple Passwords or Safari"
        case .chrome: "Google Chrome"
        case .edge: "Microsoft Edge"
        case .brave: "Brave"
        case .firefox: "Firefox"
        case .bitwarden: "Bitwarden"
        case .lastPass: "LastPass"
        case .dashlane: "Dashlane"
        case .keePass: "KeePass or KeePassXC"
        case .passwards: "Passwards"
        case .otherCSV: "Another app (CSV)"
        }
    }

    public var fileExtensions: [String] {
        switch self {
        case .onePassword: ["1pux", "csv"]
        case .bitwarden: ["json", "csv"]
        case .passwards: ["1pux", "json", "csv"]
        case .otherCSV: ["csv", "tsv", "txt"]
        default: ["csv"]
        }
    }

    /// Files from these can hold several vaults.
    public var hasVaults: Bool { self == .onePassword || self == .passwards }

    /// What a file turned out to be.
    public enum Contents: Sendable {
        case batch(ImportBatch)
        /// A CSV file; its columns may still need the user's help.
        case table(CSVTable)
    }

    public static func read(_ url: URL) throws -> Contents {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let start = try handle.read(upToCount: 64) ?? Data()
        if start.starts(with: Data("PK".utf8)) {
            return .batch(try OnePuxImporter().importArchive(at: url))
        }
        let size = try handle.seekToEnd()
        guard size <= 256 * 1024 * 1024 else { throw ImportError.archiveTooLarge }
        let data = CSVTable.withoutByteOrderMark(try Data(contentsOf: url))
        let text = CSVTable.withoutByteOrderMark(start).drop { $0 == 0x20 || (0x09...0x0D).contains($0) }
        if text.first == UInt8(ascii: "{") {
            return .batch(try JSONImporter.importJSON(data: data))
        }
        return .table(try CSVTable(data: data))
    }
}
