import PasswardsCore
import PasswardsOrchestration
import SwiftUI
import UniformTypeIdentifiers

/// The item's icon, which opens the icon picker, beside the large title field.
struct EditorHeader: View {
    @Binding var item: VaultItem
    let store: VaultStore
    let focus: EditorFocusBinding

    @State private var pickerShown = false
    @State private var picture: PickedPicture?
    /// The icon picture the item already has.
    @State private var storedIcon: NSImage?
    @Environment(\.interface) private var interface
    private var extras: EditorExtras { .shared }

    var body: some View {
        HStack(spacing: interface(14)) {
            Button { pickerShown = true } label: {
                icon
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                            .frame(width: 17, height: 17)
                            .background(Theme.fieldCard, in: RoundedRectangle(cornerRadius: 5))
                            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.searchFieldBorder, lineWidth: 1) }
                            .offset(x: 5, y: 5)
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Change Icon")
            .accessibilityLabel("Change icon")
            .popover(isPresented: $pickerShown, arrowEdge: .bottom) {
                IconPicker(overview: $item.overview, choosePicture: choosePicture)
            }
            .dropDestination(for: URL.self) { files, _ in
                guard let file = files.first, file.isFileURL else { return false } // not a web address, which would be fetched
                load(file)
                return true
            }

            TextField("Title", text: $item.overview.title, prompt: editorPrompt(item.overview.category.displayName))
                .textFieldStyle(.plain)
                .font(interface.font(20, .bold))
                .focused(focus, equals: .title)
                .padding(.horizontal, interface(12))
                .frame(height: interface(46))
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
        }
        .padding(.leading, EditorMetrics.gutter)
        .sheet(item: $picture) { picture in
            IconCropper(picture: picture) { extras.icon = $0 }
                .onLock(store.appState) { self.picture = nil }
        }
        .task(id: item.overview.iconAttachmentID) {
            guard item.overview.iconAttachmentID != nil else { return storedIcon = nil }
            let overview = item.overview
            let data = await store.appState.core.whileUnlocked { await store.attachments?.icon(for: overview) }
            guard !Task.isCancelled else { return } // another icon was picked meanwhile
            storedIcon = data.flatMap { $0 }.flatMap(NSImage.init(data:))
        }
    }

    @ViewBuilder
    private var icon: some View {
        let size = interface(52), overview = item.overview
        if let image = extras.icon.flatMap(NSImage.init(data:)) ?? storedIcon {
            Image(nsImage: image).resizable().interpolation(.high).scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.235, style: .continuous))
        } else if let symbol = overview.iconSymbol, !symbol.isEmpty {
            CustomIconView(symbol: symbol, colorToken: overview.iconColor ?? overview.category.colorToken, size: size)
        } else if let site = item.details.sections.flatMap(\.fields).first(where: { $0.kind == .url && !$0.value.isEmpty }) {
            FaviconView(urlString: site.value, fallback: overview.category, size: size, title: overview.title)
        } else {
            CategoryIconView(category: overview.category, size: size)
        }
    }

    private func choosePicture() {
        pickerShown = false
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.message = "Choose a picture for this item’s icon."
        Task { if let url = await panel.choose(store.appState).first { load(url) } }
    }

    private func load(_ file: URL) {
        Task {
            let picked = await Task.detached { PickedPicture(file: file) }.value
            guard store.editorDraft?.id == item.id else { return } // locked or closed meanwhile
            if let picked { picture = picked } else { store.showToast("That file isn’t a picture that can be used as an icon.") }
        }
    }
}
