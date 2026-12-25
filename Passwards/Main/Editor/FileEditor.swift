import PasswardsCore
import SwiftUI
import UniformTypeIdentifiers

/// A file kept with the item. A new or replaced file is only stored when the item is
/// saved; until then the old one stays.
struct FileEditor: View {
    @Binding var field: ItemField
    @Binding var item: VaultItem
    let store: VaultStore

    @State private var stored: AttachmentMetadata?
    @State private var fileOver = false
    @Environment(\.interface) private var interface

    private var pending: URL? { store.pendingAttachments[field.id] }
    private var name: String? { pending?.lastPathComponent ?? stored?.filename }

    private var detail: String? {
        if let pending {
            let size = (try? pending.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return "\(size.formatted(.byteCount(style: .file))), added when you save"
        }
        return stored.map { $0.size.formatted(.byteCount(style: .file)) }
    }

    var body: some View {
        HStack(spacing: 10) {
            if let name {
                Image(nsImage: NSWorkspace.shared.icon(for: UTType(filenameExtension: (name as NSString).pathExtension) ?? .data))
                    .resizable()
                    .frame(width: interface(28), height: interface(28))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(interface.font(14)).lineLimit(1).truncationMode(.middle)
                    if let detail { Text(detail).font(interface.font(12)).foregroundStyle(.secondary) }
                }
            } else {
                Text("Choose a file, or drop one here").font(interface.font(14)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button(name == nil ? "Choose File…" : "Replace…") {
                Task { use(await EditorFiles.choose(several: false, store: store)) }
            }
            .buttonStyle(FlatButtonStyle())
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .overlay { if fileOver { RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.accent, lineWidth: 2).padding(-4) } }
        .dropDestination(for: URL.self) { files, _ in
            let files = EditorFiles.usable(files, store: store)
            use(files)
            return !files.isEmpty
        } isTargeted: { fileOver = $0 }
        .task(id: field.value) {
            stored = field.value.isEmpty ? nil : try? await store.attachments?.metadata(attachmentID: field.value)
        }
    }

    /// The first file goes here, any others in fields of their own below.
    private func use(_ files: [URL]) {
        guard let first = files.first, store.editorDraft?.id == item.id else { return } // locked meanwhile
        store.pendingAttachments[field.id] = first
        let section = item.details.sections.first { $0.fields.contains { $0.id == field.id } }
        EditorFiles.attach(Array(files.dropFirst()), to: section?.id, of: &item, store: store)
    }
}

enum EditorFiles {
    /// Stages files for `item`, each in a field of its own.
    static func attach(_ files: [URL], to section: UUID?, of item: inout VaultItem, store: VaultStore) {
        guard store.editorDraft?.id == item.id else { return } // locked while the panel was open
        for file in files {
            let field = item.details.addFileField(to: section, taken: Set(store.pendingAttachments.keys))
            store.pendingAttachments[field] = file
        }
    }

    static func choose(several: Bool, store: VaultStore) async -> [URL] {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = several
        return usable(await panel.choose(store.appState), store: store)
    }

    /// The chosen or dropped files that can be attached; says so if one can't.
    static func usable(_ files: [URL], store: VaultStore) -> [URL] {
        let files = files.filter(\.isFileURL) // not web addresses, which would be fetched
        if let problem = files.lazy.compactMap(problem).first { store.showToast(problem) }
        return files.filter { problem(with: $0) == nil }
    }

    /// Some documents, such as .pages and .app, are folders that look like files.
    private static func problem(with file: URL) -> String? {
        let values = try? file.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        if values?.isDirectory == true { return "Folders can’t be attached. Compress it in Finder first." }
        return (values?.fileSize ?? 0) > AttachmentStore.maxFileSize ? "Files can be up to 25 MB." : nil
    }
}
