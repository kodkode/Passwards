import SwiftUI
import PasswardsCore

extension View {
    /// The bordered box the main window uses for field groups.
    func developerCard() -> some View {
        background(Theme.fieldCard, in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.fieldCardBorder, lineWidth: 1) }
    }
}

/// Flat button like the main window's New Item.
struct FlatButtonStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.interface) private var interface

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(interface.font(13))
            .foregroundStyle(prominent ? Color.white : .primary)
            .padding(.horizontal, interface(13))
            .frame(height: interface(29))
            .background(prominent ? Theme.accent : Color.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 6))
            .overlay { if !prominent { RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.fieldCardBorder, lineWidth: 1) } }
            .opacity(!isEnabled ? 0.5 : configuration.isPressed ? 0.75 : 1)
            .contentShape(Rectangle())
    }
}

/// "● Running"
struct StatusPill: View {
    let status: ServiceStatus
    @Environment(\.interface) private var interface

    var body: some View {
        HStack(spacing: interface(5)) {
            Circle().fill(color).frame(width: interface(7), height: interface(7))
            Text(title).font(interface.font(11, .medium))
        }
        .foregroundStyle(status == .off ? AnyShapeStyle(.secondary) : AnyShapeStyle(color))
        .padding(.horizontal, interface(8))
        .padding(.vertical, interface(3))
        .background(color.opacity(0.14), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Status: \(title)")
    }

    private var title: String {
        switch status {
        case .off: "Off"
        case .running: "On"
        case .failed: "Not working"
        }
    }

    private var color: Color {
        switch status {
        case .off: .secondary
        case .running: Theme.strengthColor(.excellent)
        case .failed: Theme.strengthColor(.terrible)
        }
    }
}

/// Title row of a sub-page, with the on/off switch at the right.
struct DeveloperPageHeader<Trailing: View>: View {
    let symbol: String
    let title: String
    let subtitle: String
    @ViewBuilder let trailing: Trailing
    @Environment(\.interface) private var interface

    var body: some View {
        HStack(alignment: .center, spacing: interface(13)) {
            DeveloperIcon(symbol: symbol, size: 40)
            VStack(alignment: .leading, spacing: interface(3)) {
                Text(title)
                    .font(interface.font(20, .bold))
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle)
                    .font(interface.font(13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            trailing
        }
    }
}

struct DeveloperIcon: View {
    let symbol: String
    var size: CGFloat = 34
    @Environment(\.interface) private var interface

    var body: some View {
        let size = interface(size)
        Image(systemName: symbol)
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Theme.shark, in: RoundedRectangle(cornerRadius: size * 0.235))
            .overlay { RoundedRectangle(cornerRadius: size * 0.235).strokeBorder(.white.opacity(0.18), lineWidth: 1) }
            .accessibilityHidden(true)
    }
}

/// Underlined text tabs.
struct DeveloperTabs<Tab: Hashable & RawRepresentable>: View where Tab.RawValue == String {
    let tabs: [Tab]
    @Binding var selection: Tab
    @Environment(\.interface) private var interface

    var body: some View {
        HStack(spacing: interface(22)) {
            ForEach(tabs, id: \.self) { tab in
                Button { selection = tab } label: {
                    Text(tab.rawValue)
                        .font(interface.font(13, tab == selection ? .semibold : .regular))
                        .foregroundStyle(tab == selection ? .primary : .secondary)
                        .padding(.vertical, interface(9))
                        .overlay(alignment: .bottom) {
                            if tab == selection { Theme.accent.frame(height: 2) }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(tab == selection ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .overlay(alignment: .bottom) { Theme.contentEdge.frame(height: 1).offset(y: 0.5) }
        .accessibilityElement(children: .contain)
    }
}

/// Copies text that is not secret, and says so for a moment.
struct CopyButton: View {
    var title = "Copy"
    let text: String
    @State private var copied = false

    var body: some View {
        Button {
            ClipboardManager.copy(text)
            copied = true
        } label: {
            Label(copied ? "Copied" : title, systemImage: copied ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(FlatButtonStyle())
        .task(id: copied) {
            guard copied, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            copied = false
        }
    }
}

/// Text to paste into Terminal or a file.
struct CodeBox: View {
    let code: String
    @Environment(\.interface) private var interface

    var body: some View {
        HStack(alignment: .top, spacing: interface(12)) {
            Text(verbatim: code)
                .font(interface.font(12).monospaced())
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, interface(7))
            CopyButton(text: code)
        }
        .padding(.leading, interface(12))
        .padding([.trailing, .vertical], interface(7))
        .background(Theme.searchField, in: RoundedRectangle(cornerRadius: 7))
        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.fieldCardBorder, lineWidth: 1) }
    }
}

/// A numbered step of setup instructions.
struct SetupStep<Content: View>: View {
    let number: Int
    let title: String
    @ViewBuilder let content: Content
    @Environment(\.interface) private var interface

    var body: some View {
        HStack(alignment: .top, spacing: interface(12)) {
            Text("\(number)")
                .font(interface.font(12, .bold))
                .frame(width: interface(24), height: interface(24))
                .background(Color.primary.opacity(0.1), in: Circle())
                .accessibilityLabel("Step \(number)")
            VStack(alignment: .leading, spacing: interface(9)) {
                Text(title)
                    .font(interface.font(14, .semibold))
                    .padding(.top, interface(3))
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(interface(16))
        .developerCard()
    }
}

/// Explanatory gray text.
struct DeveloperNote: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }
    @Environment(\.interface) private var interface

    var body: some View {
        Text(text)
            .font(interface.font(13))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Centered message where a list would be.
struct DeveloperEmptyState<Action: View>: View {
    let symbol: String
    let title: String
    let message: String
    @ViewBuilder let action: Action
    @Environment(\.interface) private var interface

    var body: some View {
        VStack(spacing: interface(7)) {
            Image(systemName: symbol)
                .font(interface.font(30))
                .foregroundStyle(.tertiary)
                .padding(.bottom, interface(5))
                .accessibilityHidden(true)
            Text(title).font(interface.font(14, .semibold))
            Text(message)
                .font(interface.font(13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: interface(380))
            action.padding(.top, interface(8))
        }
        .padding(.vertical, interface(40))
        .frame(maxWidth: .infinity)
        .developerCard()
    }
}

/// The reason a service could not start.
struct ServiceProblem: View {
    let status: ServiceStatus
    let restart: () -> Void
    @Environment(\.interface) private var interface

    var body: some View {
        if case .failed(let reason) = status {
            HStack(spacing: interface(10)) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.strengthColor(.weak))
                Text("This couldn’t start: \(reason)").font(interface.font(13))
                Spacer()
                Button("Try Again", action: restart).buttonStyle(FlatButtonStyle())
            }
            .padding(interface(12))
            .developerCard()
        }
    }
}
