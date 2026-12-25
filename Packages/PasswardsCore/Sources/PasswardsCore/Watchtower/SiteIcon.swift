import Foundation

/// Finds a website's icon. Fetching and decoding stay in the apps.
public enum SiteIcon {
    /// Refuses hosts that would turn an icon fetch into a probe of the local
    /// network or a cloud metadata endpoint (e.g. an imported item whose URL is
    /// `http://169.254.169.254/` or `http://192.168.1.1/`). Blocks loopback/
    /// private/link-local/reserved IPv4 literals, any IPv6 literal, and
    /// localhost/.local names. (Literal check only: it does not resolve DNS, so a
    /// name pointing at a private IP isn't covered.)
    public static func isPublicHost(_ host: String) -> Bool {
        let host = host.hasSuffix(".") ? String(host.dropLast()) : host
        if host.isEmpty || host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") { return false }
        if host.contains(":") { return false } // IPv6 literal
        let parts = host.split(separator: ".")
        let octets = parts.compactMap { Int($0) }
        // No top-level domain starts with a digit, so this is an address. Only the
        // plain form is read: 127.1 and 0177.0.0.1 are loopback too.
        guard parts.last?.first?.isNumber == true else { return true }
        guard parts.count == 4, octets.count == 4, zip(parts, octets).allSatisfy({ String($1) == $0 && (0...255).contains($1) }) else {
            return false
        }
        let a = octets[0], b = octets[1]
        if a == 0 || a == 10 || a == 127 { return false }      // this-net, private, loopback
        if a == 169 && b == 254 { return false }               // link-local + cloud metadata
        if a == 172 && (16...31).contains(b) { return false }  // private
        if a == 192 && b == 168 { return false }               // private
        if a == 100 && (64...127).contains(b) { return false } // CGNAT
        if a >= 224 { return false }                           // multicast / reserved
        return true
    }

    /// Whether a URL may be fetched for an icon: https on a public host.
    public static func isAllowed(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host()?.lowercased() else { return false }
        return host.contains(".") && isPublicHost(host)
    }

    /// The icons a page names in its `<link rel="…icon…">` tags, largest first.
    /// SVGs are left out, as are addresses that may not be fetched.
    public static func links(inHTML html: String, base: URL) -> [URL] {
        let head = html.range(of: "</head>", options: .caseInsensitive).map { html[..<$0.lowerBound] } ?? html[...]
        var found: [(url: URL, size: Int)] = []
        for match in head.matches(of: /<link\b[^>]*>/.ignoresCase()) {
            let tag = String(match.output)
            guard let rel = attribute("rel", in: tag)?.lowercased().split(whereSeparator: \.isWhitespace),
                  rel.contains(where: { ["icon", "apple-touch-icon", "apple-touch-icon-precomposed"].contains($0) }),
                  let href = attribute("href", in: tag)?.replacingOccurrences(of: "&amp;", with: "&"),
                  let url = URL(string: href.trimmingCharacters(in: .whitespaces), relativeTo: base)?.absoluteURL,
                  url.pathExtension.lowercased() != "svg", isAllowed(url) else { continue }
            let declared = attribute("sizes", in: tag)?.lowercased().split(separator: "x").first.flatMap { Int($0) }
            // Touch icons are 180 px by convention, others usually small.
            found.append((url, declared ?? (rel.contains("icon") ? 32 : 180)))
        }
        return found.enumerated()
            .sorted { ($1.element.size, $0.offset) < ($0.element.size, $1.offset) }
            .map(\.element.url)
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        guard let regex = try? NSRegularExpression(
            pattern: "\\s\(name)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))", options: .caseInsensitive),
              let match = regex.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) else { return nil }
        return (1...3).lazy.compactMap { Range(match.range(at: $0), in: tag) }.first.map { String(tag[$0]) }
    }
}
