import SwiftUI
import PasswardsCore

/// A collection's icon, made of the vaults in it: up to four small ones on a tile.
struct CollectionIcon: View {
    let vaults: [Vault]
    var size: CGFloat = 30

    var body: some View {
        let shown = Array(vaults.prefix(4))
        let cell = size * (shown.count == 1 ? 0.62 : 0.38), gap = size * 0.06
        Group {
            if shown.isEmpty {
                Image(systemName: "square.stack").font(.system(size: size * 0.45)).foregroundStyle(.secondary)
            } else {
                VStack(spacing: gap) {
                    HStack(spacing: gap) { ForEach(shown.prefix(shown.count == 4 ? 2 : 1)) { mark($0, cell) } }
                    if shown.count > 1 {
                        HStack(spacing: gap) { ForEach(shown.dropFirst(shown.count == 4 ? 2 : 1)) { mark($0, cell) } }
                    }
                }
            }
        }
        .frame(width: size, height: size)
        .background(Color.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        .accessibilityHidden(true)
    }

    private func mark(_ vault: Vault, _ size: CGFloat) -> some View {
        Image(systemName: vault.attributes.symbolName)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Theme.color(token: vault.attributes.colorToken), in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
    }
}
