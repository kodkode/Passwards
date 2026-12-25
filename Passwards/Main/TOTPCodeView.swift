import SwiftUI
import PasswardsCore

/// A live one-time password in two halves, with the seconds left beside it. The
/// setup key itself is never shown.
struct TOTPCodeView: View {
    let secretInput: String
    @Environment(\.interface) private var interface

    var body: some View {
        if let generator = TOTPGenerator(userInput: secretInput) {
            // Whole seconds of the clock, so the code changes when it really does.
            TimelineView(.periodic(from: Date(timeIntervalSince1970: 0), by: 1)) { context in
                HStack(spacing: interface(10)) {
                    code(generator.code(at: context.date))
                    CountdownPill(remaining: generator.secondsRemaining(at: context.date), period: generator.period)
                }
            }
        } else {
            Label("This one-time password isn’t set up correctly. Edit the item and enter its setup key again.",
                  systemImage: "exclamationmark.triangle.fill")
                .font(interface.font(13))
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func code(_ code: String) -> some View {
        let half = code.count.isMultiple(of: 2) ? code.count / 2 : code.count
        return HStack(spacing: interface(6)) {
            Text(code.prefix(half))
            if half < code.count {
                Circle().fill(.secondary).frame(width: 3, height: 3)
                Text(code.dropFirst(half))
            }
        }
        .font(.system(size: interface(17), weight: .medium).monospacedDigit())
        .kerning(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(code.map(String.init).joined(separator: " "))
    }
}

/// A thin ring that empties as the code runs out. It would be a distraction in a
/// window that isn't in use, so only the seconds stay there.
struct CountdownPill: View {
    let remaining: Int
    let period: Int
    @Environment(\.interface) private var interface
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var color: Color { remaining <= 5 ? .orange : Theme.strengthColor(.excellent) }

    var body: some View {
        HStack(spacing: 5) {
            if appearsActive {
                ZStack {
                    Circle().stroke(color.opacity(0.22), lineWidth: 2)
                    Circle()
                        .trim(from: 0, to: Double(remaining) / Double(period))
                        .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(reduceMotion || remaining == period ? nil : .linear(duration: 1), value: remaining)
                }
                .frame(width: interface(12), height: interface(12))
            }
            Text("\(remaining)")
                .font(interface.font(11.5, .medium).monospacedDigit())
                .frame(minWidth: interface(15))
        }
        .padding(.horizontal, interface(7))
        .frame(height: interface(20))
        .background(color.opacity(0.13), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(remaining) seconds left")
    }
}
