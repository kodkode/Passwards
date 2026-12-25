import PasswardsCore
import SwiftUI

/// The item's tags as removable chips, and a field with suggestions to add more.
struct TagsEditor: View {
    @Binding var tags: [String]
    let known: [String]
    let focus: EditorFocusBinding

    @State private var isAdding = false
    @Environment(\.interface) private var interface
    @Bindable private var extras = EditorExtras.shared

    private var suggestions: [String] { TagEditing.suggestions(for: extras.typedTag, tags: tags, known: known) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ChipFlow(spacing: 7) {
                ForEach(tags, id: \.self) { chip($0) }
                if isAdding { field } else { addButton }
            }
            if isAdding, !suggestions.isEmpty {
                ChipFlow(spacing: 7) {
                    ForEach(suggestions, id: \.self) { tag in
                        Button { add(tag) } label: {
                            Text(tag)
                                .font(interface.font(12))
                                .padding(.horizontal, 9)
                                .frame(height: interface(22))
                                .overlay { Capsule().strokeBorder(Theme.searchFieldBorder, lineWidth: 1) }
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Add tag \(tag)")
                    }
                }
            }
        }
        .onChange(of: focus.wrappedValue) { old, new in
            // Clicking elsewhere confirms what was typed.
            guard old == .tag, new != .tag else { return }
            commit()
            isAdding = false
        }
    }

    private func chip(_ tag: String) -> some View {
        HStack(spacing: 5) {
            TagIcon()
            Text(tag).font(interface.font(13)).lineLimit(1)
            Button { tags.removeAll { $0 == tag } } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                    .frame(width: 16, height: 16).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Remove Tag")
            .accessibilityLabel("Remove tag \(tag)")
        }
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .frame(height: interface(28))
        .background(Color.primary.opacity(0.08), in: Capsule())
    }

    private var addButton: some View {
        Button {
            isAdding = true
            Task {
                try? await Task.sleep(for: .milliseconds(60)) // once the field is there
                focus.wrappedValue = .tag
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "plus").font(interface.font(11, .semibold))
                Text("Add a tag").font(interface.font(13, .medium))
            }
            .foregroundStyle(Theme.link)
            .padding(.horizontal, 11)
            .frame(height: interface(28))
            .background(Theme.accent.opacity(0.13), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var field: some View {
        TextField("Tag", text: $extras.typedTag, prompt: editorPrompt("Name, or parent/child"))
            .textFieldStyle(.plain)
            .font(interface.font(13))
            .focused(focus, equals: .tag)
            .onSubmit {
                if extras.typedTag.isEmpty { focus.wrappedValue = nil } else { commit() }
            }
            .onChange(of: extras.typedTag) { if extras.typedTag.contains(",") { commit() } }
            .onExitCommand {
                extras.typedTag = ""
                focus.wrappedValue = nil
            }
            .padding(.horizontal, 11)
            .frame(width: interface(180), height: interface(28))
            .overlay { Capsule().strokeBorder(Theme.accent, lineWidth: 1.5) }
    }

    private func commit() {
        add(extras.typedTag)
    }

    private func add(_ typed: String) {
        tags = TagEditing.adding(typed, to: tags, known: known)
        extras.typedTag = ""
    }
}

/// Puts views in rows, wrapping where the width ends.
private struct ChipFlow: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = frames(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: proposal.width ?? frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, frames(subviews, width: bounds.width)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        return subviews.map { view in
            var size = view.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            defer {
                x += size.width + spacing
                rowHeight = max(rowHeight, size.height)
            }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
    }
}
