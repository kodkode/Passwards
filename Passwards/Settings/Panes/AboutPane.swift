import SwiftUI
import PasswardsCore
import PasswardsOrchestration

struct AboutPane: View {
    let appState: AppState
    @State private var copied = false

    static let version: String = {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }()

    var body: some View {
        HStack(spacing: 18) {
            AppIconImage(size: 84).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text("Passwards").font(.system(size: 22, weight: .bold)).accessibilityAddTraits(.isHeader)
                Button {
                    ClipboardManager.copy("Passwards \(Self.version)")
                    copied = true
                } label: {
                    HStack(spacing: 6) {
                        Text(copied ? "Copied" : "Version \(Self.version)")
                        Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 11))
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Copy the version")
                .accessibilityLabel(copied ? "Copied" : "Version \(Self.version)")
                .accessibilityHint("Copies the version")
                .task(id: copied) {
                    guard copied, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
                    copied = false
                }
                Text("Your passwords stay yours: encrypted on your devices, with keys only you have.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        credits("Data", [
            Credit("Have I Been Pwned", "The breach list and the leaked-password check. Creative Commons Attribution 4.0.", "https://haveibeenpwned.com"),
            Credit("2fa.directory", "Which websites offer one-time passwords.", "https://2fa.directory"),
            Credit("Public Suffix List", "Tells where one website ends and another begins. By Mozilla and volunteers, Mozilla Public License 2.0.", "https://publicsuffix.org"),
            Credit("EFF word list", "The words in memorable passwords. By the Electronic Frontier Foundation, Creative Commons Attribution.", "https://www.eff.org/dice"),
        ])
        credits("Software", [
            Credit("GRDB.swift", "Copyright © 2015–2025 Gwendal Roué. MIT License.", "https://github.com/groue/GRDB.swift"),
            Credit("KeyboardShortcuts", "Copyright © Sindre Sorhus. MIT License.", "https://github.com/sindresorhus/KeyboardShortcuts"),
            Credit("ZIPFoundation", "Copyright © 2017–2025 Thomas Zoechling. MIT License.", "https://github.com/weichsel/ZIPFoundation"),
        ])
        DisclosureGroup("MIT License text") {
            SettingsNote(Self.mitLicense).padding(.top, 8)
        }
        .font(.system(size: 13))
    }

    private struct Credit {
        let name, detail: String
        let url: URL
        init(_ name: String, _ detail: String, _ url: String) {
            self.name = name
            self.detail = detail
            self.url = URL(string: url)!
        }
    }

    private func credits(_ title: String, _ credits: [Credit]) -> some View {
        SettingsSection(title) {
            VStack(spacing: 0) {
                ForEach(credits, id: \.name) { credit in
                    if credit.name != credits.first?.name { Theme.fieldCardBorder.frame(height: 1) }
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(credit.name).font(.system(size: 13, weight: .medium))
                            SettingsNote(credit.detail)
                        }
                        .accessibilityElement(children: .combine)
                        Spacer(minLength: 0)
                        Button { open(credit.url) } label: { Image(systemName: "arrow.up.right.square") }
                            .buttonStyle(.borderless)
                            .help(credit.url.absoluteString)
                            .accessibilityLabel("Open the \(credit.name) website")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                }
            }
            .transferCard()
        }
    }

    private func open(_ url: URL) {
        if let store = appState.vaultStore {
            ItemActions.open(url, store: store)
        } else if !TestMode.isOn {
            NSWorkspace.shared.open(url)
        }
    }

    private static let mitLicense = """
    Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the “Software”), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED “AS IS”, WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
    """
}
