import CoreGraphics
import Foundation
import ImageIO
import Vision

/// What a site gives to set up one-time passwords: a key to type, an otpauth or steam
/// link, or a QR code holding that link.
public enum OneTimePasswordSetup {
    public enum Problem: LocalizedError, Equatable, Sendable {
        case notAKey
        case tooShort
        case counterBased
        case transferCode
        case notAnImage
        case noQRCode
        case otherQRCode

        public var errorDescription: String? {
            switch self {
            case .notAKey: "This isn’t a setup key. Keys have only the letters A to Z and the digits 2 to 7."
            case .tooShort: "This setup key is incomplete. Copy all of it."
            case .counterBased: "This key makes codes by count instead of time, which isn’t supported."
            case .transferCode: "This code moves accounts between authenticator apps. Use the QR code from the website instead."
            case .notAnImage: "There’s no picture to read. Copy or choose a picture of the QR code."
            case .noQRCode: "No QR code found in the picture. Make sure all four corners are visible."
            case .otherQRCode: "This QR code isn’t for one-time passwords."
            }
        }
    }

    /// Why `input` can't make codes, nil if it can.
    public static func problem(with input: String) -> Problem? {
        let input = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = input.lowercased()
        if lower.hasPrefix("otpauth-migration:") { return .transferCode }
        if lower.hasPrefix("otpauth://hotp") { return .counterBased }
        guard let generator = TOTPGenerator(userInput: input) else { return .notAKey }
        return generator.secret.count < 5 ? .tooShort : nil
    }

    /// The setup link in a picture of a QR code.
    public static func read(imageData: Data) throws(Problem) -> String {
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 4096, // a huge picture would fill the memory
        ] as CFDictionary
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { throw .notAnImage }
        return try read(image)
    }

    static func read(_ image: CGImage) throws(Problem) -> String {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try? VNImageRequestHandler(cgImage: image).perform([request])
        let texts = (request.results ?? []).compactMap(\.payloadStringValue)
        guard !texts.isEmpty else { throw .noQRCode }
        let links = texts.filter { text in ["otpauth", "steam://"].contains { text.lowercased().hasPrefix($0) } }
        guard let link = links.first(where: { problem(with: $0) == nil }) ?? links.first else { throw .otherQRCode }
        if let problem = problem(with: link) { throw problem }
        return link
    }
}
