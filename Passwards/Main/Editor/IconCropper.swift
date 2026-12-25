import ImageIO
import PasswardsCore
import SwiftUI
import UniformTypeIdentifiers

/// A picture chosen as an icon, scaled down so a large photo is quick to handle.
nonisolated struct PickedPicture: Identifiable, Sendable {
    let id = UUID()
    let image: CGImage

    init?(file: URL) {
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1536,
        ] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        self.init(image: image)
    }

    init(image: CGImage) { self.image = image }

    func png(cropped crop: SquareCrop) -> Data? {
        guard let square = image.cropping(to: crop.rect.integral) else { return nil }
        let side = min(square.width, 512) // the header draws it again with every change
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(square, in: CGRect(x: 0, y: 0, width: side, height: side))
        return context.makeImage().flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
    }
}

/// Picks the square of a picture that becomes the icon: drag to move, slider to zoom.
struct IconCropper: View {
    let picture: PickedPicture
    let use: (Data) -> Void

    @State private var crop: SquareCrop
    @State private var dragStart: CGPoint?
    @Environment(\.dismiss) private var dismiss

    private static let side: CGFloat = 260

    init(picture: PickedPicture, use: @escaping (Data) -> Void) {
        self.picture = picture
        self.use = use
        _crop = State(initialValue: SquareCrop(image: CGSize(width: picture.image.width, height: picture.image.height)))
    }

    var body: some View {
        VStack(spacing: 16) {
            Text("Position the Icon").font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
            square
            HStack(spacing: 10) {
                Image(systemName: "photo").font(.system(size: 11)).foregroundStyle(.secondary).accessibilityHidden(true)
                Slider(value: $crop.zoom, in: 1...SquareCrop.maxZoom).tint(Theme.accent).accessibilityLabel("Zoom")
                Image(systemName: "photo").font(.system(size: 16)).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .frame(width: Self.side)
            HStack {
                Button("Cancel") { dismiss() }.buttonStyle(.transferSecondary).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Use Picture") {
                    if let data = picture.png(cropped: crop) { use(data) }
                    dismiss()
                }
                .buttonStyle(.transferPrimary)
                .keyboardShortcut(.defaultAction)
            }
            .frame(width: Self.side)
        }
        .padding(22)
        .background(Theme.detailBackground)
    }

    private var square: some View {
        let scale = Self.side / crop.side
        return Image(decorative: picture.image, scale: 1)
            .resizable()
            .frame(width: crop.image.width * scale, height: crop.image.height * scale)
            .offset(x: -crop.rect.minX * scale, y: -crop.rect.minY * scale)
            .frame(width: Self.side, height: Self.side, alignment: .topLeading)
            .background(Color.primary.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: Self.side * 0.235, style: .continuous))
            .contentShape(Rectangle())
            .gesture(
                DragGesture()
                    .onChanged { drag in
                        let start = dragStart ?? crop.center
                        dragStart = start
                        crop.move(to: CGPoint(x: start.x - drag.translation.width / scale, y: start.y - drag.translation.height / scale))
                    }
                    .onEnded { _ in dragStart = nil }
            )
            .pointerStyle(.grabIdle)
            .focusable()
            .onMoveCommand(perform: move)
            .accessibilityElement()
            .accessibilityLabel("Picture")
            .accessibilityHint("Shows the part used as the icon")
            .accessibilityAction(named: "Move Left") { move(.left) }
            .accessibilityAction(named: "Move Right") { move(.right) }
            .accessibilityAction(named: "Move Up") { move(.up) }
            .accessibilityAction(named: "Move Down") { move(.down) }
    }

    /// Like dragging the picture that way.
    private func move(_ direction: MoveCommandDirection) {
        let step = crop.side / 20
        var center = crop.center
        switch direction {
        case .left: center.x += step
        case .right: center.x -= step
        case .up: center.y += step
        case .down: center.y -= step
        @unknown default: return
        }
        crop.move(to: center)
    }
}
