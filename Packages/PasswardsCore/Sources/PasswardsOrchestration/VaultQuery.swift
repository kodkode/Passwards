import Foundation
import PasswardsCore

/// Platform-neutral list filter. Mirrors the macOS sidebar selection but with no
/// UI naming, so both apps share the same filtering. The Watchtower case carries
/// the already-resolved set of flagged item IDs (the app resolves it from its
/// Watchtower report) so this layer has no Watchtower dependency.
public enum VaultFilter: Equatable, Sendable {
    case allItems
    case favorites
    case flagged(Set<String>)
    /// Exactly these, archived and deleted ones included.
    case items(Set<String>)
    case category(PasswardsCore.Category)
    case tag(String)
    case vault(String)
    case archive
    case trash
}

public enum VaultSortKey: Sendable {
    case title
    case dateEdited
    case dateCreated
}

/// Finding a web address in what people type into a website field.
public enum WebAddress {
    /// The address with a scheme, which is added only when it's really missing:
    /// "httpbin.org" starts with "http" but has none.
    public static func withScheme(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.contains("://") ? trimmed : "https://" + trimmed
    }

    /// nil when it isn't an http(s) address with a host.
    public static func url(_ raw: String) -> URL? {
        guard let url = URL(string: withScheme(raw)), ["http", "https"].contains(url.scheme?.lowercased()),
              url.host()?.isEmpty == false else { return nil }
        return url
    }
}

/// Pure, shared vault list/derivation logic — the complex, easy-to-get-wrong part
/// both apps need. No navigation state, no repositories: just data in → data out,
/// so it's unit-testable and identical on macOS and iOS.
public enum VaultQuery {
    /// Items shown for the given filter + search + category + sort. Pure.
    public static func filteredSorted(
        _ summaries: [ItemSummary],
        filter: VaultFilter,
        search: String,
        categoryFilter: PasswardsCore.Category?,
        sortKey: VaultSortKey,
        ascending: Bool
    ) -> [ItemSummary] {
        var result = summaries

        switch filter {
        case .allItems:
            result = result.filter { $0.trashedAt == nil && !$0.overview.isArchived }
        case .flagged(let flagged):
            result = result.filter { $0.trashedAt == nil && !$0.overview.isArchived && flagged.contains($0.id) }
        case .items(let ids):
            result = result.filter { ids.contains($0.id) }
        case .favorites:
            result = result.filter { $0.trashedAt == nil && !$0.overview.isArchived && $0.overview.isFavorite }
        case .category(let category):
            result = result.filter { $0.trashedAt == nil && !$0.overview.isArchived && $0.overview.category == category }
        case .tag(let tag):
            result = result.filter {
                $0.trashedAt == nil && !$0.overview.isArchived &&
                $0.overview.tags.contains { TagPath.contains(tag, $0) }
            }
        case .vault(let vaultID):
            result = result.filter { $0.trashedAt == nil && !$0.overview.isArchived && $0.vaultID == vaultID }
        case .archive:
            result = result.filter { $0.trashedAt == nil && $0.overview.isArchived }
        case .trash:
            result = result.filter { $0.trashedAt != nil }
        }

        if let categoryFilter {
            result = result.filter { $0.overview.category == categoryFilter }
        }

        if !search.isEmpty {
            let query = search.lowercased()
            result = result.filter {
                $0.overview.title.lowercased().contains(query)
                || $0.overview.subtitle.lowercased().contains(query)
                || $0.overview.allWebsites.contains(where: { $0.lowercased().contains(query) })
                || $0.overview.tags.contains(where: { $0.lowercased().contains(query) })
            }
        }

        switch sortKey {
        case .title:
            result.sort {
                let l = $0.overview.title.localizedCaseInsensitiveCompare($1.overview.title)
                return ascending ? l == .orderedAscending : l == .orderedDescending
            }
        case .dateEdited:
            result.sort { ascending ? $0.updatedAt > $1.updatedAt : $0.updatedAt < $1.updatedAt }
        case .dateCreated:
            result.sort { ascending ? $0.createdAt > $1.createdAt : $0.createdAt < $1.createdAt }
        }
        return result
    }

    /// List sections: grouped by month for date sorts (like 1P8), flat for title sort.
    public static func grouped(
        _ visible: [ItemSummary],
        sortKey: VaultSortKey
    ) -> [(header: String?, items: [ItemSummary])] {
        guard sortKey != .title else {
            return visible.isEmpty ? [] : [(nil, visible)]
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "MMMM yyyy"
        var groups: [(header: String?, items: [ItemSummary])] = []
        for summary in visible {
            let date = sortKey == .dateEdited ? summary.updatedAt : summary.createdAt
            let header = formatter.string(from: date).uppercased()
            if let last = groups.indices.last, groups[last].header == header {
                groups[last].items.append(summary)
            } else {
                groups.append((header, [summary]))
            }
        }
        return groups
    }

    /// List sections by first letter, for the title sort on the Mac. Digits and
    /// symbols share "#".
    public static func groupedByLetter(_ visible: [ItemSummary]) -> [(header: String?, items: [ItemSummary])] {
        var groups: [(header: String?, items: [ItemSummary])] = []
        for summary in visible {
            // "Æb" sorts between "Ad" and "Af", so it belongs under A.
            let letter = summary.overview.title.first.flatMap { String($0).applyingTransform(StringTransform("Latin-ASCII"), reverse: false)?.first }
            let header = letter?.isLetter == true ? letter!.uppercased() : "#"
            if let last = groups.indices.last, groups[last].header == header {
                groups[last].items.append(summary)
            } else {
                groups.append((header, [summary]))
            }
        }
        return groups
    }

    /// What ⌘C copies: the username of a login, otherwise the field the item is
    /// mostly about. A login without a username has none, so that ⌘C never puts a
    /// password on the clipboard unasked.
    public static func primaryField(of item: VaultItem) -> ItemField? {
        let fields = item.details.sections.flatMap(\.fields).filter { !$0.value.isEmpty && $0.kind != .file && $0.kind != .linkedItem }
        func first(_ purpose: FieldPurpose) -> ItemField? { fields.first { $0.purpose == purpose } }
        switch item.overview.category {
        case .login: return first(.username)
        // The username of a card is the name on it.
        case .creditCard: return first(.password) ?? first(.username) ?? fields.first
        default:
            let notes = item.details.notes.isEmpty ? nil : ItemField(label: "notes", kind: .concealed, value: item.details.notes)
            return first(.username) ?? first(.password) ?? fields.first ?? notes
        }
    }

    /// Computes the derived overview bits (subtitle, URLs, OTP flag, password
    /// strength bucket) that keep the list and Watchtower fast without decrypting
    /// details. Pure; called on every create/save.
    public static func reconcileOverview(_ item: inout VaultItem) {
        if let username = item.details.firstField(withPurpose: .username)?.value, !username.isEmpty {
            item.overview.subtitle = username
        } else if item.overview.category == .creditCard,
                  let number = item.details.firstField(withPurpose: .password)?.value, number.count >= 4 {
            item.overview.subtitle = "•••• " + number.suffix(4)
        } else {
            item.overview.subtitle = ""
        }
        item.overview.urls = item.details.sections
            .flatMap(\.fields)
            .filter { $0.kind == .url && !$0.value.isEmpty }
            .map(\.value)
        item.overview.hasOTP = item.details.sections
            .flatMap(\.fields)
            .contains { $0.kind == .otp && !$0.value.isEmpty }
        if item.overview.category.holdsPassword,
           let password = item.details.firstField(withPurpose: .password)?.value, !password.isEmpty {
            item.overview.strengthBucket = PasswordStrength.score(password).rawValue
        } else {
            item.overview.strengthBucket = nil
        }
    }
}
