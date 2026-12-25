import Foundation

/// Lightweight, always-decrypted-at-unlock projection of an item. Drives the
/// sidebar, list, search, and most Watchtower checks without touching details.
public struct ItemOverview: Codable, Sendable, Equatable, Hashable {
    public var title: String
    public var subtitle: String
    public var urls: [String]
    public var tags: [String]
    public var isFavorite: Bool
    public var isArchived: Bool
    public var category: Category
    public var hasOTP: Bool
    /// 0–4 strength bucket of the primary password, precomputed on save.
    public var strengthBucket: Int?
    /// Watchtower checks the user dismissed for this item.
    public var watchtowerExclusions: Set<String>
    /// User-chosen custom icon (SF Symbol name). Overrides the favicon/category
    /// icon when set. Optional so older items decode with no custom icon.
    public var iconSymbol: String?
    /// Color token for the custom icon; falls back to the category color.
    public var iconColor: String?
    /// Attachment holding the user's own icon image (`AttachmentStore.addIcon`).
    /// Wins over `iconSymbol`. Only the ID is here, because the overview of every
    /// item stays in memory.
    public var iconAttachmentID: String?
    /// Websites with an autofill rule other than `.anywhere`, by address. They are
    /// NOT in `urls`: code that knows nothing of rules (an older version, the iPhone's
    /// AutoFill) fills whatever is there, so it must offer less, never more.
    /// Derived by `VaultItem.applyAutofillRules`.
    public internal(set) var autofillRules: [String: AutofillRule]?

    /// Every website, for display, search and icons. To decide about filling, use
    /// `allowsAutofill(on:)`.
    public var allWebsites: [String] { urls + (autofillRules?.keys.sorted() ?? []) }

    public func autofillRule(for url: String) -> AutofillRule { autofillRules?[url] ?? .anywhere }

    public init(
        title: String = "",
        subtitle: String = "",
        urls: [String] = [],
        tags: [String] = [],
        isFavorite: Bool = false,
        isArchived: Bool = false,
        category: Category = .login,
        hasOTP: Bool = false,
        strengthBucket: Int? = nil,
        watchtowerExclusions: Set<String> = [],
        iconSymbol: String? = nil,
        iconColor: String? = nil,
        iconAttachmentID: String? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self.urls = urls
        self.tags = tags
        self.isFavorite = isFavorite
        self.isArchived = isArchived
        self.category = category
        self.hasOTP = hasOTP
        self.strengthBucket = strengthBucket
        self.watchtowerExclusions = watchtowerExclusions
        self.iconSymbol = iconSymbol
        self.iconColor = iconColor
        self.iconAttachmentID = iconAttachmentID
    }
}

public struct PasswordHistoryEntry: Codable, Sendable, Equatable, Hashable {
    public var value: String
    public var replacedAt: Date

    public init(value: String, replacedAt: Date) {
        self.value = value
        self.replacedAt = replacedAt
    }
}

/// Where an item is used. Text alone is fine; coordinates are optional.
public struct ItemLocation: Codable, Sendable, Equatable, Hashable {
    public var label: String
    public var address: String
    public var latitude: Double?
    public var longitude: Double?

    public init(label: String = "", address: String = "", latitude: Double? = nil, longitude: Double? = nil) {
        self.label = label
        self.address = address
        self.latitude = latitude
        self.longitude = longitude
    }
}

/// A reminder ahead of the date in one of the item's date fields.
public struct ExpiryAlert: Codable, Sendable, Equatable, Hashable {
    public var fieldID: UUID
    public var leadDays: Int

    public init(fieldID: UUID, leadDays: Int) {
        self.fieldID = fieldID
        self.leadDays = leadDays
    }
}

/// Full decrypted payload, loaded on demand when an item is opened.
public struct ItemDetails: Codable, Sendable, Equatable, Hashable {
    public var sections: [ItemSection]
    public var notes: String
    public var passwordHistory: [PasswordHistoryEntry]
    public var location: ItemLocation?
    public var expiryAlert: ExpiryAlert?

    public init(
        sections: [ItemSection] = [], notes: String = "", passwordHistory: [PasswordHistoryEntry] = [],
        location: ItemLocation? = nil, expiryAlert: ExpiryAlert? = nil
    ) {
        self.sections = sections
        self.notes = notes
        self.passwordHistory = passwordHistory
        self.location = location
        self.expiryAlert = expiryAlert
    }

    public static let passwordHistoryLimit = 50

    /// Keeps `previous`'s password history, plus its password if this one replaces it.
    public mutating func keepPasswordHistory(of previous: ItemDetails, now: Date = Date()) {
        let known = Set(previous.passwordHistory)
        // Entries only this copy has are older ones; `previous` may have more recent ones.
        var history = passwordHistory.filter { !known.contains($0) } + previous.passwordHistory
        if let old = previous.firstField(withPurpose: .password)?.value, !old.isEmpty,
           old != firstField(withPurpose: .password)?.value {
            history.append(PasswordHistoryEntry(value: old, replacedAt: now))
        }
        passwordHistory = Array(history.suffix(Self.passwordHistoryLimit))
    }

    public func firstField(withPurpose purpose: FieldPurpose) -> ItemField? {
        for section in sections {
            if let field = section.fields.first(where: { $0.purpose == purpose }) {
                return field
            }
        }
        return nil
    }

    public func firstField(ofKind kind: FieldKind) -> ItemField? {
        for section in sections {
            if let field = section.fields.first(where: { $0.kind == kind }) {
                return field
            }
        }
        return nil
    }
}

extension ItemDetails {
    /// Non-default autofill rules by address. Where two fields hold the same address,
    /// the stricter rule counts.
    public var autofillRules: [String: AutofillRule]? {
        var rules: [String: AutofillRule] = [:]
        for field in sections.flatMap(\.fields) where field.kind == .url && !field.value.isEmpty {
            guard let rule = field.autofillRule, rule != .anywhere else { continue }
            if let other = rules[field.value], other.strictness >= rule.strictness { continue }
            rules[field.value] = rule
        }
        return rules.isEmpty ? nil : rules
    }

    /// IDs of the files an item with this overview refers to.
    func attachmentIDs(with overview: ItemOverview) -> Set<String> {
        Set(sections.flatMap(\.fields).filter { $0.kind == .file && !$0.value.isEmpty }.map(\.value)
            + [overview.iconAttachmentID].compactMap { $0 })
    }
}

/// A fully decrypted item as used by the UI.
public struct VaultItem: Codable, Identifiable, Sendable, Equatable {
    public var id: String
    public var vaultID: String
    public var overview: ItemOverview
    public var details: ItemDetails
    public var createdAt: Date
    public var updatedAt: Date
    public var trashedAt: Date?

    public init(
        id: String = UUID().uuidString,
        vaultID: String,
        overview: ItemOverview = ItemOverview(),
        details: ItemDetails = ItemDetails(),
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        trashedAt: Date? = nil
    ) {
        self.id = id
        self.vaultID = vaultID
        self.overview = overview
        self.details = details
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.trashedAt = trashedAt
    }
}

extension VaultItem {
    var attachmentIDs: Set<String> { details.attachmentIDs(with: overview) }

    /// Moves websites with an autofill rule out of `overview.urls`. Anything that
    /// stores an item must have called this; `ItemRepository` does.
    public mutating func applyAutofillRules() {
        overview.autofillRules = details.autofillRules
        if let rules = overview.autofillRules { overview.urls.removeAll { rules[$0] != nil } }
    }
}

/// List-row projection: overview plus identity/timestamps, no details.
public struct ItemSummary: Identifiable, Sendable, Equatable, Hashable {
    public var id: String
    public var vaultID: String
    public var overview: ItemOverview
    public var createdAt: Date
    public var updatedAt: Date
    public var trashedAt: Date?

    public init(id: String, vaultID: String, overview: ItemOverview, createdAt: Date, updatedAt: Date, trashedAt: Date?) {
        self.id = id
        self.vaultID = vaultID
        self.overview = overview
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.trashedAt = trashedAt
    }
}

public struct VaultAttributes: Codable, Sendable, Equatable {
    public var name: String
    public var symbolName: String
    public var colorToken: String
    /// nil when it has none. When saving, nil keeps the stored one and "" removes it
    /// (`VaultRepository.updateVaultAttributes`).
    public var description: String?

    public init(name: String, symbolName: String = "lock.fill", colorToken: String = "blue", description: String? = nil) {
        self.name = name
        self.symbolName = symbolName
        self.colorToken = colorToken
        self.description = description
    }
}

public struct Vault: Identifiable, Sendable, Equatable {
    public var id: String
    public var attributes: VaultAttributes
    public var createdAt: Date

    public init(id: String = UUID().uuidString, attributes: VaultAttributes, createdAt: Date = Date()) {
        self.id = id
        self.attributes = attributes
        self.createdAt = createdAt
    }
}
