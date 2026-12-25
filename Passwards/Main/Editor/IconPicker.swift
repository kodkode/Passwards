import SwiftUI
import PasswardsCore

/// Symbols and colors for an item's icon, a picture of the user's own, and the way
/// back to the automatic icon.
struct IconPicker: View {
    @Binding var overview: ItemOverview
    let choosePicture: () -> Void
    @Environment(\.dismiss) private var dismiss
    private var extras: EditorExtras { .shared }

    private static let symbols: [(name: String, label: String)] = [
        ("globe", "Globe"), ("person.fill", "Person"), ("person.2.fill", "People"), ("envelope.fill", "Mail"),
        ("phone.fill", "Phone"), ("bubble.left.fill", "Chat"), ("creditcard.fill", "Card"), ("banknote.fill", "Money"),
        ("cart.fill", "Shopping"), ("bag.fill", "Bag"), ("house.fill", "Home"), ("building.2.fill", "Office"),
        ("briefcase.fill", "Work"), ("graduationcap.fill", "School"), ("book.fill", "Book"), ("doc.fill", "Document"),
        ("key.fill", "Key"), ("lock.fill", "Lock"), ("shield.fill", "Shield"), ("wifi", "Wi-Fi"),
        ("server.rack", "Server"), ("desktopcomputer", "Computer"), ("terminal.fill", "Terminal"), ("cloud.fill", "Cloud"),
        ("gamecontroller.fill", "Games"), ("play.rectangle.fill", "Video"), ("music.note", "Music"), ("camera.fill", "Camera"),
        ("airplane", "Travel"), ("car.fill", "Car"), ("fork.knife", "Food"), ("dumbbell.fill", "Sport"),
        ("cross.case.fill", "Health"), ("pawprint.fill", "Pet"), ("leaf.fill", "Leaf"), ("bolt.fill", "Bolt"),
        ("gift.fill", "Gift"), ("ticket.fill", "Ticket"), ("heart.fill", "Heart"), ("star.fill", "Star"),
    ]
    private static let colors = ["blue", "cyan", "teal", "green", "yellow", "orange", "red", "pink", "purple", "slate"]

    private var color: String { overview.iconColor ?? overview.category.colorToken }
    private var isAutomatic: Bool {
        overview.iconSymbol == nil && overview.iconAttachmentID == nil && extras.icon == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(32), spacing: 4), count: 8), spacing: 4) {
                ForEach(Self.symbols, id: \.name) { symbol in
                    let isOn = extras.icon == nil && overview.iconSymbol == symbol.name
                    Button { pick(symbol: symbol.name, color: color) } label: {
                        Image(systemName: symbol.name)
                            .font(.system(size: 15))
                            .foregroundStyle(isOn ? .white : .primary)
                            .frame(width: 32, height: 32)
                            .background(isOn ? Theme.accent : .clear, in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(symbol.label)
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
            HStack(spacing: 9) {
                ForEach(Self.colors, id: \.self) { token in
                    let isOn = extras.icon == nil && overview.iconSymbol != nil && color == token
                    Button { pick(symbol: overview.iconSymbol ?? "globe", color: token) } label: {
                        Circle().fill(Theme.color(token: token))
                            .frame(width: 20, height: 20)
                            .overlay {
                                if isOn { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white) }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(token.capitalized)
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
            Theme.fieldCardBorder.frame(height: 1)
            HStack {
                Button("Choose Picture…", action: choosePicture).buttonStyle(FlatButtonStyle())
                Spacer()
                Button("Reset") {
                    extras.icon = nil
                    overview.iconSymbol = nil
                    overview.iconColor = nil
                    overview.iconAttachmentID = nil
                    dismiss()
                }
                .buttonStyle(FlatButtonStyle())
                .disabled(isAutomatic)
                .help("Use the website’s or category’s icon")
            }
        }
        .padding(16)
        .fixedSize()
    }

    private func pick(symbol: String, color: String) {
        overview.iconSymbol = symbol
        overview.iconColor = color
        overview.iconAttachmentID = nil
        extras.icon = nil
    }
}
