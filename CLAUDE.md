# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository. It holds rules and traps the code can't show; read the code for what a file contains.

## What this is

Passwards: a native macOS clone of 1Password 8 (Swift 6 + SwiftUI), built for the owner's daily personal use with real passwords, plus a companion **iOS app** (`PasswardsiOS/`) sharing the same encrypted vault via iCloud. **The two apps have different designs on purpose:**
- **macOS = 1Password 8 clone.** Design fidelity to 1P8 is a hard requirement: match its layout, colors and behavior. The owner's reference is a real 1P8 screenshot (2026-12-24): flat gray surfaces, no translucency. Icons and artwork are original drawings; never copy 1Password's own assets or wording (the repo is public).
- **iOS = the "playful" Claude Design handoff** (`design_handoff_passwards_ios/`, `PhoneApp.dc.html`), owner-chosen (2026-07-02) for iOS **only**: Fredoka headings (weight 600) + DM Sans body, lavender-white background, indigo accent, light and dark palettes, 28px cards, glossy icon tiles, a Sentinel speedometer gauge, a floating-pill tab bar (Home / Items / Sentinel / Search). It replaces the rejected "Stitch / Vault Sentinel" and "iOS-as-1Password" themes. The handoff's "Members / Invite People" is only a placeholder.

**Deferred by the owner's explicit decision: passkeys and item/vault sharing.** Don't build them unprompted. Seams are in `PasswardsCore/ExtensionPoints.swift`.

**Never try features in the real vault; use the test app below.** Screen Recording permission is granted: after UI changes, relaunch, capture (`screencapture -x /tmp/shot.png`, or `screencapture -l <windowid>`), Read the PNG, and look at it before calling a design change done.

## Commands

```bash
# Build the app
xcodebuild -project Passwards.xcodeproj -scheme Passwards -configuration Debug -allowProvisioningUpdates build

# All unit tests live in the SPM package (no signing needed)
cd Packages/PasswardsCore && swift test
cd Packages/PasswardsCore && swift test --filter "TOTPTests/rfc6238Vectors"   # one suite or test

# Browser extension logic (no packages needed)
node --test BrowserExtension/tests/*.test.js

# Relaunch after build. Kill it fully first, or macOS re-activates the old
# instance and the user sees stale UI. A plain ⌘Q isn't enough: with the menu bar
# icon on, it only closes the windows.
osascript -e 'quit app "Passwards"'; until ! pgrep -f "Passwards.app/Contents/MacOS"; do sleep 0.5; done
open ~/Library/Developer/Xcode/DerivedData/Passwards-*/Build/Products/Debug/Passwards.app

# Never exec the binary directly to start the app: that bypasses LaunchServices and
# the browser-extension host will spawn duplicate instances. (CLI commands are fine.)
# The app's windows can be captured: the owner had the screen-capture blocking
# removed (2026-12-24). Don't add it back unprompted.
```

### Test app (made-up account, separate from the real vault)

```bash
scripts/build-test-app.sh <out>   # → <out>/Passwards Test.app
scripts/smoke-test-app.sh <out>   # clicks through the main actions (about a minute, takes keyboard focus)
open -n "<out>/Passwards Test.app" --args -testReset YES -testSeed YES [-appTheme dark|light]
open -n "<out>/Passwards Test.app" --args -testUnlock YES   # keep the last test vault
<out>/drive tree | press "Edit" | set "Search" "x" | menu File "Import…" | shot out.png   # control it
```

It is the Debug app re-signed as `com.michael.passwards.uitest` with only sandbox entitlements, so macOS gives it its own container. `TestMode.isOn` (true only for that bundle ID in Debug) also swaps the Keychain, sockets, clipboard, iCloud, Touch ID, global shortcuts, login item and browser manifests for private stand-ins. **Any new code that touches something outside the app's container must check `TestMode.isOn` too.** Add a step to the smoke test for each new feature.

More switches, for states that are hard to reach (`TestDriver`, which also holds the made-up account and samples):
- `-testBiometrics success|cancel|wrong|lockedOut|changed|unavailable[:seconds]`: what the fingerprint sensor answers. `-testApproval allow|deny|delay:<seconds>`: what approval prompts answer.
- `-testTouchID YES`, `-testPasswordDue YES`: only with `-testSeed` or `-testUnlock`. `-testTamper YES`: a protected setting changed while locked; needs an earlier run's vault.
- `-testCameBack <number>`: so many items came back after a deletion, because another device had changed them.
- `-testScreen create|signIn|recover|databaseError`, `-testCloud none|offline|notSignedIn|account|conflict|conflictOffline`, `-testStartList YES`, `-testMenuBar YES`, `-testPanelFile <name>` (answers import/export file panels).

## Naming gotcha

Product, bundle and app module are `Passwards` / `com.michael.passwards`; the package is `PasswardsCore`. The app target uses filesystem-synchronized groups: new files under `Passwards/` need no pbxproj edit (iOS and the Safari extension do).

**Legacy identifiers kept on purpose** (the app was renamed from "2Password"; renaming these would orphan live data): the vault at `…/Application Support/2Password/2password.sqlite` (+ `Attachments/`), the sockets (`2pw.sock`, fallback `.2password-*.sock`), and the CloudKit container `iCloud.com.michael.twopassword`.

## Architecture

- **`Packages/PasswardsCore`** (headless, fully testable): crypto, models, storage (GRDB), sync (CKSyncEngine), generator, TOTP, Watchtower, importers, browser bridge, SSH, CLI. Deps: GRDB, ZIPFoundation. Crypto is Apple's only (CryptoKit, CommonCrypto, Security) plus our own `BcryptPBKDF`: no third-party code may touch key material.
- **`Packages/PasswardsCore/Sources/PasswardsOrchestration`** (same package, shared by BOTH apps): `AccountController` owns the phase machine, repos and every account action; `SyncController` gates and drives sync; `VaultQuery` is the pure filter/sort/reconcile logic; `PlatformServices` are the protocols each app fills in. **May import SwiftUI/Observation, NEVER AppKit/UIKit.**
- **`Passwards/`** (macOS, default MainActor isolation): UI and AppKit. `AppState` is a thin shell around `core` (`AccountController`). `AppDelegate` owns `AppState` and `QuickAccessController` and calls `bootstrap()` once. There is one shared `VaultStore` (`ensureVaultStore()`); don't create a second one.
- **`PasswardsiOS/`**: see its section.

### Encryption layering (the core invariant)

```
password ─NFKD→ HKDF(salt,email) → PBKDF2-SHA256×650k ─┐
SecretKey (Keychain-only, never in DB/CloudKit) ─HKDF──┴─XOR→ AUK
AUK → encMasterKey → per-vault keys → per-item keys → blobs/files
```

Every DB column and CKRecord field with item or vault data is AES-256-GCM ciphertext with **AAD = record-type:ID** (`EncryptedBlob`). Plaintext is limited to IDs, timestamps and sync state, plus the account row's email and KDF parameters. If you add a stored field, decide explicitly which side it's on. `KeyStore` holds the decrypted keys while unlocked; `lock()` clears it, the `VaultStore` caches and copied secrets.

**Private device-only data:** `SealedValue` seals one value in `syncMeta` under the master key (AAD `<purpose>:<accountID>`), with no cache. It holds the draft, item usage, UI state (searches, last place), collections, activity log, generator history and hidden alerts. Never put any of these in UserDefaults. A restore clears them all except collections, which the backup carries.

**Touch ID unlock** (`BiometricUnlock`) wraps the master key to a non-exportable **Secure Enclave key**, so it is enforced by cryptography, not by a boolean. The key is per device and never syncs.
- The entitlements MUST include `keychain-access-groups` = `$(AppIdentifierPrefix)com.michael.passwards`, or creating the key fails with `OSStatus -34018`.
- The automatic prompt comes on app activation, not when the lock screen appears. **Re-prompt loop:** dismissing the system dialog re-activates the app, so the prompt is one-shot per locked session (`biometricAutoPrompted`, set by both the automatic and the manual path, re-armed only by a fresh lock). The manual button is never blocked by it.
- **While the password is due** (`TouchIDDueTests`): on the Mac the wrapped key is removed (`pause`) and made again after a password unlock (`resume`), only if the fingerprints are unchanged. On iOS it must never be removed, only refused, because the AutoFill extension shares it. `BiometricUnlock.isOn` = the user has it on; `isEnrolled` = it works right now.

**Protected settings** (`SecureSettings`, Mac only): a copy of the settings in `protectedKeys`, signed with a subkey of the master key, is kept in the Keychain and checked at every unlock; values changed while locked are put back with a notice. A new security-relevant setting must be added to `protectedKeys`, `fallbacks` (a test checks this) and `SettingNames`. Fallbacks are written, not removed, because `defaults write -g` shows through. While unlocked, a change made by another program is put back at once (KVO without a following `didChangeNotification`), so write protected settings only through `UserDefaults.standard`.

### Item model: overview/details split

`ItemOverview` is decrypted for ALL items at unlock and cached in `VaultStore.summaries`; `ItemDetails` is decrypted per item on demand. Derived values (subtitle, urls, hasOTP, strengthBucket) are recomputed in `VaultQuery.reconcileOverview` on save; add new derived state there.

- New `ItemOverview` fields must be **optional or have safe defaults**, so old blobs and synced records still decode. Unknown values must survive: `Category`, `FieldKind` have `.unknown(String)`; `AutofillRule` and `SectionKind` are open string structs.
- **A new editable field on `ItemOverview`/`ItemDetails`/`ItemField` must be added to `ItemMerge`** (or edits are dropped) and to the comparison behind `duplicateGroups` in `WatchtowerAuditor` (or "Remove Extra Copies" trashes items that differ). One that holds an item or attachment ID must be remapped in `ImportWriter`.
- **Autofill rules fail closed.** A website with a rule is not in `overview.urls` but in `overview.autofillRules`, so older versions offer less, never more; an unknown rule counts as `never`. `VaultItem.applyAutofillRules()` does this in `ItemRepository` and `ItemSaver`; code that seals an item itself must call it. Decide about filling with `overview.allowsAutofill(on:)`; use `overview.allWebsites` for display, search and checks.
- Icon order: own picture (an attachment, `iconAttachmentID`) → chosen symbol → website icon → category icon.
- Turn a saved address into a URL with `SiteMatcher.url`/`webURL`/`WebAddress`, never `hasPrefix("http")`. Icons are fetched only from addresses `SiteIcon.isAllowed` accepts, also after redirects.

- **Damaged data (`DamagedDataTests`):** one bad row must never keep the vault from loading. `readItems()`/`readSummaries()` also return what couldn't be read, `allItems()`/`allSummaries()` just skip it; tell the user when it matters. Dates from files, iCloud or old rows go through `StoredDate`.
- **Links** only point inside a vault: `move`/`duplicate` drop the others, and moving straight back restores them.

### Saving, writing, deleting

**Saving edits (`ItemSavingTests`):** both apps save through `ItemSaver`, which **throws** on failure; editors close only after a successful save. A save is a three-way merge (edited / opened with / stored), so a stale editor can't write an old password back. Every save that changes details keeps the old version in the history. Unsaved changes are kept on disk by `EditorDraftKeeper`/`DraftStore` (one draft, this device only) and reopen after unlock; `lock()` flushes them *before* dropping the key. Since only one draft is kept, every way to open an editor must wait for the draft check after an unlock (`draftChecked`/`afterDraftCheck`).

**Item writes:** use `ItemRepository`'s bulk functions for several items. **Every write that must sync has to bump `updatedAt`**, to later than the stored version (`date(after:)`). `restoreVersion` keeps favorite, archive and trash state, ignored alerts and password history.

**Deletion (`AttachmentCleanupTests`, `VaultDeletionTests`):** permanent deletion goes through `AppDatabase.delete { … }` with `deleteItems`/`deleteVault`: rows and tombstones in one transaction, files after the commit. Never delete an item, vault or attachment row directly, and remove attachment files only through `removeFiles`, which leaves those a restore has brought back. There is always at least one vault. Attachments have two extra sync states: `added` (stored, but no saved item uses it; not uploaded) and `dropped` (the item stopped using it; gone from iCloud, kept while a version or the draft needs it). History isn't synced, so a remote attachment deletion only marks the row `dropped`. `collectGarbage()` removes files without a row after 24 hours.

### Bootstrap never orphans an existing vault

`openVaultAndRoute()` reaches `.onboarding` **only** when the database opened cleanly and holds no account. Every other result (corruption, locked file, full disk, failed migration, undecodable account row, items without an account) goes to `.databaseError`, **never** to onboarding: creating an account there would make a new master key and lose every encrypted item. Three layers enforce it: `VaultRepository.createInitialAccount` refuses if any account or item row exists; `createAccount` checks `hasAccount()` before making a Secret Key; the routing. `DatabaseErrorView` therefore has no "create account" button.

`destroyOnDiskVault()` (behind the typed `ERASE`), `signOut()` and `DeviceReset` delete the real vault directory. They are **deliberately not unit-tested; never call them from a test.** `DatabaseErrorView` erases through the same `ResetSheet` and `DeviceReset.signOut` as Settings. `DeviceReset.signOut` deletes the keys only once the files are gone and never touches iCloud; clear new per-device state there. `SignOutRisk` decides the warning: with a sync conflict or no iCloud account, the vault counts as only on this Mac.

### CloudKit sync (active, verified across two Macs)

`SyncEngine` (CKSyncEngine, one "Main" zone, last write wins with the losing version kept in local history, tombstones for deletions) signs with `Passwards+CloudKit.entitlements` and uses the **Development** environment, where record types appear on first write. Deploy the schema before any **Production** build, or uploads fail there. `SyncController` checks the entitlement at runtime, because CloudKit crashes uncatchably without it. Sync also runs while locked (ciphertext only); local changes go out through `VaultStore.refresh()` → `sync.kick()`.

- **Account record (`AccountSyncTests`):** iCloud holds exactly one. `verifyCloudAccount()` runs before the engine is created; a **different account ID halts sync** (`.accountConflict`, until relaunch or the sync switch) without keeping its etag, since a retry on that etag would overwrite the other account's keys. The account is always sent first, in a batch by itself. A password or recovery change made here sets `accountLocallyChanged`; while it is set, an incoming server record must **not** be adopted, or the old password comes back. Creating an account is refused when iCloud has one, unless `allowingSeparateAccount`.
- **Replacing the other account (`AccountReplacementTests`, Settings > Account > Replace…):** never delete the zone: a device with the old account answers that by uploading its vault again. `replaceCloudAccount` reads everything, then overwrites the account record first (such devices then halt), deletes the old account's records, and only then lets sync start. What has to go is stored in `syncMeta` (`accountReplacement`) just before the overwrite; `start()` finishes it if the overwrite got through and drops it otherwise. Only the account ID shown to the user is ever replaced. Every request in it that changes iCloud comes right after `checkNotStopped()`; the next engine finishes the rest. The time of the overwrite (`replacedAt`) is known only from its answer and is stored even after a stop (`addTime`), or an old record uploaded just before it would stay.
- **Vaults and items (`VaultSyncTests`, `ItemSyncTests`):** the newest rename wins; a missing `updatedAt` counts as oldest. `markSynced` leaves a row pending if it changed while its save was in flight.
- **A deletion covers only what this device had seen (`StaleDeletionTests`, `SyncEngine+Deletions`):** CloudKit deletes whatever the version is and tells other devices only the name, so only the deleting device can protect a newer version. `deleteItems` stores the deleted version in `syncMeta` (`deletedVersion:<record>`). Tombstones are sent only after a complete fetch that began later (`deletionsToSend`, enforced again in `nextRecordZoneChangeBatch`); never queue a `.deleteRecord` any other way. One such check allows one request (`useCheck`) in one `manualSync`, within a minute; every retry fetches again. Only a deletion that gets through resets the retry delay, or a failing one would be retried every 2 seconds. An item that arrives with an unseen version takes back its own deletion, its files' and its vault's (`takeBack`); a rename, or an item in the trash, doesn't. Remove a tombstone only with `removeTombstones`. The receiving side stays as it is: a deletion that arrives counts as informed. A gap of moments between fetch and deletion remains, and earlier app versions don't check.
- **Remote vault deletions wait for the end of the fetch** (`applyFetched` → `finishFetch`): an item moved out of the vault may still be on its way, and would be deleted everywhere. While that is only in memory, `saveState` holds back the engine's token; don't store the token any other way. If iCloud has a newer version of one of its items that can't be stored here yet (`MovedItemSyncTests`), the deletion goes on waiting in `syncMeta` (`vaultDeletionsWaitingForItems`), across relaunches, and `buildRecord` sends nothing of that vault, neither items nor their files. Such a newer version is never overwritten by an older local change (`resolveConflict`). A remote item deletion loses to an unsent local change or file, unless the item is in the trash here. Unsent items also keep their vault (`UnsentItemSyncTests`): it is uploaded again with only those in it, since nothing can be moved while locked. There, an upload also counts as unsent until a fetch that began after it is complete, because iCloud accepts items and files for a vault that is already gone. That is stored in `syncMeta` (`unconfirmedUpload:<record>`) together with “synced”; only `confirmUploads` or the record's own deletion may clear it. An item deletion waits for the end of the fetch while the item has an unconfirmed file, because only the file's own deletion shows that the other device had seen it.
- **Recovery (`SyncRecoveryTests`):** records that can't be stored stay in `failedRecords`/`failedDeletions`, and the token isn't saved until they are. Records without their vault, item or file wait in `syncMeta` (`recordsWaitingForParent`) and are fetched again. A changed `cloudUser` means everything is uploaded again. Set the status through `settleStatus()`, never `.idle` directly.
- **The 30-day purge** runs only after a successful `manualSync` (at launch only when sync is off). Its tombstones carry `purgedVersion`, so any later restore on another device wins. `purgedItem` links every deleted item and its files, not only purged ones.
- Store a new password with `VaultRepository.savePassword`, not `saveAccount`, or a recovery code changed elsewhere comes back.
- `SyncController.fetchRemoteAccount()` throws CloudKit's own error because iOS catches `CKError`.

### Recovery code + encrypted backup (both opt-in)

**Recovery code** (`Crypto/RecoveryCode.swift`): a ~147-bit code, made only after the current password is typed, seals the master key + Secret Key into `recoveryBlob`, which syncs. It is reusable and survives password changes. `prepareRecoveryCode` + `activateRecoveryCode` keep the old code valid until the new one is typed back. Turning it off overwrites the blob with random bytes, not NULL: a new CKRecord can't delete a server field, so the old copy would stay usable. Recovery on the same Mac reads the local blob. **Owner-accepted trade: an encrypted copy of the Secret Key is in iCloud, sealed under the code.**

**Backup** (`PasswardsCore/Backup/`): one `.pwbackup` file = a readable header (the account record) + the whole vault sealed under the master key. Opening reuses `AccountCrypto.unlock`/`recover`; no new crypto. A recovery code opens any backup made with it, even after it is replaced, so `encode(includeRecovery:)` can leave it out.
- **A restore is decided by one transaction (`RestoreTests`):** until it is committed, an error or a crash leaves the old vault whole; after it nothing may throw. Whatever can fail goes before it, and is undone after an error: the attachment files are written, inside the transaction, and last of all, right before the commit, the Secret Key is saved (`beforeCommit`), because what the Keychain held before might not go back. Only what this restore replaced is undone, and if that fails the user is told (`keychainNotPutBack`, or `keychainStateUnknown` if the Keychain can't be read afterwards: never claim what it holds then). Only a key that the vault here itself lacks is saved first and stays: an account never changes its key. A Keychain that can't be read isn't one without an entry (`BlobStore.load` throws), and the restore is refused. An attachment is encrypted only once, so a copy in the backup that opens is the right one: it replaces one here that differs or can't be read, before the commit, never after it. If it doesn't open, the one here stays. Until the commit a second link keeps the old file, because one that can't be read isn't a missing one and must come back after a failure. What must follow goes after it, noted in the transaction if a crash may not skip it (`touchIDOutdated`, `accountLocallyChanged`). A new step must take one of these two places.
- `BackupStore.restore` clears every table **including `syncMeta`** in that transaction and inserts everything as pending. Only the note about an unfinished `accountReplacement` stays, or the old account's records would remain in iCloud and be taken for this one's. Only then does it remove leftover files, from a list made at the start of the transaction, since a file that came later is being added. So a new attachment file must appear in the folder only inside the transaction that inserts its row (`fileComesWithRow`).
- Don't clean up after an interrupted restore at launch by guessing: the iOS AutoFill extension runs `AccountController.boot()` in a second process, perhaps while the app is restoring.
- Clearing `syncMeta` forces a full fetch; with the old token, synced items the backup lacks would **silently disappear**. So the live engine must be stopped first, and `SyncController.stop()` must really tear it down (keep `engine` in a local before setting nil, then await its `stop()`), or it writes the old token back. `stop()` doesn't wait for what the engine is still doing, which can be waiting for iCloud and go on after the restore (`SyncStopTests`). So the stop is checked inside every transaction: **code in `Sync/` changes the database only through `database.write`** or an `AppDatabase` function that uses it, never `database.writer.write` (only exception: `addTime`, which changes nothing but its own note), and writes files only inside such a transaction. A check outside it, or once at the start of an operation, isn't enough.
- Restore resets Touch ID; the app then offers to turn it on again. After a crash the next launch turns it off, because its key may be the replaced vault's.
- A failed restore leaves no Secret Key or file of the backup behind. The Secret Key of a replaced account stays in the Keychain on purpose: it may be the only copy.
- **Free space** (`FreeSpace`): `volumeAvailableCapacityForImportantUsage` is 0, not nil, when macOS can't tell (a disk image, or its service doesn't answer), so take the larger of it and `volumeAvailableCapacity`. Refuse only if both are too small.
- `makeBackup` also names the items whose attached file isn't in the backup.

### Secrets after a lock (`LockSecretsTests`)

- Anything that shows or copies a secret after an `await` must go through `AccountController.whileUnlocked {}` or re-check `phase` and `lockCount`.
- New decrypted caches and state belong in `VaultStore.clearSecrets()`.
- **`.onLock` works only in the `body` of a view on screen**, not on a root view given to `NSHostingController` and not in a sheet waiting behind another. A window that shows vault data also needs `.background(ClosesOnLock(appState:))`; a system panel (save, print, Quick Look) needs `appState.onNextLock { … }`. Never use `runModal` or an app-modal `run()`: it holds up auto-lock. Use `FloatingAlert.ask` (a lock or 2 minutes means no), `NSOpenPanel.choose(appState)`, `NSSavePanel.ask` or `TransferWindow`.
- Copy secrets only via `ClipboardManager` / `IOSPasteboardService`, with `field.isSecretWhenCopied`. On macOS never make a revealed secret selectable (drag and Services skip the protection).
- Set a master key only through `AccountController.setMasterKey`, which waits for a lock in progress.
- `AutoLockDeadlines` (tested) decides when idle time or time in the background is over; `AutoLockMonitor` only reports events and sets the timer. It asks on `willBecomeActive`, so a vault that is due is locked before the app can be used, and `didBecomeActive` then offers Touch ID. Idle time before a sleep, the sleep, and idle time after it are one stretch, even if a key press woke the Mac. What can’t be known around a sleep counts as unused; an unlock counts as use.
- `AutoLockMonitor` treats display sleep like Mac sleep. It also runs while onboarding shows the Secret Key; keep it in step with `LockSettings`.
- iOS "Immediately" locks on entering the background (`lock(keepingClipboard: true)`) and clears the copied secret on return. The app-switcher cover is a separate window (`PrivacyWindow`), because sheets sit above any SwiftUI overlay.

## macOS app

### Main window and menus

- `MainWindow` is a plain `HStack` in a `.hiddenTitleBar` window with **no system toolbar**, because macOS 26+ wraps toolbar items in glass capsules. Don't add `.toolbar` items or go back to `NavigationSplitView`/`.sidebar` Lists. The account menu is an overlay, not a popover, which would blend into the sidebar.
- Sizes that follow density or zoom come from `@Environment(\.interface)` (`InterfaceMetrics`), fixed ones from `WindowMetrics`, colors from `Theme`. The theme is set through `NSApp.appearance`.
- All menus are in `App/AppCommands.swift`; views must not define the same shortcuts. Items added to the **File** menu must always be present (`.disabled` when locked), never inside an `if`: a group that is empty at launch makes SwiftUI leave out the whole menu.
- `AppWindows` knows which window is in front, so item commands act on `store.commandItems`. It also checks `NSApp.keyWindow` after every event: macOS’s password suggestions take the keyboard on the lock screen, and nothing announces that the main window has it back. Use `AppWindows.shared.showMain()`, never `NSApp.windows.first`.
- The app keeps running without windows. With the menu bar icon on (`StatusItemController`), ⌘Q only closes the windows; ⌥⌘Q and the icon's menu end it. `applicationShouldTerminate` waits at most 3 s for a save, key removal and the draft; it must never veto, or logging out fails. Quit only through `AppDelegate.quit()`: a second `terminate` while the first one waits ends the app at once. Second shortcuts for a command live in `SecondKeys`.

### VaultStore

- `summaries`/`vaults` are always the whole account (browser, CLI, SSH, import and export use them). **Everything the main window shows goes through `scopedSummaries`/`scopedVaults`**, limited by the active collection. A new list, count or search must use the scoped versions.
- Every move by the user goes through `leavingEditor(_:)`, usually via `show(_:)`. `apply(_:)` and `reveal(_:)` skip it and are only for the store's own moves. Earlier places (Back, unlock) go through `existing(_:)`, which drops what is gone.
- Open and close the editor only through `VaultStore+Editor` (`beginEditing`, `beginNewItem`, `saveEditor`, `endEditing`).
- Writes go through `perform`, one at a time. **Never call something that uses `perform` from inside a `perform` closure: it waits forever.** Start changes from the stored item, never from the cached summary; read what Undo needs inside the closure. Look vaults up by ID, never by `==`.
- Lists are cached in `VaultStore+Lists`; whatever changes a list must raise `listVersion` or be part of `ListKey`.
- `SearchIndex` is in memory only and leaves out `isSecretWhenCopied` fields. Toasts never hold a secret value.
- Log errors through `logFailure` or `error.kindForLog`; the full text can contain file names, so only as private. `vaultForNewItems` decides where new and imported items go.
- `itemKeyCommands(store)` gives a view ⌘C and Delete. Keep them responder commands, not menu shortcuts, so text fields and selected text get the keys first. The sidebar takes only ⌘C: Delete there would archive items while a vault is highlighted.
- `ToastWindows` decides which window shows a toast; a sheet that copies things needs its own `ToastHost(store:itemWindow: true)`.
- `ItemActions`/`ItemActionsMenu` are the only implementation of item actions. ⌘C copies `VaultQuery.primaryField`, never a login's password. There is no star button on the item page; favorites are in the item menus.

### Item page and editor

- `ItemPageContent` also draws old versions in `ItemHistorySheet` (`present == nil` there). Logic is in `PasswardsCore/ItemPage/`; `ItemPageLayout` must not leave out any field (tested for every category).
- Concealment is decided by `field.isSecretWhenCopied`, never by kind alone. Hidden values are always ten dots. A one-time password's setup key is never shown. Reveal goes through `RevealState` and `store.revealedItemIDs`.
- `MarkedText` marks searched words; never use it for a secret. Icon pictures are saved with `updateOverview`, which adds no history version.
- Item windows float (`itemWindowsOnTop`) and step behind a window that opens a sheet.
- `LargeTypeTarget` holds IDs, never the value. In an item window (`\.isItemWindow`) navigate with `store.openLinked`/`store.showList`. Open links through `ItemActions.open`.
- The editor works on a **local `@State` copy**, never on bindings into `store.editorDraft` (it used to crash). ⌘S and the leave question run without the view, so anything outside the item (picked icon, half-typed tag) lives in `EditorExtras.shared`, new files in `store.pendingAttachments`. Background work that will change the item sets `EditorExtras.shared.isBusy`, which blocks saving.
- Change fields and sections by ID (`Editing/ItemEditing.swift`), never by a captured index. Dates are calendar days: convert with `DateValue`/`MonthYear`. Files enter only through `EditorFiles`; drop handlers must check `isFileURL`.
- `Category.offersGenerator(for:)` decides where the generator appears. In the New Item window use the bundled `PopularSite` list, never `FaviconView`, which would send what is typed to the network.

### Quick Access, lock screen, Settings, account dialogs

- `QuickAccessModel` holds everything typed or decrypted. `reset()` drops it and changes `opening`; whatever continues after an `await` must compare it, or a hidden panel fills up again. The panel must not close while `biometricPromptInFlight`. Read shortcut letters with `characters(byApplyingModifiers: .command)`: Hebrew and Cyrillic layouts have no Latin letters otherwise.
- The default shortcut (⌥⌘\ on macOS 27, ⇧⌘Space before) counts for new installations only, because KeyboardShortcuts stores the default on first launch.
- `UnlockModel` + `UnlockField` serve the lock screen and Quick Access; texts come from `UnlockMessage`. `UnlockModel.refresh()` asks the Keychain, so never call it while drawing. `AppState.newAccount` keeps the new Secret Key until onboarding is finished or the vault locks.
- Settings panes are thin wrappers around a `…Content` view with plain values. While locked, nothing protected may be saved: `SecureSettings` would treat it as tampering. Every switch needs code that reads it.
- Show account dialogs with `.accountSheet($sheet, appState:)`. Secrets appear only after `AccountApproval`. The setup QR code holds the email and Secret Key, never the password, for 60 seconds.

### Watchtower and generator

- `WatchtowerReport` holds item IDs only. Local checks are delivered first, then the two network checks. While `report.incomplete` isn't empty, nothing may be called clear. `WatchtowerState` owns one audit task; nothing may write state after `clear()` cancels it.
- Raw values of `WatchtowerCheck` are stored in items and settings keys: never rename them. The page must keep naming and linking Have I Been Pwned (CC BY 4.0). Its breach list is downloaded whole and compared locally.
- `GeneratorHistory.shared` must not save before it has loaded. Strength words come only from `PasswordStrength.Score.label`.

### Import and export

- Dialogs open through `TransferWindow`, which watches `lockCount` itself. Use its `chooseFile`/`chooseDestination`. `VaultTransfer` is the only entry point.
- Whatever an importer skips goes into the batch's `issues`, never dropped silently. `ImportWriter` inserts everything in ONE transaction and builds the records itself, so **a new record column must be added there too**.
- Items deleted in the other app get today as `trashedAt`; with the file's date, `purgeTrash` would erase them at the next launch.
- CSV export writes values **exactly**; never prefix one against spreadsheet formulas, which corrupts passwords. The dialog warns instead. Exports leave out Recently Deleted, have mode 0600 and are deleted on failure.
- Change a CSV column's kind only through `CSVImporter.assign`: one column per kind, or values are lost.
- SwiftUI writes the same text back into a field when a form reappears. A `didSet` that clears an error must check for a real change (`ExportModel.password`), or the message vanishes.
- Our 1PUX also contains `passwards.json`, an exact copy our importer prefers.
- Settings prints the Emergency Kit without the recovery code even when one exists, so its text must be true either way.

### Help

`Passwards/Help/PasswardsHelp.md` is the single source for the in-app Help **and** the website's Help. `HelpLibrary` (Orchestration, tested) splits it into articles at `# ` headings, grouped by `<!-- GROUP: name -->`; any other comment is shown as text. Link inside it with `[text](#heading-slug)`. It is for non-technical readers: plain words, no internals, and every label checked against the code. Printing needs the `com.apple.security.print` entitlement.

## Browser extension + bridge

`BrowserExtension/` is the source for all browsers; `scripts/sync-safari-extension.sh` copies it into `SafariExtension/Resources/` (only the manifest differs; never edit the copy). A new file must also be added to the script and the pbxproj. The app binary is also the native-messaging host (`BrowserHostMode`): a dumb pipe to the bridge socket. `Boot` must check for host mode before CLI commands.

**Protocol version 3** (every field is described in `BrowserWire.swift`; `BrowserWireNamesTests` pins the JSON names). The extension updates separately from the app: new fields stay optional, an unknown method is answered with `unsupported`, and the extension uses new methods only if `status` returns a `version`. It sends one request at a time, so a handler that waits blocks fills.

**Release rules (`SiteMatcherTests`):** every path that hands a password to a page goes through `SiteMatcher.matches(saved:page:)`, which uses the bundled Public Suffix List (`scripts/update-psl.sh`), never a bare domain comparison. IP addresses match only exactly; an https login is never released to an http page. A fill without a page URL is refused. For copies, the **app** writes the clipboard.

**Approval rules (don't weaken):**
- Any program running as the user can read the extension's pairing key, so `withApproval` asks for Touch ID on **every** fill or copy of a password or code, with no cache and no setting. The one exception is Open & Fill (`fill.pending`) started in the app. When the popup starts it (`app.open` with action `fill`), the app asks first and only then stages the one-shot fill. Never let it be staged without one of the two.
- Never answer another method with a saved password: the save card uses `login.check` (yes/no, rate-limited), and the popup has no reveal.
- `copiesCodeAfterFill` (off): the app writes the code to the clipboard; the browser never gets it from this. A generated password enters the history only if the app itself made it.
- **Only a click may open the app.** Requests a page makes by itself use `PASSIVE`, so their first message says `allowLaunch: false`; `BrowserHostMode` reads it and doesn't start Passwards. A new page command that nobody clicked for needs it too (a test checks this).
- `rpc` repeats a request only if it is harmless (`REPEATABLE`) or was refused unseen, so one click never asks twice. The popup closes when the prompt appears, so fills run in `background.js`.
- Pairing is commit-then-reveal (`pair-request` → `pair-commit` → `pair-key` → `pair-response`); without the commitment, a man in the middle can search for keys that make the 6-digit codes match. `revoke(_:)` also ends live sessions. An installed helper file alone never means "connected". A new browser in `BrowserIntegration.known` also needs its folder in both entitlements files.

**Page rules (don't weaken):**
- Content scripts may use only `PAGE_COMMANDS`, from the top frame of a page that isn't sandboxed, and always for `sender.url`: never `sender.tab.url`, which may already be the next page, and never a URL in the message.
- A captured password stays in the background worker with the address it was typed on, never goes back to a page, and is dropped when the app is seen locked. If it isn't clear which login it belongs to, the user chooses; never preselect a guess. With several logins of the same username, that means the one filled for this very sign-in (`createFills`: used up by one sign-in, gone with the page or after 3 minutes; a name picked for step one goes on only if that step was sent, and not after another website; the name typed or picked there lives and ends with it, and counts for a change-password form only after a password was sent and not refused; a login filled later replaces it), or none. Sites rewrite names: if the names seen in one sign-in (`otherNames`) lead to different logins, none is preselected, even if the last one matches exactly. `BrowserLogins.sameUsername` and `sameUsername` in `background.js` are the same rule twice, because app and extension are updated separately.
- On-page UI goes through `overlay()`: closed shadow root, top layer, trusted events only, and clicks refused when our element was altered or covered. Safari can't check for covering elements, so the other checks must work without `IntersectionObserver`. Inside a modal dialog, add our elements to that dialog, or they can't be clicked. Focus and submit events inside a shadow tree don't reach the document: `watch(root)` listens on each tree.
- Decisions about fields and captures are pure functions (`PasswardsForms` and others), tested in `BrowserExtension/tests`, which isn't shipped to Safari.

## SSH agent, CLI, Developer page

- `SSHKey.parse(_:passphrase:)` reads OpenSSH, PKCS#1, PKCS#8 and SEC1 keys. The public half is always computed from the private one. `SSHKeyIndex` (Orchestration, tested) remembers it per item until the item changes or the vault locks, so the first search after an unlock or a change has to read private keys **before** the approval, to compute their public halves (it stops at the key it looks for, and drops each one at once). Later searches read none of the keys already in the index and unchanged; one that isn’t there yet still needs its first read. A signature reads only its own key, after the approval. Never keep a private key in it. Parse and sign off the main actor: RSA is slow. Tests compare with the system `ssh-keygen`.
- Both sockets sit on `UnixSocketServer` (0600, same user only). The name of the app that asked (`RequestingApp`) is information, not proof.
- `HeldSSHRequests` keeps requests of programs that aren't in front until the user goes there or opens them from the menu bar icon. Releasing one only allows the prompt; it is never an approval.
- **Approval rules (don't weaken):** `SSHKeyIndex.sign` (tested) signs only after `.approved` or `.remembered`, keeps no private key while the prompt is open, reads the item afterwards, and right before signing checks once more that it is still an SSH key, not archived, not deleted, with the same key. `SSHApprovals` are per key and scope, stamped with `lockCount`, and end on every lock. An unknown program is remembered only under "any app". Every CLI `get` asks for Touch ID, with no cache, and `CLIResolver.get` (tested) gives nothing of an item that was archived, deleted or moved while the user was being asked. A prompt closes when its caller hangs up; a cancelled prompt always means no. Never log item titles.
- **CLI:** `CLITool` does the work, `CLIMode` is a thin wrapper. `CLIResolver` never guesses: an ambiguous name is an error. A one-time password field gives the current code; the setup key only with `?attribute=otp-secret`. Exit codes are the raw values of `CLIFailure.Code`.
- Change the switches only through `SSHAgentController.setEnabled` / `CLIControlController.setEnabled`.

## iOS app (`PasswardsiOS/`)

iOS 18, iPhone only, bundle id `com.michael.passwards`, default MainActor isolation. It uses the same `AccountController`, `SyncController`, repos and crypto as the Mac, and the same App Group (`group.com.michael.passwards`), keychain group and iCloud container. `IOSVaultModel` is its `VaultStore`; `IOSWatchtowerModel` has its own 0–100 score. The tabs are in `Home/IOSMainTabs.swift`, the sheets in `Items/IOSSheets.swift`.

- **pbxproj gotcha (opposite of macOS):** new `PasswardsiOS/` files **must be added to `project.pbxproj`** (file reference, build file, group, Sources phase; earlier done with the `xcodeproj` Ruby gem), or they silently aren't compiled.
- **Push:** the entitlement is `aps-environment` on iOS but `com.apple.developer.aps-environment` on the Mac. Xcode drops the wrong one without a word, and changes from other devices then arrive only at the next unlock. Check the signed app with `codesign -d --entitlements -`.
- **`Color(light:dark:)` crash:** its initializer must stay `nonisolated`. SwiftUI resolves colors on a background thread, and a MainActor closure there ends in `dispatch_assert_queue` → SIGTRAP.
- `IOSCodeScanner` reads the Mac's `SetupCode`; never log or show what the camera reads. AutoFill checks a hand-picked login with `autofillChoice(on:)` (fill, ask or refuse).
- **Tab bar:** real Liquid Glass (`.glassEffect(.regular.interactive(), in:)`) on iOS 26, `.ultraThinMaterial` + hairline before. No `.plusLighter` sheen (looks milky) and no `GlassEffectContainer` + `glassEffectID` (endless re-rendering).
- **Favicons** are loaded centrally into `IOSVaultModel.favicons` and passed down as a plain `UIImage` to the stateless `FaviconImage`. A leaf with its own `@State`/`.task`, or a `UIViewRepresentable`, does NOT show on the Home tab. `IOSFaviconLoader` guards every address and redirect against private networks (`SSRFRedirectGuard`).
- **No headless UI tests:** check on the simulator (`xcodebuild` + `simctl`). `-uiPreview <screen>` (Debug) shows one seeded screen, but it skips `boot()`, which makes `SyncController` loop and starves favicons. Check favicons and speed with a real account on the simulator.

## Testing conventions

Swift Testing (`@Test`/`#expect`), not XCTest. Crypto and TOTP changes must keep the published test vectors green. `TestEnvironment.make()` (`StorageTests`) builds an unlocked in-memory vault; reuse it. Importers run against inline fixtures, HIBP against recorded responses, never live calls. A test that needs a whole `AccountController` starts it on a `TestDevice` (`RestoreTests`), with its own folder, Keychain and Touch ID; never call its `eraseVaultAndRestartOnboarding` or `signOut`, which still delete the real folder. **Never write a test that touches `…/Application Support/2Password/`**: that is the owner's real vault.

**`TEST_LOG.md`** is the owner's record of test runs. **Append a dated row to its run log after each `swift test` / `xcodebuild` run**, until the app ships.

## Dev references

`docs/agent-teams.md`: how to run agent teams in this repo (enabled in `.claude/settings.local.json`).
`docs/future-improvements.md`: small known weaknesses that were judged not worth a change yet.
