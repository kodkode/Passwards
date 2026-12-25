import SwiftUI
import PasswardsOrchestration

struct SettingsSidebar: View {
    let selected: SettingsPane
    let select: (SettingsPane) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 2) {
            ForEach(SettingsPane.allCases, id: \.self) { pane in
                if pane == SettingsPane.technical.first {
                    Theme.contentEdge.frame(height: 1).padding(.horizontal, 8).padding(.vertical, 9)
                }
                row(pane)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(Theme.sidebarBackground)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
            let panes = SettingsPane.allCases
            let next = panes.firstIndex(of: selected)! + (press.key == .downArrow ? 1 : -1)
            if panes.indices.contains(next) { select(panes[next]) }
            return .handled
        }
        .onAppear { focused = true }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Settings panes")
    }

    private func row(_ pane: SettingsPane) -> some View {
        Button {
            focused = true
            select(pane)
        } label: {
            HStack(spacing: 11) {
                Image(systemName: pane.symbol)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 25, height: 25)
                    .background(pane.color, in: RoundedRectangle(cornerRadius: 6))
                    .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.white.opacity(0.18), lineWidth: 1) }
                    .accessibilityHidden(true)
                Text(pane.title).font(.system(size: 13.5))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .frame(height: 38)
            .background(pane == selected ? Theme.sidebarSelection : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(pane.title)
        .accessibilityAddTraits(pane == selected ? .isSelected : [])
    }
}

extension SettingsPane {
    var title: String {
        switch self {
        case .account: "Account"
        case .general: "General"
        case .appearance: "Appearance"
        case .security: "Security"
        case .privacy: "Privacy"
        case .browser: "Browser"
        case .shortcuts: "Keyboard Shortcuts"
        case .developer: "Developer"
        case .advanced: "Advanced"
        case .about: "About"
        }
    }

    fileprivate var symbol: String {
        switch self {
        case .account: "person.fill"
        case .general: "gearshape.fill"
        case .appearance: "paintpalette.fill"
        case .security: "lock.fill"
        case .privacy: "hand.raised.fill"
        case .browser: "globe"
        case .shortcuts: "command"
        case .developer: "chevron.left.forwardslash.chevron.right"
        case .advanced: "wrench.and.screwdriver.fill"
        case .about: "info"
        }
    }

    fileprivate var color: Color {
        switch self {
        case .account: Theme.color(token: "indigo")
        case .general: Theme.color(token: "slate")
        case .appearance: Theme.color(token: "pink")
        case .security: Theme.accent
        case .privacy: Theme.color(token: "forest")
        case .browser: Theme.color(token: "aqua")
        case .shortcuts: Theme.color(token: "orange")
        case .developer: Theme.shark
        case .advanced: Theme.color(token: "steel")
        case .about: Theme.color(token: "violet")
        }
    }
}
