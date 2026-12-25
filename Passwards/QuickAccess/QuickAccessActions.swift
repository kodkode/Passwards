import PasswardsCore
import SwiftUI

/// Everything that can be done with one item: copying first, then opening.
struct QuickAccessActions: View {
    let model: QuickAccessModel
    @Environment(\.interface) private var interface

    var body: some View {
        let actions = model.actions
        VStack(spacing: 0) {
            header
            Theme.contentEdge.frame(height: 1)
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                            if action.opens, index > 0, !actions[index - 1].opens {
                                Theme.contentEdge.frame(height: 1).padding(.vertical, 6).padding(.horizontal, 9)
                            }
                            row(action, isSelected: index == model.actionSelection).id(index)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .frame(height: min(interface(31) * CGFloat(actions.count) + 25, interface(330)))
                .onChange(of: model.actionSelection) { _, index in scroll.scrollTo(index) }
            }
            .padding(.horizontal, 10)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Item actions")
    }

    private var header: some View {
        HStack(spacing: 11) {
            if let id = model.item?.id, let summary = model.store?.summary(id) {
                ItemIconView(summary: summary, size: interface(34)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(summary.overview.title.isEmpty ? "Untitled" : summary.overview.title)
                        .font(interface.font(15, .semibold)).lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                    if !summary.overview.subtitle.isEmpty {
                        Text(summary.overview.subtitle).font(interface.font(12.5)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 0)
            QuickAccessCloseButton(label: "Back to Results", action: model.back)
        }
        .padding(.horizontal, 19)
        .padding(.bottom, 10)
    }

    private func row(_ action: QuickAccessModel.Action, isSelected: Bool) -> some View {
        Button { model.perform(action.kind) } label: {
            HStack {
                Text(action.title).font(interface.font(13.5)).lineLimit(1)
                Spacer(minLength: 12)
                Text(action.shortcut)
                    .font(interface.font(12.5))
                    .foregroundStyle(isSelected ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.secondary))
            }
            .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .padding(.horizontal, 9)
            .frame(height: interface(31))
            .background(isSelected ? Theme.accent : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(HoverRowStyle(isOn: !isSelected))
        .accessibilityLabel(action.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A value in letters big enough to type from, numbered.
struct QuickAccessLargeType: View {
    let label: String
    let value: String
    let back: () -> Void
    @Environment(\.interface) private var interface

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(label).font(interface.font(13, .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                QuickAccessCloseButton(label: "Back to Actions", action: back)
            }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: interface(34)), spacing: 4)], spacing: 8) {
                    ForEach(Array(value.enumerated()), id: \.offset) { index, character in
                        VStack(spacing: 1) {
                            Text(character == " " ? "␣" : String(character))
                                .font(.system(size: interface(27), weight: .semibold, design: .monospaced))
                                .foregroundStyle(color(character))
                            Text("\(index + 1)").font(interface.font(9.5)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .frame(height: min(interface(54) * ceil(CGFloat(value.count) / 13), interface(280)))
            .accessibilityElement()
            .accessibilityLabel(value.map(String.init).joined(separator: " "))
        }
        .padding(.horizontal, 19)
        .padding(.bottom, 14)
    }

    private func color(_ character: Character) -> Color {
        character.isNumber ? Theme.accent : character.isLetter ? .primary : Theme.color(token: "red")
    }
}

private struct QuickAccessCloseButton: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}
