import PasswardsCore
import SwiftUI

/// A bordered tile or row of the New Item window.
struct ChoiceButton<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: Label
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            label
                .background(hovering ? Color.primary.opacity(0.08) : Theme.fieldCard, in: RoundedRectangle(cornerRadius: 9))
                .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.fieldCardBorder, lineWidth: 1) }
                .contentShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Stands in for a website's icon, which would have to be downloaded.
struct SiteInitial: View {
    let site: PopularSite

    private static let colors = ["blue", "teal", "green", "orange", "red", "pink", "purple", "indigo", "slate"]
    /// The same color each time; `hashValue` changes with every launch.
    private var color: Color {
        Theme.color(token: Self.colors[site.host.unicodeScalars.reduce(0) { $0 + Int($1.value) } % Self.colors.count])
    }

    var body: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(color.gradient)
            .overlay { Text(site.name.prefix(1).uppercased()).font(.system(size: 14, weight: .bold)).foregroundStyle(.white) }
            .frame(width: 28, height: 28)
            .accessibilityHidden(true)
    }
}
