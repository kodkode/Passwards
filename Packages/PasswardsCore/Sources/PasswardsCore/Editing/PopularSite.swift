import Foundation

/// A well-known website, suggested when adding a login. A fixed list, so nothing typed
/// in the search leaves the Mac.
public struct PopularSite: Identifiable, Hashable, Sendable {
    public let name: String
    public let host: String
    public var id: String { host }
    public var url: String { "https://\(host)" }

    /// Up to `limit` sites for what was typed: names that start with it, then a later
    /// word that does, then the address. A full address that isn't in the list is
    /// offered too.
    public static func search(_ typed: String, limit: Int = 6) -> [PopularSite] {
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard typed.count > 1 else { return [] }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        func rank(_ site: PopularSite) -> Int? {
            if site.name.range(of: typed, options: options.union(.anchored)) != nil { return 0 }
            if site.name.range(of: " " + typed, options: options) != nil { return 1 }
            if site.host.range(of: typed, options: options.union(.anchored)) != nil { return 2 }
            return nil
        }
        let found = all.compactMap { site in rank(site).map { (rank: $0, site: site) } }
            .sorted { ($0.rank, $0.site.name) < ($1.rank, $1.site.name) }.map(\.site)
        if let own = own(typed), !all.contains(where: { $0.host == own.host }) { return Array(([own] + found).prefix(limit)) }
        if let own = own(typed), let known = all.first(where: { $0.host == own.host }) { return [known] }
        return Array(found.prefix(limit))
    }

    private static func own(_ typed: String) -> PopularSite? {
        guard typed.contains("."), !typed.contains(" "), let url = SiteMatcher.webURL(typed), let host = url.host()?.lowercased(),
              let domain = WatchtowerAuditor.registrableDomain(host), domain.contains(".") else { return nil }
        let name = domain.split(separator: ".").first.map(String.init) ?? domain
        return PopularSite(name: name.prefix(1).uppercased() + name.dropFirst(), host: host.hasPrefix("www.") ? String(host.dropFirst(4)) : host)
    }

    static let all: [PopularSite] = list.split(separator: "\n").map {
        let parts = $0.split(separator: "|")
        return PopularSite(name: String(parts[0]), host: String(parts[1]))
    }

    private static let list = """
        Adobe|adobe.com
        Airbnb|airbnb.com
        AliExpress|aliexpress.com
        Amazon|amazon.com
        Amazon Web Services|aws.amazon.com
        American Express|americanexpress.com
        Apple|apple.com
        Asana|asana.com
        Atlassian|atlassian.com
        Autodesk|autodesk.com
        Bank of America|bankofamerica.com
        Battle.net|battle.net
        Best Buy|bestbuy.com
        Bitwarden|bitwarden.com
        Bluesky|bsky.app
        Booking.com|booking.com
        Box|box.com
        Canva|canva.com
        Capital One|capitalone.com
        Chase|chase.com
        ChatGPT|chatgpt.com
        Claude|claude.ai
        Cloudflare|cloudflare.com
        Coinbase|coinbase.com
        Costco|costco.com
        Coursera|coursera.org
        Delta Air Lines|delta.com
        DigitalOcean|digitalocean.com
        Discord|discord.com
        Disney+|disneyplus.com
        DocuSign|docusign.com
        DoorDash|doordash.com
        Dropbox|dropbox.com
        Duolingo|duolingo.com
        eBay|ebay.com
        Epic Games|epicgames.com
        Etsy|etsy.com
        Evernote|evernote.com
        Expedia|expedia.com
        Facebook|facebook.com
        FedEx|fedex.com
        Fidelity|fidelity.com
        Figma|figma.com
        GitHub|github.com
        GitLab|gitlab.com
        GoDaddy|godaddy.com
        Google|google.com
        Grammarly|grammarly.com
        Heroku|heroku.com
        Hilton|hilton.com
        Home Depot|homedepot.com
        HubSpot|hubspot.com
        Hulu|hulu.com
        IKEA|ikea.com
        IMDb|imdb.com
        Instacart|instacart.com
        Instagram|instagram.com
        Intuit|intuit.com
        Kickstarter|kickstarter.com
        LinkedIn|linkedin.com
        Lyft|lyft.com
        Mailchimp|mailchimp.com
        Marriott|marriott.com
        Mastercard|mastercard.com
        Max|max.com
        Medium|medium.com
        Microsoft|microsoft.com
        Namecheap|namecheap.com
        Netflix|netflix.com
        Nike|nike.com
        Nintendo|nintendo.com
        Notion|notion.so
        Okta|okta.com
        OpenTable|opentable.com
        Oracle|oracle.com
        Patreon|patreon.com
        PayPal|paypal.com
        Pinterest|pinterest.com
        PlayStation|playstation.com
        Proton|proton.me
        Quora|quora.com
        Reddit|reddit.com
        Revolut|revolut.com
        Roblox|roblox.com
        Salesforce|salesforce.com
        Samsung|samsung.com
        Shopify|shopify.com
        Skype|skype.com
        Slack|slack.com
        Snapchat|snapchat.com
        SoundCloud|soundcloud.com
        Spotify|spotify.com
        Square|squareup.com
        Squarespace|squarespace.com
        Stack Overflow|stackoverflow.com
        Starbucks|starbucks.com
        Steam|steampowered.com
        Strava|strava.com
        Stripe|stripe.com
        Target|target.com
        Telegram|telegram.org
        Ticketmaster|ticketmaster.com
        TikTok|tiktok.com
        Trello|trello.com
        Tripadvisor|tripadvisor.com
        Tumblr|tumblr.com
        Twitch|twitch.tv
        Uber|uber.com
        Udemy|udemy.com
        United Airlines|united.com
        UPS|ups.com
        Venmo|venmo.com
        Vercel|vercel.com
        Vimeo|vimeo.com
        Walmart|walmart.com
        Wells Fargo|wellsfargo.com
        Wikipedia|wikipedia.org
        Wise|wise.com
        WordPress|wordpress.com
        X|x.com
        Xbox|xbox.com
        Yahoo|yahoo.com
        Yelp|yelp.com
        YouTube|youtube.com
        Zoom|zoom.us
        """
}
