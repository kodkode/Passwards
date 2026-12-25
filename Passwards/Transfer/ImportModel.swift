import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// State of the import dialog. Holds decrypted data only while an import runs.
@MainActor @Observable
final class ImportModel {
    enum Page {
        case sources
        case file
        case columns(CSVTable)
        case working
        case done(ImportWriter.Result)
    }

    enum Destination: Hashable {
        case vaultsFromFile
        case newVault
        case vault(String)
    }

    let vaults: [Vault]
    private let transfer: VaultTransfer
    /// Reloads the item list after something was added.
    private let didImport: () async -> Void

    var page: Page
    var query = ""
    private(set) var source: ImportSource
    private(set) var file: URL?
    var destination: Destination
    var newVaultName = ""
    var addsTag = true
    private(set) var columns: [CSVColumn] = []
    var hasHeaderRow = true { didSet { if hasHeaderRow != oldValue { headerRowChanged() } } }
    private(set) var progress: Double?
    var message: String?
    private var task: Task<Void, Never>?
    private var fileTable: CSVTable?

    init(vaults: [Vault], currentVaultID: String?, source: ImportSource? = nil, transfer: VaultTransfer, didImport: @escaping () async -> Void) {
        self.vaults = vaults
        self.transfer = transfer
        self.didImport = didImport
        self.source = .onePassword
        page = .sources
        defaultVault = (currentVaultID ?? vaults.first?.id).map(Destination.vault) ?? .newVault
        destination = defaultVault
        if let source { choose(source) }
    }

    private let defaultVault: Destination

    var matches: [ImportSource] {
        query.isEmpty ? ImportSource.allCases : ImportSource.allCases.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    /// Only 1PUX and our own JSON know which vault an item belongs to.
    var offersVaultsFromFile: Bool { source.hasVaults && file?.pathExtension.lowercased() != "csv" }

    /// Today's date where the user is.
    var tag: String { "Imported \(Date.now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day()))" }

    var canImport: Bool {
        file != nil && (destination != .newVault || !newVaultName.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    // MARK: Steps

    func choose(_ source: ImportSource) {
        self.source = source
        file = nil
        message = nil
        newVaultName = source == .otherCSV ? "Imported" : source.name
        destination = source.hasVaults ? .vaultsFromFile : defaultVault
        page = .file
    }

    func back() {
        message = nil
        fileTable = nil
        if case .columns = page { page = .file } else { page = .sources }
    }

    func use(_ url: URL) {
        guard source.fileExtensions.contains(url.pathExtension.lowercased()) else {
            message = "“\(url.lastPathComponent)” isn’t a \(source.fileKinds) file."
            return
        }
        message = nil
        file = url
        if !offersVaultsFromFile, destination == .vaultsFromFile { destination = defaultVault }
    }

    func removeFile() {
        file = nil
        message = nil
    }

    private func headerRowChanged() {
        guard let fileTable else { return }
        let table = hasHeaderRow ? fileTable : fileTable.withoutHeaders
        columns = CSVImporter.columns(for: table.headers)
        page = .columns(table)
    }

    /// Reads the file, and imports it unless its columns need the user's help.
    func start() {
        // Return can arrive twice.
        guard case .file = page, let file, canImport else { return }
        run { [self] in
            switch try await VaultTransfer.read(file) {
            case .batch(let batch):
                try await add(batch)
            case .table(let table):
                let guess = CSVImporter.columns(for: table.headers)
                if source != .otherCSV, CSVImporter.isUsable(guess) {
                    try await add(table, columns: guess)
                } else {
                    try Task.checkCancellation()
                    fileTable = table
                    hasHeaderRow = true
                    columns = guess
                    page = .columns(table)
                }
            }
        }
    }

    func setColumn(_ column: CSVColumn, at index: Int) {
        CSVImporter.assign(column, to: index, in: &columns)
    }

    func startWithColumns() {
        guard case .columns(let table) = page else { return }
        run { [self] in try await add(table, columns: columns) }
    }

    private func add(_ table: CSVTable, columns: [CSVColumn]) async throws {
        try await add(await VaultTransfer.batch(from: table, columns: columns, vaultName: source.name))
    }

    private func add(_ batch: ImportBatch) async throws {
        guard batch.itemCount > 0 else { throw ImportError.empty }
        let target: ImportWriter.Destination = switch destination {
        case .vaultsFromFile: .vaultsFromFile
        case .newVault: .newVault(name: newVaultName.trimmingCharacters(in: .whitespaces))
        case .vault(let id): .vault(id: id)
        }
        // A new vault already keeps the items apart.
        var usesTag = false
        if case .vault = target { usesTag = addsTag }
        let result = try await transfer.add(batch, to: target, tag: usesTag ? tag : nil) { share in
            Task { @MainActor [weak self] in self?.progress = share }
        }
        // The items are stored now, so this must run even if Cancel was just pressed.
        await Task { await didImport() }.value
        fileTable = nil
        page = .done(result)
    }

    private func run(_ work: @escaping () async throws -> Void) {
        let previous = page
        message = nil
        progress = nil
        page = .working
        task = Task {
            // A dropped file is only readable inside the sandbox while this is open.
            let hasAccess = file?.startAccessingSecurityScopedResource() == true
            defer { if hasAccess { file?.stopAccessingSecurityScopedResource() } }
            do {
                try await work()
            } catch is CancellationError {
                page = previous
                message = "Import cancelled. Nothing was added."
            } catch {
                page = previous
                message = "\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription) Nothing was added."
            }
        }
    }

    func cancel() { task?.cancel() }
}
