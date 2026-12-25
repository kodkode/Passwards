import Foundation

/// Reads our own JSON export and Bitwarden's unencrypted one.
enum JSONImporter {
    static func importJSON(data: Data) throws -> ImportBatch {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ImportError.malformed
        }
        if root["format"] as? String == "passwards-export" { return try passwards(data) }
        if root["encrypted"] as? Bool == true { throw ImportError.encryptedExport }
        if let items = root["items"] as? [[String: Any]] { return bitwarden(items, root: root) }
        throw ImportError.unknownFormat
    }

    // MARK: Passwards

    /// Lets one unreadable item be skipped instead of failing the whole file.
    private struct Lossy<Value: Decodable>: Decodable {
        var value: Value?
        init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
    }

    private struct Document: Decodable {
        struct Vault: Decodable {
            var name: String
            var attributes: VaultAttributes?
            var items: [Lossy<Exporters.DocumentItem>]
        }
        var version: Int
        var vaults: [Vault]
    }

    /// `files`: the attached files, when the JSON comes from inside a 1PUX file.
    static func passwards(_ data: Data, files: OnePuxImporter.ArchivedFiles? = nil) throws -> ImportBatch {
        var files = files
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            guard let date = Exporters.parseDate(try container.decode(String.self)) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a date")
            }
            return date
        }
        guard let document = try? decoder.decode(Document.self, from: data) else { throw ImportError.malformed }

        var batch = ImportBatch()
        for vault in document.vaults {
            var imported = ImportedVault(attributes: vault.attributes ?? VaultAttributes(name: vault.name))
            for (index, entry) in vault.items.enumerated() {
                try Task.checkCancellation()
                guard let source = entry.value else {
                    batch.issues.append(ImportIssue(.skipped, item: "Item \(index + 1) in \(vault.name)", reason: "This item couldn’t be read."))
                    continue
                }
                var item = VaultItem(id: source.id, vaultID: "", overview: source.overview, details: source.details,
                                     createdAt: source.createdAt, updatedAt: source.updatedAt)
                item.details.removeFields { field in
                    guard field.kind == .file, !field.value.isEmpty else { return false }
                    let name = source.files?[field.value] ?? field.label
                    switch files?.take(id: field.value) {
                    case .success(let file):
                        imported.files[source.id, default: [:]][field.id] = ImportedFile(name: name, archive: file.archive, path: file.path)
                        return false
                    case .failure(let problem):
                        batch.issues.append(ImportIssue(.incomplete, item: source.overview.title, reason: problem.reason(name)))
                    case nil:
                        batch.issues.append(ImportIssue(.incomplete, item: source.overview.title, reason:
                            "“\(name)” isn’t included: JSON exports don’t contain attached files."))
                    }
                    return true
                }
                if let icon = item.overview.iconAttachmentID {
                    item.overview.iconAttachmentID = nil // the writer stores a new one
                    if case .success(let file) = files?.take(id: icon) {
                        imported.icons[source.id] = ImportedFile(name: "icon.png", archive: file.archive, path: file.path)
                    } else {
                        batch.issues.append(ImportIssue(.incomplete, item: source.overview.title, reason: "Its custom icon isn’t in the file."))
                    }
                }
                imported.items.append(item)
            }
            batch.vaults.append(imported)
        }
        return batch
    }

    // MARK: Bitwarden

    private static func bitwarden(_ items: [[String: Any]], root: [String: Any]) -> ImportBatch {
        var folders: [String: String] = [:]
        for folder in (root["folders"] as? [[String: Any]] ?? []) + (root["collections"] as? [[String: Any]] ?? []) {
            if let id = folder["id"] as? String, let name = folder["name"] as? String { folders[id] = name }
        }
        var vault = ImportedVault(attributes: VaultAttributes(name: "Bitwarden"))
        var issues: [ImportIssue] = []
        for source in items {
            var converter = BitwardenItem(source: source)
            var item = converter.convert()
            let ids = [source["folderId"] as? String].compactMap(\.self) + (source["collectionIds"] as? [String] ?? [])
            item.overview.tags = ids.compactMap { folders[$0] }
            vault.items.append(item)
            issues += converter.issues
        }
        return ImportBatch(vaults: [vault], issues: issues)
    }

    private struct BitwardenItem {
        let source: [String: Any]
        var issues: [ImportIssue] = []

        init(source: [String: Any]) { self.source = source }

        mutating func convert() -> VaultItem {
            var item = VaultItem(id: source["id"] as? String ?? UUID().uuidString, vaultID: "")
            let title = Self.text(source["name"])
            item.overview.title = title.isEmpty ? "Untitled" : title
            item.overview.isFavorite = source["favorite"] as? Bool ?? false
            item.overview.isArchived = !Self.text(source["archivedDate"]).isEmpty
            item.details.notes = Self.text(source["notes"])
            if let created = Exporters.parseDate(Self.text(source["creationDate"])) { item.createdAt = created }
            if let edited = Exporters.parseDate(Self.text(source["revisionDate"])) { item.updatedAt = edited }
            if !Self.text(source["deletedDate"]).isEmpty { item.markDeleted(&issues) }

            var main: [ItemField] = []
            switch source["type"] as? Int {
            case 1:
                item.overview.category = .login
                let login = source["login"] as? [String: Any] ?? [:]
                add(&main, "username", login["username"], purpose: .username)
                add(&main, "password", login["password"], .concealed, purpose: .password)
                add(&main, "one-time password", login["totp"], .otp)
                for uri in login["uris"] as? [[String: Any]] ?? [] { add(&main, "website", uri["uri"], .url) }
                if let keys = login["fido2Credentials"] as? [Any], !keys.isEmpty {
                    issues.append(ImportIssue(.incomplete, item: item.overview.title, reason: "Its passkey was left out: Passwards can’t store passkeys."))
                }
            case 2:
                item.overview.category = .secureNote
            case 3:
                item.overview.category = .creditCard
                let card = source["card"] as? [String: Any] ?? [:]
                add(&main, "cardholder name", card["cardholderName"], purpose: .username)
                add(&main, "type", card["brand"])
                add(&main, "number", card["number"], .concealed, purpose: .password)
                add(&main, "verification number", card["code"], .concealed)
                if let year = Int(Self.text(card["expYear"])), let month = Int(Self.text(card["expMonth"])) {
                    add(&main, "expiry date", String(format: "%04d-%02d", year < 100 ? year + 2000 : year, month), .monthYear)
                } else {
                    add(&main, "expiry month", card["expMonth"])
                    add(&main, "expiry year", card["expYear"])
                }
            case 4:
                item.overview.category = .identity
                let identity = source["identity"] as? [String: Any] ?? [:]
                add(&main, "title", identity["title"])
                add(&main, "first name", identity["firstName"], purpose: .username)
                add(&main, "middle name", identity["middleName"])
                add(&main, "last name", identity["lastName"])
                add(&main, "company", identity["company"])
                add(&main, "email", identity["email"], .email)
                add(&main, "default phone", identity["phone"], .phone)
                let address = ["address1", "address2", "address3", "city", "state", "postalCode", "country"]
                    .map { Self.text(identity[$0]) }.filter { !$0.isEmpty }.joined(separator: "\n")
                add(&main, "address", address, .address)
                add(&main, "username", identity["username"])
                add(&main, "social security number", identity["ssn"], .concealed)
                add(&main, "passport number", identity["passportNumber"], .concealed)
                add(&main, "license number", identity["licenseNumber"], .concealed)
            case 5:
                item.overview.category = .sshKey
                let key = source["sshKey"] as? [String: Any] ?? [:]
                add(&main, "private key", key["privateKey"], .sshKey, purpose: .password)
                add(&main, "public key", key["publicKey"])
                add(&main, "fingerprint", key["keyFingerprint"] ?? key["fingerprint"])
            default:
                item.overview.category = .secureNote
                issues.append(ImportIssue(.incomplete, item: item.overview.title, reason: "This kind of item is unknown, so only its notes and extra fields came across."))
            }

            var extra: [ItemField] = []
            for field in source["fields"] as? [[String: Any]] ?? [] {
                let label = Self.text(field["name"]).isEmpty ? "field" : Self.text(field["name"])
                switch field["type"] as? Int {
                case 1: add(&extra, label, field["value"], .concealed)
                case 3: break // points at this item's own username or password
                default: add(&extra, label, field["value"])
                }
            }
            if !main.isEmpty { item.details.sections.append(ItemSection(fields: main)) }
            if !extra.isEmpty { item.details.sections.append(ItemSection(title: "Other Details", fields: extra)) }
            for entry in source["passwordHistory"] as? [[String: Any]] ?? [] {
                guard let old = entry["password"] as? String, !old.isEmpty else { continue }
                let date = Exporters.parseDate(Self.text(entry["lastUsedDate"])) ?? item.updatedAt
                item.details.passwordHistory.append(PasswordHistoryEntry(value: old, replacedAt: date))
            }
            return item
        }

        private static func text(_ value: Any?) -> String {
            (value as? String) ?? (value as? NSNumber)?.stringValue ?? ""
        }

        private func add(_ fields: inout [ItemField], _ label: String, _ value: Any?, _ kind: FieldKind = .text, purpose: FieldPurpose? = nil) {
            let value = Self.text(value)
            if !value.isEmpty { fields.append(ItemField(label: label, kind: kind, value: value, purpose: purpose)) }
        }
    }
}

extension VaultItem {
    /// For an item that was in the other app's trash. Its 30 days in Recently Deleted
    /// start now, or an old one would be erased at the next launch.
    mutating func markDeleted(_ issues: inout [ImportIssue]) {
        trashedAt = Date()
        issues.append(ImportIssue(.incomplete, item: overview.title, reason: "It was deleted in the other app, so it is now in Recently Deleted."))
    }
}

extension ItemDetails {
    /// Removes the fields `shouldRemove` picks. Sections keep their place.
    mutating func removeFields(where shouldRemove: (ItemField) -> Bool) {
        for index in sections.indices { sections[index].fields.removeAll(where: shouldRemove) }
    }
}
