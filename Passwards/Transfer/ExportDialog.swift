import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// The Export dialog: password, what to export and in which format, then the result.
struct ExportDialog: View {
    @Bindable var model: ExportModel
    let close: () -> Void
    @FocusState private var passwordFocused: Bool

    var body: some View {
        Group {
            switch model.page {
            case .form: form
            case .formulaWarning(let titles): formulaWarning(titles)
            case .working(let title): working(title)
            case .done(let result, let url): done(result, url)
            }
        }
        .frame(width: 480, height: 570)
    }

    private var form: some View {
        TransferPage(title: "Export", close: close) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 7) {
                        TransferHeading("Account password")
                        SecureField("Account password", text: $model.password, prompt: Text("Enter your account password"))
                            .transferField().font(.system(size: 13))
                            .focused($passwordFocused)
                            .onSubmit(model.start)
                        if let error = model.passwordError {
                            Label(error, systemImage: "exclamationmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.red)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    Picker(selection: $model.vaultID) {
                        Text("All vaults").tag(String?.none)
                        Divider()
                        ForEach(model.vaults) { vault in Text(vault.attributes.name).tag(String?.some(vault.id)) }
                    } label: {
                        TransferHeading("What to export")
                    }

                    VStack(alignment: .leading, spacing: 7) {
                        TransferHeading("Format")
                        VStack(spacing: 0) {
                            ForEach(Array(ExportFormat.allCases.enumerated()), id: \.element) { index, format in
                                if index > 0 { Theme.fieldCardBorder.frame(height: 1) }
                                ExportFormatRow(format: format, isSelected: model.format == format) { model.format = format }
                            }
                        }
                        .transferCard()
                    }

                    if let message = model.message { TransferNote(kind: .error, text: message) }
                    TransferNote(text: "The file will not be encrypted. Anyone who can open it can read every password in it. Archived items are included; Recently Deleted is not.")
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 6)
                .padding(.bottom, 12)
            }
        } footer: {
            Button("Cancel", action: close).buttonStyle(.transferSecondary)
            Button("Export…", action: model.start)
                .buttonStyle(.transferPrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(model.password.isEmpty)
        }
        .onAppear {
            passwordFocused = true
            if let error = model.passwordError { AccessibilityNotification.Announcement(error).post() }
        }
    }

    private func formulaWarning(_ titles: [String]) -> some View {
        TransferPage(title: "Before You Save", back: model.backToForm, close: close) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    TransferNote(text: "Don’t open this file in Numbers, Excel or another spreadsheet app. Import it directly instead.")
                    Text("\(titles.count == 1 ? "1 item has" : "\(titles.count) items have") a value that starts with =, +, - or @. A spreadsheet app can run such a value as a formula. Passwards saves it unchanged, because altering it would change your password.")
                        .font(.system(size: 13))
                        .fixedSize(horizontal: false, vertical: true)
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(titles.enumerated()), id: \.offset) { index, title in
                            if index > 0 { Theme.fieldCardBorder.frame(height: 1) }
                            Text(title.isEmpty ? "Untitled" : title)
                                .font(.system(size: 13))
                                .lineLimit(1)
                                .padding(.horizontal, 14)
                                .frame(height: 34)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transferCard()
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 18)
            }
        } footer: {
            Button("Cancel", action: close).buttonStyle(.transferSecondary)
            Button("Save Anyway…", action: model.continueAfterWarning).buttonStyle(.transferPrimary).keyboardShortcut(.defaultAction)
        }
    }

    private func working(_ title: String) -> some View {
        TransferPage(title: "Export") {
            TransferProgress(title: title, detail: "If you cancel, no file is kept.", share: model.progress)
        } footer: {
            Button("Cancel", action: model.cancel).buttonStyle(.transferSecondary).keyboardShortcut(.cancelAction)
        }
    }

    private func done(_ result: VaultTransfer.ExportResult, _ url: URL) -> some View {
        let items = "\(result.itemCount) \(result.itemCount == 1 ? "item" : "items")"
        let files = result.fileCount == 0 ? "" : " with \(result.fileCount) attached \(result.fileCount == 1 ? "file" : "files")"
        return TransferPage(title: "Export", close: close) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    TransferDone(title: "Export saved", detail: "\(items)\(files) saved to “\(url.lastPathComponent)”.")
                        .padding(.top, 10)
                    TransferNote(text: "This file isn’t encrypted. Keep it only as long as you need it, don’t send it by email or leave it in a shared or cloud folder, and delete it when you’re done.")
                    if result.leftOut > 0 {
                        TransferNote(kind: .info, text: "\(result.leftOut == 1 ? "1 item was" : "\(result.leftOut) items were") left out, because CSV only holds logins and passwords. Export as 1PUX to include everything.")
                    }
                    if !result.issues.isEmpty {
                        TransferHeading("Not everything was exported")
                        ImportIssueList(issues: result.issues)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 18)
            }
        } footer: {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }.buttonStyle(.transferSecondary)
            Button("Done", action: close).buttonStyle(.transferPrimary).keyboardShortcut(.defaultAction)
        }
    }
}

private struct ExportFormatRow: View {
    let format: ExportFormat
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(isSelected ? Theme.accent : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(format.name).font(.system(size: 13, weight: .medium))
                    Text(format.summary)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
