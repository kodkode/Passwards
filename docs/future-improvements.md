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
