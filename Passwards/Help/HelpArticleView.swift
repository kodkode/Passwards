import SwiftUI
import PasswardsOrchestration

struct HelpArticleView: View {
    let article: HelpLibrary.Article

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(article.title)
                .font(.system(size: 27, weight: .bold))
                .padding(.bottom, 10)
                .accessibilityAddTraits(.isHeader)
            ForEach(article.items) { item in
                HelpBlockView(block: item.block)
                    .padding(.leading, item.isIndented ? 27 : 0)
                    .padding(.top, spaceAbove(item))
                    .id(item.id)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func spaceAbove(_ item: HelpLibrary.Item) -> CGFloat {
        switch item.block {
        case .heading(let level, _): level == 2 ? 28 : 20
        case .bullet, .numbered: item.id > 0 && isListRow(article.items[item.id - 1]) ? 7 : 11
        default: 13
        }
    }

    private func isListRow(_ item: HelpLibrary.Item) -> Bool {
        switch item.block {
        case .bullet, .numbered: true
        default: false
        }
    }
}

private struct HelpBlockView: View {
    let block: HelpLibrary.Block

    var body: some View {
        switch block {
        case .heading(let level, let text):
            Text(Self.styled(text, codeSize: level == 2 ? 17 : 14, codeWeight: .bold))
                .font(.system(size: level == 2 ? 18 : 15, weight: .bold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let text):
            prose(text)
        case .bullet(let text):
            listRow(Text(verbatim: "•"), text)
        case .numbered(let number, let text):
            listRow(Text(verbatim: "\(number).").monospacedDigit(), text)
        case .code(let text):
            CodeBox(code: text)
        case .callout(let text):
            HStack(alignment: .firstTextBaseline, spacing: 11) {
                Image(systemName: "info.circle.fill").foregroundStyle(Theme.accent).accessibilityHidden(true)
                prose(text)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        case .divider:
            Theme.contentEdge.frame(height: 1).padding(.vertical, 8)
        case .table(let headers, let rows):
            table(headers, rows)
        }
    }

    private func prose(_ text: AttributedString) -> some View {
        Text(Self.styled(text))
            .font(.system(size: 14))
            .lineSpacing(4)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func listRow(_ marker: Text, _ text: AttributedString) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            marker.font(.system(size: 14)).foregroundStyle(.secondary).frame(width: 18, alignment: .trailing)
            prose(text)
        }
    }

    private func table(_ headers: [AttributedString], _ rows: [[AttributedString]]) -> some View {
        Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                ForEach(headers.indices, id: \.self) { cell(headers[$0], isHeader: true) }
            }
            ForEach(rows.indices, id: \.self) { row in
                Theme.fieldCardBorder.frame(height: 1)
                GridRow {
                    ForEach(rows[row].indices, id: \.self) { cell(rows[row][$0], isHeader: false) }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .transferCard()
    }

    private func cell(_ text: AttributedString, isHeader: Bool) -> some View {
        Text(Self.styled(text))
            .font(.system(size: 13, weight: isHeader ? .semibold : .regular))
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 13)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background { Rectangle().fill(Color.primary.opacity(isHeader ? 0.05 : 0)) }
    }

    /// Gives `code` its own font and tint.
    private static func styled(_ text: AttributedString, codeSize: CGFloat = 12.5, codeWeight: Font.Weight = .regular) -> AttributedString {
        var text = text
        for run in text.runs where run.inlinePresentationIntent?.contains(.code) == true {
            text[run.range].font = .system(size: codeSize, weight: codeWeight, design: .monospaced)
            text[run.range].backgroundColor = Color.primary.opacity(0.08)
        }
        return text
    }
}
