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

    private struct Address {
        /// Lowercased, nil when the address had none.
        let scheme: String?
        let site: String

        init?(_ string: String) {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasScheme = trimmed.contains("://")
            guard let url = URL(string: hasScheme ? trimmed : "https://\(trimmed)"),
                  let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  let host = url.host(),
                  let site = PublicSuffixList.shared.registrableDomain(host: host) else { return nil }
            self.scheme = hasScheme ? scheme : nil
            self.site = site
        }
    }
}
