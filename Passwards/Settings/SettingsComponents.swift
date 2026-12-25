import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// A bold heading with its settings below it.
struct SettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsHeading(title)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SettingsHeading: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.system(size: 15, weight: .bold)).accessibilityAddTraits(.isHeader)
    }
}

/// Gray helper text.
struct SettingsNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct SettingsProblem: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.system(size: 12))
            .foregroundStyle(Theme.strengthColor(.terrible))
            .fixedSize(horizontal: false, vertical: true)
            .onAppear { AccessibilityNotification.Announcement(text).post() }
    }
}

struct SettingsCheckbox: View {
    let title: String
    var note: String?
    @Binding var isOn: Bool

    init(_ title: String, note: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.note = note
        _isOn = isOn
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(title, isOn: $isOn)
                .toggleStyle(.checkbox)
                .font(.system(size: 13))
                .accessibilityHint(note ?? "")
            if let note { SettingsNote(note).padding(.leading, 20).accessibilityHidden(true) }
        }
    }
}

/// A line of text ending in a pop-up. A stored value that isn't among the choices
/// (set by an older version, or by hand) is listed too, rather than shown as blank.
struct SettingsPopup<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let choices: [Value]
    let name: (Value) -> String
    @Environment(\.isEnabled) private var isEnabled

    init(_ title: String, selection: Binding<Value>, choices: [Value], name: @escaping (Value) -> String) {
        self.title = title
        _selection = selection
        self.choices = choices
        self.name = name
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 13)).opacity(isEnabled ? 1 : 0.4).accessibilityHidden(true)
            Picker(title, selection: $selection) {
                ForEach(choices.contains(selection) ? choices : [selection] + choices, id: \.self) {
                    Text(name($0)).tag($0)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
        }
    }
}

/// Shown in panes that hold account data or protected settings while the vault is locked.
struct SettingsLockedNote: View {
    let text: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.fill").foregroundStyle(.secondary).accessibilityHidden(true)
            Text(text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Unlock…") { AppWindows.shared.showMain() }.buttonStyle(FlatButtonStyle())
        }
        .padding(12)
        .transferCard()
    }
}

/// How settings spell out times.
enum SettingsTime {
    static func hours(_ hours: Int) -> String {
        switch hours {
        case 0: "Never"
        case let hours where hours % 168 == 0: count(hours / 168, "week")
        case let hours where hours % 24 == 0: count(hours / 24, "day")
        default: count(hours, "hour")
        }
    }

    static func minutes(_ minutes: Int) -> String {
        switch minutes {
        case 0: "Never"
        case let minutes where minutes % 60 == 0: count(minutes / 60, "hour")
        default: count(minutes, "minute")
        }
    }

    static func seconds(_ seconds: Int) -> String {
        switch seconds {
        case 0: "Never"
        case let seconds where seconds % 60 == 0: count(seconds / 60, "minute")
        default: count(seconds, "second")
        }
    }

    private static func count(_ number: Int, _ unit: String) -> String { "\(number) \(unit)\(number == 1 ? "" : "s")" }
}
