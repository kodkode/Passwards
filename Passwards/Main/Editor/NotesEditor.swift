import PasswardsCore
import SwiftUI

struct NotesEditor: View {
    @Binding var notes: String
    let minHeight: CGFloat
    let focus: EditorFocusBinding
    @Environment(\.interface) private var interface

    var body: some View {
        EditorBlock {
            VStack(alignment: .leading, spacing: 6) {
                Text("notes").font(interface.font(12)).foregroundStyle(Theme.fieldLabel).accessibilityHidden(true)
                GrowingTextEditor(label: "Notes", text: $notes, prompt: "Anything worth remembering", minHeight: minHeight)
                    .focused(focus, equals: .notes)
                Text(verbatim: "Formatting: # heading, **bold**, *italic*, - list, > quote, `code`")
                    .font(interface.font(11))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .padding(.leading, EditorMetrics.gutter)
        }
    }
}

/// The item's one place: an address, coordinates or a map link.
struct LocationEditor: View {
    @Binding var location: ItemLocation?
    let focus: EditorFocusBinding
    @Environment(\.interface) private var interface

    var body: some View {
        if let place = location {
            EditorBlock {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        TextField("Location label", text: Binding(get: { place.label }, set: { location?.label = $0 }), prompt: editorPrompt("location"))
                            .textFieldStyle(.plain)
                            .font(interface.font(12))
                            .foregroundStyle(Theme.fieldLabel)
                        TextField("Location", text: Binding(get: { place.address }, set: { location?.setAddress($0) }),
                                  prompt: editorPrompt("Address, coordinates or map link"))
                            .textFieldStyle(.plain)
                            .font(interface.font(14))
                            .focused(focus, equals: .location)
                        // Found in a link; plain coordinates speak for themselves.
                        if place.address.contains(":"), let latitude = place.latitude, let longitude = place.longitude {
                            Label("\(latitude.formatted(.number.precision(.fractionLength(0...5)))), \(longitude.formatted(.number.precision(.fractionLength(0...5))))",
                                  systemImage: "mappin.and.ellipse")
                                .font(interface.font(12))
                                .foregroundStyle(.secondary)
                        }
                    }
                    RemoveButton(name: "location") { location = nil }
                }
                .padding(.leading, EditorMetrics.gutter + 14)
                .padding(.trailing, 8)
                .padding(.vertical, interface(8))
            }
            .id(EditorFocus.location)
        }
    }
}
