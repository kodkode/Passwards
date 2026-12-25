import SwiftUI

/// Small full-color glyphs for the sidebar and list header, drawn for this app
/// in the style of 1P8's. All are laid out in a 16×16 box.
private let steel = Color(.sRGB, red: 0.68, green: 0.73, blue: 0.77)
private let steelDark = Color(.sRGB, red: 0.38, green: 0.45, blue: 0.51)

struct AllItemsIcon: View {
    var body: some View {
        Canvas { context, _ in
            context.fill(Path(roundedRect: CGRect(x: 0, y: 0.5, width: 16, height: 15), cornerRadius: 3), with: .color(steel))
            context.fill(Path(roundedRect: CGRect(x: 2, y: 3, width: 12, height: 1.6), cornerRadius: 0.8), with: .color(steelDark))
            context.fill(Path { path in
                path.move(to: CGPoint(x: 1.6, y: 6.4))
                path.addLine(to: CGPoint(x: 14.4, y: 6.4))
                path.addLine(to: CGPoint(x: 14.4, y: 8.2))
                path.addLine(to: CGPoint(x: 11, y: 8.2))
                path.addLine(to: CGPoint(x: 9.8, y: 10.4))
                path.addLine(to: CGPoint(x: 6.2, y: 10.4))
                path.addLine(to: CGPoint(x: 5, y: 8.2))
                path.addLine(to: CGPoint(x: 1.6, y: 8.2))
                path.closeSubpath()
            }, with: .color(steelDark))
        }
        .frame(width: 16, height: 16)
    }
}

struct WatchtowerIcon: View {
    var body: some View {
        Canvas { context, _ in
            context.fill(Path { path in
                // Battlements.
                for x in [2.0, 6.7, 11.4] { path.addRect(CGRect(x: x, y: 0, width: 2.6, height: 2.6)) }
                path.addRect(CGRect(x: 2, y: 2.3, width: 12, height: 3.4))
                // Tapered body.
                path.move(to: CGPoint(x: 4, y: 5.6))
                path.addLine(to: CGPoint(x: 12, y: 5.6))
                path.addLine(to: CGPoint(x: 14, y: 16))
                path.addLine(to: CGPoint(x: 2, y: 16))
                path.closeSubpath()
            }, with: .color(Color(.sRGB, red: 0.56, green: 0.62, blue: 0.69)))
            context.fill(Path { path in
                path.addArc(center: CGPoint(x: 8, y: 11.6), radius: 1.9, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
                path.addLine(to: CGPoint(x: 9.9, y: 16))
                path.addLine(to: CGPoint(x: 6.1, y: 16))
                path.closeSubpath()
            }, with: .color(Color(.sRGB, red: 0.13, green: 0.17, blue: 0.22)))
        }
        .frame(width: 16, height: 16)
    }
}

struct RecentlyDeletedIcon: View {
    var body: some View {
        ZStack {
            Path { path in
                path.addArc(center: CGPoint(x: 8.2, y: 8.2), radius: 6.6, startAngle: .degrees(-140), endAngle: .degrees(165), clockwise: false)
                path.move(to: CGPoint(x: 1.6, y: 0.9))
                path.addLine(to: CGPoint(x: 1.6, y: 4.9))
                path.addLine(to: CGPoint(x: 5.6, y: 4.9))
            }
            .stroke(Color(.sRGB, red: 0.64, green: 0.64, blue: 0.64), style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
            Capsule()
                .fill(Color(.sRGB, red: 0.86, green: 0.28, blue: 0.18))
                .frame(width: 7, height: 2.2)
        }
        .frame(width: 16, height: 16)
    }
}

struct TagIcon: View {
    var body: some View {
        UnevenRoundedRectangle(topLeadingRadius: 3.5, bottomLeadingRadius: 7, bottomTrailingRadius: 7, topTrailingRadius: 7)
            .fill(Color(.sRGB, red: 0.27, green: 0.66, blue: 0.43))
            .overlay(alignment: .topLeading) {
                Circle().fill(.black.opacity(0.6)).frame(width: 3, height: 3).offset(x: 3, y: 3)
            }
            .frame(width: 14, height: 14)
            .frame(width: 16, height: 16)
    }
}

struct VaultBadge: View {
    let symbolName: String
    let color: Color
    var size: CGFloat = 16

    var body: some View {
        Circle()
            .fill(color.gradient)
            .overlay {
                Image(systemName: symbolName)
                    .font(.system(size: size * 0.47, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: size, height: size)
    }
}

/// Four blue tiles, alternating round and square.
struct CategoriesIcon: View {
    var body: some View {
        Canvas { context, _ in
            let blue = GraphicsContext.Shading.color(Color(.sRGB, red: 0x67 / 255, green: 0xCB / 255, blue: 1))
            for (x, y, radius) in [(0.0, 0.0, 1.6), (7.8, 0.0, 3.1), (0.0, 7.8, 3.1), (7.8, 7.8, 1.6)] {
                context.fill(Path(roundedRect: CGRect(x: x, y: y, width: 6.2, height: 6.2), cornerRadius: radius), with: blue)
            }
        }
        .frame(width: 14, height: 14)
    }
}

/// Magnifier with list lines beside it.
struct FindInListIcon: View {
    var body: some View {
        Path { path in
            path.addEllipse(in: CGRect(x: 6, y: 1.2, width: 9, height: 9))
            path.move(to: CGPoint(x: 13.8, y: 9)); path.addLine(to: CGPoint(x: 17, y: 12.4))
            path.move(to: CGPoint(x: 0.8, y: 2)); path.addLine(to: CGPoint(x: 4.2, y: 2))
            path.move(to: CGPoint(x: 0.8, y: 6)); path.addLine(to: CGPoint(x: 3.2, y: 6))
            path.move(to: CGPoint(x: 0.8, y: 10)); path.addLine(to: CGPoint(x: 4.6, y: 10))
        }
        .stroke(style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        .frame(width: 18, height: 14)
    }
}

/// Down arrow beside three shortening lines.
struct SortIcon: View {
    var body: some View {
        Path { path in
            path.move(to: CGPoint(x: 3.5, y: 1))
            path.addLine(to: CGPoint(x: 3.5, y: 12.5))
            path.move(to: CGPoint(x: 0.8, y: 9.8))
            path.addLine(to: CGPoint(x: 3.5, y: 12.5))
            path.addLine(to: CGPoint(x: 6.2, y: 9.8))
            path.move(to: CGPoint(x: 8.6, y: 1.8)); path.addLine(to: CGPoint(x: 15.6, y: 1.8))
            path.move(to: CGPoint(x: 8.6, y: 5.8)); path.addLine(to: CGPoint(x: 13.6, y: 5.8))
            path.move(to: CGPoint(x: 8.6, y: 9.8)); path.addLine(to: CGPoint(x: 11.6, y: 9.8))
        }
        .stroke(style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        .frame(width: 16, height: 14)
    }
}

/// The faint artwork in the empty detail pane: a vault door with a key, a
/// padlock and a card tucked behind it. Original line art, tinted to barely
/// lift off the pane like 1P8's.
struct VaultIllustration: View {
    var body: some View {
        Canvas { context, _ in
            let line = GraphicsContext.Shading.color(Theme.illustrationLine)
            let fill = GraphicsContext.Shading.color(Theme.illustrationFill)
            let center = CGPoint(x: 160, y: 205)

            func draw(_ path: Path, width: CGFloat = 4, in context: GraphicsContext) {
                context.fill(path, with: fill)
                context.stroke(path, with: line, style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
            }
            func circle(_ radius: CGFloat, at point: CGPoint) -> Path {
                Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
            }
            func turned(_ degrees: Double, about point: CGPoint) -> GraphicsContext {
                var copy = context
                copy.translateBy(x: point.x, y: point.y)
                copy.rotate(by: .degrees(degrees))
                return copy
            }

            // Sparks.
            for (angle, inner, outer) in [(-124.0, 172.0, 190.0), (-108, 180, 202), (-90, 186, 210), (-72, 180, 202), (-56, 172, 190)] {
                let a = angle * .pi / 180
                context.stroke(Path { path in
                    path.move(to: CGPoint(x: center.x + cos(a) * inner, y: center.y + sin(a) * inner))
                    path.addLine(to: CGPoint(x: center.x + cos(a) * outer, y: center.y + sin(a) * outer))
                }, with: line, style: StrokeStyle(lineWidth: 3, lineCap: .round))
            }

            // Padlock, top.
            let lock = turned(-6, about: CGPoint(x: 160, y: 72))
            lock.stroke(Path { path in
                path.move(to: CGPoint(x: -20, y: -10))
                path.addLine(to: CGPoint(x: -20, y: -24))
                path.addArc(center: CGPoint(x: 0, y: -24), radius: 20, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
                path.addLine(to: CGPoint(x: 20, y: -10))
            }, with: line, style: StrokeStyle(lineWidth: 8, lineCap: .round))
            draw(Path(roundedRect: CGRect(x: -36, y: -12, width: 72, height: 60), cornerRadius: 9), in: lock)

            // Key, left.
            let key = turned(42, about: CGPoint(x: 36, y: 92))
            draw(Path(roundedRect: CGRect(x: 0, y: -6, width: 80, height: 12), cornerRadius: 3), in: key)
            draw(circle(23, at: CGPoint(x: -10, y: 0)), in: key)
            key.stroke(circle(8, at: CGPoint(x: -15, y: 0)), with: line, lineWidth: 4)

            // Payment card, right.
            let card = turned(-24, about: CGPoint(x: 258, y: 126))
            draw(Path(roundedRect: CGRect(x: -46, y: -30, width: 92, height: 62), cornerRadius: 7), in: card)
            card.fill(Path(CGRect(x: -46, y: -17, width: 92, height: 13)), with: line)

            // Door.
            draw(circle(120, at: center), width: 5, in: context)
            context.stroke(circle(106, at: center), with: line, lineWidth: 2.5)
            for step in 0..<12 {
                let a = Double(step) * .pi / 6 + .pi / 12
                context.fill(circle(2.6, at: CGPoint(x: center.x + cos(a) * 113, y: center.y + sin(a) * 113)), with: line)
            }

            // Five-spoke wheel.
            for step in 0..<5 {
                let a = Double(step) * 2 * .pi / 5 - .pi / 2
                let tip = CGPoint(x: center.x + cos(a) * 80, y: center.y + sin(a) * 80)
                context.stroke(Path { path in path.move(to: center); path.addLine(to: tip) },
                               with: line, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                draw(circle(9, at: tip), in: context)
            }
            context.stroke(circle(54, at: center), with: line, lineWidth: 8)
            draw(circle(27, at: center), width: 5, in: context)
            context.fill(circle(7, at: CGPoint(x: center.x, y: center.y - 5)), with: line)
            context.fill(Path(roundedRect: CGRect(x: center.x - 3.5, y: center.y - 3, width: 7, height: 17), cornerRadius: 2), with: line)
        }
        .frame(width: 320, height: 330)
        .accessibilityHidden(true)
    }
}
