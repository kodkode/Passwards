import SwiftUI
import PasswardsCore

/// What the open editor holds besides the item. It lives outside the view because
/// saving can start elsewhere (⌘S, the question before leaving).
@Observable
final class EditorExtras {
    static let shared = EditorExtras()

    /// A picture picked as the icon. Stored once the item is saved.
    var icon: Data?
    /// A tag being typed, not confirmed yet.
    var typedTag = ""
    /// An SSH key is being made or a picture read. Saving now would leave it out.
    var isBusy = false

    /// The `lockCount` for which an interrupted edit was last looked for, and the editor
    /// somebody wants to open until that is done (see `VaultStore.afterDraftCheck`).
    @ObservationIgnored var draftCheckedAt: Int?
    @ObservationIgnored var waitingEditor: (() -> Void)?

    var hasChanges: Bool { icon != nil || !TagPath.normalized(typedTag).isEmpty }

    func clear() {
        icon = nil
        typedTag = ""
        isBusy = false
    }
}

enum EditorFocus: Hashable {
    case title, location, notes, tag
    case label(UUID), value(UUID), section(UUID)
}

typealias EditorFocusBinding = FocusState<EditorFocus?>.Binding
