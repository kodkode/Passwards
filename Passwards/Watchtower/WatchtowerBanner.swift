import SwiftUI
import PasswardsCore

/// The alert at the top of a flagged item: colored by kind, foldable, with the
/// fix (if there's one), Ignore and Hide Until Tomorrow. `WatchtowerState.alerts(for:)`
/// makes the alerts; pass `action` and `onHide` to show those buttons.
struct WatchtowerBanner: View {
    let alert: WatchtowerAlert
    var action: ((WatchtowerAlert.Action) -> Void)?
    var onHide: (() -> Void)?
    let onIgnore: () -> Void
    @State private var expanded = true
    @Environment(\.interface) private var interface

    init(alert: WatchtowerAlert, action: ((WatchtowerAlert.Action) -> Void)? = nil, onHide: (() -> Void)? = nil,
         onIgnore: @escaping () -> Void) {
        self.alert = alert
        self.action = action
        self.onHide = onHide
        self.onIgnore = onIgnore
    }

    /// Without the item's details, the wording is general.
    init(check: WatchtowerCheck, onDismiss: @escaping () -> Void) {
        self.init(alert: WatchtowerAlert(check: check), onIgnore: onDismiss)
    }

    /// Two-factor is a suggestion, not a problem, so it gets a quiet card.
    private var isQuiet: Bool { alert.check == .twoFactorAvailable }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.down")
                        .font(interface.font(10, .bold))
                        .rotationEffect(.degrees(expanded ? 0 : -90))
                        .frame(width: 12)
                    Text(alert.title).font(interface.font(13.5, .semibold))
                    Spacer(minLength: 8)
                    Image(systemName: alert.check.symbol)
                        .font(interface.font(15))
                        .foregroundStyle(isQuiet ? AnyShapeStyle(alert.check.color) : AnyShapeStyle(.white.opacity(0.85)))
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")

            if expanded {
                Text(alert.message)
                    .font(interface.font(12.5))
                    .foregroundStyle(isQuiet ? AnyShapeStyle(.secondary) : AnyShapeStyle(.white.opacity(0.92)))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 20)
                FlowLayout(spacing: 8) {
                    if let action, let kind = alert.action {
                        Button { action(kind) } label: {
                            button(kind.title, fill: isQuiet ? alert.check.color : .white,
                                   text: isQuiet ? .white : alert.check.color)
                        }
                    }
                    Button(action: onIgnore) {
                        button("Ignore", fill: isQuiet ? .primary.opacity(0.1) : .white.opacity(0.2), text: isQuiet ? .primary : .white)
                    }
                    .help("Don’t show this alert for this item again")
                    if let onHide {
                        Button(action: onHide) {
                            button("Hide Until Tomorrow", fill: .clear, text: isQuiet ? .secondary : .white)
                        }
                        .help("Bring this alert back tomorrow")
                    }
                }
                .buttonStyle(.plain)
                .padding(.leading, 20)
                .padding(.top, 2)
            }
        }
        .foregroundStyle(isQuiet ? Color.primary : .white)
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background(isQuiet ? Theme.fieldCard : alert.check.color, in: RoundedRectangle(cornerRadius: 9))
        .overlay {
            if isQuiet { RoundedRectangle(cornerRadius: 9).strokeBorder(alert.check.color.opacity(0.7), lineWidth: 1) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Watchtower alert")
    }

    private func button(_ title: String, fill: Color, text: Color) -> some View {
        Text(title)
            .font(interface.font(12.5, .medium))
            .foregroundStyle(text)
            .padding(.horizontal, 11)
            .frame(height: interface(25))
            .background(fill, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
    }
}

extension WatchtowerCheck {
    /// Red for security problems, purple for suggestions, gray for dates.
    var color: Color {
        switch self {
        case .compromisedWebsites, .vulnerablePasswords, .reusedPasswords, .weakPasswords, .unsecuredWebsites:
            Theme.color(token: "red")
        case .twoFactorAvailable, .duplicateItems: Theme.color(token: "purple")
        case .expiringItems: Theme.color(token: "slate")
        }
    }

    var symbol: String {
        switch self {
        case .compromisedWebsites: "network.badge.shield.half.filled"
        case .vulnerablePasswords: "lock.trianglebadge.exclamationmark"
        case .reusedPasswords: "arrow.triangle.2.circlepath"
        case .weakPasswords: "key.slash"
        case .unsecuredWebsites: "lock.open"
        case .twoFactorAvailable: "key.radiowaves.forward"
        case .expiringItems: "calendar.badge.clock"
        case .duplicateItems: "square.on.square"
        }
    }
}
