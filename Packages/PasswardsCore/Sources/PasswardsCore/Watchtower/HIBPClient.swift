import Foundation
import CryptoKit

/// Have I Been Pwned "Pwned Passwords" range client (k-anonymity model):
/// SHA-1 the password locally, send only the first 5 hex characters, and
/// compare the returned suffix list on-device. `Add-Padding` hides even the
/// response size.
public struct HIBPClient: Sendable {
    typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    let baseURL: String
    let fetch: Fetch
    private let answers = Answers()

    /// What this client already learned, by hash and in memory only, so checking
    /// again after one edit doesn't ask about every password. Drop the client to
    /// forget it.
    private actor Answers {
        var counts: [String: Int] = [:]
        func store(_ count: Int, for hash: String) { counts[hash] = count }
    }

    /// Without a session, uses one that writes nothing to disk.
    public init(session: URLSession? = nil, baseURL: String = "https://api.pwnedpasswords.com/range/") {
        self.init(baseURL: baseURL) { try await (session ?? .watchtower).data(for: $0) }
    }

    init(baseURL: String = "https://api.pwnedpasswords.com/range/", fetch: @escaping Fetch) {
        self.baseURL = baseURL
        self.fetch = fetch
    }

    /// Returns the number of breaches the password appears in (0 = not found).
    /// Throws when it couldn't be checked; never treat that as 0.
    public func breachCount(password: String) async throws -> Int {
        let digest = Insecure.SHA1.hash(data: Data(password.utf8))
        let hex = digest.map { String(format: "%02X", $0) }.joined()
        let prefix = String(hex.prefix(5))
        let suffix = String(hex.dropFirst(5))

        if let known = await answers.counts[hex] { return known }

        guard let url = URL(string: baseURL + prefix) else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.setValue("true", forHTTPHeaderField: "Add-Padding")
        request.timeoutInterval = 15

        let (data, response) = try await fetch(request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        // A sign-in page of a public network also answers 200.
        guard data.prefix(36).firstIndex(of: UInt8(ascii: ":")) == data.startIndex + suffix.utf8.count else { throw URLError(.cannotParseResponse) }
        let count = Self.match(suffix: suffix, in: data)
        await answers.store(count, for: hex)
        return count
    }

    /// Which of `passwords` appear in a breach. Asks about several at once, and
    /// gives up after a few failures (offline) instead of waiting for every one.
    func breached(_ passwords: Set<String>) async -> (found: Set<String>, complete: Bool) {
        await withTaskGroup(of: (password: String, breached: Bool?).self) { group in
            var waiting = passwords.makeIterator()
            func addNext() {
                guard !Task.isCancelled, let password = waiting.next() else { return }
                group.addTask { (password, try? await breachCount(password: password) > 0) }
            }
            for _ in 0..<4 { addNext() }

            var found: Set<String> = []
            var failures = 0
            for await answer in group {
                switch answer.breached {
                case true?: found.insert(answer.password)
                case false?: break
                case nil: failures += 1
                }
                if failures < 5 { addNext() }
            }
            return (found, failures == 0 && !Task.isCancelled)
        }
    }

    /// The count of `suffix` in a list of "SUFFIX:COUNT" lines; padding entries have
    /// count 0. Compares only the start of each line, since a list has about a thousand
    /// and there is one for every password.
    static func match(suffix: String, in body: Data) -> Int {
        let wanted = Array((suffix.uppercased() + ":").utf8)
        return body.withUnsafeBytes { bytes -> Int in
            var line = bytes.startIndex
            while line + wanted.count <= bytes.count {
                // `& 0xDF` makes a letter a capital.
                if wanted.indices.allSatisfy({ let byte = bytes[line + $0]; return byte == wanted[$0] || (byte >= 0x61 && byte & 0xDF == wanted[$0]) }) {
                    let digits = bytes[(line + wanted.count)...].prefix { (0x30...0x39).contains($0) }
                    return Int(String(decoding: digits, as: UTF8.self)) ?? 0
                }
                guard let end = bytes[line...].firstIndex(of: 0x0A) else { break }
                line = end + 1
            }
            return 0
        }
    }
}
