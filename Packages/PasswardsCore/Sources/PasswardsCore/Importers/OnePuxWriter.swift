import Foundation
import ZIPFoundation

/// Writes a .1pux file: the published format for other apps, plus an exact copy in
/// our own JSON (`OnePuxImporter.exactCopyName`) that our importer prefers.
/// Format: https://support.1password.com/1pux-format/
public enum OnePuxExport {
    /// Creates `url`, which must not exist yet. Returns the number of attached files
    /// written and those that couldn't be read. The caller deletes `url` if this throws.
    public static func write(
        _ vaults: [ExportedVault], attachments: AttachmentStore, accountID: String, email: String,
        to url: URL, progress: @Sendable (Double) -> Void = { _ in }
    ) async throws -> (fileCount: Int, issues: [ImportIssue]) {
        var writer = OnePuxWriter(attachments: attachments, accountID: accountID, email: email)
        return try await writer.write(vaults, to: url, progress: progress)
    }
}

struct OnePuxWriter {
    let attachments: AttachmentStore
    let accountID: String
    let email: String
    private var fileNames: [String: String] = [:]
    private var fileSizes: [String: Int] = [:]

    init(attachments: AttachmentStore, accountID: String, email: String) {
        self.attachments = attachments
        self.accountID = accountID
        self.email = email
    }

    mutating func write(_ vaults: [ExportedVault], to url: URL, progress: @Sendable (Double) -> Void) async throws -> (fileCount: Int, issues: [ImportIssue]) {
        let archive = try Archive(url: url, accessMode: .create)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try Self.add("export.attributes", try JSONSerialization.data(withJSONObject: [
            "version": 3, "description": "Passwards Unencrypted Export", "createdAt": Int(Date().timeIntervalSince1970),
        ] as [String: Any]), to: archive)

        var issues: [ImportIssue] = []
        let files = vaults.flatMap(\.items).flatMap { item in
            item.details.sections.flatMap(\.fields).filter { $0.kind == .file && !$0.value.isEmpty }.map { (item.overview.title, $0) }
                + [item.overview.iconAttachmentID].compactMap(\.self).map { (item.overview.title, ItemField(label: "icon", kind: .file, value: $0)) }
        }
        for (index, (title, field)) in files.enumerated() {
            try Task.checkCancellation()
            var file: (name: String, data: Data)?
            do {
                file = (try await attachments.metadata(attachmentID: field.value).filename, try await attachments.decrypt(attachmentID: field.value))
            } catch {
                guard await attachments.keyStore.isUnlocked else { throw ImportError.locked }
                issues.append(ImportIssue(.incomplete, item: title, reason: "The file in “\(field.label)” couldn’t be read, so it isn’t in the export."))
            }
            // Outside the `catch`: failing to write, say on a full disk, ends the export.
            if let file, fileNames[field.value] == nil {
                try Self.add(Self.path(field.value, file.name), file.data, to: archive)
                fileNames[field.value] = file.name
                fileSizes[field.value] = file.data.count
            }
            progress(Double(index + 1) / Double(files.count + 1))
        }

        let exactCopy = try Exporters.json(vaults: vaults, fileNames: fileNames)
        let data = try JSONSerialization.data(withJSONObject: exportData(vaults), options: [.sortedKeys, .withoutEscapingSlashes])
        try Task.checkCancellation()
        guard await attachments.keyStore.isUnlocked else { throw ImportError.locked }
        try Self.add("export.data", data, to: archive)
        try Self.add(OnePuxImporter.exactCopyName, exactCopy, to: archive)
        return (fileNames.count, issues)
    }

    private static func add(_ path: String, _ data: Data, to archive: Archive) throws {
        try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count), permissions: 0o600, compressionMethod: .deflate) { position, size in
            let start = data.startIndex + Int(position)
            return data[start..<min(start + size, data.endIndex)]
        }
    }

    private static func path(_ id: String, _ name: String) -> String {
        "files/\(id)__" + name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "\u{0}", with: "_")
    }

    // MARK: export.data

    func exportData(_ vaults: [ExportedVault]) -> [String: Any] {
        ["accounts": [[
            "attrs": ["accountName": email, "name": email, "avatar": "", "email": email, "uuid": accountID, "domain": ""],
            "vaults": vaults.map { exported in
                [
                    "attrs": [
                        "uuid": exported.vault.id, "desc": exported.vault.attributes.description ?? "",
                        "avatar": "", "name": exported.vault.attributes.name, "type": "U",
                    ],
                    "items": exported.items.map(itemData),
                ] as [String: Any]
            },
        ] as [String: Any]]]
    }

    private func itemData(_ item: VaultItem) -> [String: Any] {
        let category = item.overview.category
        let fields = item.details.sections.flatMap(\.fields)
        var placed: Set<UUID> = []
        var details: [String: Any] = [
            "notesPlain": item.details.notes,
            "passwordHistory": item.details.passwordHistory.map { ["value": $0.value, "time": Int($0.replacedAt.timeIntervalSince1970)] as [String: Any] },
        ]

        // Username, password, websites and the document have places of their own.
        var loginFields: [[String: Any]] = []
        for (purpose, name, type) in [(FieldPurpose.username, "username", "T"), (.password, "password", "P")] {
            guard let field = fields.first(where: { $0.purpose == purpose }), !field.value.isEmpty else { continue }
            if category == .login {
                loginFields.append(["value": field.value, "id": "", "name": name, "fieldType": type, "designation": name])
                placed.insert(field.id)
            } else if category == .password, purpose == .password {
                details["password"] = field.value
                placed.insert(field.id)
            }
        }
        details["loginFields"] = loginFields
        if category == .login || category == .password, let first = item.details.sections.first, first.title.isEmpty {
            placed.formUnion(first.fields.filter { $0.kind == .url }.map(\.id))
        }
        if category == .document, let file = fields.first(where: { $0.kind == .file && fileNames[$0.value] != nil }) {
            details["documentAttributes"] = fileData(file.value)
            placed.insert(file.id)
        }

        details["sections"] = item.details.sections.compactMap { section -> [String: Any]? in
            let fields = section.fields.filter { !placed.contains($0.id) }.compactMap { field -> [String: Any]? in
                guard let value = value(of: field, in: item) else { return nil }
                return [
                    "title": field.label, "id": field.id.uuidString, "value": value,
                    "guarded": false, "multiline": field.value.contains("\n"), "dontGenerate": false,
                    "inputTraits": ["keyboard": "default", "correction": "default", "capitalization": "default"],
                ]
            }
            return fields.isEmpty ? nil : ["title": section.title, "name": "Section_\(section.id.uuidString)", "fields": fields]
        }

        return [
            "uuid": item.id,
            "favIndex": item.overview.isFavorite ? 1 : 0,
            "createdAt": Int(item.createdAt.timeIntervalSince1970),
            "updatedAt": Int(item.updatedAt.timeIntervalSince1970),
            "state": item.overview.isArchived ? "archived" : "active",
            "categoryUuid": OnePuxImporter.categories.first { $0.value == category }?.key ?? "003",
            "details": details,
            "overview": [
                "subtitle": item.overview.subtitle,
                "title": item.overview.title,
                "url": item.overview.allWebsites.first ?? "",
                "urls": fields.filter { $0.kind == .url && !$0.value.isEmpty }.map { ["label": $0.label, "url": $0.value] },
                "tags": item.overview.tags,
            ] as [String: Any],
        ]
    }

    private func fileData(_ id: String) -> [String: Any] {
        ["fileName": fileNames[id] ?? "", "documentId": id, "decryptedSize": fileSizes[id] ?? 0]
    }

    /// The field's value under its 1PUX type; nil when there is none.
    private func value(of field: ItemField, in item: VaultItem) -> [String: Any]? {
        let value = field.value
        if value.isEmpty { return nil }
        switch field.kind {
        case .text: return ["string": value]
        case .concealed where item.overview.category == .creditCard && field.purpose == .password: return ["creditCardNumber": value]
        case .concealed, .unknown: return ["concealed": value]
        case .email: return ["email": ["email_address": value, "provider": NSNull()] as [String: Any]]
        case .url: return ["url": value]
        case .phone: return ["phone": value]
        case .otp: return ["totp": value]
        case .address: return ["address": ["street": value, "city": "", "country": "", "zip": "", "state": ""]]
        case .linkedItem: return ["reference": value]
        case .signInWith: return ["ssoLogin": ["provider": value]]
        case .file: return fileNames[value] == nil ? nil : ["file": fileData(value)]
        case .date:
            guard let date = OnePuxImporter.dateFormatter.date(from: value) else { return ["string": value] }
            return ["date": Int(date.timeIntervalSince1970) + 43_200] // noon, so no time zone changes the day
        case .monthYear:
            let parts = value.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 2, (1...12).contains(parts[1]) else { return ["string": value] }
            return ["monthYear": parts[0] * 100 + parts[1]]
        case .sshKey:
            var metadata = ["privateKey": value]
            if let key = try? SSHKey.parse(value) {
                metadata["publicKey"] = key.authorizedKeyLine
                metadata["fingerprint"] = key.fingerprintSHA256
                metadata["keyType"] = key.algorithm.rawValue
            }
            return ["sshKey": ["privateKey": value, "metadata": metadata] as [String: Any]]
        }
    }
}
