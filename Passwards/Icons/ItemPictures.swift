import AppKit
import PasswardsCore
import PasswardsOrchestration

/// The pictures chosen as item icons, decrypted while the vault is unlocked. The list
/// and Quick Access show many at once, so they are kept here rather than in each view.
@Observable
final class ItemPictures {
    static let shared = ItemPictures()

    private var pictures: [String: NSImage] = [:]
    @ObservationIgnored private var loading: Task<Void, Never>?

    func picture(_ attachmentID: String) -> NSImage? { pictures[attachmentID] }

    /// Reads the ones it doesn't have yet. One that isn't on this Mac yet is tried
    /// again at the next load, which follows every sync.
    func load(for items: [ItemSummary], from core: AccountController) {
        let wanted = Set(items.compactMap(\.overview.iconAttachmentID))
        if pictures.keys.contains(where: { !wanted.contains($0) }) { pictures = pictures.filter { wanted.contains($0.key) } }
        loading?.cancel()
        let missing = items.filter { $0.overview.iconAttachmentID.map { pictures[$0] == nil } ?? false }
        guard !missing.isEmpty, let store = core.attachmentStore else { return }
        loading = Task {
            for item in missing {
                guard let id = item.overview.iconAttachmentID, !Task.isCancelled else { return }
                let data = await core.whileUnlocked { await store.icon(for: item.overview) } ?? nil
                guard !Task.isCancelled else { return }
                if let data, let picture = NSImage(data: data) { pictures[id] = picture }
            }
        }
    }

    func clear() {
        loading?.cancel()
        loading = nil
        pictures = [:]
    }
}
