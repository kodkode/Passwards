import Foundation

/// Changes the editor makes to an item's fields and sections, always by ID: an index
/// may be out of date by the time a popover or a drag uses it.
extension ItemDetails {
    public func field(_ id: UUID) -> ItemField? {
        sections.lazy.flatMap(\.fields).first { $0.id == id }
    }

    public mutating func updateField(_ id: UUID, _ change: (inout ItemField) -> Void) {
        guard let place = sections.place(of: id) else { return }
        change(&sections[place.section].fields[place.field])
    }

    /// Adds `field` at the end of a section, or in a new one if the item has none.
    public mutating func add(_ field: ItemField, to sectionID: UUID?) {
        if let index = sections.firstIndex(where: { $0.id == sectionID }) {
            sections[index].fields.append(field)
        } else {
            sections.append(ItemSection(fields: [field]))
        }
    }

    /// Adds a file: into the first empty file field of a Document's own, else a new field.
    /// Returns the field it belongs to. `taken` are fields with a file still to be saved.
    public mutating func addFileField(to sectionID: UUID?, taken: Set<UUID>) -> UUID {
        if let empty = sections.lazy.flatMap(\.fields).first(where: { $0.kind == .file && $0.value.isEmpty && !taken.contains($0.id) }) {
            return empty.id
        }
        let field = ItemField(label: "file", kind: .file)
        add(field, to: sectionID ?? sections.first { $0.kind == nil }?.id)
        return field.id
    }

    /// Adds an empty question to the item's security questions, which have a section of
    /// their own. Returns its field.
    public mutating func addSecurityQuestion() -> UUID {
        let field = ItemField(label: "", kind: .concealed)
        if let index = sections.firstIndex(where: { $0.kind == .securityQuestions }) {
            sections[index].fields.append(field)
        } else {
            sections.append(ItemSection(title: "Security Questions", fields: [field], kind: .securityQuestions))
        }
        return field.id
    }

    public mutating func removeField(_ id: UUID) {
        guard let place = sections.place(of: id) else { return }
        sections[place.section].fields.remove(at: place.field)
        if sections[place.section].fields.isEmpty, sections[place.section].kind == .securityQuestions {
            sections.remove(at: place.section)
        }
        dropLostAlert()
    }

    public mutating func removeSection(_ id: UUID) {
        sections.removeAll { $0.id == id }
        dropLostAlert()
    }

    private mutating func dropLostAlert() {
        if let alert = expiryAlert, field(alert.fieldID) == nil { expiryAlert = nil }
    }

    /// Removes what was added in the editor but never filled in. File fields stay: a new
    /// file gets its value only when it is stored.
    public mutating func tidy() {
        func isBlank(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        for index in sections.indices {
            sections[index].fields.removeAll { $0.purpose == nil && $0.kind != .file && isBlank($0.label) && $0.value.isEmpty }
        }
        sections.removeAll { $0.fields.isEmpty && isBlank($0.title) }
        sections.removeAll { $0.kind == .securityQuestions && $0.fields.isEmpty }
        if let place = location, isBlank(place.address), place.latitude == nil {
            location = nil
        }
        dropLostAlert()
    }
}

extension ItemSection {
    /// Holds main fields, so it can't be removed, nor moved while it is the first.
    public var isBuiltIn: Bool { fields.contains { $0.purpose != nil } }

    /// How many fields at the top stay where they are (username, password).
    public var pinnedCount: Int { fields.prefix { $0.purpose != nil }.count }
}

extension [ItemSection] {
    public func place(of fieldID: UUID) -> (section: Int, field: Int)? {
        for (section, value) in enumerated() {
            if let field = value.fields.firstIndex(where: { $0.id == fieldID }) { return (section, field) }
        }
        return nil
    }

    /// Moves a field to where `target` is, which may be in another section.
    public mutating func moveField(_ id: UUID, onto target: UUID) {
        guard id != target, let from = place(of: id), let to = place(of: target) else { return }
        moveField(from: from, to: to)
    }

    public mutating func moveField(_ id: UUID, toEndOf sectionID: UUID) {
        guard let from = place(of: id), let section = firstIndex(where: { $0.id == sectionID }) else { return }
        moveField(from: from, to: (section, self[section].fields.count - (from.section == section ? 1 : 0)))
    }

    /// One place up (-1) or down (1), into the next section at the ends. For the
    /// keyboard and VoiceOver.
    public mutating func moveField(_ id: UUID, by step: Int) {
        guard let from = place(of: id) else { return }
        let next = from.field + step
        if next >= self[from.section].pinnedCount, next < self[from.section].fields.count {
            return moveField(from: from, to: (from.section, next))
        }
        var section = from.section + step
        while indices.contains(section), self[section].kind != self[from.section].kind { section += step }
        guard indices.contains(section) else { return }
        moveField(from: from, to: (section, step < 0 ? self[section].fields.count : 0))
    }

    private mutating func moveField(from: (section: Int, field: Int), to: (section: Int, field: Int)) {
        // A question stays a question, and the main fields stay on top.
        guard self[from.section].kind == self[to.section].kind, self[from.section].fields[from.field].purpose == nil else { return }
        let field = self[from.section].fields.remove(at: from.field)
        let place = Swift.max(to.field, self[to.section].pinnedCount)
        self[to.section].fields.insert(field, at: Swift.min(place, self[to.section].fields.count))
    }

    public mutating func moveSection(_ id: UUID, onto target: UUID) {
        guard let from = firstIndex(where: { $0.id == id }), let to = firstIndex(where: { $0.id == target }),
              canMove(from: from, to: to) else { return }
        insert(remove(at: from), at: to)
    }

    public mutating func moveSection(_ id: UUID, by step: Int) {
        guard let from = firstIndex(where: { $0.id == id }), canMove(from: from, to: from + step) else { return }
        insert(remove(at: from), at: from + step)
    }

    /// The main fields' section keeps its place at the top.
    private func canMove(from: Int, to: Int) -> Bool {
        from != to && indices.contains(to) && !([from, to].contains(0) && self[0].isBuiltIn)
    }
}

extension VaultItem {
    /// The public key, fingerprint and type of an SSH Key item, which follow from its
    /// private key. Without a private key, ones filled in by hand are ordinary fields.
    public func isDerivedFromSSHKey(_ field: ItemField) -> Bool {
        let label = field.label.lowercased()
        guard overview.category == .sshKey, field.kind == .text, field.purpose == nil,
              ["public key", "fingerprint", "key type"].contains(label),
              // One the user adds with the same name is not it.
              details.sections.lazy.flatMap(\.fields).first(where: { $0.label.lowercased() == label })?.id == field.id
        else { return false }
        return field.value.isEmpty || details.firstField(ofKind: .sshKey)?.value.isEmpty == false
    }
}
