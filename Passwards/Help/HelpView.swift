import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// The in-app Help window: the bundled `PasswardsHelp.md`, which the website's Help
/// is made from too, as a searchable set of articles.
struct HelpView: View {
    private static let library: HelpLibrary = {
        guard let url = Bundle.main.url(forResource: "PasswardsHelp", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return HelpLibrary(markdown: "") }
        return HelpLibrary(markdown: text)
    }()

    var body: some View { HelpLibraryView(library: Self.library) }
}

struct HelpLibraryView: View {
    let library: HelpLibrary
    @State private var query: String
    @State private var selected: String?
    /// A heading to scroll to after following a link.
    @State private var heading: Int?
    @FocusState private var focus: Focus?

    private enum Focus { case search, list }

    init(library: HelpLibrary, article: String? = nil, query: String = "") {
        self.library = library
        _selected = State(initialValue: article ?? library.articles.first?.id)
        _query = State(initialValue: query)
    }

    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        let hits = isSearching ? library.search(query) : []
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                searchField.padding(12)
                list(hits)
            }
            .frame(width: 268)
            .background(Theme.sidebarBackground)
            Theme.contentEdge.frame(width: 1)
            page.frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.detailBackground)
        }
        .overlay(alignment: .top) { Theme.contentEdge.frame(height: 1) }
        .frame(minWidth: 860, idealWidth: 960, maxWidth: .infinity, minHeight: 560, idealHeight: 700, maxHeight: .infinity)
        .tint(Theme.accent)
        .background(FlatTitleBar())
        .onChange(of: query) {
            if isSearching, let first = library.search(query).first { show(first.id) }
        }
        .onAppear { focus = .search }
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Search Help", text: $query, prompt: Text("Search Help"))
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($focus, equals: .search)
                .onExitCommand { query = "" }
                .accessibilityLabel("Search Help")
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 30)
        .background(Theme.searchField, in: RoundedRectangle(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.searchFieldBorder, lineWidth: 1) }
        .background {
            Button("") { focus = .search }.keyboardShortcut("f", modifiers: .command).opacity(0).accessibilityHidden(true)
        }
    }

    // MARK: List

    private func list(_ hits: [HelpLibrary.Hit]) -> some View {
        let visible = isSearching ? hits.map(\.id) : library.articles.map(\.id)
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    if isSearching {
                        if hits.isEmpty {
                            Text("No article mentions “\(query)”.")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .padding(10)
                        }
                        ForEach(hits) { row($0.article, snippet: $0.snippet) }
                    } else {
                        ForEach(library.groups) { group in
                            Text(group.name.uppercased())
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Theme.sidebarHeader)
                                .padding(.horizontal, 10)
                                .padding(.top, group.id == library.groups.first?.id ? 2 : 16)
                                .padding(.bottom, 5)
                                .accessibilityAddTraits(.isHeader)
                                .accessibilityLabel(group.name)
                            ForEach(group.articles) { row($0, snippet: nil) }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
            .focusable()
            .focused($focus, equals: .list)
            .focusEffectDisabled()
            .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                guard let index = visible.firstIndex(where: { $0 == selected }) else { return .ignored }
                let next = index + (press.key == .downArrow ? 1 : -1)
                if visible.indices.contains(next) {
                    show(visible[next])
                    proxy.scrollTo(visible[next])
                }
                return .handled
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(isSearching ? "Search results" : "Articles")
    }

    private func row(_ article: HelpLibrary.Article, snippet: String?) -> some View {
        Button {
            focus = .list
            show(article.id)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(article.title).font(.system(size: 13, weight: snippet == nil ? .regular : .semibold)).lineLimit(1)
                if let snippet {
                    Text(snippet).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(article.id == selected ? Theme.sidebarSelection : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(article.id)
        .accessibilityLabel(article.title)
        .accessibilityAddTraits(article.id == selected ? .isSelected : [])
    }

    // MARK: Article

    @ViewBuilder private var page: some View {
        if let article = library.article(selected) {
            ScrollViewReader { proxy in
                ScrollView {
                    HelpArticleView(article: article)
                        .padding(.horizontal, 44)
                        .padding(.vertical, 34)
                        .frame(maxWidth: 760, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .id(article.id) // start each article at its top
                .onChange(of: heading, initial: true) {
                    guard let heading else { return }
                    self.heading = nil
                    // The article may have just changed; let it appear first.
                    Task { proxy.scrollTo(heading, anchor: .top) }
                }
            }
            .environment(\.openURL, OpenURLAction(handler: follow))
        } else {
            Text("Help couldn’t be loaded.").foregroundStyle(.secondary)
        }
    }

    private func show(_ id: String) {
        heading = nil
        selected = id
    }

    private func follow(_ url: URL) -> OpenURLAction.Result {
        if url.scheme == nil, let fragment = url.fragment() {
            guard let target = library.target(ofLink: fragment) else { return .discarded }
            query = ""
            selected = target.article
            heading = target.item
            return .handled
        }
        // The test app must not open the user's browser.
        return TestMode.isOn ? .handled : .systemAction
    }
}

/// Paints the title bar in the list's flat tone, like the main window's bar.
private struct FlatTitleBar: NSViewRepresentable {
    final class BarView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.titlebarAppearsTransparent = true
            window?.backgroundColor = NSColor(Theme.sidebarBackground)
        }
    }

    func makeNSView(context: Context) -> BarView { BarView() }
    func updateNSView(_ nsView: BarView, context: Context) {}
}
