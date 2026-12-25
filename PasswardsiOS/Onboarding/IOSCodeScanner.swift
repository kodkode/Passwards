import AVFoundation
import PasswardsCore
import PasswardsOrchestration
import SwiftUI
import UIKit
import VisionKit

/// Full-screen camera that reads the setup code a Mac shows under "Set Up Another
/// Device". It closes itself with the first setup code it sees. The code holds the
/// Secret Key, so nothing from the camera is logged, kept or shown.
struct IOSCodeScanner: View {
    let onFound: (SetupCode) -> Void

    /// False without a camera, and in the simulator.
    static var isSupported: Bool { DataScannerViewController.isSupported }

    private enum Problem { case noAccess, otherCode, cameraFailed }
    @State private var isAllowed = false
    @State private var problem: Problem?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()
            if isAllowed, problem != .cameraFailed {
                CodeCamera(onText: read) { problem = .cameraFailed }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea()
                    .accessibilityLabel("Camera")
            }
            IOSScannerCard(title: title, message: message) {
                if problem == .noAccess {
                    Button { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } } label: {
                        Text("Open Settings").font(Theme.text(16, .bold)).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PrimaryPill())
                }
                Button("Cancel") { dismiss() }
                    .font(Theme.text(16, .medium)).foregroundStyle(Theme.accent)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .padding(16)
        }
        .task {
            isAllowed = await AVCaptureDevice.requestAccess(for: .video)
            if !isAllowed { problem = .noAccess }
        }
    }

    private var title: String {
        switch problem {
        case nil: "Scan the code on your Mac"
        case .noAccess: "Passwards can’t use the camera"
        case .otherCode: "That’s a different code"
        case .cameraFailed: "The camera isn’t available"
        }
    }

    private var message: String {
        switch problem {
        case nil, .otherCode: "In Passwards on your Mac, click your account name, choose Set Up Another Device, and point your iPhone at the code."
        case .noAccess: "Turn on the camera for Passwards in Settings, or type the Secret Key instead."
        case .cameraFailed: "Another app may be using it. Try again later, or type the Secret Key instead."
        }
    }

    private func read(_ text: String) {
        if let code = SetupCode(text: text) {
            onFound(code)
            dismiss()
        } else if problem == nil {
            problem = .otherCode
            AccessibilityNotification.Announcement(title).post()
        }
    }
}

/// The card over the camera.
struct IOSScannerCard<Actions: View>: View {
    let title: String
    let message: String
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: 10) {
            GlossyIcon(symbol: "qrcode.viewfinder", color: Theme.accent, size: 48).accessibilityHidden(true)
            Text(title).font(Theme.title(20, .semibold)).foregroundStyle(Theme.primaryLabel)
                .accessibilityAddTraits(.isHeader)
            Text(message).font(Theme.text(14.5)).foregroundStyle(Theme.label)
                .fixedSize(horizontal: false, vertical: true)
            actions
        }
        .multilineTextAlignment(.center)
        .padding(20)
        .frame(maxWidth: 460)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.rCard, style: .continuous))
    }
}

private struct CodeCamera: UIViewControllerRepresentable {
    let onText: (String) -> Void
    let onFailure: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onText: onText, onFailure: onFailure) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let camera = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced,
            isGuidanceEnabled: false, isHighlightingEnabled: true)
        camera.delegate = context.coordinator
        // Once it's on screen.
        Task { do { try camera.startScanning() } catch { onFailure() } }
        return camera
    }

    func updateUIViewController(_ camera: DataScannerViewController, context: Context) {
        context.coordinator.onText = onText
    }

    static func dismantleUIViewController(_ camera: DataScannerViewController, coordinator: Coordinator) {
        coordinator.isDone = true
        camera.stopScanning()
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var onText: (String) -> Void
        let onFailure: () -> Void
        var isDone = false

        init(onText: @escaping (String) -> Void, onFailure: @escaping () -> Void) {
            self.onText = onText
            self.onFailure = onFailure
        }

        func dataScanner(_ camera: DataScannerViewController, didAdd added: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let code) in added {
                guard !isDone, let text = code.payloadStringValue else { continue }
                isDone = SetupCode(text: text) != nil // the first one counts
                onText(text)
            }
        }

        func dataScanner(_ camera: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            onFailure()
        }
    }
}
