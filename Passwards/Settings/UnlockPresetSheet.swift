import SwiftUI
import PasswardsOrchestration

extension UnlockPreset {
    var title: String {
        switch self {
        case .convenient: "Convenient"
        case .balanced: "Balanced"
        case .strict: "Strict"
        }
    }

    var summary: String {
        switch self {
        case .convenient: "Locks rarely and lets Touch ID do the work. For a Mac only you use."
        case .balanced: "Locks when you step away. Right for most people."
        case .strict: "Locks after a minute and asks for the password often. For shared places."
        }
    }

    fileprivate var symbol: String {
        switch self {
        case .convenient: "hare.fill"
        case .balanced: "scalemass.fill"
        case .strict: "shield.lefthalf.filled"
        }
    }
}

/// Picks a ready-made set of lock settings and shows what it would change.
struct UnlockPresetSheet: View {
    let current: LockSettings
    let apply: (LockSettings) -> Void
    let close: () -> Void
    @State private var chosen: UnlockPreset?

    init(current: LockSettings, chosen: UnlockPreset? = nil, apply: @escaping (LockSettings) -> Void, close: @escaping () -> Void) {
        self.current = current
        self.apply = apply
        self.close = close
        _chosen = State(initialValue: chosen ?? UnlockPreset.matching(current))
    }

    var body: some View {
        TransferPage(title: "How should Passwards lock?", close: close) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    ForEach(UnlockPreset.allCases, id: \.self, content: card)
                }
                .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 0) {
                    ForEach(rows, id: \.title) { row in
                        if row.title != rows.first?.title { Theme.fieldCardBorder.frame(height: 1) }
                        HStack(spacing: 7) {
                            Text(row.title)
                            Spacer()
                            if row.new != row.old {
                                Text(row.old).foregroundStyle(.secondary)
                                Image(systemName: "arrow.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                            }
                            Text(row.new).fontWeight(row.new == row.old ? .regular : .semibold)
                        }
                        .font(.system(size: 12.5))
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(row.new == row.old ? "\(row.title): \(row.new)" : "\(row.title): changes from \(row.old) to \(row.new)")
                    }
                }
                .transferCard()
                SettingsNote("You can still change each one afterwards.")
            }
            .padding(.horizontal, 22)
            .padding(.top, 6)
        } footer: {
            Button("Cancel", action: close).buttonStyle(.transferSecondary)
            Button("Use This Preset") {
                if let chosen { apply(chosen.settings) }
                close()
            }
            .buttonStyle(.transferPrimary)
            .keyboardShortcut(.defaultAction)
            .disabled(chosen == nil || chosen?.settings == current)
        }
        .frame(width: 600, height: 500)
    }

    private func card(_ preset: UnlockPreset) -> some View {
        let isChosen = preset == chosen
        let shape = RoundedRectangle(cornerRadius: 8)
        return Button { chosen = preset } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Image(systemName: preset.symbol).font(.system(size: 17)).foregroundStyle(Theme.accent)
                    Spacer()
                    if isChosen { Image(systemName: "checkmark.circle.fill").font(.system(size: 15)).foregroundStyle(Theme.accent) }
                }
                .frame(height: 20)
                Text(preset.title).font(.system(size: 13.5, weight: .semibold))
                Text(preset.summary)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(13)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(isChosen ? Theme.accent.opacity(0.13) : Theme.fieldCard, in: shape)
            .overlay { shape.strokeBorder(isChosen ? Theme.accent : Theme.fieldCardBorder, lineWidth: isChosen ? 1.5 : 1) }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(preset.title). \(preset.summary)")
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private var rows: [(title: String, old: String, new: String)] {
        let new = chosen?.settings ?? current
        func onOff(_ value: Bool) -> String { value ? "On" : "Off" }
        return [
            ("Ask for the password every", SettingsTime.hours(current.requirePasswordAfterHours), SettingsTime.hours(new.requirePasswordAfterHours)),
            ("Lock when this Mac isn’t used for", SettingsTime.minutes(current.idleMinutes), SettingsTime.minutes(new.idleMinutes)),
            ("Lock while in other apps for", SettingsTime.minutes(current.backgroundMinutes), SettingsTime.minutes(new.backgroundMinutes)),
            ("Lock on sleep", onOff(current.onSleep), onOff(new.onSleep)),
            ("Lock with the screen", onOff(current.onScreenLock), onOff(new.onScreenLock)),
            ("Lock when the screen saver starts", onOff(current.onScreensaver), onOff(new.onScreensaver)),
        ]
    }
}
