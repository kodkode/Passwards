import KeyboardShortcuts
import SwiftUI
import PasswardsCore

struct ShortcutsPane: View {
    /// Two of our own actions with the same keys. macOS's own conflicts are reported
    /// by the recorder when the keys are pressed.
    @State private var clash: String?

    private static let titles: [(name: KeyboardShortcuts.Name, title: String)] = [
        (.toggleQuickAccess, "Open Quick Access"), (.lockApp, "Lock Passwards"), (.showApp, "Show Passwards"),
    ]

    var body: some View {
        SettingsSection("Work in every app") {
            VStack(spacing: 0) {
                ForEach(Self.titles, id: \.title) { name, title in
                    if title != Self.titles[0].title { Theme.fieldCardBorder.frame(height: 1) }
                    HStack(spacing: 10) {
                        Text(title).font(.system(size: 13)).accessibilityHidden(true)
                        Spacer()
                        KeyboardShortcuts.Recorder(for: name) { _ in findClash() }
                            .accessibilityLabel("Shortcut for \(title)")
                        Button("Reset") {
                            KeyboardShortcuts.reset(name)
                            findClash()
                        }
                        .buttonStyle(FlatButtonStyle())
                        .help(name == .showApp ? "Remove the shortcut" : "Go back to the usual shortcut")
                        .accessibilityLabel("Reset the shortcut for \(title)")
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 46)
                }
            }
            .transferCard()
            // Setting one claims the keys from macOS at once, and those belong to the real app.
            .disabled(TestMode.isOn)
            if let clash { SettingsProblem(clash) }
            SettingsNote(TestMode.isOn
                ? "The test app leaves these to the real one."
                : "Click a shortcut and press the new keys. Keys that another app uses may not reach Passwards; pick others if nothing happens.")
        }
        .onAppear(perform: findClash)

        ForEach(ShortcutCatalog.fixed, id: \.title) { group in
            SettingsSection(group.title) {
                VStack(spacing: 7) {
                    ForEach(group.rows, id: \.action) { row in
                        HStack {
                            Text(row.action).foregroundStyle(.secondary)
                            Spacer()
                            Text(row.keys).fontWeight(.medium)
                        }
                        .font(.system(size: 13))
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    private func findClash() {
        let used = Self.titles.compactMap { name, title in KeyboardShortcuts.getShortcut(for: name).map { ($0, title) } }
        clash = Dictionary(grouping: used, by: \.0).values.first { $0.count > 1 }.map { same in
            "\(same.map { "“\($0.1)”" }.joined(separator: " and ")) use the same keys, so both happen at once. Change one of them."
        }
    }
}
