import PasswardsCore
import SwiftUI

/// A web address with the rule for which of its pages it may fill.
struct WebsiteEditor: View {
    @Binding var field: ItemField
    let name: String
    let focus: EditorFocusBinding
    let hasRule: Bool
    @State private var rulesShown = false
    @Environment(\.interface) private var interface

    private var isCustom: Bool { field.autofillRule != nil && field.autofillRule != .anywhere }

    var body: some View {
        HStack(spacing: 4) {
            TextField(name, text: $field.value, prompt: editorPrompt("https://example.com"))
                .textFieldStyle(.plain)
                .font(interface.font(14))
                .autocorrectionDisabled()
                .focused(focus, equals: .value(field.id))
            if hasRule || isCustom { rule }
        }
    }

    private var rule: some View {
        Button { rulesShown = true } label: {
            EditorIconLabel(systemName: "slider.horizontal.3", tint: Theme.accent)
                .overlay(alignment: .topTrailing) {
                    if isCustom { Circle().fill(Theme.accent).frame(width: 6, height: 6).offset(x: -1, y: 2) }
                }
        }
        .buttonStyle(.plain)
        .help("Autofill Behavior")
        .accessibilityLabel("Autofill behavior")
        .accessibilityValue(isCustom ? "Customized" : "Default")
        .popover(isPresented: $rulesShown, arrowEdge: .bottom) { AutofillRulePicker(field: $field) }
    }
}

private struct AutofillRulePicker: View {
    @Binding var field: ItemField

    private static let rules: [(rule: AutofillRule, title: String)] = [
        (.anywhere, "Anywhere on this website"), (.exactHost, "Only on this exact host"), (.never, "Never on this website"),
    ]

    private var rule: AutofillRule { field.autofillRule ?? .anywhere }
    private var url: URL? { SiteMatcher.webURL(field.value) }
    private var host: String {
        guard let url, let host = url.host() else { return "example.com" }
        return url.port.map { "\(host):\($0)" } ?? host
    }

    private var explanation: String {
        switch rule {
        case .anywhere: "Offered on every page of \(url.flatMap { WatchtowerAuditor.registrableDomain($0.absoluteString) } ?? host), subdomains included."
        case .exactHost: "Offered only on \(host). Other subdomains, “www.” and other ports count as different."
        case .never: "Never offered on \(host). You can still copy it from here."
        default: "This rule comes from a newer version. Until you update, nothing is filled here."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("OFFER THIS ITEM")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            Picker("Offer this item", selection: Binding(get: { rule }, set: { field.autofillRule = $0 == .anywhere ? nil : $0 })) {
                ForEach(Self.rules, id: \.rule) { choice in
                    Text(choice.rule == .anywhere ? "\(choice.title) (default)" : choice.title).tag(choice.rule)
                }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            Text(explanation)
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Theme.accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 7))
        }
        .padding(16)
        .frame(width: 300)
    }
}
