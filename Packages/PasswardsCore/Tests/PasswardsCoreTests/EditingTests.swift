import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PasswardsCore

struct DateValueTests {
    @Test(arguments: ["Pacific/Pago_Pago", "America/Los_Angeles", "UTC", "Asia/Jerusalem", "Pacific/Kiritimati"])
    func aDayStaysTheSameDay(zone: String) throws {
        let zone = try #require(TimeZone(identifier: zone))
        for value in ["1950-01-01", "2024-02-29", "2026-03-29", "2026-10-25", "2027-12-31"] {
            #expect(DateValue.string(from: try #require(DateValue.date(from: value, timeZone: zone)), timeZone: zone) == value)
        }
        // What a picker gives: the first and last moment of the chosen day.
        let start = try #require(DateValue.calendar(zone).date(from: DateComponents(year: 2026, month: 7, day: 4)))
        #expect(DateValue.string(from: start, timeZone: zone) == "2026-07-04")
        #expect(DateValue.string(from: start.addingTimeInterval(86_399), timeZone: zone) == "2026-07-04")
    }

    @Test(arguments: ["", "2026", "2026-02-30", "2026-13-01", "05/2027", "a-b-c", "2026-05-01-01", "-5-05-01"])
    func whatIsNotADayIsNotRead(value: String) {
        #expect(DateValue.date(from: value) == nil)
    }

    @Test func monthsAreReadHoweverTheyWereTyped() {
        for value in ["2027-05", "05/2027", "5/27", "05.2027", "2027/5"] { #expect(MonthYear(value)?.value == "2027-05") }
        for value in ["", "2027", "2027-13", "13/27", "May 2027", "2027-05-01"] { #expect(MonthYear(value) == nil) }
        let zone = TimeZone(identifier: "Pacific/Kiritimati")!
        #expect(MonthYear(DateValue.date(from: "2027-01-01", timeZone: zone)!, timeZone: zone).value == "2027-01")
    }
}

struct OneTimePasswordSetupTests {
    @Test func tellsWhatIsWrongWithAKey() {
        #expect(OneTimePasswordSetup.problem(with: "jbsw y3dp ehpk 3pxp") == nil)
        #expect(OneTimePasswordSetup.problem(with: " otpauth://totp/A:me?secret=JBSWY3DPEHPK3PXP&issuer=A\n") == nil)
        #expect(OneTimePasswordSetup.problem(with: "J") == .tooShort)
        #expect(OneTimePasswordSetup.problem(with: "JBSW") == .tooShort)
        #expect(OneTimePasswordSetup.problem(with: "JBSWY3DP0189") == .notAKey)
        #expect(OneTimePasswordSetup.problem(with: "123456") == .notAKey)
        #expect(OneTimePasswordSetup.problem(with: "otpauth://totp/A") == .notAKey)
        #expect(OneTimePasswordSetup.problem(with: "otpauth://hotp/A?secret=JBSWY3DPEHPK3PXP&counter=1") == .counterBased)
        #expect(OneTimePasswordSetup.problem(with: "otpauth-migration://offline?data=abc") == .transferCode)
    }

    @Test func readsTheLinkFromAQRCode() throws {
        let link = "otpauth://totp/Example:me@example.com?secret=JBSWY3DPEHPK3PXP&issuer=Example"
        #expect(try OneTimePasswordSetup.read(imageData: png(qr: link)) == link)
        #expect(throws: OneTimePasswordSetup.Problem.otherQRCode) { try OneTimePasswordSetup.read(imageData: png(qr: "https://example.com")) }
        #expect(throws: OneTimePasswordSetup.Problem.transferCode) { try OneTimePasswordSetup.read(imageData: png(qr: "otpauth-migration://offline?data=abc")) }
        #expect(throws: OneTimePasswordSetup.Problem.noQRCode) { try OneTimePasswordSetup.read(imageData: png(qr: nil)) }
        #expect(throws: OneTimePasswordSetup.Problem.notAnImage) { try OneTimePasswordSetup.read(imageData: Data("no".utf8)) }
    }

    private func png(qr text: String?) throws -> Data {
        let context = try #require(CGContext(data: nil, width: 400, height: 400, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 400))
        if let text {
            let filter = try #require(CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data(text.utf8)]))
            let output = try #require(filter.outputImage)
            let code = try #require(CIContext().createCGImage(output, from: output.extent))
            context.interpolationQuality = .none
            context.draw(code, in: CGRect(x: 50, y: 50, width: 300, height: 300))
        }
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }
}

struct ItemEditingTests {
    let username = ItemField(label: "username", kind: .text, purpose: .username)
    let password = ItemField(label: "password", kind: .concealed, purpose: .password)
    let site = ItemField(label: "website", kind: .url)
    let date = ItemField(label: "expires", kind: .date)
    let extra = ItemField(label: "extra", kind: .text)

    private var details: ItemDetails {
        ItemDetails(sections: [ItemSection(fields: [username, password, site, date]), ItemSection(title: "More", fields: [extra]), ItemSection(title: "Last")])
    }

    private func labels(_ details: ItemDetails) -> [[String]] { details.sections.map { $0.fields.map(\.label) } }

    @Test func fieldsMoveWithinAndBetweenSections() {
        var item = details
        item.sections.moveField(date.id, onto: site.id)
        #expect(labels(item)[0] == ["username", "password", "expires", "website"])
        item.sections.moveField(date.id, onto: site.id)
        #expect(labels(item)[0] == ["username", "password", "website", "expires"])
        item.sections.moveField(date.id, onto: extra.id)
        #expect(labels(item) == [["username", "password", "website"], ["expires", "extra"], []])
        item.sections.moveField(date.id, toEndOf: item.sections[2].id)
        #expect(labels(item)[2] == ["expires"])
        item.sections.moveField(date.id, toEndOf: item.sections[2].id)
        #expect(labels(item)[2] == ["expires"])
    }

    @Test func theMainFieldsStayOnTop() {
        var item = details
        item.sections.moveField(extra.id, onto: username.id)
        #expect(labels(item)[0] == ["username", "password", "extra", "website", "expires"])
        let before = item
        item.sections.moveField(username.id, onto: site.id)
        item.sections.moveField(password.id, by: 1)
        #expect(item == before)
        item.sections.moveSection(item.sections[1].id, onto: item.sections[0].id)
        item.sections.moveSection(item.sections[0].id, by: 1)
        #expect(item == before)
        item.sections.moveSection(item.sections[2].id, by: -1)
        #expect(item.sections.map(\.title) == ["", "Last", "More"])
    }

    @Test func steppingReachesEverySection() {
        var item = details
        item.sections.moveField(site.id, by: -1) // under the password already
        #expect(labels(item)[0] == ["username", "password", "website", "expires"])
        item.sections.moveField(date.id, by: 1)
        #expect(labels(item)[1] == ["expires", "extra"])
        item.sections.moveField(date.id, by: 1)
        #expect(labels(item)[1] == ["extra", "expires"])
        item.sections.moveField(date.id, by: 1)
        #expect(labels(item)[2] == ["expires"])
        let end = item
        item.sections.moveField(date.id, by: 1)
        #expect(item == end)
        item.sections.moveField(date.id, by: -1)
        #expect(labels(item)[1] == ["extra", "expires"])
    }

    @Test func questionsKeepToTheirSection() {
        var item = details
        let first = item.addSecurityQuestion(), second = item.addSecurityQuestion()
        #expect(item.sections.count == 4 && item.sections[3].fields.map(\.id) == [first, second])
        #expect(item.sections[3].fields.allSatisfy { $0.kind == .concealed })
        let before = item
        item.sections.moveField(first, onto: extra.id)
        item.sections.moveField(first, by: -1)
        item.sections.moveField(extra.id, onto: first)
        #expect(item == before)
        item.removeField(first)
        item.removeField(second)
        #expect(item.sections.count == 3)
    }

    @Test func removingTheDateRemovesItsReminder() {
        var item = details
        item.expiryAlert = ExpiryAlert(fieldID: date.id, leadDays: 30)
        item.removeField(site.id)
        #expect(item.expiryAlert != nil)
        item.removeField(date.id)
        #expect(item.expiryAlert == nil)
    }

    @Test func tidyingDropsOnlyWhatIsEmpty() {
        let start = details
        var item = start
        item.sections.append(ItemSection())
        _ = item.addSecurityQuestion()
        item.location = ItemLocation(label: "home", address: " ")
        item.tidy()
        #expect(item == start)
        item.location = ItemLocation(address: "Main Street 1")
        item.tidy()
        #expect(item.location?.address == "Main Street 1")
    }

    @Test func tidyingDropsUnnamedEmptyFieldsButKeepsFilesAndMainFields() {
        var item = details
        let file = ItemField(label: "", kind: .file), named = ItemField(label: "x", kind: .text), filled = ItemField(label: "", kind: .text, value: "1")
        item.sections[1].fields += [ItemField(label: " ", kind: .url), file, named, filled]
        item.sections[0].fields[0].label = ""
        item.sections.append(ItemSection(fields: [ItemField(label: "", kind: .text)])) // nothing left in it
        item.tidy()
        #expect(item.sections.count == 3)
        #expect(item.sections[1].fields.map(\.id) == [extra.id, file.id, named.id, filled.id])
        #expect(item.sections[0].fields.map(\.id) == [username.id, password.id, site.id, date.id])
    }

    @Test func theFirstSectionMovesUnlessItHoldsMainFields() {
        var plain = [ItemSection(title: "A"), ItemSection(title: "B")]
        plain.moveSection(plain[0].id, by: 1)
        #expect(plain.map(\.title) == ["B", "A"])
        var item = [ItemSection(title: "A"), ItemSection(title: "Main", fields: [password]), ItemSection(title: "C")]
        item.moveSection(item[2].id, by: -1) // main fields further down, as imported
        #expect(item.map(\.title) == ["A", "C", "Main"])
        item.moveSection(item[2].id, by: -1)
        item.moveSection(item[1].id, by: -1)
        #expect(item.map(\.title) == ["Main", "A", "C"])
        item.moveSection(item[1].id, by: -1)
        #expect(item.map(\.title) == ["Main", "A", "C"])
    }

    @Test func sshDetailsAreReadOnlyOnlyWithAPrivateKey() throws {
        var item = VaultItem(vaultID: "v")
        item.overview.category = .sshKey
        item.details = ItemDetails(sections: CategoryTemplates.template(for: .sshKey))
        func derived() -> [ItemField] { item.details.sections.flatMap(\.fields).filter(item.isDerivedFromSSHKey) }
        #expect(derived().count == 3)
        let publicKey = try #require(derived().first { $0.label.lowercased() == "public key" })
        item.details.updateField(publicKey.id) { $0.value = "ssh-ed25519 AAAA" }
        #expect(!derived().contains { $0.id == publicKey.id }) // typed or imported without the key
        try item.details.setSSHKey(SSHKey.generate(.ed25519, comment: ""))
        #expect(derived().count == 3)
        let own = ItemField(label: "fingerprint", kind: .text, value: "mine")
        item.details.add(own, to: nil)
        #expect(!item.isDerivedFromSSHKey(own))
        item.overview.category = .login
        #expect(derived().isEmpty)
    }

    @Test func filesFillTheEmptyFieldFirst() {
        var document = ItemDetails(sections: CategoryTemplates.template(for: .document))
        let first = document.addFileField(to: nil, taken: []), second = document.addFileField(to: nil, taken: [first])
        #expect(first != second && document.sections.count == 1 && document.sections[0].fields.count == 2)
        var note = ItemDetails()
        #expect(note.addFileField(to: nil, taken: []) == note.sections.first?.fields.first?.id)
    }
}

struct GeneratorOfferTests {
    /// Every built-in field with a password of the user's own choosing, and nothing else.
    @Test func onlyWherePasswordsAreChosen() {
        let offered = Category.allCases.flatMap { category in
            CategoryTemplates.template(for: category).flatMap(\.fields).filter(category.offersGenerator).map { "\(category.rawValue): \($0.label)" }
        }
        #expect(Set(offered) == [
            "login: password", "password: password", "cryptoWallet: password", "database: password",
            "emailAccount: password", "server: password", "server: console password",
            "wirelessRouter: base station password", "wirelessRouter: wireless network password", "wirelessRouter: attached storage password",
        ])
    }

    @Test func fieldsTheUserAdded() {
        #expect(Category.login.offersGenerator(for: ItemField(label: "", kind: .concealed)))
        #expect(Category.creditCard.offersGenerator(for: ItemField(label: "online password", kind: .concealed)))
        #expect(!Category.creditCard.offersGenerator(for: ItemField(label: "second PIN", kind: .concealed)))
        #expect(!Category.login.offersGenerator(for: ItemField(label: "password", kind: .otp)))
        #expect(!Category.login.offersGenerator(for: ItemField(label: "API key", kind: .concealed)))
    }
}

struct EditingListTests {
    @Test func tagsAreAddedOnce() {
        #expect(TagEditing.adding("work, Home ,", to: ["Work"], known: ["home", "Trips"]) == ["Work", "home"])
        #expect(TagEditing.adding(" / ", to: [], known: []) == [])
        #expect(TagEditing.suggestions(for: "tr", tags: ["Trips"], known: ["Extra", "Trips", "Travel"]) == ["Travel", "Extra"])
        #expect(TagEditing.suggestions(for: "", tags: ["a"], known: ["a", "b"]) == ["b"])
    }

    @Test func sitesAreFound() {
        #expect(PopularSite.search("git").map(\.name) == ["GitHub", "GitLab"])
        #expect(PopularSite.search("web").map(\.name) == ["Amazon Web Services"])
        #expect(PopularSite.search("github.com").map(\.host) == ["github.com"])
        #expect(PopularSite.search("www.example.co.uk").first == PopularSite(name: "Example", host: "example.co.uk"))
        #expect(PopularSite.search("g").isEmpty)
        #expect(PopularSite.search("zzzz").isEmpty)
        #expect(Set(PopularSite.all.map(\.host)).count == PopularSite.all.count)
        #expect(PopularSite.all.allSatisfy { SiteMatcher.webURL($0.url) != nil })
    }

    @Test func providersOwnTheirLogins() {
        var item = ItemOverview(title: "x")
        item.urls = ["https://accounts.google.com/login"]
        #expect(SignInProvider.all.filter { $0.owns(item) }.map(\.name) == ["Google"])
        item.category = .password
        #expect(!SignInProvider.all.contains { $0.owns(item) })
    }

    @Test func placesAreReadFromLinks() {
        func place(_ text: String) -> [Double]? {
            var location = ItemLocation()
            location.setAddress(text)
            #expect(location.address == text)
            return location.latitude.flatMap { lat in location.longitude.map { [lat, $0] } }
        }
        #expect(place("52.37, 4.89") == [52.37, 4.89])
        #expect(place("https://maps.apple.com/?ll=52.37,4.89&q=Home") == [52.37, 4.89])
        #expect(place("https://www.google.com/maps/@-33.86,151.2,15z") == [-33.86, 151.2])
        #expect(place("geo:52.37,4.89;u=35") == [52.37, 4.89])
        #expect(place("Main Street 1, 12") == nil)
        #expect(place("95, 200") == nil)
    }

    @Test func aCropStaysInsideThePicture() {
        var crop = SquareCrop(image: CGSize(width: 400, height: 200))
        #expect(crop.rect == CGRect(x: 100, y: 0, width: 200, height: 200))
        crop.move(to: CGPoint(x: -50, y: 900))
        #expect(crop.rect == CGRect(x: 0, y: 0, width: 200, height: 200))
        crop.zoom = 2
        crop.move(to: CGPoint(x: 400, y: 200))
        #expect(crop.rect == CGRect(x: 300, y: 100, width: 100, height: 100))
        crop.zoom = 0
        #expect(crop.rect == CGRect(x: 200, y: 0, width: 200, height: 200))
    }
}

struct SmartPasswordTests {
    @Test func meetsTheUsualRules() {
        let passwords = (0..<500).map { _ in PasswordGenerator.smart() }
        #expect(Set(passwords).count == 500)
        for password in passwords {
            #expect(password.count == 20)
            #expect(password.first!.isLetter && password.last!.isLetter)
            #expect(password.contains(where: \.isLowercase) && password.contains(where: \.isUppercase) && password.contains(where: \.isNumber))
            #expect(password.count { "-_.!@*".contains($0) } == 2)
            #expect(!password.contains { "0Oo1lI".contains($0) })
        }
    }
}
