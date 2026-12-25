import SwiftUI
import PasswardsCore
import PasswardsOrchestration
import UniformTypeIdentifiers

/// Saves the Emergency Kit: a page to print with the sign-in details, the Secret
/// Key and a blank box to write the account password in by hand.
enum EmergencyKitPDF {
    /// The open save dialog, whose handler holds the Secret Key.
    private static weak var openPanel: NSSavePanel?

    /// Closes an open save dialog on lock, so the kit can't be saved afterwards.
    static func cancelPendingSave() { openPanel?.cancel(nil) }

    static func save(email: String, secretKey: SecretKey, recoveryCode: String? = nil, presentingWindow: NSWindow?) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "Passwards Emergency Kit.pdf"
        panel.title = "Save Emergency Kit"
        openPanel = panel

        let handler: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let kit = render(email: email, secretKey: secretKey, recoveryCode: recoveryCode)
                guard !kit.isEmpty else { throw CocoaError(.fileWriteUnknown) }
                try kit.write(to: url)
            } catch {
                Task { await FloatingAlert.ask(NSAlert(error: error)) }
            }
        }
        if let presentingWindow {
            panel.beginSheetModal(for: presentingWindow, completionHandler: handler)
        } else {
            panel.begin(completionHandler: handler)
        }
    }

    /// One page, A4 or US Letter depending on the region.
    static func render(email: String, secretKey: SecretKey, recoveryCode: String? = nil) -> Data {
        let page = Locale.current.measurementSystem == .us ? CGSize(width: 612, height: 792) : CGSize(width: 595, height: 842)
        let view = EmergencyKitPage(email: email, secretKey: secretKey, recoveryCode: recoveryCode, created: Date())
            .frame(width: page.width, height: page.height)
            .environment(\.colorScheme, .light)
        let data = NSMutableData()
        var mediaBox = CGRect(origin: .zero, size: page)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else { return Data() }
        context.beginPDFPage(nil)
        ImageRenderer(content: view).render { _, draw in draw(context) }
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }
}

/// The printed page. Fixed colors: paper is always light.
struct EmergencyKitPage: View {
    let email: String
    let secretKey: SecretKey
    let recoveryCode: String?
    let created: Date

    private let ink = Color(white: 0.13)
    private let faded = Color(white: 0.38)
    private let line = Color(.sRGB, red: 0.70, green: 0.77, blue: 0.87)
    private let panel = Color(.sRGB, red: 0.92, green: 0.95, blue: 0.99)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "lock.shield.fill").font(.system(size: 26)).foregroundStyle(.white)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Emergency Kit").font(.system(size: 22, weight: .bold))
                    Text("for your Passwards account").font(.system(size: 11))
                }
                Spacer()
                Text("Created \(created.formatted(date: .long, time: .omitted))").font(.system(size: 10))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 44)
            .frame(height: 92)
            .background(Theme.accentDeep)

            Text("Print this page, write your account password on it by hand, and keep it where you keep your passport. With it, you or someone you trust can open your vault again.")
                .font(.system(size: 11.5))
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 44)
                .padding(.vertical, 22)

            VStack(alignment: .leading, spacing: 13) {
                box("Email address", hint: nil) { value(email, monospaced: false) }
                box("Secret Key", hint: "Letters and numbers only. There is never a 0, O, 1, I, L or U in it.") { value(secretKey.formatted, monospaced: true) }
                if let recoveryCode {
                    box("Recovery code", hint: "Opens your account if you forget the password. Treat it like the password itself.") { value(recoveryCode, monospaced: true) }
                }
                box("Account password", hint: "Write it here by hand. Passwards never prints it.", height: 66) { Color.clear }
            }
            .padding(20)
            .background(panel, in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 44)

            Spacer(minLength: 16)

            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 12) {
                    note("To sign in on another device", "Install Passwards, choose to sign in to an existing account, then type your account password. The Secret Key comes from this page: type it, or let Passwards read the code.")
                    note("Keep this page private", "Whoever has this page with the password on it can open everything. Don’t email it, and don’t keep photos of it or put it in a shared folder.")
                }
                VStack(spacing: 6) {
                    QRCodeImage(text: SetupCode(email: email, secretKey: secretKey).text).frame(width: 104, height: 104)
                    Text("Passwards can read the email address and Secret Key from this code.")
                        .font(.system(size: 9))
                        .foregroundStyle(faded)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(width: 130)
                note("If this page is lost", recoveryNote)
            }
            .padding(.horizontal, 44)
            .padding(.bottom, 40)
        }
        .foregroundStyle(ink)
        .background(.white)
    }

    private var recoveryNote: String {
        recoveryCode == nil
            ? "You can make a new one on any device where Passwards is unlocked. Without the Secret Key or a recovery code, nobody can open your vault on a new device."
            : "Anyone who finds the recovery code can use it. Replace the code in Settings on a device where Passwards is unlocked, then print a new page."
    }

    private func value(_ text: String, monospaced: Bool) -> some View {
        Text(text)
            .font(.system(size: 14, weight: .semibold, design: monospaced ? .monospaced : .default))
            .lineLimit(1)
            .minimumScaleFactor(0.5)
    }

    private func box(_ label: String, hint: String?, height: CGFloat = 40, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.system(size: 11, weight: .semibold))
            content()
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .leading)
                .background(.white, in: RoundedRectangle(cornerRadius: 5))
                .overlay { RoundedRectangle(cornerRadius: 5).stroke(line, lineWidth: 1) }
            if let hint { Text(hint).font(.system(size: 9)).foregroundStyle(faded) }
        }
    }

    private func note(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 10, weight: .bold))
            Text(text).font(.system(size: 9.5)).lineSpacing(1.5).foregroundStyle(faded).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}
