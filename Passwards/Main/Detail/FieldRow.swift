import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// One field of an item, shown and acted on according to its kind.
struct FieldRow: View {
    let field: ItemField
    let item: VaultItem
    let store: VaultStore
    @Binding var reveal: RevealState
    var isInCard = true
    /// nil in the preview of an old version, where nothing else can be opened.
    var present: ((ItemSheet) -> Void)?
    @Environment(\.interface) private var interface

    private var label: String { field.label.isEmpty ? field.kind.displayName.lowercased() : field.label }
    private var isRevealed: Bool { reveal.isRevealed(field.id) }
    private var isLive: Bool { present != nil }

    var body: some View {
        switch field.kind {
        case .file:
            AttachmentRow(field: field, store: store, isInCard: isInCard, isLive: isLive)
        case .linkedItem:
            LinkedItemRow(label: label, itemID: field.value, store: store, isInCard: isInCard).disabled(!isLive)
        case .signInWith:
            SignInWithRow(field: field, label: label, store: store, isInCard: isInCard, copy: copy).disabled(!isLive)
        case .otp:
            row { TOTPCodeView(secretInput: field.value) } menu: { largeType; secretReference }
        case .url:
            website
        case .email:
            row { text(field.value) } menu: {
                if let url = Self.link("mailto:", field.value) { Button("Send Email") { ItemActions.open(url, store: store) } }
                largeType
                secretReference
            }
        case .phone:
            row { text(field.value) } menu: {
                if let url = Self.link("tel:", field.value.filter { !$0.isWhitespace }) {
                    Button("Call") { ItemActions.open(url, store: store) }
                }
                largeType
                secretReference
            }
        case .address:
            row { text(field.value) } menu: {
                if let url = MapLink.url(address: field.value) { Button("Open in Maps") { ItemActions.open(url, store: store) } }
                largeType
                secretReference
            }
        case .date, .monthYear:
            row { text(FieldDate.display(field.value)) } menu: { largeType; secretReference }
        default:
            if field.isSecretWhenCopied { secret } else {
                row { text(field.value) } menu: { largeType; token; secretReference }
            }
        }
    }

    // MARK: Kinds

    private var secret: some View {
        DetailRow(label: label, isInCard: isInCard, spokenValue: score.map { "Password strength: \($0.label)" } ?? "", action: copy) {
            ConcealedValue(value: field.value, isRevealed: isRevealed, isKey: field.kind == .sshKey)
        } accessory: {
            if let score { StrengthLabel(score: score).accessibilityHidden(true) }
        } menu: {
            Button(isRevealed ? "Conceal" : "Reveal") { reveal.toggle(field.id) }
            largeType
            if isPassword, isLive, !item.details.passwordHistory.isEmpty {
                Button("Password History") { present?(.passwordHistory) }
            }
            token
            if field.kind == .sshKey, isLive { Button("Export Private Key…") { present?(.exportKey(field.id)) } }
            secretReference
        }
    }

    private var website: some View {
        let url = WebAddress.url(field.value)
        return DetailRow(label: label, actionTitle: url == nil ? "Copy" : "Open", isInCard: isInCard) {
            if let url { open(url) } else { copy() }
        } value: {
            VStack(alignment: .leading, spacing: 2) {
                if url != nil || field.value.contains("://") { AddressText(address: field.value) } else { text(field.value) }
                if let note = autofillNote { Text(note).font(interface.font(11.5)).foregroundStyle(.secondary) }
            }
        } menu: {
            if url != nil {
                Button("Copy Address", action: copy)
                if isLive, item.trashedAt == nil, item.overview.category == .login, item.details.firstField(withPurpose: .password) != nil {
                    Button("Open and Fill") { openAndFill() }
                }
            }
            largeType
            secretReference
        }
    }

    private func row<Value: View, MenuItems: View>(@ViewBuilder _ value: () -> Value, @ViewBuilder menu: () -> MenuItems) -> some View {
        DetailRow(label: label, isInCard: isInCard, action: copy, value: value, menu: menu)
    }

    private func text(_ value: String) -> some View {
        MarkedText(value).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Menu items

    @ViewBuilder private var largeType: some View {
        // A window finds the value by the item's and field's ID, so not for old versions.
        if isLive, LargeTypeTarget(itemID: item.id, source: .field(field.id)).resolve(in: item.details) != nil {
            Button("Show in Large Type") { LargeTypeWindow.open(LargeTypeTarget(itemID: item.id, source: .field(field.id))) }
        }
    }

    @ViewBuilder private var token: some View {
        if isLive, DecodedJWT(field.value) != nil {
            Button("Show Token Contents") { present?(.token(field.id)) }
        }
    }

    @ViewBuilder private var secretReference: some View {
        if isLive, CLIControlController.isEnabled, item.trashedAt == nil, !item.overview.isArchived {
            Button("Copy Secret Reference") {
                guard store.appState.phase == .unlocked else { return } // the menu may have been open since before a lock
                ClipboardManager.copy(CLIResolver(vaults: store.vaults, items: store.summaries).reference(to: field, in: item).text)
                store.showToast("Secret reference copied")
            }
        }
    }

    // MARK: Actions

    private func copy() {
        var copied = field
        copied.label = label
        // As it reads on the page, not as it is stored.
        if field.kind == .date || field.kind == .monthYear { copied.value = FieldDate.display(field.value) }
        ItemActions.copy(copied, of: item.id, store: store)
    }

    private func open(_ url: URL) {
        store.recordUse(item.id)
        ItemActions.open(url, store: store)
    }

    private func openAndFill() {
        if TestMode.isOn { return store.showToast("Would open \(field.value) and fill") }
        store.openAndFill(itemID: item.id, urlString: WebAddress.withScheme(field.value))
    }

    private static func link(_ scheme: String, _ value: String) -> URL? {
        value.addingPercentEncoding(withAllowedCharacters: .urlUserAllowed.union(.init(charactersIn: "@"))).flatMap { URL(string: scheme + $0) }
    }

    // MARK: Details

    /// The item's main password, the only one whose strength means something: a PIN
    /// or a card's code is short by design.
    private var isPassword: Bool {
        item.overview.category.holdsPassword && item.details.firstField(withPurpose: .password)?.id == field.id
    }
    private var score: PasswordStrength.Score? { isPassword ? PasswordStrength.score(field.value) : nil }

    private var autofillNote: String? {
        switch field.autofillRule {
        case AutofillRule.exactHost: "Fills only on exactly this address"
        case AutofillRule.never: "Not filled in the browser"
        default: nil
        }
    }
}

/// A web address with only its host standing out, in full: a port or a path can
/// decide where a password goes.
struct AddressText: View {
    let address: String

    var body: some View {
        MarkedText(text)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var text: AttributedString {
        let parts = AddressParts(address)
        var host = AttributedString(parts.host)
        host.foregroundColor = Theme.link
        host.underlineStyle = .single
        return AttributedString(parts.scheme) + host + AttributedString(parts.rest)
    }
}

enum MapLink {
    static func url(address: String) -> URL? {
        let place = address.split(whereSeparator: \.isNewline).joined(separator: ", ")
        guard !place.isEmpty else { return nil }
        return url([URLQueryItem(name: "q", value: place)])
    }

    /// The coordinates when there are any, otherwise the address.
    static func url(_ location: ItemLocation) -> URL? {
        guard let latitude = location.latitude, let longitude = location.longitude else { return url(address: location.address) }
        return url([URLQueryItem(name: "ll", value: "\(latitude),\(longitude)"),
                    URLQueryItem(name: "q", value: location.label.isEmpty ? "Location" : location.label)])
    }

    private static func url(_ query: [URLQueryItem]) -> URL? {
        var components = URLComponents(string: "https://maps.apple.com/")
        components?.queryItems = query
        return components?.url
    }
}
