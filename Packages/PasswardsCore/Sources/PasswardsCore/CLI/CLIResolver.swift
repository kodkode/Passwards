import Foundation

/// Finds what a CLI request is asking for. Pure, so every rule is testable. A name
/// that fits more than one thing is an error, never a guess: the wrong item's
/// secret must not end up in someone's script.
public struct CLIResolver: Sendable {
    private let vaults: [Vault]
    /// Archived and deleted items are left out.
    private let items: [ItemSummary]

    public init(vaults: [Vault], items: [ItemSummary]) {
        self.vaults = vaults
        self.items = items
            .filter { Self.isOffered($0.overview, trashedAt: $0.trashedAt) }
            .sorted { $0.overview.title.localizedStandardCompare($1.overview.title) == .orderedAscending }
    }

    private static func isOffered(_ overview: ItemOverview, trashedAt: Date?) -> Bool {
        trashedAt == nil && !overview.isArchived
    }

    // MARK: Lists

    public func vaultList() -> [CLIVaultSummary] {
        vaults.map { CLIVaultSummary(id: $0.id, name: $0.attributes.name) }
    }

    public func itemList(_ request: CLIRequest) throws(CLIFailure) -> [CLIItemSummary] {
        var found = items
        if let name = request.vault {
            let id = try vault(name).id
            found.removeAll { $0.vaultID != id }
        }
        if let name = request.category {
            let category = try Self.category(name)
            found.removeAll { $0.overview.category != category }
        }
        if let tag = request.tag?.lowercased() {
            found.removeAll { item in
                !item.overview.tags.contains { $0.lowercased() == tag || $0.lowercased().hasPrefix(tag + "/") }
            }
        }
        if request.favorite == true { found.removeAll { !$0.overview.isFavorite } }
        return found.map(summary)
    }

    public func summary(_ item: ItemSummary) -> CLIItemSummary {
        CLIItemSummary(
            id: item.id, title: item.overview.title, username: item.overview.subtitle,
            category: item.overview.category.rawValue,
            vault: CLIVaultSummary(id: item.vaultID, name: vaults.first { $0.id == item.vaultID }?.attributes.name ?? ""),
            tags: item.overview.tags, favorite: item.overview.isFavorite)
    }

    /// Accepts "SSH Key", "ssh-key", "sshKey"…
    private static func category(_ name: String) throws(CLIFailure) -> Category {
        func simplified(_ text: String) -> String { text.lowercased().filter(\.isLetter) }
        let wanted = simplified(name)
        if let match = Category.allCases.first(where: { simplified($0.rawValue) == wanted || simplified($0.displayName) == wanted }) {
            return match
        }
        let names = Category.allCases.map(\.displayName).sorted().joined(separator: ", ")
        throw CLIFailure(.usage, "There is no category “\(name)”. Categories: \(names).")
    }

    // MARK: One vault, one item

    private func vault(_ name: String) throws(CLIFailure) -> Vault {
        if let match = vaults.first(where: { $0.id.isSame(as: name) }) { return match }
        let matches = vaults.filter { $0.attributes.name.isSame(as: name) }
        guard let match = matches.first else {
            throw CLIFailure(.notFound, "There is no vault “\(name)”. Vaults: \(vaults.map(\.attributes.name).joined(separator: ", ")).")
        }
        guard matches.count == 1 else {
            throw CLIFailure(.ambiguous, "More than one vault is named “\(name)”. Use an ID instead:\n" + matches.map { "  \($0.id)" }.joined(separator: "\n"))
        }
        return match
    }

    public func item(_ name: String, vault vaultName: String?) throws(CLIFailure) -> ItemSummary {
        var candidates = items
        var place = ""
        if let vaultName {
            let vault = try vault(vaultName)
            candidates.removeAll { $0.vaultID != vault.id }
            place = " in the vault “\(vault.attributes.name)”"
        }
        if let match = candidates.first(where: { $0.id.isSame(as: name) }) { return match }
        let matches = candidates.filter { $0.overview.title.isSame(as: name) }
        guard let match = matches.first else {
            let similar = candidates.filter { $0.overview.title.localizedCaseInsensitiveContains(name) }.prefix(5)
            let hint = similar.isEmpty ? "" : " Similar titles: " + similar.map { "“\($0.overview.title)”" }.joined(separator: ", ") + "."
            throw CLIFailure(.notFound, "There is no item titled “\(name)”\(place).\(hint)")
        }
        guard matches.count == 1 else {
            let list = matches.map { item in
                let details = summary(item)
                return "  \(item.id)  \(details.vault.name)" + (details.username.isEmpty ? "" : "  \(details.username)")
            }
            throw CLIFailure(.ambiguous, "More than one item is titled “\(name)”\(place). Name the vault or use an ID:\n" + list.joined(separator: "\n"))
        }
        return match
    }

    /// Answers `get`. `approve` is given the words for the prompt, and throws unless the
    /// user agrees. Read once before asking, so the prompt names what will be read and a
    /// mistake needs no Touch ID; once after, for the values as they are then.
    @MainActor
    public func get(_ request: CLIRequest, app: String, read: @MainActor (String) async -> VaultItem?,
                    approve: @MainActor (CLIItemSummary, String) async throws -> Void) async throws -> CLIResponse {
        guard let name = request.item, !name.isEmpty else { throw CLIFailure(.usage, "Name an item.") }
        let found = try item(name, vault: request.vault)
        let shown = summary(found)
        let selection = request.selection ?? .primary

        func fields() async throws -> [CLIFieldValue] {
            guard let item = await read(found.id) else {
                throw CLIFailure(.failed, "Couldn’t open “\(shown.title)”.")
            }
            // It may have changed since the list was made, above all while the user was being asked.
            guard Self.isOffered(item.overview, trashedAt: item.trashedAt), item.vaultID == found.vaultID else {
                throw CLIFailure(.notFound, "“\(shown.title)” was just archived, deleted or moved.")
            }
            return try Self.fields(selection, of: item.details, category: item.overview.category,
                                   needsValues: request.needsValues ?? false)
        }
        try await approve(shown, Self.promptReason(app: app, selection: selection, fields: try await fields(), item: shown))
        return CLIResponse(item: shown, fields: try await fields())
    }

    // MARK: Fields

    /// Reads the fields `selection` asks for. One-time password fields give the
    /// current code; only `otp-secret` gives the setup secret. Fails if all named fields
    /// are empty, or with `needsValues` if any is.
    public static func fields(_ selection: CLIRequest.Selection, of details: ItemDetails,
                              category: Category, at date: Date = Date(),
                              needsValues: Bool = false) throws(CLIFailure) -> [CLIFieldValue] {
        let all = details.sections.flatMap { section in section.fields.map { Located(field: $0, section: section) } }
        switch selection {
        case .primary:
            guard let field = all.first(where: { $0.field.purpose == .password && !$0.field.value.isEmpty }) else {
                throw CLIFailure(.notFound, "This item has no password. Name a field instead. " + available(all))
            }
            return [try value(of: field, attribute: nil, at: date)]
        case .oneTimePassword:
            let codes = all.filter { $0.field.kind == .otp && !$0.field.value.isEmpty }
            guard let code = codes.first else { throw CLIFailure(.notFound, "This item has no one-time password.") }
            guard codes.count == 1 else {
                throw CLIFailure(.ambiguous, "This item has more than one one-time password. Name one of them: \(codes.map { "“\($0.field.label)”" }.joined(separator: ", ")).")
            }
            return [try value(of: code, attribute: .otp, at: date)]
        case .fields(let names, let section, let attribute):
            var found: [CLIFieldValue] = []
            for name in names {
                if name.isSame(as: "notes"), section == nil, !all.contains(where: { $0.field.label.isSame(as: name) }) {
                    guard attribute == nil else { throw CLIFailure(.usage, "Notes can’t be read with “?”. Leave that part out.") }
                    found.append(notes(details))
                } else {
                    let field = try locate(name, section: section, in: all, category: category)
                    found.append(try value(of: field, attribute: attribute, at: date))
                }
            }
            // A script would carry on with an empty secret, so say so instead.
            if needsValues { try refuseEmpty(found) }
            guard found.contains(where: { !$0.value.isEmpty }) else {
                throw CLIFailure(.notFound, "“\(names.joined(separator: "”, “"))” is empty.")
            }
            return found
        case .all:
            var found: [CLIFieldValue] = []
            for located in all where !located.field.value.isEmpty {
                // One unusable one-time password must not hide the rest of the item.
                if let value = try? value(of: located, attribute: nil, at: date) { found.append(value) }
            }
            return details.notes.isEmpty ? found : found + [notes(details)]
        }
    }

    static func refuseEmpty(_ fields: [CLIFieldValue]) throws(CLIFailure) {
        var names: [String] = []
        for field in fields where field.value.isEmpty {
            let name = (field.label.isEmpty ? field.id : field.label).singleLine
            if !names.contains(name) { names.append(name) }
        }
        guard !names.isEmpty else { return }
        throw CLIFailure(.notFound, "“\(names.joined(separator: "”, “"))” \(names.count == 1 ? "is" : "are") empty.")
    }

    private struct Located {
        let field: ItemField
        let section: ItemSection
    }

    private static func locate(_ name: String, section: String?, in all: [Located], category: Category) throws(CLIFailure) -> Located {
        var fields = all
        if let section {
            fields.removeAll { !$0.section.title.isSame(as: section) && !$0.section.id.uuidString.isSame(as: section) }
            guard !fields.isEmpty else { throw CLIFailure(.notFound, "This item has no section “\(section)”.") }
        }
        if let match = fields.first(where: { $0.field.id.uuidString.isSame(as: name) }) { return match }
        var matches = fields.filter { $0.field.label.isSame(as: name) }
        // An imported login may label these two differently.
        if matches.isEmpty, [.login, .password].contains(category) {
            matches = fields.filter { $0.field.purpose == FieldPurpose(rawValue: name.lowercased()) }
        }
        guard let match = matches.first else {
            throw CLIFailure(.notFound, "This item has no field “\(name)”. " + available(fields))
        }
        guard matches.count == 1 else {
            let list = matches.map { "  \($0.field.id.uuidString)  \($0.section.title.isEmpty ? "(no section)" : $0.section.title)" }
            throw CLIFailure(.ambiguous, "More than one field is named “\(name)”. Name the section, as in op://vault/item/section/field, or use an ID:\n" + list.joined(separator: "\n"))
        }
        return match
    }

    private static func available(_ fields: [Located]) -> String {
        let labels = fields.filter { !$0.field.value.isEmpty }.map(\.field.label)
        return labels.isEmpty ? "All its fields are empty." : "Fields: \(labels.joined(separator: ", "))."
    }

    private static func value(of located: Located, attribute: SecretReference.Attribute?, at date: Date) throws(CLIFailure) -> CLIFieldValue {
        let field = located.field
        var value = field.value
        switch field.kind {
        case .file:
            throw CLIFailure(.failed, "“\(field.label)” is a file. Save it from the app instead.")
        case .sshKey where attribute == .openSSH && !value.isEmpty:
            do {
                value = try SSHKey.parse(value).openSSHPrivateKey().trimmingCharacters(in: .newlines)
            } catch {
                throw CLIFailure(.failed, "“\(field.label)” can’t be used: \(error.localizedDescription)")
            }
        case _ where attribute == .openSSH:
            guard field.kind == .sshKey else { throw CLIFailure(.usage, "“\(field.label)” isn’t an SSH private key.") }
        case .otp where attribute != .otpSecret && !value.isEmpty:
            guard let generator = TOTPGenerator(userInput: value) else {
                throw CLIFailure(.failed, "The one-time password “\(field.label)” isn’t set up correctly.")
            }
            value = generator.code(at: date)
        case .otp: break
        default:
            guard attribute == nil else { throw CLIFailure(.usage, "“\(field.label)” isn’t a one-time password.") }
        }
        return CLIFieldValue(
            id: field.id.uuidString, label: field.label,
            section: located.section.title.isEmpty ? nil : located.section.title,
            type: attribute == .otpSecret ? "otpSecret" : field.kind.name, value: value)
    }

    private static func notes(_ details: ItemDetails) -> CLIFieldValue {
        CLIFieldValue(id: "notes", label: "notes", section: nil, type: "text", value: details.notes)
    }

    /// Completes "Passwards is trying to …" in the approval prompt.
    public static func promptReason(app: String, selection: CLIRequest.Selection, fields: [CLIFieldValue],
                                    item: CLIItemSummary) -> String {
        let what = switch selection {
        case .all: "every field, secrets included,"
        case .oneTimePassword: "the current one-time password"
        case .primary, .fields:
            "the " + fields.map { $0.type == "otpSecret" ? "one-time password setup secret (\($0.label.short))" : $0.label.short }
                .formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
        }
        return "let \(app.short) read \(what) of “\(item.title.short)” in the vault “\(item.vault.name.short)”"
    }

    // MARK: Secret references

    /// The reference for a field, for a "Copy Secret Reference" action. Uses names
    /// where they are unique and can be written in a reference, IDs elsewhere.
    public func reference(to field: ItemField, in item: VaultItem) -> SecretReference {
        func isUnique(_ name: String, among names: [String]) -> Bool {
            SecretReference.canHold(name) && names.count { $0.isSame(as: name) } == 1
        }
        let vault = vaults.first { $0.id == item.vaultID }
        let vaultName = vault.map(\.attributes.name) ?? ""
        let title = item.overview.title
        let labels = item.details.sections.flatMap(\.fields).map(\.label)
        let section = item.details.sections.first { $0.fields.contains { $0.id == field.id } }

        var reference = SecretReference(
            vault: isUnique(vaultName, among: vaults.map(\.attributes.name)) ? vaultName : item.vaultID,
            item: isUnique(title, among: items.filter { $0.vaultID == item.vaultID }.map(\.overview.title)) ? title : item.id,
            field: field.label)
        if let section, isUnique(section.title, among: item.details.sections.map(\.title)),
           isUnique(field.label, among: section.fields.map(\.label)) {
            reference.section = section.title
        } else if !isUnique(field.label, among: labels) {
            reference.field = field.id.uuidString
        }
        if field.kind == .otp { reference.attribute = .otp }
        return reference
    }
}

private extension String {
    func isSame(as other: String) -> Bool { compare(other, options: .caseInsensitive) == .orderedSame }

    /// For the system prompt, which has little room.
    var short: String {
        let line = singleLine
        return line.count > 60 ? line.prefix(59) + "…" : line
    }
}

private extension FieldKind {
    var name: String {
        guard let data = try? JSONEncoder().encode([self]),
              let names = try? JSONDecoder().decode([String].self, from: data) else { return "unknown" }
        return names[0]
    }
}
