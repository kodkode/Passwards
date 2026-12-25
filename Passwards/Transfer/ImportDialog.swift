import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// The Import dialog: pick a source, add the file, then see what came across.
struct ImportDialog: View {
    @Bindable var model: ImportModel
    let close: () -> Void
    let showVault: (String) -> Void
    @FocusState private var searchFocused: Bool
    @State private var dropTargeted = false

    var body: some View {
        Group {
            switch model.page {
            case .sources: sources
            case .file: fileStep
            case .columns(let table): columnStep(table)
            case .working: working
            case .done(let result): ImportResultPage(result: result, file: model.file, close: close, showVault: showVault)
            }
        }
        .frame(width: 480, height: 600)
    }

    // MARK: Source list

    private var sources: some View {
        TransferPage(title: "Import", close: close) {
            VStack(spacing: 0) {
                Text("Where are your passwords now?")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 14)
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("", text: $model.query, prompt: Text("Search apps and browsers"))
                        .focused($searchFocused)
                        .accessibilityLabel("Search apps and browsers")
                        .onSubmit { if let first = model.matches.first { model.choose(first) } }
                }
                .transferField()
                .font(.system(size: 13))
                .padding(.horizontal, 24)
                .padding(.bottom, 12)

                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(model.matches) { source in
                            ImportSourceRow(source: source) { model.choose(source) }
                        }
                        if model.matches.isEmpty {
                            VStack(spacing: 12) {
                                Text("“\(model.query)” isn’t in the list, but most apps can save a CSV file.")
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                                Button("Import a CSV File") { model.choose(.otherCSV) }.buttonStyle(.transferSecondary)
                            }
                            .font(.system(size: 13))
                            .padding(.top, 50)
                            .padding(.horizontal, 40)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                }
            }
        } footer: {
            Button("Cancel", action: close).buttonStyle(.transferSecondary)
        }
        .onAppear { searchFocused = true }
    }

    // MARK: File

    private var fileStep: some View {
        TransferPage(title: "Import from \(model.source == .otherCSV ? "CSV" : model.source.name)", back: model.back, close: close) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 14) {
                        ImportSourceTile(source: model.source, size: 44)
                        Image(systemName: "arrow.right").font(.system(size: 15, weight: .semibold)).foregroundStyle(.secondary)
                        AppIconImage(size: 50)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityHidden(true)

                    ForEach(Array(model.source.steps.enumerated()), id: \.offset) { index, step in
                        ImportStep(number: index + 1, text: step)
                    }
                    ImportStep(number: model.source.steps.count + 1, text: "Add the \(model.source.fileKinds) file here.")
                    dropArea
                    if let message = model.message { TransferNote(kind: .error, text: message) }
                    destinationPicker
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 18)
            }
        } footer: {
            Button("Cancel", action: close).buttonStyle(.transferSecondary)
            Button(model.source == .otherCSV ? "Continue" : "Import", action: model.start)
                .buttonStyle(.transferPrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canImport)
        }
    }

    private var dropArea: some View {
        VStack(spacing: 0) {
            if let file = model.file {
                HStack(spacing: 10) {
                    Image(systemName: "doc.text.fill").font(.system(size: 20)).foregroundStyle(Theme.accent).accessibilityHidden(true)
                    Text(file.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button(action: model.removeFile) {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(file.lastPathComponent)")
                }
                .padding(.horizontal, 14)
                .frame(height: 62)
            } else {
                VStack(spacing: 7) {
                    Image(systemName: "arrow.down.doc").font(.system(size: 24, weight: .light)).foregroundStyle(.secondary)
                    Text("Drop the file here").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 84)
                .accessibilityHidden(true)
            }
            Theme.fieldCardBorder.frame(height: 1)
            Button {
                Task { if let url = await TransferWindow.chooseFile(ofTypes: model.source.fileExtensions) { model.use(url) } }
            } label: {
                Label(model.file == nil ? "Choose File…" : "Choose Another File…", systemImage: "plus.circle.fill")
                    .foregroundStyle(Theme.link)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .frame(height: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .font(.system(size: 13))
        .background(dropTargeted ? Theme.accent.opacity(0.15) : Theme.fieldCard, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8).strokeBorder(
                dropTargeted ? Theme.accent : Theme.searchFieldBorder,
                style: StrokeStyle(lineWidth: 1, dash: model.file == nil ? [5, 4] : []))
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, url.isFileURL else { return false }
            model.use(url)
            return true
        } isTargeted: { dropTargeted = $0 }
    }

    private var destinationPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker(selection: $model.destination) {
                if model.offersVaultsFromFile { Text("Same vaults as in the file").tag(ImportModel.Destination.vaultsFromFile) }
                ForEach(model.vaults) { vault in Text(vault.attributes.name).tag(ImportModel.Destination.vault(vault.id)) }
                Divider()
                Text("New vault").tag(ImportModel.Destination.newVault)
            } label: {
                TransferHeading("Import into")
            }
            .pickerStyle(.menu)
            if model.destination == .newVault {
                TextField("Vault name", text: $model.newVaultName, prompt: Text("Vault name")).transferField().font(.system(size: 13))
            }
            if case .vault = model.destination {
                Toggle("Tag the items “\(model.tag)” so they’re easy to find", isOn: $model.addsTag)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))
            }
        }
    }

    // MARK: Columns

    private func columnStep(_ table: CSVTable) -> some View {
        TransferPage(title: "Match the Columns", back: model.back, close: close) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Say what each column of “\(model.file?.lastPathComponent ?? "the file")” holds. Extra fields keep the column’s name.")
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(.secondary)
                    Toggle("The first row holds the column names", isOn: $model.hasHeaderRow).toggleStyle(.checkbox)
                    VStack(spacing: 0) {
                        ForEach(Array(model.columns.indices), id: \.self) { index in
                            if index > 0 { Theme.fieldCardBorder.frame(height: 1) }
                            columnRow(index, table)
                        }
                    }
                    .transferCard()
                    if let message = model.message { TransferNote(kind: .error, text: message) }
                    if !model.columns.contains(.password) {
                        TransferNote(text: "No column is set to Password, so these items will have none.")
                    }
                }
                .font(.system(size: 13))
                .padding(.horizontal, 24)
                .padding(.bottom, 18)
            }
        } footer: {
            Button("Cancel", action: close).buttonStyle(.transferSecondary)
            Button("Import \(table.rows.count) \(table.rows.count == 1 ? "Row" : "Rows")", action: model.startWithColumns)
                .buttonStyle(.transferPrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(model.columns.allSatisfy { $0 == .ignore })
        }
    }

    private func columnRow(_ index: Int, _ table: CSVTable) -> some View {
        let name = table.headers.indices.contains(index) ? table.headers[index] : ""
        let sample = table.rows.lazy.compactMap { $0.indices.contains(index) && !$0[index].isEmpty ? $0[index] : nil }.first
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(name.isEmpty ? "Column \(index + 1)" : name).lineLimit(1)
                // Any other column could hold a secret.
                Text(sample.map { model.columns[index].isSafeToPreview ? $0 : "••••••••" } ?? "Empty")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 12)
            Picker(name, selection: Binding { model.columns[index] } set: { model.setColumn($0, at: index) }) {
                ForEach(CSVColumn.allCases.filter { $0 != .fieldList }) { Text($0.displayName).tag($0) }
            }
            .labelsHidden()
            .frame(width: 190)
        }
        .padding(.horizontal, 14)
        .frame(height: 50)
    }

    // MARK: Working

    private var working: some View {
        TransferPage(title: "Import") {
            TransferProgress(
                title: model.progress == nil ? "Reading your file…" : "Importing…",
                detail: "Items are encrypted first and added all at once at the end, so stopping now changes nothing.",
                share: model.progress)
        } footer: {
            Button("Cancel", action: model.cancel).buttonStyle(.transferSecondary).keyboardShortcut(.cancelAction)
        }
    }
}

private struct ImportSourceRow: View {
    let source: ImportSource
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ImportSourceTile(source: source)
                Text(source.name).font(.system(size: 14))
                Spacer()
                Text(source.fileExtensions.map { $0.uppercased() }.joined(separator: ", "))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .frame(height: 46)
            .background(hovering ? Color.primary.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(source.name)
    }
}

private struct ImportStep: View {
    let number: Int
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)")
                .font(.system(size: 11, weight: .bold))
                .frame(width: 20, height: 20)
                .background(Color.primary.opacity(0.1), in: Circle())
            Text(text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// What was added, and every item or file that wasn't, with the reason.
private struct ImportResultPage: View {
    let result: ImportWriter.Result
    let file: URL?
    let close: () -> Void
    let showVault: (String) -> Void

    private var summary: String {
        let items = "\(result.itemCount) \(result.itemCount == 1 ? "item" : "items")"
        let files = result.fileCount == 0 ? "" : " with \(result.fileCount) attached \(result.fileCount == 1 ? "file" : "files")"
        return items + files + " added."
    }

    var body: some View {
        TransferPage(title: "Import", close: close) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    TransferDone(title: "Import finished", detail: summary)
                    VStack(spacing: 0) {
                        ForEach(Array(result.vaults.enumerated()), id: \.element.id) { index, vault in
                            if index > 0 { Theme.fieldCardBorder.frame(height: 1) }
                            vaultRow(vault)
                        }
                    }
                    .transferCard()

                    if !result.issues.isEmpty {
                        HStack {
                            TransferHeading("Not everything came across")
                            Spacer()
                            Button("Copy List") {
                                ClipboardManager.copy(result.issues.map { "\($0.item): \($0.reason)" }.joined(separator: "\n"), concealed: true)
                            }
                            .buttonStyle(.link)
                            .font(.system(size: 12))
                        }
                        ImportIssueList(issues: result.issues)
                    }
                    TransferNote(text: "“\(file?.lastPathComponent ?? "The file")” isn’t encrypted: anyone who opens it can read your passwords. Check that everything is here, then delete it.")
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 10)
            }
        } footer: {
            if let file {
                Button("Show File in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }.buttonStyle(.transferSecondary)
            }
            Button("Done", action: close).buttonStyle(.transferPrimary).keyboardShortcut(.defaultAction)
        }
    }

    private func vaultRow(_ vault: ImportWriter.Result.Vault) -> some View {
        Button { showVault(vault.id) } label: {
            HStack(spacing: 11) {
                Image(systemName: vault.attributes.symbolName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(Theme.color(token: vault.attributes.colorToken), in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(vault.attributes.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Text("\(vault.itemCount) \(vault.itemCount == 1 ? "item" : "items")\(vault.isNew ? ", new vault" : "")")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .frame(height: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows this vault")
    }
}

struct ImportIssueList: View {
    let issues: [ImportIssue]

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(issues.enumerated()), id: \.element.id) { index, issue in
                if index > 0 { Theme.fieldCardBorder.frame(height: 1) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(issue.item).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Text(issue.reason).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
        }
        .transferCard()
    }
}
