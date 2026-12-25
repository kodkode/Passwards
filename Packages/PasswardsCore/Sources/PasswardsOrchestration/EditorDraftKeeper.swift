import Foundation
import os
import PasswardsCore

/// Saves the open editor's draft shortly after each change and hands it back after
/// the next unlock. Both apps' editors call `update` while typing and `clear` once
/// the edit is saved or discarded; locking deliberately does neither.
@MainActor
public final class EditorDraftKeeper {
    private var store: DraftStore?
    private var pending: EditorDraft?
    private var writeScheduled = false
    /// The last queued database operation; each one waits for the one before it, so
    /// a delete can't be overtaken by an older write.
    private var lastOperation: Task<Void, Never>?
    private let delay: Duration

    public init(delay: Duration = .milliseconds(300)) {
        self.delay = delay
    }

    func attach(_ store: DraftStore?) {
        self.store = store
    }

    public func update(_ item: VaultItem, base: VaultItem?) {
        pending = EditorDraft(item: item, base: base)
        guard !writeScheduled else { return }
        writeScheduled = true
        Task {
            try? await Task.sleep(for: delay)
            writeScheduled = false
            await flush()
        }
    }

    /// Writes the latest change now: when the app leaves the foreground, and before
    /// a lock drops the key the draft is sealed with.
    public func flush() async {
        await enqueue { [self] in
            guard let draft = pending else { return }
            pending = nil
            do { try await store?.save(draft) } catch { log("save", error) }
        }
    }

    public func load() async -> EditorDraft? {
        do {
            return try await store?.load()
        } catch {
            log("load", error)
            return nil
        }
    }

    public func clear() async {
        pending = nil
        await enqueue { [self] in
            do { try await store?.clear() } catch { log("clear", error) }
        }
    }

    private func enqueue(_ operation: @escaping @MainActor () async -> Void) async {
        let previous = lastOperation
        let task = Task {
            await previous?.value
            await operation()
        }
        lastOperation = task
        await task.value
    }

    private func log(_ action: String, _ error: Error) {
        Logger(subsystem: "com.michael.passwards", category: "drafts")
            .error("draft \(action, privacy: .public) failed: \(error.kindForLog, privacy: .public) \(String(describing: error), privacy: .private)")
    }
}
