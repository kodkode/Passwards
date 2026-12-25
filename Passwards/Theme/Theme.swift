import SwiftUI
import PasswardsCore

/// 1Password 8 visual language: brand blues, dark surfaces, category colors.
enum Theme {
    // Brand
    static let accent = Color(.sRGB, red: 0x05 / 255, green: 0x72 / 255, blue: 0xEC / 255) // Azure Radiance
    static let accentDeep = Color(.sRGB, red: 0x03 / 255, green: 0x64 / 255, blue: 0xD3 / 255) // Science Blue
    static let shark = Color(.sRGB, red: 0x30 / 255, green: 0x31 / 255, blue: 0x36 / 255)

    /// Lock screen / onboarding backdrop.
    static let heroGradient = LinearGradient(
        colors: [accentDeep, Color(.sRGB, red: 0x02 / 255, green: 0x2C / 255, blue: 0x66 / 255)],
        startPoint: .top, endPoint: .bottom
    )

    // Dark theme surfaces (≈ 1P8)
    static let windowDark = Color(.sRGB, red: 0x1F / 255, green: 0x20 / 255, blue: 0x23 / 255)
    static let cardDark = Color(.sRGB, red: 0x2A / 255, green: 0x2C / 255, blue: 0x30 / 255)

    // MARK: Adaptive surfaces matched to 1P8's panels

    /// `contrast` is used instead while Increase Contrast is on.
    private static func gray(_ darkValue: Int, light lightValue: Int, contrast: (dark: Int, light: Int)? = nil) -> Color {
        func light(_ value: Int) -> NSColor { NSColor(white: CGFloat(value) / 255, alpha: 1).usingColorSpace(.sRGB)! }
        func dark(_ value: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(value) / 255, green: CGFloat(value) / 255, blue: CGFloat(value) / 255, alpha: 1)
        }
        return Color(light: light(lightValue), dark: dark(darkValue),
                     contrastLight: contrast.map { light($0.light) }, contrastDark: contrast.map { dark($0.dark) })
    }

    /// Item list and detail share one surface; the sidebar and top bar share a
    /// slightly lighter one. Dark values are measured from 1P8.
    static let listBackground = gray(0x26, light: 0xFF)
    static let detailBackground = gray(0x26, light: 0xFF)
    static let sidebarBackground = gray(0x2C, light: 0xF3)
    /// A panel floating over the sidebar.
    static let raisedBackground = gray(0x36, light: 0xFF)
    static let sidebarSelection = gray(0x68, light: 0xD6)
    static let sidebarHeader = gray(0xBE, light: 0x60)
    /// Edge between the sidebar tone and the content surface.
    static let contentEdge = gray(0x3D, light: 0xDD, contrast: (0x90, 0x70))
    /// Line between the list and the detail pane.
    static let columnDivider = gray(0x08, light: 0xDD, contrast: (0x90, 0x70))
    static let bannerBorder = gray(0x54, light: 0xC8, contrast: (0xA0, 0x60))
    static let searchField = gray(0x23, light: 0xFF)
    static let searchFieldBorder = gray(0x66, light: 0xB8, contrast: (0xB0, 0x50))
    static let illustrationLine = gray(0x1D, light: 0xE4)
    static let illustrationFill = gray(0x2A, light: 0xF7)
    /// Around what has the keyboard.
    static let focusRing = Color(light: NSColor(srgbRed: 0x4A / 255, green: 0x90 / 255, blue: 0xF0 / 255, alpha: 1),
                                 dark: NSColor(srgbRed: 0x8F / 255, green: 0xB9 / 255, blue: 0xF6 / 255, alpha: 1))
    /// Behind the letters that were searched for.
    static let foundText = Color(.sRGB, red: 1, green: 0.76, blue: 0.1).opacity(0.38)
    static let favorite = Color(.sRGB, red: 0xDE / 255, green: 0x66 / 255, blue: 0)

    /// Field-group card fill + border.
    static let fieldCard = gray(0x2C, light: 0xFF)
    static let fieldCardBorder = gray(0x3D, light: 0xDD, contrast: (0x90, 0x70))

    /// The lavender-blue field labels ("username", "password") of 1P8 dark.
    static let fieldLabel = Color(
        light: NSColor(srgbRed: 0.33, green: 0.35, blue: 0.75, alpha: 1),
        dark: NSColor(srgbRed: 0x8F / 255, green: 0x93 / 255, blue: 0xE8 / 255, alpha: 1),
        contrastLight: NSColor(srgbRed: 0.20, green: 0.21, blue: 0.55, alpha: 1),
        contrastDark: NSColor(srgbRed: 0xC4 / 255, green: 0xC7 / 255, blue: 1, alpha: 1)
    )

    /// Password character coloring, same rule as 1P8: digits blue, symbols red.
    static func coloredPassword(_ password: String, font: Font = .body.monospaced()) -> AttributedString {
        var result = AttributedString()
        for char in password {
            var piece = AttributedString(String(char))
            if char.isNumber {
                piece.foregroundColor = accent
            } else if !char.isLetter {
                piece.foregroundColor = Color(.sRGB, red: 0xE5 / 255, green: 0x3E / 255, blue: 0x3E / 255)
            }
            result += piece
        }
        result.font = font
        return result
    }

    /// Category icon background colors, keyed by `Category.colorToken`.
    static func color(token: String) -> Color {
        switch token {
        case "blue": Color(.sRGB, red: 0.10, green: 0.46, blue: 0.92)
        case "yellow": Color(.sRGB, red: 0.95, green: 0.77, blue: 0.06)
        case "teal": Color(.sRGB, red: 0.00, green: 0.65, blue: 0.65)
        case "green": Color(.sRGB, red: 0.20, green: 0.70, blue: 0.32)
        case "slate": Color(.sRGB, red: 0.42, green: 0.46, blue: 0.55)
        case "gray": Color(.sRGB, red: 0.50, green: 0.52, blue: 0.56)
        case "indigo": Color(.sRGB, red: 0.35, green: 0.34, blue: 0.84)
        case "mint": Color(.sRGB, red: 0.00, green: 0.78, blue: 0.58)
        case "orange": Color(.sRGB, red: 0.95, green: 0.52, blue: 0.11)
        case "purple": Color(.sRGB, red: 0.58, green: 0.35, blue: 0.84)
        case "cyan": Color(.sRGB, red: 0.05, green: 0.65, blue: 0.85)
        case "sky": Color(.sRGB, red: 0.25, green: 0.61, blue: 0.95)
        case "red": Color(.sRGB, red: 0.88, green: 0.25, blue: 0.25)
        case "pink": Color(.sRGB, red: 0.92, green: 0.35, blue: 0.62)
        case "forest": Color(.sRGB, red: 0.13, green: 0.55, blue: 0.27)
        case "navy": Color(.sRGB, red: 0.13, green: 0.25, blue: 0.55)
        case "magenta": Color(.sRGB, red: 0.78, green: 0.22, blue: 0.65)
        case "steel": Color(.sRGB, red: 0.35, green: 0.42, blue: 0.50)
        case "maroon": Color(.sRGB, red: 0.55, green: 0.18, blue: 0.25)
        case "violet": Color(.sRGB, red: 0.48, green: 0.28, blue: 0.78)
        case "terminalGreen": Color(.sRGB, red: 0.12, green: 0.60, blue: 0.40)
        case "aqua": Color(.sRGB, red: 0.10, green: 0.58, blue: 0.72)
        default: accent
        }
    }

    /// Tile colors where 1P8's differ from the shared `colorToken` palette,
    /// which the iPhone app also uses.
    static func tileColor(_ category: PasswardsCore.Category) -> Color {
        switch category {
        case .apiCredential: Color(.sRGB, red: 0.19, green: 0.75, blue: 0.80)
        case .password: Color(.sRGB, red: 0.02, green: 0.33, blue: 0.35)
        case .document: Color(.sRGB, red: 0.30, green: 0.67, blue: 0.96)
        case .server: Color(.sRGB, red: 0.62, green: 0.65, blue: 0.69)
        default: color(token: category.colorToken)
        }
    }

    static func strengthColor(_ score: PasswordStrength.Score) -> Color {
        switch score {
        case .terrible: Color(.sRGB, red: 0.88, green: 0.25, blue: 0.25)
        case .weak: Color(.sRGB, red: 0.95, green: 0.52, blue: 0.11)
        case .fair: Color(.sRGB, red: 0.95, green: 0.77, blue: 0.06)
        case .good: Color(.sRGB, red: 0.45, green: 0.75, blue: 0.25)
        case .excellent: Color(.sRGB, red: 0.20, green: 0.70, blue: 0.32)
        }
    }
}

extension Color {
    /// Adapts to light and dark when drawn, and to Increase Contrast where given.
    nonisolated init(light: NSColor, dark: NSColor, contrastLight: NSColor? = nil, contrastDark: NSColor? = nil) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let strong = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? (isDark ? contrastDark : contrastLight) : nil
            return strong ?? (isDark ? dark : light)
        })
    }
}

/// Vector replica of 1P8's default illustrated avatar: person with brown hair
/// and a pink shirt on a pale lavender tile.
struct DefaultAvatarView: View {
    var size: CGFloat = 34

    var body: some View {
        let s = size
        ZStack {
            RoundedRectangle(cornerRadius: s * 0.24, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(.sRGB, red: 0.92, green: 0.91, blue: 1.00),
                            Color(.sRGB, red: 0.87, green: 0.86, blue: 0.98),
                        ],
                        startPoint: .top, endPoint: .bottom
                    )
                )

            // Hair (rim shows above/around the face)
            Circle()
                .fill(Color(.sRGB, red: 0.38, green: 0.26, blue: 0.18))
                .frame(width: s * 0.48, height: s * 0.48)
                .offset(y: -s * 0.12)

            // Face
            Ellipse()
                .fill(Color(.sRGB, red: 0.95, green: 0.76, blue: 0.59))
                .frame(width: s * 0.34, height: s * 0.38)
                .offset(y: -s * 0.05)

            // Ears
            HStack(spacing: s * 0.31) {
                Circle().fill(Color(.sRGB, red: 0.95, green: 0.76, blue: 0.59))
                    .frame(width: s * 0.09, height: s * 0.09)
                Circle().fill(Color(.sRGB, red: 0.95, green: 0.76, blue: 0.59))
                    .frame(width: s * 0.09, height: s * 0.09)
            }
            .offset(y: -s * 0.05)

            // Neck
            Rectangle()
                .fill(Color(.sRGB, red: 0.91, green: 0.70, blue: 0.53))
                .frame(width: s * 0.12, height: s * 0.12)
                .offset(y: s * 0.18)

            // Shirt / shoulders
            ShoulderShape()
                .fill(Color(.sRGB, red: 0.91, green: 0.49, blue: 0.50))
                .frame(width: s * 0.62, height: s * 0.34)
                .offset(y: s * 0.36)
        }
        .frame(width: s, height: s)
        .clipShape(RoundedRectangle(cornerRadius: s * 0.24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: s * 0.24, style: .continuous)
                .strokeBorder(.white.opacity(0.12), lineWidth: 0.75)
        }
    }

    private nonisolated struct ShoulderShape: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addQuadCurve(
                to: CGPoint(x: rect.maxX, y: rect.maxY),
                control: CGPoint(x: rect.midX, y: rect.minY - rect.height * 0.6)
            )
            path.closeSubpath()
            return path
        }
    }
}

/// The real app icon, for in-app branding (lock screen, onboarding, empty states).
struct AppIconImage: View {
    var size: CGFloat

    var body: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
    }
}

/// The colored rounded-square category icon, styled after 1P8's dimensional
/// tiles: vertical gradient, top edge highlight, soft inner border, and a
/// white glyph with a subtle drop shadow.
struct CategoryIconView: View {
    let category: PasswardsCore.Category
    var size: CGFloat = 32

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: size * 0.235, style: .continuous)
    }

    var body: some View {
        let base = Theme.tileColor(category)
        shape
            .fill(base)
            .overlay {
                // Lighter top → darker bottom, like 1P's tiles.
                shape.fill(
                    LinearGradient(
                        stops: [
                            .init(color: .white.opacity(0.30), location: 0),
                            .init(color: .white.opacity(0.05), location: 0.55),
                            .init(color: .black.opacity(0.12), location: 1),
                        ],
                        startPoint: .top, endPoint: .bottom
                    )
                )
            }
            .overlay {
                // Inner edge highlight.
                shape.strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.45), .white.opacity(0.06)],
                        startPoint: .top, endPoint: .bottom
                    ),
                    lineWidth: max(size / 32, 0.75)
                )
            }
            .frame(width: size, height: size)
            .overlay {
                CategoryGlyph(category: category, size: size)
            }
            .shadow(color: .black.opacity(0.25), radius: size / 28, y: size / 32)
    }
}

/// Category icons for menus, which can show pictures but not views.
enum CategoryTile {
    private static var images: [PasswardsCore.Category: Image] = [:]

    static func image(_ category: PasswardsCore.Category) -> Image {
        if let image = images[category] { return image }
        let renderer = ImageRenderer(content: CategoryIconView(category: category, size: 16).padding(1))
        renderer.scale = 2
        let image = renderer.nsImage.map(Image.init(nsImage:)) ?? Image(systemName: category.symbolName)
        images[category] = image
        return image
    }
}

/// A user-chosen custom item icon: the same 1P-style tile in a chosen color,
/// with an SF Symbol instead of the category glyph.
struct CustomIconView: View {
    let symbol: String
    let colorToken: String
    var size: CGFloat = 32

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: size * 0.235, style: .continuous)
    }

    var body: some View {
        let base = Theme.color(token: colorToken)
        shape
            .fill(base)
            .overlay {
                shape.fill(
                    LinearGradient(
                        stops: [
                            .init(color: .white.opacity(0.30), location: 0),
                            .init(color: .white.opacity(0.05), location: 0.55),
                            .init(color: .black.opacity(0.12), location: 1),
                        ],
                        startPoint: .top, endPoint: .bottom
                    )
                )
            }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.45), .white.opacity(0.06)],
                        startPoint: .top, endPoint: .bottom
                    ),
                    lineWidth: max(size / 32, 0.75)
                )
            }
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.2), radius: size / 40, y: size / 60)
            }
            .shadow(color: .black.opacity(0.25), radius: size / 28, y: size / 32)
    }
}

/// Five-segment password strength bar with label, as in the 1P8 generator.
struct StrengthBar: View {
    let score: PasswordStrength.Score
    var showLabel = true

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 3) {
                ForEach(0..<5) { index in
                    Capsule()
                        .fill(index <= score.rawValue ? Theme.strengthColor(score) : Color.secondary.opacity(0.25))
                        .frame(height: 4)
                }
            }
            if showLabel {
                Text(score.label)
                    .font(.caption)
                    .foregroundStyle(Theme.strengthColor(score))
            }
        }
    }
}
