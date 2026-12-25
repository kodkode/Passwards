import SwiftUI
import PasswardsCore
import PasswardsOrchestration
import QuickLook
import QuickLookUI
import UniformTypeIdentifiers

/// An attached file: a click shows it with Quick Look, the menu saves it.
struct AttachmentRow: View {
    let field: ItemField
    let store: VaultStore
    var isInCard = true
    /// Old versions only list their files.
    var isLive = true

    @State private var metadata: AttachmentMetadata?
    @State private var isMissing = false
    @State private var isBusy = false
    @State private var preview: URL?
    @State private var opening: Task<Void, Never>?
    @Environment(\.interface) private var interface

    var body: some View {
        DetailRow(label: field.label.isEmpty ? "file" : field.label, actionTitle: isLive ? "Preview" : "Download",
                  isInCard: isInCard, action: isLive ? showPreview : download) {
            HStack(spacing: interface(10)) {
                Image(nsImage: NSWorkspace.shared.icon(for: type))
                    .resizable()
                    .frame(width: interface(30), height: interface(30))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    if let metadata {
                        Text(metadata.filename).lineLimit(1).truncationMode(.middle)
                        Text(Int64(metadata.size).formatted(.byteCount(style: .file)))
                            .font(interface.font(11.5))
                            .foregroundStyle(.secondary)
                    } else {
                        Text(isMissing ? "This file isn’t on this Mac" : "Loading…").foregroundStyle(.secondary)
                    }
                }
            }
        } accessory: {
            if isBusy { ProgressView().controlSize(.small) }
        } menu: {
            Button("Download…", action: download)
        }
        .disabled(metadata == nil || isBusy)
        .task(id: field.value) {
            metadata = nil
            isMissing = false
            await loadMetadata()
        }
        // Files can arrive after their item.
        .onChange(of: store.appState.sync.status) { if isMissing { Task { await loadMetadata() } } }
        .quickLookPreview($preview)
        .onChange(of: preview) { old, new in if new == nil, let old { Self.remove(old) } }
        .onLock(store.appState, perform: closePreview)
        .onDisappear(perform: closePreview)
    }

    private func loadMetadata() async {
        let found = try? await store.attachments?.metadata(attachmentID: field.value)
        guard !Task.isCancelled else { return }
        (metadata, isMissing) = (found, found == nil)
    }

    private var type: UTType {
        metadata.flatMap { UTType(filenameExtension: ($0.filename as NSString).pathExtension) } ?? .data
    }

    // MARK: Preview

    private func showPreview() {
        guard let metadata else { return }
        opening = withFile { data in
            // Another item may be open by now, and then nothing would delete the file.
            guard !Task.isCancelled else { return }
            do {
                let file = try Self.temporaryFile(data, named: metadata.filename)
                preview = file
                store.appState.onNextLock { Self.closePanel(showing: file) }
            } catch {
                store.showToast("Couldn’t open “\(metadata.filename)”")
            }
        }
    }

    /// Quick Look shows files, not data. The file is readable only by this user and
    /// is deleted when the panel closes and when the vault locks.
    private static func temporaryFile(_ data: Data, named name: String) throws -> URL {
        let folder = AppState.previewTempDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = folder.appendingPathComponent(SafeFilename.of(name))
        guard FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return url
    }

    private static func remove(_ url: URL) { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

    private func closePreview() {
        opening?.cancel()
        guard let preview else { return }
        Self.closePanel(showing: preview)
        self.preview = nil
    }

    /// The panel is the app's, so it would stay open without this row.
    private static func closePanel(showing file: URL) {
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible { panel.close() }
        remove(file)
    }

    // MARK: Saving

    private func download() {
        guard let metadata else { return }
        NSSavePanel.ask(name: SafeFilename.of(metadata.filename), appState: store.appState) { url in
            withFile { data in
                do {
                    try data.write(to: url, options: .atomic)
                    store.showToast("“\(url.lastPathComponent)” saved")
                } catch {
                    store.showToast("Couldn’t save “\(url.lastPathComponent)”")
                }
            }
        }
    }

    /// Nothing happens if the vault locks before the file is decrypted.
    @discardableResult private func withFile(_ use: @escaping (Data) -> Void) -> Task<Void, Never> {
        isBusy = true
        return Task {
            let data = await store.decryptAttachment(id: field.value)
            isBusy = false
            guard store.appState.phase == .unlocked else { return }
            if let data { use(data) } else { store.showToast("This file couldn’t be opened") }
        }
    }
}
