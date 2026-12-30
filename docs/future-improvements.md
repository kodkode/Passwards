# Future improvements

Small, known weaknesses that were judged not worth a change yet. None of them blocks a release. Remove an entry once it is done.

## Replacing the account in iCloud: identical notes

*Low severity, only constructed cases. Found in the review of Phase 3 (2026-12-29).*

`SyncEngine.addTime` (`AccountReplacement.swift`) adds the time of the overwrite to the stored note only if the note is still, byte for byte, the one it was written for. If a later replacement stored exactly the same note, a late answer to the earlier one could add its older time. An old record uploaded between the two would then stay in iCloud.

Possible fix: give every note its own random ID.

## A failed restore: a third Secret Key in the Keychain

*Low severity, only constructed cases. Found in the review of Phase 3 (2026-12-29).*

After a failed restore, `BackupRestoreError.keychainNotPutBack` says that the Keychain now holds the backup's Secret Key. The app concludes this from the entry being different from the one before. If another program had stored a third value at that very moment, the message would name the wrong key. The vault itself isn't affected.

Possible fix: compare the entry with the backup's Secret Key too, and use `keychainStateUnknown` if it is neither.

## Browser extension: forms that ask only for a new password

*Low severity: the card names the login, and nothing is saved without a click. Found in the review of Phase 4 (2026-12-30).*

A form with a new password but no current one and no username can be the second page of a sign-up, a password reset, or a change of password on a site that doesn't ask for the old one. The page doesn't say which. The extension treats it like the second page of a sign-in: it uses the name sent on this site in the last 3 minutes, unless another website was visited before a password was sent. If the user starts to sign in as A, gives up, and then opens B's reset page on the same site in the same tab, A can be preselected.

Possible fix: never preselect on such a form. Sign-ups and resets that ask for the name one page earlier would then lose it, and the user would have to choose or type it every time.

## Browser extension: more than 50 logins for one website

*Low severity: needs more than 50 saved logins for the same website. Found in the review of Phase 4 (2026-12-30).*

For the save card, the app names at most 50 logins of the website (`BrowserLogins.candidates`), those with the username on the page first. The extension decides from that list alone. A login that isn't in it can't be chosen in the card or preselected, even if it was the one just filled. And if a name used earlier in the same sign-in belongs to such a login, the extension doesn't see the conflict, and can preselect the login with the name the page shows.

Possible fix: let the answer say that the list isn't complete, and preselect nothing then; or let the extension send the filled login and the other names, so that the app always includes those.

## The countdown of a one-time password keeps the processor busy

*Low severity: costs battery, nothing else. Found in Phase 6 (2026-12-30).*

While an item with a one-time password is open in the window in use, the ring beside the code moves without a pause (`CountdownPill` in `TOTPCodeView.swift`). In the Debug build that took about a third of one processor core; the same window with an item without a one-time password took nothing measurable. The Release build wasn't measured; that comes first, as a separate task. The ring stops when the window isn't in use, and with Reduce Motion on.

Possible fix: move the ring once a second, without the animation in between.

## Test driver: empty values among the attributes read at once

*Test tool only. Found in the review of Phase 6 (2026-12-30).*

`readAll` in `scripts/drive-test-app.swift` drops the attributes that come back as an error, but keeps an empty value (`CFNull`) as if the element had that attribute. Code that expects a certain type, such as the forced cast to `AXValue` in `frame`, could then fail or read nonsense.

Fix: leave out `CFNull` too when filling `visited`.

## Click-through test: "gone" also passes if the window can't be read

*Test tool only. Found in the review of Phase 6 (2026-12-30).*

`gone` in `scripts/smoke-test-app.sh` passes as soon as the text isn't in the output of `drive tree`. If the driver fails, for example because the app has quit, there is no such text either, and the step passes.

Fix: count a "not there" only if `drive tree` succeeded. It also succeeds, with no output, when the app has no window, so an empty answer shouldn't count either.
