import Foundation

/// A company whose account can be used to sign in elsewhere.
public struct SignInProvider: Identifiable, Hashable, Sendable {
    public let name: String
    let domains: Set<String>
    public var id: String { name }

    public static let all: [SignInProvider] = [
        .init(name: "Apple", domains: ["apple.com", "icloud.com"]),
        .init(name: "Google", domains: ["google.com", "gmail.com", "youtube.com"]),
        .init(name: "Microsoft", domains: ["microsoft.com", "live.com", "outlook.com", "microsoftonline.com", "office.com"]),
        .init(name: "Facebook", domains: ["facebook.com"]),
        .init(name: "GitHub", domains: ["github.com"]),
        .init(name: "Amazon", domains: ["amazon.com"]),
        .init(name: "X", domains: ["x.com", "twitter.com"]),
        .init(name: "Slack", domains: ["slack.com"]),
        .init(name: "Discord", domains: ["discord.com"]),
        .init(name: "Okta", domains: ["okta.com"]),
    ]

    /// Whether this login is an account with the provider.
    public func owns(_ item: ItemOverview) -> Bool {
        item.category == .login && item.allWebsites.contains {
            WatchtowerAuditor.registrableDomain($0).map(domains.contains) == true
        }
    }
}
