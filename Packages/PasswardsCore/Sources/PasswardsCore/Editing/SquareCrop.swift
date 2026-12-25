import CoreGraphics

/// The square of a picture used as an icon.
public struct SquareCrop: Equatable, Sendable {
    public let image: CGSize
    /// 1 shows the largest square that fits.
    public var zoom: CGFloat = 1 { didSet { zoom = min(max(zoom, 1), Self.maxZoom); keepInside() } }
    /// In pixels, from the picture's top left.
    public private(set) var center: CGPoint

    public static let maxZoom: CGFloat = 6

    public init(image: CGSize) {
        self.image = image
        center = CGPoint(x: image.width / 2, y: image.height / 2)
    }

    public var side: CGFloat { min(image.width, image.height) / zoom }
    public var rect: CGRect { CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side) }

    /// Moves the square to `point`, or as close as the picture's edges allow.
    public mutating func move(to point: CGPoint) {
        center = point
        keepInside()
    }

    private mutating func keepInside() {
        center.x = min(max(center.x, side / 2), image.width - side / 2)
        center.y = min(max(center.y, side / 2), image.height - side / 2)
    }
}
