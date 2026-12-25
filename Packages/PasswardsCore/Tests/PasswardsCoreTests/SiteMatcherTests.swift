import Testing
@testable import PasswardsCore

@Suite("Site matching")
struct SiteMatcherTests {
    @Test("Logins are released to the same site", arguments: [
        ("https://github.com/login", "https://www.github.com/session"),
        ("github.com", "https://github.com"),
        ("HTTPS://GitHub.com", "https://github.com"),
        ("httpie.io", "https://httpie.io/docs"),
        ("http://example.com", "http://example.com/login"),
        ("http://example.com", "https://example.com/login"),
        ("192.168.1.1", "http://192.168.1.1/"),
        ("https://192.168.1.1", "https://192.168.1.1:8443/admin"),
        ("http://[fe80::1]/", "http://[fe80::1]/login"),
    ])
    func released(saved: String, page: String) {
        #expect(SiteMatcher.matches(saved: saved, page: page))
    }

    @Test("Logins are not released elsewhere", arguments: [
        // Different devices that share the last two numbers of their address.
        ("http://192.168.1.1", "http://203.0.1.1"),
        ("192.168.0.1", "http://10.0.0.1"),
        ("http://[fe80::1]/", "http://[fe80::2]/"),
        ("http://[2001:db8::1.2.3.4]/", "http://1.2.3.4/"),
        // An https login on an unprotected page.
        ("https://bank.com", "http://bank.com"),
        ("bank.com", "http://bank.com"),
        ("https://192.168.1.1", "http://192.168.1.1"),
        // Lookalikes and shared suffixes.
        ("https://bank.com", "https://notbank.com"),
        ("https://bank.com", "https://bank.com.evil.net"),
        ("https://bank.co.uk", "https://evil.co.uk"),
        // Not web pages, or not addresses.
        ("https://bank.com", "ftp://bank.com"),
        ("https://bank.com", "about:blank"),
        ("", ""),
        ("localhost", "https://localhost"),
    ])
    func refused(saved: String, page: String) {
        #expect(!SiteMatcher.matches(saved: saved, page: page))
    }

    @Test("An IP address is its own site; a malformed one is none")
    func ipAddresses() {
        let psl = PublicSuffixList.shared
        #expect(psl.registrableDomain(host: "192.168.1.1") == "192.168.1.1")
        #expect(psl.registrableDomain(host: "[::1]") == "::1")
        #expect(psl.registrableDomain(host: "::1") == "::1")
        #expect(psl.registrableDomain(host: "1.1") == nil)
        #expect(psl.registrableDomain(host: "999.168.1.1") == nil)
        #expect(psl.registrableDomain(host: "1e100.net") == "1e100.net")
    }

    @Test("A site whose name starts with http is not taken for a full URL")
    func addressesWithoutScheme() {
        #expect(SiteMatcher.url("httpbin.org")?.absoluteString == "https://httpbin.org")
        #expect(SiteMatcher.url(" HTTP://a.com ")?.scheme?.lowercased() == "http")
        #expect(SiteMatcher.webURL("example.com/?next=https://other.com")?.host() == "example.com")
        #expect(SiteMatcher.url("ssh://server.example.com")?.scheme == "ssh")
        #expect(SiteMatcher.webURL("ssh://server.example.com") == nil)
        #expect(SiteMatcher.webURL("") == nil)
        #expect(SiteMatcher.matches(saved: "httpie.io", page: "https://httpie.io/login"))
        #expect(!SiteMatcher.matches(saved: "httpie.io", page: "http://httpie.io/login"))
        #expect(!SiteMatcher.matches(saved: "example.com/?next=https://other.com", page: "https://other.com"))
    }
}
