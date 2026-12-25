import PasswardsCore
import SwiftUI

/// The editor for new and existing items, in the detail pane.
///
/// Edits happen on a local `@State` copy of the item, never through a binding into
/// `store.editorDraft`, so clearing the draft on save or cancel can't race SwiftUI
/// (force-unwrap crash). `VaultStore+Editor` saves and closes it.
struct ItemEditView: View {
    let store: VaultStore
    @State private var item: VaultItem
    @State private var dragged: EditorDrag?
    /// Sections that show their title field even while it is empty: those added just now,
    /// and those that had a title, or clearing it to type another would hide the field.
    @State private var titledSections: Set<UUID>
    @State private var linkPickerSection: UUID?
    @State private var fileOver = false
    @State private var addedRow: EditorFocus?
    @FocusState private var focus: EditorFocus?
    @Environment(\.interface) private var interface
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(store: VaultStore, draft: VaultItem) {
        self.store = store
        _item = State(initialValue: draft)
        _titledSections = State(initialValue: Set(draft.details.sections.filter { !$0.title.isEmpty }.map(\.id)))
    }

    private var isNew: Bool { store.editorPrevious == nil }

    var body: some View {
        VStack(spacing: 0) {
            EditingBar(item: $item, store: store, isNew: isNew, cancelsWithEscape: focus != .tag)
            ScrollViewReader { scroller in
                ScrollView { form }
                    .onChange(of: focus) {
                        // A row just added may be below the edge of the window.
                        if let focus, focus == addedRow { withAnimation(reduceMotion ? nil : .default) { scroller.scrollTo(focus) } }
                        addedRow = nil
                    }
            }
        }
        .background(colorScheme == .dark ? Theme.detailBackground : Theme.sidebarBackground)
        .overlay { if fileOver { Rectangle().strokeBorder(Theme.accent, lineWidth: 2).allowsHitTesting(false) } }
        .dropDestination(for: URL.self) { files, _ in
            let files = EditorFiles.usable(files, store: store)
            EditorFiles.attach(files, to: nil, of: &item, store: store)
            return !files.isEmpty
        } isTargeted: { fileOver = $0 }
        .onChange(of: item) { store.editorChanged(item, isModified: true) }
        .task { focus = .title }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            if store.editorResumed { resumedNote }
            EditorHeader(item: $item, store: store, focus: $focus).padding(.bottom, 4)
            if item.overview.category == .secureNote { notes }
            sections
            LocationEditor(location: $item.details.location, focus: $focus)
            if item.overview.category != .secureNote { notes }
            TagsEditor(tags: $item.overview.tags, known: store.allTags, focus: $focus)
                .padding(.leading, EditorMetrics.gutter)
        }
        .padding(.leading, 6)
        .padding(.trailing, 22)
        .padding(.vertical, 20)
        .frame(maxWidth: interface(680), alignment: .leading)
        .frame(maxWidth: .infinity)
    }

    private var notes: some View { NotesEditor(notes: $item.details.notes, minHeight: item.overview.category == .secureNote ? 260 : 84, focus: $focus) }

    private var resumedNote: some View {
        TransferNote(kind: .info, text: "Your unsaved changes were restored. Choose any new files or icon picture again.")
            .padding(.leading, EditorMetrics.gutter)
    }

    // MARK: Sections

    @ViewBuilder
    private var sections: some View {
        ForEach(item.details.sections) { section in
            SectionEditor(
                item: $item, section: section, store: store, isNew: isNew,
                showsTitle: section.id != item.details.sections.first?.id || titledSections.contains(section.id),
                dragged: $dragged, focus: $focus, add: { add($0, to: section.id) }
            )
            .popover(isPresented: linkPickerShown(at: section.id), arrowEdge: .bottom) { linkPicker }
        }
        if item.details.sections.allSatisfy({ $0.kind == .securityQuestions }) {
            // Nothing to add to yet, e.g. in a Secure Note.
            EditorBlock { AddMoreMenu(hasLocation: item.details.location != nil, canLink: !isNew) { add($0, to: nil) } }
                .popover(isPresented: linkPickerShown(at: Self.noSection), arrowEdge: .bottom) { linkPicker }
        }
    }

    private static let noSection = UUID()

    private func linkPickerShown(at section: UUID) -> Binding<Bool> {
        Binding(get: { linkPickerSection == section }, set: { if !$0, linkPickerSection == section { linkPickerSection = nil } })
    }

    private var linkPicker: some View {
        LinkedItemPicker(item: item, store: store) { linked in
            item.details.add(ItemField(label: "related item", kind: .linkedItem, value: linked.id), to: linkPickerSection)
        }
    }

    private func add(_ addition: EditorAddition, to section: UUID?) {
        switch addition {
        case .securityQuestion:
            moveFocus(to: .label(item.details.addSecurityQuestion()))
        case .field(let kind):
            var field = ItemField(label: "", kind: kind)
            if kind == .date { field.value = DateValue.string(from: .now) }
            if kind == .monthYear { field.value = MonthYear(.now).value }
            item.details.add(field, to: section)
            moveFocus(to: .label(field.id))
        case .signIn:
            item.details.add(ItemField(label: "sign in with", kind: .signInWith), to: section)
        case .location:
            item.details.location = ItemLocation()
            moveFocus(to: .location)
        case .section:
            let new = ItemSection()
            titledSections.insert(new.id)
            let index = item.details.sections.firstIndex { $0.id == section }.map { $0 + 1 }
            item.details.sections.insert(new, at: index ?? item.details.sections.count)
            moveFocus(to: .section(new.id))
        case .files:
            Task {
                let files = await EditorFiles.choose(several: true, store: store)
                EditorFiles.attach(files, to: section, of: &item, store: store)
            }
        case .link:
            linkPickerSection = section ?? Self.noSection
        }
    }

    /// Once the new row is there to take it.
    private func moveFocus(to target: EditorFocus) {
        Task {
            try? await Task.sleep(for: .milliseconds(60))
            addedRow = target
            focus = target
        }
    }
}
