import Foundation

/// Decides whether a login saved for one address may be released to a page.
/// Every path that hands a password to a website goes through here.
public enum SiteMatcher {
    /// True when `page` is on the same site (registrable domain, or the exact IP
    /// address) as `saved`, over a connection at least as safe: a login saved for
    /// an https site is never released to an http page, which anyone on the
    /// network could be impersonating.
    public static func matches(saved: String, page: String) -> Bool {
        guard let saved = Address(saved), let page = Address(page), saved.site == page.site else { return false }
        if page.scheme != "http" { return true }
        // An address typed without a scheme counts as https, except a bare IP:
        // routers and other local devices often have no https at all.
        return saved.scheme == "http" || (saved.scheme == nil && PublicSuffixList.isIPAddress(saved.site))
    }

    /// A saved address as a URL, with https:// added if it was typed without a
    /// scheme. Use this instead of `hasPrefix("http")`, which takes a site such as
    /// httpbin.org for a complete URL.
    public static func url(_ address: String) -> URL? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(string: hasScheme(trimmed) ? trimmed : "https://\(trimmed)")
    }

    /// The same, or nil if it isn't a website (such as ssh://server).
    public static func webURL(_ address: String) -> URL? {
        guard let url = url(address), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host()?.isEmpty == false else { return nil }
        return url
    }

    /// "://" in the path or query doesn't count.
    private static func hasScheme(_ address: String) -> Bool {
        guard let end = address.range(of: "://")?.lowerBound, let first = address.first, first.isLetter else { return false }
        return address[..<end].allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) }
    }

    private struct Address {
        /// Lowercased, nil when the address had none.
        let scheme: String?
        let site: String

        init?(_ string: String) {
            guard let url = SiteMatcher.webURL(string), let host = url.host(),
                  let site = PublicSuffixList.shared.registrableDomain(host: host) else { return nil }
            self.scheme = SiteMatcher.hasScheme(string.trimmingCharacters(in: .whitespacesAndNewlines)) ? url.scheme?.lowercased() : nil
            self.site = site
        }
    }
}
