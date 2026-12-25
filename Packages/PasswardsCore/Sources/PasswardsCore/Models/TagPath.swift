import Foundation

/// Tags nest with slashes: "Work/Clients" is inside "Work".
public enum TagPath {
    /// Trimmed, without empty levels: " Work / Clients/ " is "Work/Clients".
    public static func normalized(_ tag: String) -> String {
        tag.split(separator: "/")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "/")
    }

    /// Whether `tag` is `parent` or nested under it.
    public static func contains(_ parent: String, _ tag: String) -> Bool {
        tag == parent || tag.hasPrefix(parent + "/")
    }

    /// Renames `old` and everything nested under it, without leaving duplicates.
    public static func renaming(_ old: String, to new: String, in tags: [String]) -> [String] {
        guard tags.contains(where: { contains(old, $0) }) else { return tags }
        var seen = Set<String>()
        return tags
            .map { contains(old, $0) ? new + $0.dropFirst(old.count) : $0 }
            .filter { seen.insert($0).inserted }
    }
}
