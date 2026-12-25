import KeyboardShortcuts
import SwiftUI

/// Help > Keyboard Shortcuts (⌘/).
struct ShortcutListView: View {
    static let windowID = "shortcuts"

    private static func global(_ name: KeyboardShortcuts.Name) -> String {
        KeyboardShortcuts.getShortcut(for: name)?.description ?? "Not set"
    }

    private var groups: [(title: String, rows: [(action: String, keys: String)])] {
        [
            ("Everywhere", [
                ("Quick Access", Self.global(.toggleQuickAccess)),
                ("Lock Passwards", Self.global(.lockApp)),
                ("Show Passwards", Self.global(.showApp)),
            ]),
        ] + ShortcutCatalog.fixed
    }

    var body: some View {
        let groups = groups
        HStack(alignment: .top, spacing: 36) {
            ForEach(Array(stride(from: 0, to: groups.count, by: 2)), id: \.self) { column(groups.dropFirst($0).prefix(2)) }
        }
        .padding(28)
        .background(Theme.detailBackground)
    }

    private func column(_ groups: some Collection<(title: String, rows: [(action: String, keys: String)])>) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            ForEach(Array(groups), id: \.title) { group in
                VStack(alignment: .leading, spacing: 9) {
                    Text(group.title)
                        .font(.system(size: 13, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    ForEach(group.rows, id: \.action) { row in
                        HStack(spacing: 14) {
                            Text(row.action).foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                            Text(row.keys).fontWeight(.medium)
                        }
                        .font(.system(size: 12.5))
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
        .frame(width: 250)
    }
}
