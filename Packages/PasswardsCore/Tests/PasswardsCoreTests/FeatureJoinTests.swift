import Foundation
import Testing
@testable import PasswardsCore

/// Rules that only hold when features built separately work together.
@Suite("Features working together")
struct FeatureJoinTests {
    private func login(_ website: String, rule: AutofillRule? = nil, password: String = "Violet-Harbor-Nine-Lamps!") -> VaultItem {
        var item = VaultItem(vaultID: "v")
        item.overview.category = .login
        item.overview.title = website
        item.overview.urls = [website]
        var site = ItemField(label: "website", kind: .url, value: website)
        site.autofillRule = rule
        item.details = ItemDetails(sections: [ItemSection(title: "", fields: [
            ItemField(label: "password", kind: .concealed, value: password, purpose: .password), site,
        ])])
        item.applyAutofillRules()
        return item
    }

    private func summary(_ item: VaultItem) -> ItemSummary {
        ItemSummary(id: item.id, vaultID: item.vaultID, overview: item.overview, createdAt: item.createdAt, updatedAt: item.updatedAt, trashedAt: nil)
    }

    @Test("The browser follows each website's autofill rule")
    func browserRules() {
        let all = [summary(login("https://a.example.com")), summary(login("https://b.example.com", rule: .exactHost)),
                   summary(login("https://c.example.com", rule: .never))]
        func titles(_ page: String) -> [String] { BrowserLogins.logins(in: all, matching: page).map(\.overview.title) }
        #expect(titles("https://www.example.com/login") == ["https://a.example.com"])
        #expect(titles("https://b.example.com/login") == ["https://b.example.com", "https://a.example.com"])
        #expect(titles("https://c.example.com/login") == ["https://a.example.com"])
    }

    @Test("Watchtower still checks websites that have an autofill rule")
    func auditedWithRule() async {
        let item = login("http://shop.example.com", rule: .never)
        let report = await WatchtowerAuditor().audit(items: [item])
        #expect(report.items(for: .unsecuredWebsites) == [item.id])
    }

    @Test("An item's own reminder replaces the default expiry warning")
    func ownReminder() async throws {
        var item = login("https://a.example.com")
        let date = ItemField(label: "renewal", kind: .date, value: "2030-06-30")
        item.details.sections[0].fields.append(date)
        item.details.expiryAlert = ExpiryAlert(fieldID: date.id, leadDays: 30)
        func isFlagged(_ month: Int, _ day: Int) async -> Bool {
            let now = Calendar.gregorianLocal.date(from: DateComponents(year: 2030, month: month, day: day))!
            return await !WatchtowerAuditor().audit(items: [item], now: now).items(for: .expiringItems).isEmpty
        }
        #expect(await !isFlagged(5, 30))
        #expect(await isFlagged(6, 2))
    }
}
