import SwiftUI

/// The item's tags; a click lists everything with that tag.
struct TagChips: View {
    let tags: [String]
    let open: (String) -> Void
    @Environment(\.interface) private var interface

    var body: some View {
        FlowLayout(spacing: interface(7)) {
            ForEach(tags, id: \.self) { tag in
                Button { open(tag) } label: {
                    Label(tag, systemImage: "tag")
                        .labelStyle(.titleAndIcon)
                        .font(interface.font(12.5))
                        .lineLimit(1)
                        .padding(.horizontal, interface(10))
                        .frame(height: interface(25))
                        .background(Color.primary.opacity(0.09), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Show items with this tag")
                .accessibilityLabel("Tag \(tag)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tags")
    }
}

/// Lays views out in rows, like words in a paragraph.
nonisolated struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, arrange(subviews, width: bounds.width).frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let ideal = subview.sizeThatFits(.unspecified)
            // One that is wider than the page is cut short rather than running off it.
            let size = CGSize(width: min(ideal.width, width), height: ideal.height)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            widest = max(widest, x + size.width)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (frames, CGSize(width: widest, height: y + rowHeight))
    }
}
