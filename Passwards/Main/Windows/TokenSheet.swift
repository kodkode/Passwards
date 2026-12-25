import SwiftUI
import PasswardsCore

/// What a JSON Web Token says, in readable form.
struct TokenSheet: View {
    let field: ItemField
    let itemID: String
    let store: VaultStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.interface) private var interface

    var body: some View {
        TransferPage(title: "Token Contents", close: { dismiss() }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let token = DecodedJWT(field.value) {
                        TransferNote(kind: .info, text: "The signature isn’t checked, so this doesn’t prove that the token is genuine.")
                        if let dates = dates(token) { Text(dates).font(interface.font(12.5)) }
                        block("Header", token.header)
                        block("Payload", token.payload)
                    } else {
                        Text("This isn’t a readable token anymore.").foregroundStyle(.secondary)
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } footer: {
            Button("Close") { dismiss() }.buttonStyle(.transferPrimary).keyboardShortcut(.defaultAction)
        }
        .frame(width: interface(520), height: interface(520))
        .overlay(alignment: .bottom) { ToastHost(store: store, itemWindow: true) }
    }

    private func dates(_ token: DecodedJWT) -> String? {
        var parts: [String] = []
        if let issued = token.issuedAt { parts.append("Issued \(issued.formatted(date: .long, time: .shortened)).") }
        if let expires = token.expiresAt {
            parts.append("\(expires < .now ? "Expired" : "Expires") \(expires.formatted(date: .long, time: .shortened)).")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private func block(_ title: String, _ json: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                TransferHeading(title)
                Spacer()
                Button("Copy") { ItemActions.copy(ItemField(label: title, kind: .concealed, value: json), of: itemID, store: store) }
                    .buttonStyle(QuietButtonStyle(height: 22))
                    .foregroundStyle(Theme.link)
                    .font(interface.font(12.5))
                    .accessibilityLabel("Copy \(title.lowercased())")
            }
            Text(verbatim: json)
                .font(.system(size: interface(12), design: .monospaced))
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .transferCard()
        }
    }
}
