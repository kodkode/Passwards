import Foundation
import PasswardsCore

public enum ExportFormat: String, CaseIterable, Identifiable, Sendable {
    case onePux, csv, json

    public var id: String { rawValue }
    public var fileExtension: String { self == .onePux ? "1pux" : rawValue }
}

/// Import and export for one open vault. Everything here runs off the main actor.
public struct VaultTransfer: Sendable {
    let vaults: VaultRepository
    let items: ItemRepository
    let attachments: AttachmentStore

    public init(vaults: VaultRepository, items: ItemRepository, attachments: AttachmentStore) {
        self.vaults = vaults
        self.items = items
        self.attachments = attachments
    }

    // MARK: Import

    public static func read(_ url: URL) async throws -> ImportSource.Contents {
        try ImportSource.read(url)
    }

    public static func batch(from table: CSVTable, columns: [CSVColumn], vaultName: String) async -> ImportBatch {
        let result = CSVImporter().items(from: table, columns: columns)
        return ImportBatch(vaults: [ImportedVault(attributes: VaultAttributes(name: vaultName), items: result.items)], issues: result.issues)
    }

    /// Adds the whole batch, or nothing if it throws. `tag` is put on every item.
    public func add(
        _ batch: ImportBatch, to destination: ImportWriter.Destination, tag: String? = nil,
        progress: @Sendable (Double) -> Void = { _ in }
    ) async throws -> ImportWriter.Result {
        var batch = batch
        for v in batch.vaults.indices {
            for i in batch.vaults[v].items.indices {
                try Task.checkCancellation()
                VaultQuery.reconcileOverview(&batch.vaults[v].items[i])
                if let tag, !batch.vaults[v].items[i].overview.tags.contains(tag) { batch.vaults[v].items[i].overview.tags.append(tag) }
            }
        }
        return try await ImportWriter(vaults: vaults, attachments: attachments).write(batch, to: destination, progress: progress)
    }

    // MARK: Export

    public struct ExportPlan: Sendable, Equatable {
        public var itemCount = 0
        /// Items a CSV file has no place for.
        public var leftOut = 0
        /// Titles of items a spreadsheet app could misread as formulas.
        public var formulaTitles: [String] = []
        public var fileCount = 0
    }

    public struct ExportResult: Sendable {
        public var itemCount: Int
        public var leftOut: Int
        public var fileCount: Int
        public var issues: [ImportIssue]
    }

    /// What an export would hold. `vaultID` nil means every vault.
    public func plan(_ format: ExportFormat, vaultID: String?) async throws -> ExportPlan {
        let all = try await exportedVaults(vaultID).vaults.flatMap(\.items)
        guard format == .csv else {
            return ExportPlan(itemCount: all.count, fileCount: all.flatMap { $0.details.sections.flatMap(\.fields) }.filter { $0.kind == .file && !$0.value.isEmpty }.count)
        }
        let fitting = all.filter(Exporters.fitsCSV)
        return ExportPlan(itemCount: fitting.count, leftOut: all.count - fitting.count,
                          formulaTitles: fitting.filter(Exporters.looksLikeFormula).map(\.overview.title))
    }

    /// Writes an unencrypted file, replacing `url`. The caller must have checked the
    /// account password. If it throws, no part of the export is left on disk.
    public func export(
        _ format: ExportFormat, vaultID: String?, accountID: String, email: String, to url: URL,
        progress: @Sendable (Double) -> Void = { _ in }
    ) async throws -> ExportResult {
        let (vaults, unreadable) = try await exportedVaults(vaultID)
        let all = vaults.flatMap(\.items)
        var result = ExportResult(itemCount: all.count, leftOut: 0, fileCount: 0, issues: [])

        switch format {
        case .csv:
            let fitting = all.filter(Exporters.fitsCSV)
            result.itemCount = fitting.count
            result.leftOut = all.count - fitting.count
            try await write(Exporters.csv(items: fitting), to: url)
        case .json:
            var names: [String: String] = [:]
            for field in all.flatMap({ $0.details.sections.flatMap(\.fields) }) where field.kind == .file && !field.value.isEmpty {
                names[field.value] = try? await attachments.metadata(attachmentID: field.value).filename
            }
            try await write(Exporters.json(vaults: vaults, fileNames: names), to: url)
        case .onePux:
            try removeOlderFile(at: url)
            do {
                (result.fileCount, result.issues) = try await OnePuxExport.write(
                    vaults, attachments: attachments, accountID: accountID, email: email, to: url, progress: progress)
            } catch {
                try? FileManager.default.removeItem(at: url)
                throw error
            }
        }
        result.issues += unreadable
        return result
    }

    /// Last check before anything readable reaches the disk.
    private func write(_ data: Data, to url: URL) async throws {
        try Task.checkCancellation()
        _ = try await vaults.allVaults() // throws once locked
        try removeOlderFile(at: url)
        do {
            // Only this user may read it, from the first byte.
            guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            try data.write(to: url)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    /// Exports are written in place, not through a temporary copy: that could be left
    /// behind, unencrypted, after a crash.
    private func removeOlderFile(at url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    /// Deleted items stay out of exports. Items that can't be read come back as issues.
    private func exportedVaults(_ vaultID: String?) async throws -> (vaults: [ExportedVault], unreadable: [ImportIssue]) {
        let found = try await items.readItems()
        let byVault = Dictionary(grouping: found.values.filter { $0.trashedAt == nil }, by: \.vaultID)
        let vaults = try await vaults.allVaults().filter { vaultID == nil || $0.id == vaultID }
        let exported = vaults.map { vault in
            ExportedVault(vault: vault, items: (byVault[vault.id] ?? []).sorted { $0.overview.title.localizedStandardCompare($1.overview.title) == .orderedAscending })
        }
        let issues = vaults.compactMap { vault -> ImportIssue? in
            let count = found.unreadable.values.count { $0 == vault.id }
            return count == 0 ? nil : ImportIssue(
                .skipped, item: vault.attributes.name,
                reason: count == 1 ? "1 item couldn’t be read, so it isn’t in the file." : "\(count) items couldn’t be read, so they aren’t in the file.")
        }
        return (exported, issues)
    }
}
