import SwiftUI

/// The frame shared by the import, export and backup dialogs: title with optional
/// back arrow and close button, content, and buttons at the bottom right.
struct TransferPage<Content: View, Footer: View>: View {
    let title: String
    var back: (() -> Void)?
    /// nil hides the close button, for work that has to be cancelled explicitly.
    var close: (() -> Void)?
    @ViewBuilder let content: Content
    @ViewBuilder let footer: Footer

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text(title).font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                HStack {
                    if let back { iconButton("chevron.left", "Back", action: back) }
                    Spacer()
                    if let close { iconButton("xmark", "Close", action: close).keyboardShortcut(.cancelAction) }
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 50)

            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            Theme.fieldCardBorder.frame(height: 1)
            HStack(spacing: 10) {
                Spacer()
                footer
            }
            .padding(.horizontal, 18)
            .frame(height: 58)
        }
        .background(Theme.detailBackground)
        .tint(Theme.accent)
    }

    private func iconButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Flat dialog buttons: blue for the main action, outlined for the rest.
struct TransferButtonStyle: ButtonStyle {
    var isPrimary = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        configuration.label
            .font(.system(size: 13, weight: isPrimary ? .semibold : .regular))
            .foregroundStyle(isPrimary ? Color.white : .primary)
            .padding(.horizontal, 14)
            .frame(minWidth: 76, minHeight: 30)
            .background(isPrimary ? Theme.accent : Theme.fieldCard, in: shape)
            .overlay { if !isPrimary { shape.strokeBorder(Theme.searchFieldBorder, lineWidth: 1) } }
            .opacity(!isEnabled ? 0.45 : configuration.isPressed ? 0.75 : 1)
            .contentShape(shape)
    }
}

extension ButtonStyle where Self == TransferButtonStyle {
    static var transferPrimary: TransferButtonStyle { TransferButtonStyle(isPrimary: true) }
    static var transferSecondary: TransferButtonStyle { TransferButtonStyle() }
}

/// A short boxed message.
struct TransferNote: View {
    enum Kind { case warning, error, info }
    var kind: Kind = .warning
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: kind == .info ? "info.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(kind == .warning ? Color.orange : kind == .error ? .red : .secondary)
                .accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .transferCard()
        .accessibilityElement(children: .combine)
        .onAppear { if kind == .error { AccessibilityNotification.Announcement(text).post() } }
    }
}

struct TransferHeading: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
    }
}

extension View {
    func transferCard() -> some View {
        background(Theme.fieldCard, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.fieldCardBorder, lineWidth: 1) }
    }

    func transferField() -> some View {
        textFieldStyle(.plain)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(Theme.searchField, in: RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.searchFieldBorder, lineWidth: 1) }
    }
}

/// Progress of an import, export or backup.
struct TransferProgress: View {
    let title: String
    let detail: String
    /// nil while the amount of work isn't known yet.
    var share: Double?

    var body: some View {
        VStack(spacing: 14) {
            Text(title).font(.system(size: 15, weight: .semibold))
            if let share { ProgressView(value: share) } else { ProgressView().progressViewStyle(.linear) }
            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 60)
        .frame(maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// The tick and headline at the top of a result page.
struct TransferDone: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 38))
                .foregroundStyle(Theme.color(token: "green"))
                .accessibilityHidden(true)
            Text(title).font(.system(size: 17, weight: .bold))
            Text(detail).font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }
}
