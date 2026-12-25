import UIKit
import PasswardsOrchestration

/// iOS App Group shared by the app and (later) the AutoFill extension. iOS app
/// groups must be `group.`-prefixed; the macOS app uses its own `<TeamID>.` group
/// — that's fine, App Group containers are per-device and never cross-sync (only
/// CloudKit does). The keychain group + iCloud container DO match macOS exactly.
enum IOSAppGroup {
    static let identifier = "group.com.michael.passwards"
}

/// iOS pasteboard adapter for the shared `PasteboardService` seam.
struct IOSPasteboardService: PasteboardService {
    /// Stored with every secret we copy, so locking clears that secret but not
    /// something copied from another app since. (`changeCount` can't tell: focusing
    /// a text field raises it without changing the contents.)
    private static let secretMarker = "com.michael.passwards.secret"

    func copy(_ value: String, concealed: Bool) {
        if concealed {
            // Keep secrets off other devices (no Universal Clipboard) and auto-expire.
            UIPasteboard.general.setItems(
                [["public.utf8-plain-text": value, Self.secretMarker: Data([1])]],
                options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(90)]
            )
        } else {
            UIPasteboard.general.string = value
        }
    }

    func clearSecret() {
        guard UIPasteboard.general.contains(pasteboardTypes: [Self.secretMarker]) else { return }
        UIPasteboard.general.items = []
    }
}

/// iOS auto-lock adapter. SwiftUI drives the actual scene-phase transitions (see
/// `IOSAppModel`); this just tracks whether locking is armed (i.e. unlocked) and
/// relays the lock request the controller wired into `onShouldLock`.
@MainActor
final class IOSAutoLockService: AutoLockService {
    var onShouldLock: (() -> Void)?
    let lockReason: LockReason? = .background
    private(set) var isArmed = false

    func start() { isArmed = true }
    func stop() { isArmed = false }

    /// Called by the app shell when returning to the foreground after being
    /// backgrounded longer than the configured threshold.
    func lockNow() { if isArmed { onShouldLock?() } }
}
