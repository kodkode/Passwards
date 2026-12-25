# The Passwards website

A static site: the home page (`index.html`) and the Help (`help/index.html`). No framework, no packages, and nothing is loaded from other servers (a Content-Security-Policy in each page enforces that).

## See it

```bash
python3 -m http.server 4173 --directory website
```

Then open http://localhost:4173. The demos that encrypt things need `localhost` or https, so opening the file directly isn't enough.

## What is written by hand, and what is generated

| File | Where it comes from |
|------|---------------------|
| `index.html`, `assets/css`, `assets/js` | Written by hand |
| `help/index.html` | `node website/build.mjs`, from `Passwards/Help/PasswardsHelp.md` |
| The questions in `index.html` (between the `FAQ:START` and `FAQ:END` comments) | The same script, from the Help's "Questions and Answers" |
| `assets/data/words.json` | The same script, from the generator's word list in `PasswardsCore/Resources` |

Run `node website/build.mjs` after the Help changes. It stops with an error if a link inside the Help leads nowhere. It splits the file by the same rules as `HelpLibrary.swift`; keep the two in step.

## Rules

- **Only say what is true of the apps.** The numbers and labels on the home page were checked against the code and the Help. The Watchtower demo uses the sum from `WatchtowerReport.computedScore`, the generator the character sets and strength limits from `PasswordGenerator` and `PasswordStrength`, and the key demo the steps of `KeyDerivation` and `EncryptedBlob`. If one of those changes, change `assets/js/home.js` too.
- **Screenshots show a made-up account only**: the Mac test app (`scripts/build-test-app.sh`) and the iPhone simulator with `-uiPreview`. Never the real vault.
- **No assets or wording of other password managers.** They are named only where Passwards imports from them.
- **No requests to other servers.** Fonts are in `assets/fonts` (Fredoka, DM Sans and Geist Mono, all under the SIL Open Font License).

## Putting it online

Upload the `website` folder as it is to any static host. Nothing has been deployed yet.
