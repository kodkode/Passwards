import Foundation
import ZIPFoundation

/// Imports 1Password's .1pux export format (a ZIP with an `export.data` JSON and a
/// `files` folder). Format: https://support.1password.com/1pux-format/
public struct OnePuxImporter: Sendable {
    public typealias ImportError = PasswardsCore.ImportError

    /// Our own exports also carry this file: an exact copy in our JSON format, for
    /// what 1PUX has no place for (custom icons, field order, field purposes).
    static let exactCopyName = "passwards.json"

    /// Guards against a small archive that unpacks to gigabytes. Attached files are
    /// only unpacked one at a time, while they are being encrypted.
    let maxExportDataSize: Int
    let maxAttachmentSize: Int
    let maxFileEntries: Int

    public init(
        maxExportDataSize: Int = 256 * 1024 * 1024,
        maxAttachmentSize: Int = AttachmentStore.maxFileSize,
        maxFileEntries: Int = 10_000
    ) {
        self.maxExportDataSize = maxExportDataSize
        self.maxAttachmentSize = maxAttachmentSize
        self.maxFileEntries = maxFileEntries
    }

    public func importArchive(at url: URL) throws -> ImportBatch {
        let archive: Archive
        do { archive = try Archive(url: url, accessMode: .read) } catch { throw ImportError.malformed }
        var files = ArchivedFiles(maxSize: maxAttachmentSize)
        for entry in archive where entry.type == .file && entry.path.hasPrefix("files/") {
            files.add(entry, in: url)
            guard files.count <= maxFileEntries else { throw ImportError.archiveTooLarge }
        }

        if let exact = archive[Self.exactCopyName] {
            do {
                return try JSONImporter.passwards(try Self.extract(exact, from: archive, limit: maxExportDataSize), files: files)
            } catch ImportError.malformed {} // use the standard part instead
        }

        guard let entry = archive["export.data"] else { throw ImportError.missingExportData }
        return try parse(jsonData: try Self.extract(entry, from: archive, limit: maxExportDataSize), files: files)
    }

    /// Unpacks one entry into memory, but never more than `limit` bytes, whatever
    /// size the archive claims. Throws if the contents are damaged.
    static func extract(_ entry: Entry, from archive: Archive, limit: Int) throws -> Data {
        guard entry.uncompressedSize <= UInt64(limit) else { throw ImportError.archiveTooLarge }
        var data = Data()
        let checksum = try archive.extract(entry) { chunk in
            guard data.count + chunk.count <= limit else { throw ImportError.archiveTooLarge }
            data.append(chunk)
        }
        guard checksum == entry.checksum else { throw ImportError.malformed }
        return data
    }

    // MARK: Attached files

    /// The archive's `files` folder. Names are `<documentId>__<file name>`.
    struct ArchivedFiles {
        enum Problem: Error {
            case missing
            case tooLarge(UInt64, limit: Int)

            func reason(_ name: String) -> String {
                switch self {
                case .missing: "“\(name)” is missing from the export."
                case .tooLarge(let size, let limit):
                    "“\(name)” was left out: it is \(Self.megabytes(size)), and the limit is \(Self.megabytes(UInt64(limit)))."
                }
            }

            private static func megabytes(_ bytes: UInt64) -> String {
                Int64(clamping: bytes).formatted(.byteCount(style: .memory))
            }
        }

        let maxSize: Int
        private(set) var count = 0
        private var byDocument: [String: (file: ImportedFile, size: UInt64)] = [:]
        private var unused: Set<String> = []

        init(maxSize: Int = .max) { self.maxSize = maxSize }

        mutating func add(_ entry: Entry, in archive: URL) {
            let name = String(entry.path.dropFirst("files/".count))
            let id = String(name.prefix { $0 != "_" })
            guard !id.isEmpty else { return }
            count += 1
            byDocument[id] = (ImportedFile(name: name, archive: archive, path: entry.path), entry.uncompressedSize)
            unused.insert(id)
        }

        mutating func take(id: String) -> Result<ImportedFile, Problem> {
            guard let found = byDocument[id] else { return .failure(.missing) }
            unused.remove(id)
            guard found.size <= UInt64(maxSize) else { return .failure(.tooLarge(found.size, limit: maxSize)) }
            return .success(found.file)
        }

        var unusedCount: Int { unused.count }
    }

    // MARK: Contents

    func parse(jsonData: Data, files: ArchivedFiles = ArchivedFiles()) throws -> ImportBatch {
        guard let root = (try? JSONSerialization.jsonObject(with: jsonData)) as? [String: Any],
              let accounts = root["accounts"] as? [[String: Any]] else { throw ImportError.malformed }
        var batch = ImportBatch()
        var files = files

        for account in accounts {
            for vaultDict in account["vaults"] as? [[String: Any]] ?? [] {
                var vault = ImportedVault(attributes: Self.attributes(vaultDict["attrs"] as? [String: Any] ?? [:]))
                for (index, entry) in (vaultDict["items"] as? [[String: Any]] ?? []).enumerated() {
                    try Task.checkCancellation()
                    // Some exports put each item inside an "item" object.
                    let source = entry["item"] as? [String: Any] ?? entry
                    guard let overview = source["overview"] as? [String: Any] else {
                        batch.issues.append(ImportIssue(.skipped, item: "Item \(index + 1) in \(vault.name)", reason: "This item couldn’t be read."))
                        continue
                    }
                    var converter = ItemConverter(source: source, overviewSource: overview, files: files)
                    let item = converter.convert()
                    files = converter.files
                    batch.issues += converter.issues
                    vault.items.append(item)
                    if !converter.attached.isEmpty { vault.files[item.id, default: [:]].merge(converter.attached) { $1 } }
                }
                batch.vaults.append(vault)
            }
        }
        if files.unusedCount > 0 {
            batch.issues.append(ImportIssue(.incomplete, item: "Other files", reason:
                "\(files.unusedCount == 1 ? "1 file in the export doesn’t" : "\(files.unusedCount) files in the export don’t") belong to an item (custom icons, for example), so they were left out."))
        }
        return batch
    }

    private static func attributes(_ source: [String: Any]) -> VaultAttributes {
        let name = source["name"] as? String ?? ""
        let description = source["desc"] as? String ?? ""
        return VaultAttributes(name: name.isEmpty ? "Imported" : name, symbolName: "tray.and.arrow.down.fill", colorToken: "purple",
                               description: description.isEmpty ? nil : description)
    }

    static let categories: [String: Category] = [
        "001": .login, "002": .creditCard, "003": .secureNote, "004": .identity,
        "005": .password, "006": .document, "100": .softwareLicense,
        "101": .bankAccount, "102": .database, "103": .driverLicense,
        "104": .outdoorLicense, "105": .membership, "106": .passport,
        "107": .rewardProgram, "108": .socialSecurityNumber, "109": .wirelessRouter,
        "110": .server, "111": .emailAccount, "112": .apiCredential,
        "113": .medicalRecord, "114": .sshKey, "115": .cryptoWallet,
    ]

    /// 1PUX dates are in seconds; ours are "YYYY-MM-DD".
    static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX") // not the user's calendar
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
}

/// Converts one 1PUX item.
private struct ItemConverter {
    let source: [String: Any]
    let overviewSource: [String: Any]
    var files: OnePuxImporter.ArchivedFiles
    var issues: [ImportIssue] = []
    var attached: [UUID: ImportedFile] = [:]
    private var title = ""

    init(source: [String: Any], overviewSource: [String: Any], files: OnePuxImporter.ArchivedFiles) {
        self.source = source
        self.overviewSource = overviewSource
        self.files = files
    }

    private mutating func lost(_ reason: String) {
        issues.append(ImportIssue(.incomplete, item: title, reason: reason))
    }

    mutating func convert() -> VaultItem {
        let details = source["details"] as? [String: Any] ?? [:]
        let state = source["state"] as? String
        var item = VaultItem(id: source["uuid"] as? String ?? UUID().uuidString, vaultID: "")

        title = overviewSource["title"] as? String ?? ""
        if title.isEmpty { title = "Untitled" }
        item.overview.title = title
        let type = source["categoryUuid"] as? String ?? "001"
        item.overview.category = OnePuxImporter.categories[type] ?? .login
        if OnePuxImporter.categories[type] == nil { lost("This kind of item is unknown, so it came across as a login.") }
        item.overview.tags = overviewSource["tags"] as? [String] ?? []
        item.overview.isFavorite = (source["favIndex"] as? Int ?? 0) > 0
        item.overview.isArchived = state == "archived"
        if let created = (source["createdAt"] as? TimeInterval).flatMap(StoredDate.fromTimestamp) { item.createdAt = created }
        if let updated = (source["updatedAt"] as? TimeInterval).flatMap(StoredDate.fromTimestamp) { item.updatedAt = updated }
        if state == "trashed" { item.markDeleted(&issues) }

        // Username and password, then whatever else a login form had.
        var main = ItemSection(), form = ItemSection(title: "Web Form")
        for field in details["loginFields"] as? [[String: Any]] ?? [] {
            guard let value = field["value"] as? String, !value.isEmpty else { continue }
            switch field["designation"] as? String {
            case "username": main.fields.append(ItemField(label: "username", kind: .text, value: value, purpose: .username))
            case "password": main.fields.append(ItemField(label: "password", kind: .concealed, value: value, purpose: .password))
            default:
                let name = field["name"] as? String ?? ""
                form.fields.append(ItemField(label: name.isEmpty ? "field" : name, kind: field["fieldType"] as? String == "P" ? .concealed : .text, value: value))
            }
        }
        if let password = details["password"] as? String, !password.isEmpty {
            main.fields.append(ItemField(label: "password", kind: .concealed, value: password, purpose: .password))
        }

        // The item's own file: in "documentAttributes", or in "file" next to the details.
        let document = details["documentAttributes"] as? [String: Any]
            ?? (source["file"] as? [String: Any])?["attrs"] as? [String: Any]
        if let document, let field = file(document) { main.fields.append(field) }

        var sections: [ItemSection] = []
        for source in details["sections"] as? [[String: Any]] ?? [] {
            let fields = (source["fields"] as? [[String: Any]] ?? []).flatMap { convertField($0) }
            if !fields.isEmpty { sections.append(ItemSection(title: source["title"] as? String ?? "", fields: fields)) }
        }
        // An untitled first section belongs with the username and password.
        if !main.fields.isEmpty, sections.first?.title.isEmpty == true { main.fields += sections.removeFirst().fields }
        if !main.fields.isEmpty { sections.insert(main, at: 0) }

        // Websites live outside the fields. Many items repeat one as a field.
        var websites: [(label: String, url: String)] = (overviewSource["urls"] as? [[String: Any]] ?? []).compactMap { entry in
            (entry["url"] as? String).map { (entry["label"] as? String ?? "", $0) }
        }
        if let url = overviewSource["url"] as? String, !websites.contains(where: { $0.url == url }) { websites.insert(("", url), at: 0) }
        var known = Set(sections.flatMap(\.fields).filter { $0.kind == .url }.map(\.value))
        let urlFields = websites.compactMap { website in
            !website.url.isEmpty && known.insert(website.url).inserted
                ? ItemField(label: website.label.isEmpty ? "website" : website.label, kind: .url, value: website.url) : nil
        }
        if !urlFields.isEmpty {
            if sections.first?.title.isEmpty == true { sections[0].fields += urlFields } else { sections.insert(ItemSection(fields: urlFields), at: 0) }
        }
        if !form.fields.isEmpty { sections.append(form) }

        item.details.sections = sections
        item.details.assignPurposes(for: item.overview.category)
        item.details.notes = details["notesPlain"] as? String ?? ""
        for (index, entry) in (details["passwordHistory"] as? [[String: Any]] ?? []).enumerated() {
            guard let value = entry["value"] as? String else { continue }
            // Without a time, any distinct one keeps the entries apart in the list.
            let time = (entry["time"] as? TimeInterval).flatMap(StoredDate.fromTimestamp)
            item.details.passwordHistory.append(PasswordHistoryEntry(
                value: value, replacedAt: time ?? item.createdAt.addingTimeInterval(Double(index))))
        }
        item.overview.urls = sections.flatMap(\.fields).filter { $0.kind == .url }.map(\.value)
        return item
    }

    private mutating func file(_ attributes: [String: Any]) -> ItemField? {
        guard let id = attributes["documentId"] as? String else { return nil }
        let name = attributes["fileName"] as? String ?? "file"
        switch files.take(id: id) {
        case .success(let file):
            let field = ItemField(label: name, kind: .file)
            attached[field.id] = ImportedFile(name: name, archive: file.archive, path: file.path)
            return field
        case .failure(let problem):
            lost(problem.reason(name))
            return nil
        }
    }

    private mutating func convertField(_ source: [String: Any]) -> [ItemField] {
        let title = source["title"] as? String ?? ""
        guard let holder = source["value"] as? [String: Any], let (key, raw) = holder.first, !(raw is NSNull) else { return [] }
        let object = raw as? [String: Any]
        let text = (raw as? String) ?? (raw as? NSNumber)?.stringValue ?? ""

        func field(_ fallback: String, _ kind: FieldKind, _ value: String, purpose: FieldPurpose? = nil) -> [ItemField] {
            value.isEmpty ? [] : [ItemField(label: title.isEmpty ? fallback : title, kind: kind, value: value, purpose: purpose)]
        }

        switch key {
        case "concealed": return field("password", .concealed, text)
        case "totp": return field("one-time password", .otp, text)
        case "url": return field("website", .url, text)
        case "phone": return field("phone", .phone, text)
        case "email": return field("email", .email, object?["email_address"] as? String ?? text)
        case "creditCardNumber": return field("number", .concealed, text, purpose: .password)
        case "reference": return field("linked item", .linkedItem, text)
        case "date":
            guard let seconds = raw as? TimeInterval, abs(seconds) < 100_000_000_000 else { return field("date", .text, text) }
            return field("date", .date, OnePuxImporter.dateFormatter.string(from: Date(timeIntervalSince1970: seconds)))
        case "monthYear":
            guard let number = raw as? Int, number > 0 else { return [] }
            return field("month/year", .monthYear, String(format: "%04d-%02d", number / 100, number % 100))
        case "address":
            let parts = ["street", "city", "state", "zip", "country"].compactMap { object?[$0] as? String }.filter { !$0.isEmpty }
            return field("address", .address, parts.joined(separator: "\n"))
        case "file":
            return object.flatMap { file($0) }.map { [$0] } ?? []
        case "sshKey":
            let metadata = object?["metadata"] as? [String: Any] ?? [:]
            let type = metadata["keyType"] as? String ?? (metadata["keyType"] as? [String: Any])?["t"] as? String ?? ""
            return field("private key", .sshKey, object?["privateKey"] as? String ?? text, purpose: .password)
                + [("public key", metadata["publicKey"] as? String ?? ""), ("fingerprint", metadata["fingerprint"] as? String ?? ""), ("key type", type)]
                .filter { !$0.1.isEmpty }.map { ItemField(label: $0.0, kind: .text, value: $0.1) }
        case "ssoLogin":
            return field("sign in with", .signInWith, object?["provider"] as? String ?? text)
        default: // string, menu, gender, creditCardType, and types added later
            if object != nil || raw is [Any] {
                lost("The field “\(title.isEmpty ? key : title)” has a type Passwards doesn’t know.")
                return []
            }
            return field(key == "string" ? "text" : key, .text, text)
        }
    }
}

extension ItemDetails {
    /// Marks the fields that act as username and password, going by the names in
    /// the category's template. Imports don't say which they are, and without it
    /// the item has no subtitle and Watchtower can't check its password.
    mutating func assignPurposes(for category: Category) {
        for template in CategoryTemplates.template(for: category).flatMap(\.fields) {
            guard let purpose = template.purpose, firstField(withPurpose: purpose) == nil else { continue }
            for s in sections.indices {
                if let f = sections[s].fields.firstIndex(where: { $0.purpose == nil && $0.label.lowercased() == template.label.lowercased() }) {
                    sections[s].fields[f].purpose = purpose
                    break
                }
            }
        }
    }
}
