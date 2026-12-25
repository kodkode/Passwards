import SwiftUI
import PasswardsCore

/// Where the item belongs, in words. No map is loaded, since that would tell Apple
/// the place; opening Maps is up to the user.
struct LocationRow: View {
    let location: ItemLocation
    let itemID: String
    let store: VaultStore
    @Environment(\.interface) private var interface

    private var place: String {
        if !location.address.isEmpty { return location.address }
        guard let latitude = location.latitude, let longitude = location.longitude else { return location.label }
        return "\(latitude.formatted(.number.precision(.fractionLength(5)))), \(longitude.formatted(.number.precision(.fractionLength(5))))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            DetailHeading(text: "Location")
            DetailRow(label: location.label.isEmpty ? "address" : location.label, isInCard: false) {
                ItemActions.copy(ItemField(label: "address", kind: .address, value: place), of: itemID, store: store)
            } value: {
                MarkedText(place).fixedSize(horizontal: false, vertical: true)
            } menu: {
                openInMaps
            }
            openInMaps
                .buttonStyle(QuietButtonStyle(height: 24))
                .foregroundStyle(Theme.link)
                .font(interface.font(13))
                .padding(.leading, interface(6))
        }
    }

    @ViewBuilder private var openInMaps: some View {
        if let url = MapLink.url(location) { Button("Open in Maps") { ItemActions.open(url, store: store) } }
    }
}
