import AppKit
import PasswardsCore
import PasswardsOrchestration
import SwiftUI
import CryptoKit

/// Fetches website icons directly from the site (no third-party proxy that
/// would learn vault domains), caching to disk. Falls back to nil so callers
/// show the category icon instead.
actor FaviconLoader {
    static let shared = FaviconLoader()

    private var memoryCache: [String: NSImage?] = [:]
    /// Sites that couldn't be reached, and when to try them again, so scrolling the
    /// list doesn't ask each time.
    private var retryAt: [String: Date] = [:]
    private var inFlight: [String: Task<Result, Never>] = [:]
    private let cacheDirectory: URL
    /// No cookies, and no second copy of the pages on disk.
    private let session: URLSession

    private enum Result {
        case icon(NSImage)
        /// The site answered but has no usable icon.
        case none
        /// Offline or blocked, so worth asking again later.
        case unreachable
    }

    init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        cacheDirectory = caches.appendingPathComponent("FaviconCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = 8
        session = URLSession(configuration: configuration, delegate: RedirectGuard(), delegateQueue: nil)
    }

    static var enabled: Bool {
        UserDefaults.standard.object(forKey: SettingsKeys.richIconsEnabled) as? Bool ?? true
    }

    /// What's already in memory: an icon, `.some(nil)` for a site without one, or nil.
    func remembered(_ urlString: String) -> NSImage?? {
        guard Self.enabled, let host = Self.host(from: urlString) else { return .some(nil) }
        return memoryCache[host]
    }

    func icon(forURLString urlString: String) async -> NSImage? {
        guard Self.enabled, let host = Self.host(from: urlString) else { return nil }
        if let cached = memoryCache[host] { return cached }
        if let retry = retryAt[host], retry > Date() { return nil }

        let task = inFlight[host] ?? Task { [cacheDirectory, session] in
            await Self.find(host: host, cacheFile: cacheDirectory.appendingPathComponent(Self.cacheKey(host)), session: session)
        }
        inFlight[host] = task
        let result = await task.value
        inFlight[host] = nil
        switch result {
        case .icon(let image):
            memoryCache[host] = .some(image)
            return image
        case .none:
            memoryCache[host] = .some(nil)
            return nil
        case .unreachable:
            retryAt[host] = Date().addingTimeInterval(300)
            return nil
        }
    }

    /// The icons the home page names, then the usual places.
    private static func find(host: String, cacheFile: URL, session: URLSession) async -> Result {
        if let data = try? Data(contentsOf: cacheFile), let image = NSImage(data: data) { return .icon(image) }
        var reached = false
        for host in host.hasPrefix("www.") ? [host] : [host, "www.\(host)"] {
            guard let home = URL(string: "https://\(host)/") else { continue }
            var candidates: [URL] = []
            if let page = await fetch(home, limit: 512 * 1024, session: session) {
                reached = true
                if let data = page.data {
                    candidates = Array(SiteIcon.links(inHTML: String(decoding: data, as: UTF8.self), base: page.url).prefix(4))
                }
            }
            candidates += ["apple-touch-icon.png", "favicon.ico"].map { home.appendingPathComponent($0) }
            for url in candidates {
                guard let icon = await fetch(url, limit: maxIconSize, session: session) else { continue }
                reached = true
                // Some sites answer with an HTML page, which isn't an image, and a cut-off
                // file isn't a whole one.
                guard let data = icon.data, (100..<maxIconSize).contains(data.count),
                      let image = NSImage(data: data), image.isValid else { continue }
                try? data.write(to: cacheFile)
                return .icon(image)
            }
        }
        return reached ? .none : .unreachable
    }

    private static let maxIconSize = 1_000_000

    /// nil when there's no answer; no data for an error page. Stops at `limit` bytes.
    private static func fetch(_ url: URL, limit: Int, session: URLSession) async -> (data: Data?, url: URL)? {
        guard SiteIcon.isAllowed(url), let (bytes, response) = try? await session.bytes(from: url) else { return nil }
        defer { bytes.task.cancel() } // the rest isn't needed
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return (nil, url) }
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count >= limit { break }
            }
        } catch { return nil }
        return (data, response.url ?? url)
    }

    func clearCache() {
        memoryCache.removeAll()
        retryAt.removeAll()
        try? FileManager.default.removeItem(at: cacheDirectory)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    static func host(from urlString: String) -> String? {
        guard let host = SiteMatcher.webURL(urlString)?.host()?.lowercased(),
              host.contains("."), SiteIcon.isPublicHost(host) else { return nil }
        return host
    }

    private static func cacheKey(_ host: String) -> String {
        SHA256.hash(data: Data(host.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// A public site must not be able to send the fetch on to a local address.
private nonisolated final class RedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url.map(SiteIcon.isAllowed) == true ? request : nil)
    }
}

/// Async favicon image with rounded-rect framing; nil → category icon fallback.
struct FaviconView: View {
    let urlString: String
    let fallback: PasswardsCore.Category
    var size: CGFloat = 32
    /// The item's title, for the letters shown when the website has no icon.
    var title = ""

    @State private var image: NSImage?
    @State private var shownURL: String?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size * 0.78, height: size * 0.78)
                    .frame(width: size, height: size)
                    .background(.white, in: RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                            .strokeBorder(.separator, lineWidth: 0.5)
                    }
            } else if fallback == .login, FaviconLoader.enabled,
                      let monogram = title.isEmpty ? Monogram(domain: WatchtowerAuditor.registrableDomain(urlString) ?? "") : Monogram(title) {
                MonogramIcon(monogram: monogram, size: size)
            } else {
                CategoryIconView(category: fallback, size: size)
            }
        }
        .task(id: urlString) {
            // While an address is being typed, wait for a pause: asking at once would
            // tell mybank.co about a login for mybank.com.
            if shownURL != nil, shownURL != urlString, await FaviconLoader.shared.remembered(urlString) == nil {
                image = nil
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled else { return }
            }
            shownURL = urlString
            image = await FaviconLoader.shared.icon(forURLString: urlString)
        }
    }
}

/// Stands in for a login's website icon.
private struct MonogramIcon: View {
    let monogram: Monogram
    let size: CGFloat

    /// Dark enough for white text.
    private static let colors = ["indigo", "violet", "navy", "forest", "maroon", "magenta", "steel", "terminalGreen"]

    var body: some View {
        Text(monogram.letters)
            .font(.system(size: size * (monogram.letters.count == 1 ? 0.52 : 0.42), weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Theme.color(token: Self.colors[monogram.number % Self.colors.count]).gradient,
                        in: RoundedRectangle(cornerRadius: size * 0.235, style: .continuous))
            .accessibilityHidden(true)
    }
}
