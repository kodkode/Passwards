import Foundation

/// A website known to have leaked passwords.
public struct SiteBreach: Codable, Sendable, Equatable {
    public var title: String
    public var domain: String
    /// The day of the breach (often approximate).
    public var date: Date

    public init(title: String, domain: String, date: Date) {
        self.title = title
        self.domain = domain
        self.date = date
    }

    func includes(host: String) -> Bool { ".\(host.lowercased())".hasSuffix(".\(domain)") }
}

/// The public list of breached websites from Have I Been Pwned (CC BY 4.0; the
/// Watchtower page names and links the source). The whole list is downloaded and
/// compared here, so nobody learns which sites are in the vault.
public struct SiteBreachClient: Sendable {
    typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    static let url = URL(string: "https://haveibeenpwned.com/api/v3/breaches")!
    static let refreshAfter: TimeInterval = 86_400
    /// Offline, an old list still beats none, up to a point.
    static let usableFor: TimeInterval = 30 * 86_400

    let cacheFile: URL
    let fetch: Fetch

    public init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        self.init(cacheFile: caches.appendingPathComponent("breached-websites.json")) {
            try await URLSession.watchtower.data(for: $0)
        }
    }

    init(cacheFile: URL, fetch: @escaping Fetch) {
        self.cacheFile = cacheFile
        self.fetch = fetch
    }

    public func breaches(now: Date = Date()) async throws -> [SiteBreach] {
        let cached = cached(now: now)
        if let cached, cached.age < Self.refreshAfter { return cached.breaches }
        do {
            var request = URLRequest(url: Self.url)
            request.timeoutInterval = 30
            let (data, response) = try await fetch(request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let breaches = try Self.parse(data)
            guard !breaches.isEmpty else { throw URLError(.cannotParseResponse) }
            try? JSONEncoder().encode(breaches).write(to: cacheFile, options: .atomic)
            return breaches
        } catch {
            guard let cached, cached.age < Self.usableFor else { throw error }
            return cached.breaches
        }
    }

    private func cached(now: Date) -> (breaches: [SiteBreach], age: TimeInterval)? {
        guard let data = try? Data(contentsOf: cacheFile),
              let breaches = try? JSONDecoder().decode([SiteBreach].self, from: data), !breaches.isEmpty,
              let saved = try? FileManager.default.attributesOfItem(atPath: cacheFile.path)[.modificationDate] as? Date
        else { return nil }
        return (breaches, max(0, now.timeIntervalSince(saved)))
    }

    /// Keeps real, confirmed breaches of a website that leaked passwords.
    static func parse(_ data: Data) throws -> [SiteBreach] {
        struct Entry: Decodable {
            var Title: String?, Domain: String?, BreachDate: String?, DataClasses: [String]?
            var IsVerified: Bool?, IsFabricated: Bool?, IsRetired: Bool?
            var IsSpamList: Bool?, IsMalware: Bool?, IsStealerLog: Bool?
        }
        let day = Date.ISO8601FormatStyle().year().month().day()
        return try JSONDecoder().decode([Entry].self, from: data).compactMap { entry in
            guard let title = entry.Title, var domain = entry.Domain?.lowercased(), !domain.isEmpty,
                  let date = entry.BreachDate.flatMap({ try? day.parse($0) }),
                  entry.DataClasses?.contains("Passwords") == true, entry.IsVerified != false,
                  ![entry.IsFabricated, entry.IsRetired, entry.IsSpamList, entry.IsMalware, entry.IsStealerLog].contains(true)
            else { return nil }
            if domain.hasPrefix("www.") { domain.removeFirst(4) }
            return SiteBreach(title: title, domain: domain, date: date)
        }
    }

    /// The latest breach of `host` or a domain it belongs to that happened after
    /// the password was last changed.
    static func breach(host: String, passwordChanged: Date, in byDomain: [String: [SiteBreach]]) -> SiteBreach? {
        guard let site = PublicSuffixList.shared.registrableDomain(host: host) else { return nil }
        var candidate = host
        var found: [SiteBreach] = []
        while true {
            found += byDomain[candidate] ?? []
            guard candidate != site, let dot = candidate.firstIndex(of: ".") else { break }
            candidate = String(candidate[candidate.index(after: dot)...])
        }
        // A change on the day itself may have come before the breach.
        return found.filter { passwordChanged < $0.date.addingTimeInterval(86_400) }.max { $0.date < $1.date }
    }
}

extension URLSession {
    /// Leaves nothing behind: the answers hint at which passwords were asked about.
    static let watchtower: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration)
    }()
}
