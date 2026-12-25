import SwiftUI
import PasswardsOrchestration

extension EnvironmentValues {
    /// The words searched for, marked on the item's page.
    @Entry var foundWords: SearchQuery?
}

/// Text with the words searched for marked. Not for anything secret.
struct MarkedText: View {
    let text: AttributedString
    @Environment(\.foundWords) private var words

    init(_ text: AttributedString) { self.text = text }
    init(_ text: String) { self.text = AttributedString(text) }

    var body: some View { Text(marked) }

    private var marked: AttributedString {
        guard let words, !words.terms.isEmpty else { return text }
        var marked = text
        for found in words.matches(in: String(text.characters)) {
            if let range = Range(found, in: text) { marked[range].backgroundColor = Theme.foundText }
        }
        return marked
    }
}
