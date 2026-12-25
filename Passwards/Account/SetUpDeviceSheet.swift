import CoreImage.CIFilterBuiltins
import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// The sign-in details for another device: a QR code and the same as text, after
/// approval and for one minute. The account password is never part of it.
struct SetUpDeviceSheet: View {
    static let visibleSeconds = 60

    let appState: AppState
    let close: () -> Void
    @State private var code: SetupCode?
    @State private var secondsLeft = 0
    @State private var hasExpired = false
    @State private var isMissing = false

    var body: some View {
        Group {
            if let code {
                SetUpDevicePage(code: code, secondsLeft: secondsLeft, syncs: appState.sync.status != .disabled, close: close)
                    .task(countDown)
            } else {
                AccountApproval(
                    "Set Up Another Device",
                    text: isMissing ? SecretKeyPage.missing
                        : hasExpired ? "The details were hidden after a minute. Show that it’s you to see them again."
                        : "You’ll see a code and your Secret Key for one minute. Have the other device ready, and make sure nobody else can see your screen.",
                    touchIDReason: "show your sign-in details", appState: appState, approved: show, close: close)
            }
        }
        .frame(width: 560, height: code == nil ? 280 : appState.sync.status == .disabled ? 550 : 480)
        .onLock(appState) {
            code = nil
            close()
        }
    }

    private func show() {
        guard appState.phase == .unlocked, let account = appState.account else { return }
        guard let key = KeychainStore.loadSecretKey(accountID: account.id) else { return isMissing = true }
        secondsLeft = Self.visibleSeconds
        code = SetupCode(email: account.email, secretKey: key)
    }

    private func countDown() async {
        // This clock also runs during sleep, and setting the Mac's time back doesn't
        // keep the key on screen longer.
        let end = ContinuousClock.now + .seconds(Self.visibleSeconds)
        while case let left = ContinuousClock.now.duration(to: end) / .seconds(1), left > 0 {
            secondsLeft = Int(left.rounded(.up))
            guard (try? await Task.sleep(for: .milliseconds(250))) != nil else { return }
        }
        hasExpired = true
        code = nil
    }
}

struct SetUpDevicePage: View {
    let code: SetupCode
    let secondsLeft: Int
    let syncs: Bool
    let close: () -> Void

    var body: some View {
        TransferPage(title: "Set Up Another Device", close: close) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 20) {
                    QRCodeImage(text: code.text)
                        .frame(width: 184, height: 184)
                        .padding(12)
                        .background(.white, in: RoundedRectangle(cornerRadius: 10))
                        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.fieldCardBorder, lineWidth: 1) }
                        .accessibilityLabel("QR code with your email address and Secret Key")
                    VStack(alignment: .leading, spacing: 13) {
                        step(1, "Open Passwards on the other device.")
                        step(2, "Choose to sign in to an existing account.")
                        step(3, "On an iPhone, scan this code. On a Mac, type in the details below.")
                        step(4, "Type your account password. It isn’t in the code.")
                    }
                    .padding(.top, 6)
                }
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 8) {
                        Text("Email").foregroundStyle(.secondary)
                        Text(verbatim: code.email)
                    }
                    .font(.system(size: 13))
                    .accessibilityElement(children: .combine)
                    SecretBox(label: "Secret Key", value: code.secretKey.formatted)
                }
                if !syncs {
                    TransferNote(text: "iCloud sync is off on this Mac. The other device can only sign in once your account is in iCloud, or from a backup file.")
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 4)
        } footer: {
            Text("Hidden in \(secondsLeft) s")
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
                .accessibilityLabel("Hidden in \(secondsLeft) seconds")
            Button("Done", action: close).buttonStyle(.transferPrimary).keyboardShortcut(.defaultAction)
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Text("\(number)")
                .font(.system(size: 11, weight: .bold))
                .frame(width: 20, height: 20)
                .background(Color.primary.opacity(0.1), in: Circle())
            Text(text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Sharp at any size: one pixel per square, scaled without smoothing.
struct QRCodeImage: View {
    let text: String

    var body: some View {
        if let image {
            Image(decorative: image, scale: 1).resizable().accessibilityHidden(false)
        }
    }

    private var image: CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        // Large, so that scaling it to fit keeps the edges sharp.
        let large = filter.outputImage?.samplingNearest().transformed(by: .init(scaleX: 16, y: 16))
        return large.flatMap { CIContext().createCGImage($0, from: $0.extent) }
    }
}
