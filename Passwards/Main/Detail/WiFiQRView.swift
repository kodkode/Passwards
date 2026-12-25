import CoreImage.CIFilterBuiltins
import SwiftUI
import PasswardsCore
import PasswardsOrchestration
import UniformTypeIdentifiers

/// A code that phones scan to join the router's network. It holds the Wi-Fi
/// password, so it stays hidden until asked for,
/// unless the settings say otherwise.
struct WiFiQRView: View {
    let network: WiFiQR
    let store: VaultStore
    /// nil = as the setting says.
    @State private var isToggledOn: Bool?
    @AppStorage(SettingsKeys.alwaysShowWiFiQR) private var alwaysShows = false
    @Environment(\.interface) private var interface

    private var isShown: Bool { isToggledOn ?? alwaysShows }

    var body: some View {
        VStack(alignment: .leading, spacing: interface(10)) {
            Button { isToggledOn = !isShown } label: {
                Label(isShown ? "Hide Wi-Fi QR Code" : "Show Wi-Fi QR Code", systemImage: "qrcode")
                    .font(interface.font(13, .medium))
                    .foregroundStyle(Theme.link)
            }
            .buttonStyle(QuietButtonStyle())
            .padding(.leading, interface(6))
            if isShown, let image = Self.image(network.text) {
                HStack(alignment: .center, spacing: interface(18)) {
                    WiFiQRCode(image: image)
                    VStack(alignment: .leading, spacing: interface(6)) {
                        Text(network.network).font(interface.font(15, .semibold)).lineLimit(2)
                        Text("Point a phone’s camera at the code to join this network. Anyone who scans it can read the password.")
                            .font(interface.font(12.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Menu("Save or Print") {
                            Button("Save Image…", action: save)
                            Button("Print…", action: printCode)
                        }
                        .fixedSize()
                    }
                }
                .padding(.horizontal, interface(14))
            }
        }
        .onLock(store.appState) { isToggledOn = false }
    }

    /// Large enough to print sharply. The highest correction level, because the
    /// middle is covered by a symbol.
    static func image(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "H"
        guard let output = filter.outputImage?.samplingNearest().transformed(by: CGAffineTransform(scaleX: 16, y: 16)), let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: image, size: output.extent.size)
    }

    // MARK: Outside the app

    /// The code with its network name, as a picture.
    private func picture() -> NSImage? {
        guard let image = Self.image(network.text) else { return nil }
        let renderer = ImageRenderer(content: VStack(spacing: 14) {
            WiFiQRCode(image: image, size: 300)
            Text(network.network).font(.system(size: 22, weight: .semibold)).foregroundStyle(.black)
        }.padding(30).background(.white))
        renderer.scale = 2
        return renderer.nsImage
    }

    private func save() {
        NSSavePanel.ask(name: SafeFilename.of("Wi-Fi \(network.network).png"), types: [.png], appState: store.appState) { url in
            guard let data = picture()?.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:])
            else { return }
            do {
                try data.write(to: url, options: .atomic)
                store.showToast("QR code saved")
            } catch {
                store.showToast("Couldn’t save the QR code")
            }
        }
    }

    private func printCode() {
        guard store.appState.phase == .unlocked, let window = NSApp.keyWindow, let picture = picture() else { return }
        let view = NSImageView(frame: NSRect(origin: .zero, size: picture.size))
        view.image = picture
        let info = NSPrintInfo()
        info.isHorizontallyCentered = true
        // In a sheet and not with `run()`, so a lock can take it away with its preview.
        NSPrintOperation(view: view, printInfo: info).runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        store.appState.onNextLock { [weak window, weak view] in
            guard let view else { return } // printed or cancelled long ago
            view.image = nil
            if let window, let panel = window.attachedSheet { window.endSheet(panel, returnCode: .cancel) }
        }
    }
}

/// The code itself, always black on white so cameras can read it.
struct WiFiQRCode: View {
    let image: NSImage
    var size: CGFloat = 170

    var body: some View {
        Image(nsImage: image)
            .interpolation(.none)
            .resizable()
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: "wifi")
                    .font(.system(size: size * 0.09, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(width: size * 0.18, height: size * 0.18)
                    .background(.white, in: RoundedRectangle(cornerRadius: size * 0.04))
            }
            .padding(size * 0.07)
            .background(.white, in: RoundedRectangle(cornerRadius: size * 0.07))
            .overlay { RoundedRectangle(cornerRadius: size * 0.07).strokeBorder(Color(white: 0.8), lineWidth: 1) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Wi-Fi QR code")
    }
}
