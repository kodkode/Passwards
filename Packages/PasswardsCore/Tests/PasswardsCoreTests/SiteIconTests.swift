import Foundation
import Testing
@testable import PasswardsCore

@Suite struct SiteIconTests {
    private let base = URL(string: "https://www.example.com/start")!

    @Test func iconsComeLargestFirst() {
        let html = """
        <html><head>
        <link rel="stylesheet" href="/style.css">
        <link rel="shortcut icon" href="/favicon.ico">
        <link href='//cdn.example.com/icon.png?a=1&amp;b=2' sizes='192x192' rel='icon'>
        <LINK REL=apple-touch-icon HREF=touch.png>
        <link rel="icon" href="/logo.svg" sizes="any">
        <link rel="mask-icon" href="/mask.png">
        </head><body><link rel="icon" href="/late.png" sizes="512x512"></body></html>
        """
        #expect(SiteIcon.links(inHTML: html, base: base).map(\.absoluteString) == [
            "https://cdn.example.com/icon.png?a=1&b=2",
            "https://www.example.com/touch.png",
            "https://www.example.com/favicon.ico",
        ])
    }

    /// A page can't point the app at the local network or at other schemes.
    @Test func localAddressesAreRefused() {
        let html = """
        <link rel="icon" href="https://192.168.1.1/a.png"><link rel="icon" href="https://169.254.169.254/a.png">
        <link rel="icon" href="http://example.com/a.png"><link rel="icon" href="file:///etc/passwd">
        <link rel="icon" href="https://localhost/a.png"><link rel="icon" href="https://printer.local/a.png">
        <link rel="icon" href="https://[::1]/a.png"><link rel="icon" href="data:image/png;base64,AAAA">
        """
        #expect(SiteIcon.links(inHTML: html, base: base).isEmpty)
        #expect(SiteIcon.isPublicHost("example.com"))
        #expect(SiteIcon.isPublicHost("8.8.8.8"))
        #expect(!SiteIcon.isPublicHost("172.20.0.1"))
        for host in ["localhost.", "a.localhost", "127.0.0.1.", "127.1", "0177.0.0.1", "10.0x1"] { #expect(!SiteIcon.isPublicHost(host)) }
        #expect(!SiteIcon.isPublicHost("100.64.0.1"))
    }
}
