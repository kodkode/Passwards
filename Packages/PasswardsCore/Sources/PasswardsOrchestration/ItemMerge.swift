import Foundation
import PasswardsCore

/// Three-way merge for saving an edit over an item that changed since the editor
/// opened (a sync, or the favorite star). Only what the user changed in the editor
/// overrides the stored item; everything else keeps its newer stored value. Without
/// this, saving a note could silently write an old password back.
public enum ItemMerge {
    public static func merge(edited: VaultItem, base: VaultItem, current: VaultItem) -> VaultItem {
        var result = current
        result.trashedAt = edited.trashedAt

        let (e, b, c) = (edited.overview, base.overview, current.overview)
        result.overview.title = pick(e.title, b.title, c.title)
        result.overview.tags = mergeTags(edited: e.tags, base: b.tags, current: c.tags)
        result.overview.isFavorite = pick(e.isFavorite, b.isFavorite, c.isFavorite)
        result.overview.isArchived = pick(e.isArchived, b.isArchived, c.isArchived)
        result.overview.category = pick(e.category, b.category, c.category)
        result.overview.watchtowerExclusions = pick(e.watchtowerExclusions, b.watchtowerExclusions, c.watchtowerExclusions)
        result.overview.iconSymbol = pick(e.iconSymbol, b.iconSymbol, c.iconSymbol)
        result.overview.iconColor = pick(e.iconColor, b.iconColor, c.iconColor)
        result.overview.iconAttachmentID = pick(e.iconAttachmentID, b.iconAttachmentID, c.iconAttachmentID)
        // subtitle / urls / hasOTP / strengthBucket are derived: reconcileOverview.
        // autofillRules too: VaultItem.applyAutofillRules.

        result.details.notes = pick(edited.details.notes, base.details.notes, current.details.notes)
        result.details.sections = mergeSections(
            edited: edited.details.sections, base: base.details.sections, current: current.details.sections)
        result.details.location = pick(edited.details.location, base.details.location, current.details.location)
        result.details.expiryAlert = pick(edited.details.expiryAlert, base.details.expiryAlert, current.details.expiryAlert)
        if let alert = result.details.expiryAlert,
           !result.details.sections.contains(where: { $0.fields.contains { $0.id == alert.fieldID } }) {
            result.details.expiryAlert = nil // its date field was removed
        }
        // passwordHistory: always the stored one; ItemSaver appends to it.
        return result
    }

    private static func pick<T: Equatable>(_ edited: T, _ base: T, _ current: T) -> T {
        edited == base ? current : edited
    }

    /// One tag at a time, so adding one here doesn't bring back another that was renamed
    /// or removed elsewhere.
    private static func mergeTags(edited: [String], base: [String], current: [String]) -> [String] {
        if edited == base || current == base { return pick(edited, base, current) }
        let kept = current.filter { !base.contains($0) || edited.contains($0) }
        return kept + edited.filter { !base.contains($0) && !kept.contains($0) }
    }

    private static func mergeSections(edited: [ItemSection], base: [ItemSection], current: [ItemSection]) -> [ItemSection] {
        if edited == base { return current }
        if current == base { return edited }

        let baseFields = fieldsByID(base), currentFields = fieldsByID(current)
        let editedIDs = Set(edited.flatMap(\.fields).map(\.id))

        // The editor's layout, with each field merged property by property.
        var result = edited.map { section in
            var section = section
            if let b = base.first(where: { $0.id == section.id }), let c = current.first(where: { $0.id == section.id }) {
                section.title = pick(section.title, b.title, c.title)
                section.kind = pick(section.kind, b.kind, c.kind)
            }
            section.fields = section.fields.compactMap { field in
                guard let b = baseFields[field.id] else { return field }      // added in the editor
                guard let c = currentFields[field.id] else {
                    return field == b ? nil : field                           // removed elsewhere, unless edited here
                }
                var merged = field
                merged.label = pick(field.label, b.label, c.label)
                merged.kind = pick(field.kind, b.kind, c.kind)
                merged.value = pick(field.value, b.value, c.value)
                merged.purpose = pick(field.purpose, b.purpose, c.purpose)
                merged.autofillRule = pick(field.autofillRule, b.autofillRule, c.autofillRule)
                merged.linkedItemID = pick(field.linkedItemID, b.linkedItemID, c.linkedItemID)
                return merged
            }
            return section
        }

        // Fields and sections added elsewhere while the editor was open.
        for section in current {
            let added = section.fields.filter { baseFields[$0.id] == nil && !editedIDs.contains($0.id) }
            if let index = result.firstIndex(where: { $0.id == section.id }) {
                result[index].fields += added
            } else if !added.isEmpty {
                result.append(ItemSection(id: section.id, title: section.title, fields: added, kind: section.kind))
            }
        }

        // Sections removed elsewhere that nothing edited here still needs.
        result.removeAll { section in
            section.fields.isEmpty
                && base.contains { $0.id == section.id } && !current.contains { $0.id == section.id }
        }
        return result
    }

    private static func fieldsByID(_ sections: [ItemSection]) -> [UUID: ItemField] {
        Dictionary(sections.flatMap(\.fields).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }
}
