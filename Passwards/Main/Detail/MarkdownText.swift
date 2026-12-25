import SwiftUI
import PasswardsCore
import PasswardsOrchestration

/// An item's notes, with their Markdown shown unless that is turned off in Settings.
struct NotesText: View {
    let text: String
    @AppStorage(SettingsKeys.formatsNotes) private var isFormatted = true
    @Environment(\.interface) private var interface

    init(_ text: String) { self.text = text }

    var body: some View {
        if isFormatted {
            MarkdownText(text)
        } else {
            MarkedText(text)
                .font(interface.font(14))
                .lineSpacing(interface(2))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A note with its Markdown shown. Can be selected and copied.
struct MarkdownText: View {
    let blocks: [MarkdownNote.Block]
    @Environment(\.interface) private var interface

    init(_ text: String) { blocks = MarkdownNote(text).blocks }
    private init(blocks: [MarkdownNote.Block]) { self.blocks = blocks }

    var body: some View {
        VStack(alignment: .leading, spacing: interface(9)) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                view(block, isFirst: index == 0)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func view(_ block: MarkdownNote.Block, isFirst: Bool) -> some View {
        switch block {
        case .heading(let level, let spans):
            text(spans, size: [20, 17, 15][min(max(level, 1), 3) - 1], weight: .bold)
                .padding(.top, isFirst ? 0 : interface(5))
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let spans):
            text(spans).lineSpacing(interface(2))
        case .list(let items):
            VStack(alignment: .leading, spacing: interface(4)) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: interface(7)) {
                        Text(item.number.map { "\($0)." } ?? (item.level.isMultiple(of: 2) ? "•" : "◦"))
                            .font(interface.font(14).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(minWidth: interface(14), alignment: .trailing)
                        text(item.spans)
                    }
                    .padding(.leading, interface(20) * CGFloat(min(item.level, 8)))
                }
            }
        case .quote(let blocks):
            AnyView(MarkdownText(blocks: blocks))
                .foregroundStyle(.secondary)
                .padding(.leading, interface(13))
                .overlay(alignment: .leading) { Capsule().fill(Theme.bannerBorder).frame(width: 3) }
        case .code(let code):
            MarkedText(code)
                .font(.system(size: interface(12.5), design: .monospaced))
                .fixedSize(horizontal: false, vertical: true)
                .padding(interface(10))
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
        case .divider:
            Theme.fieldCardBorder.frame(height: 1).padding(.vertical, interface(3))
        }
    }

    private func text(_ spans: [MarkdownNote.Span], size: CGFloat = 14, weight: Font.Weight = .regular) -> some View {
        var result = AttributedString()
        for span in spans {
            var piece = AttributedString(span.text)
            let isCode = span.style.contains(.code)
            var font = Font.system(size: interface(isCode ? size - 1 : size), weight: span.style.contains(.bold) ? .bold : weight,
                                   design: isCode ? .monospaced : .default)
            if span.style.contains(.italic) { font = font.italic() }
            piece.font = font
            if isCode { piece.backgroundColor = Color.primary.opacity(0.09) }
            if span.style.contains(.strikethrough) {
                piece.strikethroughStyle = .single
                piece.foregroundColor = .secondary
            }
            if let link = span.link {
                piece.link = link
                piece.foregroundColor = Theme.link
                piece.underlineStyle = .single
            }
            result += piece
        }
        return MarkedText(result).fixedSize(horizontal: false, vertical: true)
    }
}
