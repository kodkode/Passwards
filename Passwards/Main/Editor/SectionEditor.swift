import PasswardsCore
import SwiftUI
import UniformTypeIdentifiers

/// One section: its fields as rows with drag handles, and the row to add more.
struct SectionEditor: View {
    @Binding var item: VaultItem
    let section: ItemSection
    let store: VaultStore
    let isNew: Bool
    let showsTitle: Bool
    @Binding var dragged: EditorDrag?
    let focus: EditorFocusBinding
    let add: (EditorAddition) -> Void

    @Environment(\.interface) private var interface
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var sliding: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.18) }
    private var isFirst: Bool { item.details.sections.first?.id == section.id }
    private var isQuestions: Bool { section.kind == .securityQuestions }

    /// Empty until there is a private key to work them out from.
    private var fields: [ItemField] { section.fields.filter { !(item.isDerivedFromSSHKey($0) && $0.value.isEmpty) } }

    /// The main section is a card. A login's is only its username and password.
    private var cardCount: Int {
        guard isFirst, !showsTitle || section.isBuiltIn else { return 0 }
        return section.pinnedCount > 1 ? section.pinnedCount : fields.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if cardCount > 0 {
                EditorBlock(isCard: true) {
                    if showsTitle { title }
                    rows(fields.prefix(cardCount))
                    if cardCount == fields.count, section.pinnedCount < 2 { addMore }
                }
            }
            if cardCount == 0 || section.pinnedCount > 1 {
                EditorBlock {
                    if showsTitle, cardCount == 0 { title }
                    rows(fields.dropFirst(cardCount))
                    addMore
                }
            }
        }
    }

    @ViewBuilder
    private func rows(_ fields: ArraySlice<ItemField>) -> some View {
        ForEach(fields) { field in
            if field.id != fields.first?.id { EditorDivider() }
            HStack(spacing: 0) {
                if field.purpose == nil, !item.isDerivedFromSSHKey(field) {
                    DragHandle(
                        name: field.label.isEmpty ? field.kind.displayName : field.label, type: .editorField, id: field.id,
                        start: { dragged = .field(field.id) },
                        move: { step in withAnimation(sliding) { item.details.sections.moveField(field.id, by: step) } }
                    )
                } else {
                    Color.clear.frame(width: EditorMetrics.gutter, height: 1)
                }
                FieldEditor(item: $item, fieldID: field.id, store: store, focus: focus, isQuestion: isQuestions)
            }
            .id(EditorFocus.label(field.id))
            .onDrop(of: [.editorField], delegate: ReorderDrop(dragged: $dragged, animation: sliding) { dragged in
                if case .field(let id) = dragged { item.details.sections.moveField(id, onto: field.id) }
            })
        }
    }

    private var title: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if isFirst, section.isBuiltIn {
                    Color.clear.frame(width: EditorMetrics.gutter, height: 1)
                } else {
                    DragHandle(
                        name: section.title.isEmpty ? "section" : section.title, type: .editorSection, id: section.id,
                        start: { dragged = .section(section.id) },
                        move: { step in withAnimation(sliding) { item.details.sections.moveSection(section.id, by: step) } }
                    )
                }
                TextField("Section title", text: titleText, prompt: editorPrompt("Section title"))
                    .textFieldStyle(.plain)
                    .font(interface.font(13, .bold))
                    .focused(focus, equals: .section(section.id))
                    .padding(.leading, 14)
                if !section.isBuiltIn {
                    RemoveButton(name: section.title.isEmpty ? "section" : "section \(section.title)") {
                        for field in section.fields { store.pendingAttachments[field.id] = nil }
                        item.details.removeSection(section.id)
                    }
                    .padding(.trailing, 8)
                }
            }
            .frame(height: interface(38))
            .contentShape(Rectangle())
            if !fields.isEmpty { EditorDivider() }
        }
        .id(EditorFocus.section(section.id))
        .onDrop(of: [.editorField, .editorSection], delegate: ReorderDrop(dragged: $dragged, animation: sliding) { dragged in
            switch dragged {
            case .section(let id): item.details.sections.moveSection(id, onto: section.id)
            // An empty section has no rows to drop on.
            case .field(let id): if section.fields.isEmpty { item.details.sections.moveField(id, toEndOf: section.id) }
            }
        })
    }

    private var titleText: Binding<String> {
        Binding(
            get: { section.title },
            set: { new in
                guard let index = item.details.sections.firstIndex(where: { $0.id == section.id }) else { return }
                item.details.sections[index].title = new
            }
        )
    }

    private var addMore: some View {
        VStack(spacing: 0) {
            if !fields.isEmpty || showsTitle { EditorDivider() }
            AddMoreMenu(isForQuestions: isQuestions, hasLocation: item.details.location != nil, canLink: !isNew, add: add)
        }
        .onDrop(of: [.editorField], delegate: ReorderDrop(dragged: $dragged, animation: sliding) { dragged in
            if case .field(let id) = dragged { item.details.sections.moveField(id, toEndOf: section.id) }
        })
    }
}

// MARK: Reordering

enum EditorDrag { case field(UUID), section(UUID) }

/// The app's own drag types, so text dragged out of a field or from another app can
/// never start a reorder.
private extension UTType {
    static let editorField = UTType(exportedAs: "com.michael.passwards.field-reorder")
    static let editorSection = UTType(exportedAs: "com.michael.passwards.section-reorder")
}

/// Three lines to drag by. With VoiceOver or the keyboard: actions, and the arrow keys.
private struct DragHandle: View {
    let name: String
    let type: UTType
    let id: UUID
    let start: () -> Void
    let move: (Int) -> Void

    var body: some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.tertiary)
            .frame(width: EditorMetrics.gutter, height: 24)
            .contentShape(Rectangle())
            .help("Drag to Reorder")
            .onDrag {
                start()
                let provider = NSItemProvider()
                provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .ownProcess) { done in
                    done(Data(id.uuidString.utf8), nil)
                    return nil
                }
                return provider
            }
            .contextMenu {
                Button("Move Up") { move(-1) }
                Button("Move Down") { move(1) }
            }
            .focusable(interactions: .activate)
            .onKeyPress(.upArrow) { move(-1); return .handled }
            .onKeyPress(.downArrow) { move(1); return .handled }
            .accessibilityElement()
            .accessibilityLabel("Reorder \(name)")
            .accessibilityAction(named: "Move Up") { move(-1) }
            .accessibilityAction(named: "Move Down") { move(1) }
    }
}

/// Moves what is being dragged as soon as it's over a row, so the list follows the pointer.
private struct ReorderDrop: DropDelegate {
    @Binding var dragged: EditorDrag?
    let animation: Animation?
    let moveHere: (EditorDrag) -> Void

    func validateDrop(info: DropInfo) -> Bool { dragged != nil }
    func dropUpdated(info: DropInfo) -> DropProposal? { dragged == nil ? nil : DropProposal(operation: .move) }
    func dropEntered(info: DropInfo) {
        guard let dragged else { return }
        withAnimation(animation) { moveHere(dragged) }
    }
    func performDrop(info: DropInfo) -> Bool {
        dragged = nil
        return true
    }
}
