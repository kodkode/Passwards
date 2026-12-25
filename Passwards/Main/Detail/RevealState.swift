import Foundation

/// Which concealed fields of a page are shown: all of them (⌘R, or the setting to
/// always show passwords) with exceptions, or none with exceptions.
struct RevealState {
    var all = false {
        didSet { if all != oldValue { exceptions = [] } }
    }
    private var exceptions: Set<UUID> = []

    init(all: Bool = false) { self.all = all }

    func isRevealed(_ id: UUID) -> Bool { all != exceptions.contains(id) }
    mutating func toggle(_ id: UUID) { exceptions.formSymmetricDifference([id]) }
}

/// What the item page can open on top of itself.
enum ItemSheet: Identifiable, Hashable {
    case history
    case passwordHistory
    /// The readable parts of the web token in this field.
    case token(UUID)
    /// The private SSH key in this field.
    case exportKey(UUID)

    var id: Self { self }
}
