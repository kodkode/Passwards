import Foundation

/// Adding tags to an item in the editor.
public enum TagEditing {
    /// `tags` plus what was typed; commas separate several. A tag that exists with
    /// other capitals keeps its existing spelling.
    public static func adding(_ typed: String, to tags: [String], known: [String]) -> [String] {
        typed.split(separator: ",").map { TagPath.normalized(String($0)) }.reduce(into: tags) { tags, tag in
            guard !tag.isEmpty, !tags.contains(where: { isSame($0, tag) }) else { return }
            tags.append(known.first { isSame($0, tag) } ?? tag)
        }
    }

    /// Known tags the item doesn't have, those that start with the typed text first.
    public static func suggestions(for typed: String, tags: [String], known: [String], limit: Int = 6) -> [String] {
        let typed = TagPath.normalized(typed)
        let free = known.filter { tag in !tags.contains { isSame($0, tag) } }
        guard !typed.isEmpty else { return Array(free.prefix(limit)) }
        func starts(_ tag: String) -> Bool { tag.range(of: typed, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil }
        let found = free.filter { $0.localizedStandardContains(typed) }
        return Array((found.filter(starts) + found.filter { !starts($0) }).prefix(limit))
    }

    private static func isSame(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }
}
