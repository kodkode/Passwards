import PasswardsCore
import PasswardsOrchestration

/// Profile: the identity and the payment card the user calls their own. Kept sealed, on
/// this Mac only.
extension VaultStore {
    static let profileCategories: [PasswardsCore.Category] = [.identity, .creditCard]

    /// nil also while the chosen item is in Recently Deleted.
    func profileItem(_ category: PasswardsCore.Category) -> ItemSummary? {
        profile[category.rawValue].flatMap(summary).flatMap { $0.trashedAt == nil ? $0 : nil }
    }

    func profileChoices(_ category: PasswardsCore.Category) -> [ItemSummary] {
        VaultQuery.filteredSorted(summaries, filter: .category(category), search: "", categoryFilter: nil, sortKey: .title, ascending: true)
    }

    func setProfile(_ itemID: String?, for category: PasswardsCore.Category) {
        guard placeRestored else { return }
        profile[category.rawValue] = itemID
        let chosen = profile
        savedState.save("profile", in: appState.core.uiState) { try await $0.set(chosen, for: .profile) }
    }
}
