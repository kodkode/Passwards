import Foundation

/// A tag as shown in the sidebar. "Work/Clients" is `Clients` nested under `Work`.
public struct TagNode: Identifiable, Equatable, Sendable {
    /// The full tag, e.g. "Work/Clients".
    public let path: String
    public let name: String
    public let depth: Int
    public var children: [TagNode]
    public var id: String { path }

    /// This tag and everything nested in it, top to bottom, leaving out what is
    /// inside a folded tag.
    public func flattened(folded: Set<String> = []) -> [TagNode] {
        [self] + (folded.contains(path) ? [] : children.flatMap { $0.flattened(folded: folded) })
    }
}

public enum TagTree {
    /// Nests tags at their slashes. A parent gets a row even when no item carries
    /// the parent tag itself.
    public static func build(_ tags: some Sequence<String>) -> [TagNode] {
        var paths: Set<String> = []
        for tag in tags where !tag.isEmpty {
            paths.insert(tag)
            paths.formUnion(ancestors(of: tag))
        }
        let byParent = Dictionary(grouping: paths) { ancestors(of: $0).last ?? "" }
        func nodes(under parent: String, depth: Int) -> [TagNode] {
            (byParent[parent] ?? []).sorted(by: precedes).map { path in
                let name = parent.isEmpty ? path : String(path.dropFirst(parent.count + 1))
                return TagNode(path: path, name: name, depth: depth, children: nodes(under: path, depth: depth + 1))
            }
        }
        return nodes(under: "", depth: 0)
    }

    /// The tags `tag` is nested in, outermost first.
    public static func ancestors(of tag: String) -> [String] {
        tag.indices.filter { tag[$0] == "/" }.map { String(tag[..<$0]) }
            .filter { !$0.isEmpty && !$0.hasSuffix("/") }
    }

    /// Alphabetical regardless of case; capitals decide only between equal names.
    public static func precedes(_ a: String, _ b: String) -> Bool {
        switch a.localizedStandardCompare(b) {
        case .orderedAscending: true
        case .orderedDescending: false
        case .orderedSame: a < b
        }
    }
}
