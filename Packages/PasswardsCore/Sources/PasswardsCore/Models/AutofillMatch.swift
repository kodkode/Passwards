import Foundation

extension ItemOverview {
    /// Whether this login may be filled on `page`, honoring each website's autofill
    /// rule. Every path that releases a password to a page must ask this.
    public func allowsAutofill(on page: String) -> Bool {
        if urls.contains(where: { SiteMatcher.matches(saved: $0, page: page) }) { return true }
        return (autofillRules ?? [:]).contains { address, rule in
            rule == .exactHost && SiteMatcher.matches(saved: address, page: page)
                && Self.hostAndPort(address) == Self.hostAndPort(page)
        }
    }

    /// What to do when the user picks this login by hand for one of `pages`.
    public enum AutofillChoice: Equatable, Sendable {
        case fill
        /// Saved for another website, or the page is unknown: only after asking.
        case ask
        /// Its own website, but a rule or an insecure connection rules it out.
        case refuse
    }

    public func autofillChoice(on pages: [String]) -> AutofillChoice {
        if pages.contains(where: allowsAutofill) { return .fill }
        let own = Set(allWebsites.compactMap(WatchtowerAuditor.registrableDomain))
        return pages.compactMap(WatchtowerAuditor.registrableDomain).contains(where: own.contains) ? .refuse : .ask
    }

    /// "a.com" and "https://a.com:443" are the same; "a.com:8443" and "www.a.com" aren't.
    private static func hostAndPort(_ address: String) -> String? {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: address.contains("://") ? address : "https://\(address)"),
              let host = url.host()?.lowercased() else { return nil }
        let isDefault = url.port == nil || url.port == (url.scheme?.lowercased() == "http" ? 80 : 443)
        return isDefault ? host : "\(host):\(url.port!)"
    }
}
