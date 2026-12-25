import SwiftUI

/// The empty detail pane: faint vault artwork that blends into the surface.
struct LogoEmptyIllustration: View {
    var body: some View {
        VaultIllustration()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.detailBackground)
    }
}

/// Buttons along the top of the detail pane (there is no system toolbar).
struct DetailActionBar<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 8) {
            Spacer()
            content
        }
        .padding(.horizontal, 14)
        .frame(height: 54)
        .background(Theme.detailBackground)
    }
}
