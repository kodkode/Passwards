import Foundation

/// Bundled snapshot of 2fa.directory: which domains support TOTP two-factor
/// authentication. Matching is fully local.
public enum TwoFADirectory {
    /// Domains (registrable, lowercased) that support TOTP, with the address of
    /// their setup instructions if known.
    private static let guides: [String: String?] = {
        guard let url = Bundle.module.url(forResource: "2fa_directory", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let entries = try? JSONSerialization.jsonObject(with: data) as? [[Any]] else {
            return [:]
        }
        var guides: [String: String?] = [:]
        for entry in entries {
            guard entry.count == 2, let info = entry[1] as? [String: Any],
                  let methods = info["tfa"] as? [String],
                  methods.contains("totp") else { continue }
            let domains = [info["domain"] as? String].compactMap { $0 } + (info["additional-domains"] as? [String] ?? [])
            for domain in domains { guides[domain.lowercased()] = .some(info["documentation"] as? String) }
        }
        return guides
    }()

    public static let totpDomains = Set(guides.keys)

    public static func supportsTOTP(domain: String) -> Bool {
        guides[domain.lowercased()] != nil
    }

    /// The site's own instructions for turning two-factor on.
    public static func guide(domain: String) -> URL? {
        guard let guide = guides[domain.lowercased()] ?? nil, let url = URL(string: guide), url.scheme == "https" else { return nil }
        return url
    }
}
