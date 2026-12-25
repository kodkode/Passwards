import PasswardsCore
import SwiftUI

/// The New Item window: search, the everyday types as large tiles, all other types,
/// websites that match what was typed, and importing. A file dropped here becomes a
/// Document.
struct NewItemCategoryPicker: View {
    let store: VaultStore
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var fileOver = false
    @FocusState private var searchFocused: Bool

    private static let featured: [PasswardsCore.Category] = [.login, .secureNote, .creditCard, .identity, .password, .document]
    private static let others = PasswardsCore.Category.allCases
        .filter { !featured.contains($0) }
        .sorted { $0.displayName < $1.displayName }

    private var typed: String { query.trimmingCharacters(in: .whitespaces) }
    private var matches: [PasswardsCore.Category] {
        (Self.featured + Self.others).filter { $0.displayName.localizedStandardContains(typed) }
    }
    private var sites: [PopularSite] { PopularSite.search(typed) }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if typed.isEmpty { everything } else { results }
                }
                .padding(.horizontal, 32)
                .padding(.vertical, 22)
            }
            importRow
        }
        .frame(width: 640, height: 660)
        .background(Theme.detailBackground)
        .overlay { if fileOver { dropHint } }
        .dropDestination(for: URL.self) { files, _ in
            let files = EditorFiles.usable(files, store: store)
            guard !files.isEmpty else { return false }
            store.beginNewDocument(from: files)
            dismiss()
            return true
        } isTargeted: { fileOver = $0 }
        .onAppear { searchFocused = true }
    }

    // MARK: Top

    private var header: some View {
        VStack(spacing: 18) {
            Text("What would you like to add?")
                .font(.system(size: 20, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Search websites and item types", text: $query, prompt: Text("Search for a website or an item type"))
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onSubmit(chooseFirst)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                }
            }
            .font(.system(size: 14))
            .padding(.horizontal, 12)
            .frame(width: 440, height: 38)
            .background(Theme.searchField, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(searchFocused ? Theme.accent : Theme.searchFieldBorder, lineWidth: searchFocused ? 2 : 1)
            }
        }
        .padding(.top, 34)
        .padding(.bottom, 22)
        .frame(maxWidth: .infinity)
        .background {
            LinearGradient(
                colors: [Theme.accent.opacity(0.22), Theme.color(token: "purple").opacity(0.20), Theme.color(token: "pink").opacity(0.14)],
                startPoint: .leading, endPoint: .trailing
            )
            .mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom))
        }
        .overlay(alignment: .topTrailing) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .background(Color.primary.opacity(0.08), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .help("Close")
            .accessibilityLabel("Close")
            .padding(14)
        }
    }

    // MARK: Choices

    @ViewBuilder
    private var everything: some View {
        grid(columns: 3, spacing: 12) {
            ForEach(Self.featured) { category in
                ChoiceButton(action: { choose(category) }) {
                    VStack(alignment: .leading, spacing: 12) {
                        CategoryIconView(category: category, size: 40)
                        Text(category.displayName).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        VStack(alignment: .leading, spacing: 10) {
            heading("More types")
            grid(columns: 2, spacing: 8) { ForEach(Self.others, content: row) }
        }
    }

    @ViewBuilder
    private var results: some View {
        if !sites.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                heading("Login for a website")
                grid(columns: 2, spacing: 8) {
                    ForEach(sites) { site in
                        ChoiceButton(action: { choose(site) }) {
                            HStack(spacing: 10) {
                                SiteInitial(site: site)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(site.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                                    Text(site.host).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 46)
                        }
                    }
                }
            }
        }
        if !matches.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                heading("Item types")
                grid(columns: 2, spacing: 8) { ForEach(matches, content: row) }
            }
        }
        if sites.isEmpty && matches.isEmpty {
            VStack(spacing: 14) {
                Text("Nothing matches “\(typed)”").foregroundStyle(.secondary)
                Button("Create a Login Named “\(typed)”") { chooseLogin(named: typed) }.buttonStyle(FlatButtonStyle())
            }
            .font(.system(size: 13))
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .padding(.top, 50)
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }

    private func grid(columns: Int, spacing: CGFloat, @ViewBuilder content: () -> some View) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: spacing), count: columns), spacing: spacing, content: content)
    }

    private func row(_ category: PasswardsCore.Category) -> some View {
        ChoiceButton(action: { choose(category) }) {
            HStack(spacing: 10) {
                CategoryIconView(category: category, size: 26)
                Text(category.displayName).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 44)
        }
    }

    // MARK: Bottom

    private var importRow: some View {
        VStack(spacing: 0) {
            Theme.contentEdge.frame(height: 1)
            Button {
                dismiss()
                ImportExport.showImport(appState: store.appState, store: store)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "square.and.arrow.down").foregroundStyle(Theme.accent)
                    Text("Import from another app…").font(.system(size: 13, weight: .medium))
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 32)
                .frame(height: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var dropHint: some View {
        VStack(spacing: 12) {
            CategoryIconView(category: .document, size: 56)
            Text("Drop to add as a Document").font(.system(size: 15, weight: .semibold))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.detailBackground.opacity(0.94))
        .overlay { Rectangle().strokeBorder(Theme.accent, lineWidth: 3) }
        .allowsHitTesting(false)
    }

    // MARK: Choosing

    /// Return takes what is shown first.
    private func chooseFirst() {
        guard !typed.isEmpty else { return }
        if let site = sites.first { choose(site) } else if let category = matches.first { choose(category) } else { chooseLogin(named: typed) }
    }

    private func choose(_ category: PasswardsCore.Category) {
        store.beginNewItem(category: category)
        dismiss()
    }

    private func choose(_ site: PopularSite) {
        store.beginNewLogin(title: site.name, website: site.url)
        dismiss()
    }

    private func chooseLogin(named title: String) {
        store.beginNewLogin(title: title, website: nil)
        dismiss()
    }
}
