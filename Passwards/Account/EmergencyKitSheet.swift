import PDFKit
import SwiftUI
import PasswardsCore
import PasswardsOrchestration
import Security

/// Shows the Emergency Kit, and prints or saves it.
struct EmergencyKitSheet: View {
    let appState: AppState
    /// A recovery code that was just activated, to put on the page.
    var recoveryCode: String?
    /// The caller has already asked for the password.
    var isApproved = false
    let close: () -> Void

    @State private var kit: Kit?
    @State private var problem: String?
    @State private var window: NSWindow?

    private struct Kit {
        let email: String
        let secretKey: SecretKey
        let code: String?
        let pdf: PDFDocument
        let picture: NSImage
    }

    var body: some View {
        Group {
            if let kit {
                EmergencyKitPreview(
                    picture: kit.picture, includesCode: kit.code != nil, problem: problem,
                    print: Self.canPrint ? { print(kit) } : nil,
                    save: { EmergencyKitPDF.save(email: kit.email, secretKey: kit.secretKey, recoveryCode: kit.code, presentingWindow: window) },
                    close: close)
            } else if isApproved {
                Theme.detailBackground
            } else {
                AccountApproval(
                    "Emergency Kit", text: "The kit is a page with your email address and Secret Key on it. Show that it’s you to see it.",
                    touchIDReason: "show your Emergency Kit", appState: appState, approved: show, close: close)
            }
        }
        .frame(width: 520, height: kit == nil && !isApproved ? 270 : 600)
        .background(WindowReader { window = $0 })
        .onAppear { if isApproved { show() } }
        .onLock(appState) {
            kit = nil
            // A print dialog on top would keep the page alive behind the lock screen.
            if let window, let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .cancel) }
            close()
        }
        .alert("Secret Key not found", isPresented: Binding(get: { kit == nil && problem != nil }, set: { if !$0 { close() } })) {
            Button("OK", action: close)
        } message: { Text(problem ?? "") }
    }

    private func show() {
        guard appState.phase == .unlocked, let account = appState.account else { return }
        guard let key = KeychainStore.loadSecretKey(accountID: account.id) else { return problem = SecretKeyPage.missing }
        let data = EmergencyKitPDF.render(email: account.email, secretKey: key, recoveryCode: recoveryCode)
        // Drawn as a picture: PDFView would let the Secret Key be selected and dragged.
        guard let pdf = PDFDocument(data: data), let picture = NSImage(data: data) else {
            return problem = "The page couldn’t be made. Try again."
        }
        kit = Kit(email: account.email, secretKey: key, code: recoveryCode, pdf: pdf, picture: picture)
    }

    /// A sandboxed app may only print with this entitlement.
    static let canPrint: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return SecTaskCopyValueForEntitlement(task, "com.apple.security.print" as CFString, nil) as? Bool == true
    }()

    private func print(_ kit: Kit) {
        guard let window, let job = kit.pdf.printOperation(for: .shared, scalingMode: .pageScaleToFit, autoRotate: true) else {
            return problem = "Printing couldn’t start. Save the PDF and print it from Preview instead."
        }
        job.jobTitle = "Emergency Kit"
        job.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }
}

struct EmergencyKitPreview: View {
    let picture: NSImage
    let includesCode: Bool
    let problem: String?
    /// nil in a build that isn't allowed to print.
    let print: (() -> Void)?
    let save: () -> Void
    let close: () -> Void

    var body: some View {
        TransferPage(title: "Emergency Kit", close: close) {
            VStack(spacing: 14) {
                Image(nsImage: picture)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .overlay { Rectangle().strokeBorder(Theme.fieldCardBorder, lineWidth: 1) }
                    .accessibilityLabel("Your Emergency Kit: a page with your email address, Secret Key\(includesCode ? ", recovery code" : "") and a box for your password")
                TransferNote(text: print == nil
                    ? "Save it, print it from Preview, then delete the file. Write your password on the paper and keep it somewhere safe."
                    : "Print it, write your password on the paper and keep it somewhere safe. If you save it as a file, delete the file after printing.")
                if let problem { TransferNote(kind: .error, text: problem) }
            }
            .padding(.horizontal, 22)
            .padding(.top, 4)
            .padding(.bottom, 14)
        } footer: {
            if let print {
                Button("Save as PDF…", action: save).buttonStyle(.transferSecondary)
                Button("Print…", action: print).buttonStyle(.transferPrimary).keyboardShortcut(.defaultAction)
            } else {
                Button("Save as PDF…", action: save).buttonStyle(.transferPrimary).keyboardShortcut(.defaultAction)
            }
        }
    }
}

/// Hands over the window a view is in.
struct WindowReader: NSViewRepresentable {
    let found: (NSWindow?) -> Void

    final class ReaderView: NSView {
        var found: (NSWindow?) -> Void = { _ in }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let window = window
            Task { [found] in found(window) }
        }
    }

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.found = found
        return view
    }
    func updateNSView(_ nsView: ReaderView, context: Context) {}
}
