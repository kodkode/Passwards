import Testing
import Foundation
@testable import PasswardsCore

/// Backward/forward decode compatibility for the model types — old encrypted
/// blobs and synced records must keep decoding, and unknown raw values must be
/// preserved instead of making an item fail to decode and vanish from the list.
@Suite("Model compatibility")
struct CompatTests {
    // Disambiguate from the Objective-C runtime's `Category` typedef.
    private typealias Category = PasswardsCore.Category

    private func json(_ value: some Encodable) throws -> Data {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        return try e.encode(value)
    }
    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        return try d.decode(type, from: data)
    }

    /// Wrapper so single-value enums are encoded inside a JSON object (avoids
    /// top-level-fragment encoding questions and mirrors how they appear in a
    /// real blob: as a field value).
    private struct Box<T: Codable & Equatable>: Codable, Equatable { var v: T }

    @Test("Data from before the optional additions decodes, and is written back unchanged")
    func beforeOptionalAdditions() throws {
        let id = UUID().uuidString
        let overview = try decode(ItemOverview.self, Data("""
        {"title":"A","subtitle":"","urls":["https://a.com"],"tags":[],"isFavorite":false,"isArchived":false,
         "category":"login","hasOTP":false,"watchtowerExclusions":[]}
        """.utf8))
        #expect(overview.iconAttachmentID == nil && overview.autofillRules == nil)
        #expect(overview.autofillRule(for: "https://a.com") == .anywhere)

        let details = try decode(ItemDetails.self, Data("""
        {"sections":[{"id":"\(id)","title":"","fields":[{"id":"\(id)","label":"website","kind":"url","value":"https://a.com"}]}],
         "notes":"","passwordHistory":[]}
        """.utf8))
        #expect(details.location == nil && details.expiryAlert == nil && details.autofillRules == nil)
        #expect(details.sections[0].kind == nil)
        #expect(details.sections[0].fields[0].autofillRule == nil && details.sections[0].fields[0].linkedItemID == nil)

        let vault = try decode(VaultAttributes.self, Data(#"{"name":"P","symbolName":"lock.fill","colorToken":"blue"}"#.utf8))
        #expect(vault.description == nil)

        // Unused additions leave no trace, so the stored form stays the old one.
        for text in [try json(overview), try json(details), try json(vault)].map({ String(decoding: $0, as: UTF8.self) }) {
            for key in ["iconAttachmentID", "autofillRule", "location", "expiryAlert", "linkedItemID", "description"] {
                #expect(!text.contains(key))
            }
        }
    }

    @Test("Data with keys and values from a newer version decodes and keeps the values")
    func newerData() throws {
        let id = UUID().uuidString
        let details = try decode(ItemDetails.self, Data("""
        {"sections":[{"id":"\(id)","title":"","kind":"quiz","later":1,"fields":[
            {"id":"\(id)","label":"w","kind":"url","value":"https://a.com","autofillRule":"sundays","linkedItemID":"x","later":{}}]}],
         "notes":"","passwordHistory":[],"location":{"label":"Home","address":"","floor":3},
         "expiryAlert":{"fieldID":"\(id)","leadDays":60,"sound":"bell"},"later":[]}
        """.utf8))
        #expect(details.sections[0].kind == SectionKind(rawValue: "quiz"))
        #expect(details.sections[0].fields[0].autofillRule == AutofillRule(rawValue: "sundays"))
        #expect(details.location?.label == "Home" && details.location?.latitude == nil)
        #expect(details.expiryAlert?.leadDays == 60)
        #expect(try decode(ItemDetails.self, json(details)) == details)

        let vault = try decode(VaultAttributes.self, Data(
            #"{"name":"P","symbolName":"s","colorToken":"blue","description":"d","later":true}"#.utf8))
        #expect(vault.description == "d")
        let overview = try decode(ItemOverview.self, Data("""
        {"title":"A","subtitle":"","urls":[],"tags":[],"isFavorite":false,"isArchived":false,"category":"login",
         "hasOTP":false,"watchtowerExclusions":[],"iconAttachmentID":"i","autofillRules":{"https://a.com":"sundays"},"later":1}
        """.utf8))
        #expect(overview.iconAttachmentID == "i")
        #expect(try decode(ItemOverview.self, json(overview)) == overview)
    }

    @Test("Rules, section kinds and the sign-in field are stored as plain strings, which an older app reads")
    func plainStrings() throws {
        /// The field and section as they were before the additions.
        struct OldField: Decodable { var label: String; var kind: FieldKind; var value: String }
        struct OldSection: Decodable { var title: String; var fields: [OldField] }
        let section = ItemSection(title: "Q", fields: [
            ItemField(label: "Google", kind: .signInWith, value: "Google", autofillRule: .never, linkedItemID: "x"),
        ], kind: .securityQuestions)
        let data = try json(section)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains(#""kind":"securityQuestions""#) && text.contains(#""kind":"signInWith""#))
        #expect(text.contains(#""autofillRule":"never""#))
        #expect(try decode(OldSection.self, data).fields[0].value == "Google")
        #expect(try decode(ItemSection.self, data) == section)
    }

    @Test("An icon-less ItemOverview blob (pre-icon fields) decodes with nil icons")
    func iconLessOverviewDecodes() throws {
        // Exactly the fields an overview had before iconSymbol/iconColor existed.
        let legacy = Data("""
        {"title":"GitHub","subtitle":"michael","urls":["https://github.com"],
         "tags":[],"isFavorite":false,"isArchived":false,"category":"login",
         "hasOTP":false,"watchtowerExclusions":[]}
        """.utf8)
        let overview = try decode(ItemOverview.self, legacy)
        #expect(overview.iconSymbol == nil)
        #expect(overview.iconColor == nil)
        #expect(overview.category == .login)
        #expect(overview.title == "GitHub")
        #expect(overview.strengthBucket == nil)
    }

    @Test("FieldKind round-trips, preserving unknown raw values")
    func fieldKindUnknownRoundTrips() throws {
        for kind: FieldKind in [.text, .concealed, .otp, .unknown("passkey"), .unknown("futureKind")] {
            #expect(try decode(Box<FieldKind>.self, json(Box(v: kind))).v == kind)
        }
    }

    @Test("An unknown category raw value decodes to .unknown instead of throwing")
    func unknownCategoryDecodes() throws {
        let data = Data(#"{"v":"passkeyVault"}"#.utf8)
        let decoded = try decode(Box<Category>.self, data).v
        #expect(decoded == .unknown("passkeyVault"))
        // ...and round-trips back to the same raw value (lossless).
        #expect(try decode(Box<Category>.self, json(Box(v: decoded))).v == .unknown("passkeyVault"))
    }

    @Test("Known categories still encode as the same bare string (wire format unchanged)")
    func knownCategoryWireFormatUnchanged() throws {
        #expect(try json(Box(v: Category.login)) == Data(#"{"v":"login"}"#.utf8))
        #expect(try json(Box(v: Category.sshKey)) == Data(#"{"v":"sshKey"}"#.utf8))
        #expect(Category.allCases.count == 22)
        #expect(!Category.allCases.contains(.unknown("x")))
        // Every known category round-trips.
        for category in Category.allCases {
            #expect(try decode(Box<Category>.self, json(Box(v: category))).v == category)
        }
    }

    @Test("An item carrying an unknown category survives decode (doesn't vanish)")
    func itemWithUnknownCategoryDecodes() throws {
        let overview = ItemOverview(title: "Future", category: .unknown("passkeyVault"))
        let restored = try decode(ItemOverview.self, json(overview))
        #expect(restored.category == .unknown("passkeyVault"))
        #expect(restored.title == "Future")
    }

    @Test("A field purpose from a newer version survives, and doesn't hide the item")
    func unknownPurpose() throws {
        let field = ItemField(label: "x", kind: .text, value: "v", purpose: FieldPurpose(rawValue: "future"))
        let back = try decode(ItemDetails.self, try json(ItemDetails(sections: [ItemSection(fields: [field])])))
        #expect(back.sections[0].fields[0].purpose?.rawValue == "future")
        #expect(back.firstField(withPurpose: .password) == nil)
        #expect(String(decoding: try json(Box(v: FieldPurpose.password)), as: UTF8.self) == #"{"v":"password"}"#)
    }
}
