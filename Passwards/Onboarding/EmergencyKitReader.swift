import AppKit
import PasswardsCore
import PasswardsOrchestration
import PDFKit
import UniformTypeIdentifiers
import Vision

/// Finds the Secret Key in an Emergency Kit: the saved PDF, a photo or scan of the
/// page, or a picture of a setup code. All of it happens on this Mac.
enum EmergencyKitReader {
    static func chooseFile() async -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf, .image]
        panel.message = "Choose your Emergency Kit: the PDF, or a photo or scan of it."
        return await TransferWindow.pick(panel)
    }

    static func secretKey(in file: URL) async -> SecretKey? {
        await Task.detached(priority: .userInitiated) { read(file) }.value
    }

    nonisolated private static func read(_ file: URL) -> SecretKey? {
        guard let document = PDFDocument(url: file) else { return image(file).flatMap(read) }
        if let key = document.string.flatMap(SecretKey.init(foundIn:)) { return key }
        // A scan: the pages are pictures.
        for index in 0..<min(document.pageCount, 3) {
            guard let page = document.page(at: index) else { continue }
            let size = page.bounds(for: .mediaBox).size
            let picture = page.thumbnail(of: CGSize(width: size.width * 3, height: size.height * 3), for: .mediaBox)
            if let key = picture.cgImage(forProposedRect: nil, context: nil, hints: nil).flatMap(read) { return key }
        }
        return nil
    }

    /// Upright, and small enough for a photo from a phone.
    nonisolated private static func image(_ file: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 4000,
        ] as CFDictionary)
    }

    nonisolated private static func read(_ image: CGImage) -> SecretKey? {
        let text = VNRecognizeTextRequest()
        text.usesLanguageCorrection = false
        let codes = VNDetectBarcodesRequest()
        codes.symbologies = [.qr]
        try? VNImageRequestHandler(cgImage: image).perform([codes, text])
        let found = (codes.results ?? []).compactMap(\.payloadStringValue)
            + (text.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return SecretKey(foundIn: found.joined(separator: "\n"))
    }
}
