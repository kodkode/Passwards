# Passwards

A password manager for macOS and iOS, written in Swift and SwiftUI with real cryptography, and built for one person's daily use.

The Mac app is a clone of 1Password 8's layout and behaviour. The iPhone app has its own design. All icons and artwork are original drawings. Passwards is a personal project and isn't affiliated with or endorsed by 1Password.

![macOS 15+](https://img.shields.io/badge/macOS-15%2B-blue) ![iOS 18+](https://img.shields.io/badge/iOS-18%2B-blue) ![Swift 6](https://img.shields.io/badge/Swift-6-orange)

## What's implemented

### Security

- **Two secrets make the key.** The account password and a **Secret Key** (`A3-XXXXXX-…`) that is made on the device and kept in the Keychain. The Secret Key is also printed on the **Emergency Kit** PDF.
- **Key derivation:** NFKD-normalized password → HKDF salt expansion (bound to the email) → **PBKDF2-HMAC-SHA256 × 650,000** → XOR with HKDF(Secret Key) → account unlock key → master key → per-vault keys → per-item keys.
- **AES-256-GCM everywhere**, with additional data that binds each ciphertext to its record type and ID. Every database column and CloudKit field that holds item or vault data is ciphertext.
- **Touch ID** (Mac) and **Face ID** (iPhone) unlock through a Secure Enclave key that wraps the master key. The key is per device and never syncs.
- **Auto-lock** on idle time, sleep, screen lock and screensaver, and `⇧⌘L`. The account password is asked for again every few days. Copied secrets are cleared from the clipboard after 90 seconds by default, and on lock.
- **Protected settings:** a signed copy of the security settings is checked at every unlock. A value that another program changed while the app was locked is put back, with a notice.
- **Recovery code** (opt-in): a long `RC-…` code that sets a new account password when the old one is forgotten.
- **Encrypted backup** (opt-in): one `.pwbackup` file with the whole vault, sealed like the vault itself.

### Items and the main window

- **22 item types** with built-in field templates, custom fields and sections, nested tags (`Work/Clients`), favorites, archive, Recently Deleted (purged after 30 days), several vaults, collections, links between items, item history with restore, password history, and encrypted file attachments (up to 25 MB each).
- **Three-pane main window:** sidebar, item list with filter and sort, and an item page with click-to-copy rows, reveal and conceal, Large Type, strength bars and colored passwords (blue digits, red symbols). Website icons are fetched from the website itself, with no third-party service in between.
- **Password generator:** Smart, Random (8 to 100 characters), Memorable (3 to 15 words from the EFF word list) and PIN (3 to 12 digits, common PINs left out). The strength rating comes from a local estimator and a bundled list of the 100,000 most common passwords.
- **One-time passwords:** RFC 6238, checked against the RFC's test vectors. Accepts `otpauth://` addresses, bare setup keys, QR codes from a picture, and Steam keys.
- **Quick Access:** a search panel that opens over any app with `⌥⌘\` on macOS 27, or `⇧⌘Space` on earlier versions. Return opens and fills, `⌘C` copies the username, `⇧⌘C` the password, `⌥⌘C` the one-time password.
- **Watchtower:** compromised websites, vulnerable, reused and weak passwords, unsecured `http` addresses, available two-factor authentication, expiring items and duplicates, with a score from 0 to 1000.
- **Import:** 1PUX, CSV and JSON files, with step-by-step instructions for 1Password, Apple Passwords or Safari, Chrome, Edge, Brave, Firefox, Bitwarden, LastPass, Dashlane and KeePass or KeePassXC.
- **Export:** 1PUX, CSV and JSON, after the account password is typed again.
- Menu bar icon, Settings (ten pages), light and dark themes, start at login, and in-app Help.

### Browser extension

Fills and saves logins in Chrome (also Beta, Dev and Canary), Brave, Edge, Arc, Vivaldi, Chromium, and Safari 18.4 or later.

- Fills usernames, passwords and one-time passwords, offers a new password on sign-up pages, and offers to save a new or changed login.
- **Every fill or copy of a password or code is approved with Touch ID in the app**, with no cache and no setting to turn that off. The one exception is Open and Fill started from Passwards itself.
- A login is only released to the website it was saved for. Matching uses the bundled Public Suffix List, IP addresses must match exactly, and an `https` login is never filled on an `http` page.
- The browser and the app pair once, with a 6-digit code shown on both sides. The app binary is also the native-messaging host.

### SSH agent

Keeps SSH keys in the vault, so `ssh` and `git` can use them without key files on disk.

- Ed25519, RSA and ECDSA keys, read from OpenSSH, PKCS#1, PKCS#8 and SEC1 files.
- **Each use is approved in a prompt that names the program and the key.** An approval can count just once, for one terminal window, for the app that asked, or for any app. Approvals are per key, and locking Passwards ends all of them.
- Server bookmarks, and an activity list of which programs used which keys.

### Command line

The `passwards` command reads items for Terminal and scripts.

```bash
passwards vault list
passwards item list --vault Work --tag dev
passwards item get GitHub --fields username,password
passwards item get GitHub --otp
passwards read "op://Personal/GitHub/password"
passwards generate --length 24
```

- **Every read of an item is approved with Touch ID**, with no cache. Lists of vaults and items don't ask.
- An ambiguous name is an error, never a guess. Exit codes tell a script what went wrong (locked, not found, not approved, and so on).

### iPhone app

- The same account and vault as the Mac, shared through iCloud. A new iPhone joins by scanning a code shown on the Mac.
- Browse, search, add and edit items, with a security score ("Sentinel") from 0 to 100.
- **AutoFill** for other apps and Safari, through a credential provider extension.

### iCloud sync

CloudKit with `CKSyncEngine`, verified between two Macs and an iPhone. Only ciphertext is uploaded, so sync also runs while the app is locked. The newest change wins, and the losing version is kept in the item's history on that device. Deletions are tombstoned. There is no Passwards server.

## Building

You need Xcode 26 or later. The apps run on macOS 15 and iOS 18 or later.

```bash
open Passwards.xcodeproj   # then ⌘R, or:
xcodebuild -project Passwards.xcodeproj -scheme Passwards -configuration Debug -allowProvisioningUpdates build
```

The project is set up for its maker's Apple Developer account. To build the real app yourself, put in your own team, bundle IDs, app group and iCloud container.

The iPhone app is the `PasswardsiOS` target. Build it from Xcode.

### Tests

The unit tests live in the Swift package and need no signing:

```bash
cd Packages/PasswardsCore && swift test
```

The browser extension's logic has its own tests, which need no packages:

```bash
node --test BrowserExtension/tests/*.test.js
```

### Test app

The test app is the Debug Mac app under its own bundle ID, with a made-up account. It has its own container and no iCloud, App Group or shared Keychain access, so it never touches a real vault. It needs no Apple Developer account.

```bash
scripts/build-test-app.sh build/test
open -n "build/test/Passwards Test.app" --args -testReset YES -testSeed YES
```

`scripts/smoke-test-app.sh build/test` clicks through the main actions. It takes the keyboard and mouse for about a minute.

### Browser extension

- **Chrome and the others:** in Passwards, open **Settings > Browser** and click **Install…** beside the browser. Then open `chrome://extensions`, turn on **Developer mode**, click **Load unpacked** and choose the `BrowserExtension` folder.
- **Safari:** the `SafariExtension` target is built with the Mac app. `BrowserExtension/` is the only source: after a change, run `scripts/sync-safari-extension.sh` to copy it into `SafariExtension/Resources/`.

## iCloud sync setup

The Mac app signs with `Passwards/Passwards+CloudKit.entitlements`, so sync is on in a normal build.

1. Sign in to Xcode with a paid Apple Developer account, and use your own iCloud container, app group and bundle IDs.
2. Debug builds use CloudKit's **Development** environment, where record types appear on first write.
3. Before a **Production** build, deploy the schema in the [CloudKit Console](https://icloud.developer.apple.com) (Development → Deploy Schema Changes), or uploads fail there.

The app checks for the entitlement when it starts. Without it, sync stays off and the vault stays on that device.

## Architecture

```
Packages/PasswardsCore/                # Swift package: everything that can be tested without an app
  Sources/PasswardsCore/
    Crypto/         key derivation, AES-GCM blobs, key store, Keychain, Secure Enclave, recovery code
    Models/         items, fields, sections, the 22 item types
    Storage/        GRDB (SQLite) with ciphertext-only columns, attachments
    Sync/           CKSyncEngine and record coding
    Backup/         the .pwbackup file
    Generator/      password generator, strength estimator, word list
    TOTP/           RFC 6238, otpauth parser, Base32
    Watchtower/     the checks, Have I Been Pwned client, 2fa.directory matcher
    Importers/      1PUX, CSV and JSON import and export
    BrowserBridge/  pairing, encrypted channel and site matching for the browser extension
    SSH/            key parsing, agent protocol, approvals
    CLI/            the passwards command
  Sources/PasswardsOrchestration/      # shared by both apps: account and sync controllers, saving, search
Passwards/           # Mac app (SwiftUI and AppKit)
PasswardsiOS/        # iPhone app and its AutoFill extension
BrowserExtension/    # extension source for every browser, with its tests
SafariExtension/     # Safari wrapper around a copy of BrowserExtension/
scripts/             # test app, smoke test, Safari sync, Public Suffix List update
website/             # the product website and its Help page (static, no build step)
```

Dependencies: **GRDB**, **ZIPFoundation** and **KeyboardShortcuts**. All cryptography is Apple's (CryptoKit, CommonCrypto, Security) plus the project's own `BcryptPBKDF` for SSH key files. No third-party code touches key material.

Local data on the Mac: `~/Library/Containers/com.michael.passwards/Data/Library/Application Support/2Password/` (SQLite database and encrypted attachment files). The folder keeps the app's earlier name on purpose, so existing vaults stay reachable. On the iPhone the vault is in the shared App Group container, where the AutoFill extension can reach it.

The in-app Help and the website's Help come from one file, `Passwards/Help/PasswardsHelp.md`.

## Deliberately deferred

The seams for these are in `Packages/PasswardsCore/Sources/PasswardsCore/ExtensionPoints.swift`.

- Passkeys
- Sharing items or vaults with other people (needs a server)

## Security notes

- **Exports are plaintext by design.** 1PUX, CSV and JSON exports ask for the account password first and warn about it. For a safe copy, use an encrypted backup instead.
- **The account password is never stored.** The Secret Key is not in the database. With a recovery code turned on, a copy of the Secret Key sealed under that code is in iCloud. That is an accepted trade: someone with the code and access to the iCloud account, or to a backup, can open the vault.
- **Without the account password there is no way in**, unless a recovery code was set up first. Nobody can look the password up.
- **What isn't encrypted:** the email address, record IDs, how many items there are, and when they were changed.
- **What goes to the internet:** the encrypted vault, to the user's own iCloud. Two Watchtower checks against [Have I Been Pwned](https://haveibeenpwned.com) (CC BY 4.0): the first 5 characters of each password's SHA-1 hash, and a download of the whole breach list, which is compared on the device. Website icons, each from the website itself. Sync, each Watchtower check and website icons can be turned off.
- **Memory:** Swift cannot guarantee that secrets are wiped from memory, so they may stay briefly in freed memory. The threat model is theft of data at rest, not a live machine that an attacker already controls.

## Acknowledgements

Breach data from Have I Been Pwned. Memorable passwords use the EFF's long word list. Two-factor data is a snapshot of 2fa.directory. Website matching uses the Public Suffix List. The typefaces Fredoka, DM Sans and Geist Mono are used under the SIL Open Font License.
