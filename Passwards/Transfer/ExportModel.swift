import SwiftUI
import PasswardsCore
import PasswardsOrchestration

extension ExportFormat {
    var name: String {
        switch self {
        case .onePux: "1PUX"
        case .csv: "CSV"
        case .json: "JSON"
        }
    }

    var summary: String {
        switch self {
        case .onePux: "Everything, including attached files. The best choice for moving to another Mac or to 1Password."
        case .csv: "Logins and passwords only: name, website, username, password, one-time password, tags and notes. Extra fields and files are left out. Most apps can read it."
        case .json: "Every item with all its fields, but without attached files."
        }
    }
}

@MainActor @Observable
final class ExportModel {
    enum PasswordCheck { case correct, wrong, noSecretKey, locked }

    enum Page {
        case form
        /// A CSV export with cells a spreadsheet app would run as formulas.
        case formulaWarning([String])
        case working(String)
        case done(VaultTransfer.ExportResult, URL)
    }

    let vaults: [Vault]
    private let transfer: VaultTransfer
    private let accountID: String
    private let email: String
    private let checkPassword: (String) async -> PasswordCheck
    private let chooseDestination: (_ name: String, ExportFormat) async -> URL?

    private(set) var page: Page = .form
    /// The field writes its unchanged text back when the form reappears.
    var password = "" { didSet { if password != oldValue { passwordError = nil } } }
    var format: ExportFormat
    var vaultID: String?
    private(set) var passwordError: String?
    private(set) var message: String?
    private(set) var progress: Double?
    private var task: Task<Void, Never>?

    init(
        vaults: [Vault], format: ExportFormat, transfer: VaultTransfer, accountID: String, email: String,
        checkPassword: @escaping (String) async -> PasswordCheck,
        chooseDestination: @escaping (_ name: String, ExportFormat) async -> URL?
    ) {
        self.vaults = vaults
        self.format = format
        self.transfer = transfer
        self.accountID = accountID
        self.email = email
        self.checkPassword = checkPassword
        self.chooseDestination = chooseDestination
    }

    func start() {
        // Return can arrive from both the field and the default button.
        guard case .form = page, !password.isEmpty else { return }
        run("Checking your password…") { [self] in
            switch await checkPassword(password) {
            case .correct: break
            case .wrong:
                page = .form
                passwordError = "That isn’t your account password. Try again."
                return
            case .noSecretKey:
                page = .form
                passwordError = "This Mac doesn’t have your Secret Key, so your password can’t be checked. Lock Passwards and unlock it with your Secret Key first."
                return
            case .locked: throw CancellationError()
            }
            let plan = try await transfer.plan(format, vaultID: vaultID)
            try Task.checkCancellation()
            guard plan.itemCount > 0 else {
                page = .form
                message = format == .csv && plan.leftOut > 0
                    ? "There are no logins or passwords here to put in a CSV file. Choose another format."
                    : "There is nothing here to export."
                return
            }
            if plan.formulaTitles.isEmpty { try await save() } else { page = .formulaWarning(plan.formulaTitles) }
        }
    }

    func continueAfterWarning() {
        guard case .formulaWarning = page else { return }
        run("Preparing…") { [self] in try await save() }
    }

    func backToForm() { page = .form }

    private func save() async throws {
        page = .working("Choose where to save the file")
        let vaultName = vaults.first { $0.id == vaultID }?.attributes.name
        let name = "Passwards Export" + (vaultName.map { " (\($0.replacingOccurrences(of: "/", with: "-")))" } ?? "")
        guard let url = await chooseDestination(name, format) else {
            page = .form
            return
        }
        page = .working("Exporting…")
        progress = 0
        let result = try await transfer.export(format, vaultID: vaultID, accountID: accountID, email: email, to: url) { share in
            Task { @MainActor [weak self] in self?.progress = share }
        }
        password = ""
        page = .done(result, url)
    }

    private func run(_ title: String, _ work: @escaping () async throws -> Void) {
        message = nil
        progress = nil
        page = .working(title)
        task = Task {
            do {
                try await work()
            } catch is CancellationError {
                page = .form
                message = "Export cancelled. No file was saved."
            } catch {
                page = .form
                message = "The export failed, and no file was saved. \(error.localizedDescription)"
            }
        }
    }

    func cancel() { task?.cancel() }
}
