import SwiftUI
import PasswardsCore

/// The item's picture: the user's own image, their symbol, the website's icon, or
/// the category's tile.
struct ItemPicture: View {
    let overview: ItemOverview
    let store: VaultStore
    let size: CGFloat
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.235, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: size * 0.235, style: .continuous).strokeBorder(.separator, lineWidth: 0.5)
                    }
            } else if let symbol = overview.iconSymbol, !symbol.isEmpty {
                CustomIconView(symbol: symbol, colorToken: overview.iconColor ?? overview.category.colorToken, size: size)
            } else if let url = overview.allWebsites.first, !url.isEmpty {
                FaviconView(urlString: url, fallback: overview.category, size: size, title: overview.title)
            } else {
                CategoryIconView(category: overview.category, size: size)
            }
        }
        .task(id: overview.iconAttachmentID) {
            guard overview.iconAttachmentID != nil else { return image = nil }
            let data = await store.attachments?.icon(for: overview)
            guard !Task.isCancelled else { return }
            image = data.flatMap(NSImage.init(data:))
        }
    }
}

struct ItemHeader: View {
    let overview: ItemOverview
    let store: VaultStore
    @Environment(\.interface) private var interface

    var body: some View {
        HStack(spacing: interface(16)) {
            ItemPicture(overview: overview, store: store, size: interface(60))
                .overlay(alignment: .bottomTrailing) { if overview.isFavorite { star } }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(overview.isFavorite ? "\(overview.category.displayName), favorite" : overview.category.displayName)
            MarkedText(overview.title.isEmpty ? "Untitled" : overview.title)
                .font(interface.font(26, .bold))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var star: some View {
        ZStack {
            Image(systemName: "star.fill").font(interface.font(25)).foregroundStyle(Theme.detailBackground)
            Image(systemName: "star.fill").font(interface.font(17)).foregroundStyle(Color(.sRGB, red: 1, green: 0.66, blue: 0.05))
        }
        .offset(x: interface(8), y: interface(6))
        .accessibilityHidden(true)
    }
}
