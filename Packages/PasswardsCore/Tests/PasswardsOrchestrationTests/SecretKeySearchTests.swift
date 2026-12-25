import Testing
import PasswardsCore
@testable import PasswardsOrchestration

@Suite("Secret Key in a text")
struct SecretKeySearchTests {
    private let key = SecretKey(accountID: "ABC234", secret: "ZYXWVTSRQPNMKJHGFEDCBA9876")

    @Test func isFoundInAnEmergencyKitAndASetupCode() {
        #expect(SecretKey(foundIn: "Secret Key\n\(key.formatted)\nLetters and numbers only.") == key)
        #expect(SecretKey(foundIn: "passwards-setup://v1?email=a%2Bb@example.com&key=\(key.formatted)") == key)
        // Read from a photo: broken over two lines, with other dashes.
        #expect(SecretKey(foundIn: key.formatted.replacingOccurrences(of: "-", with: " – ").replacingOccurrences(of: "V", with: "V\n").lowercased()) == key)
    }

    @Test func nothingElseIsTakenForOne() {
        #expect(SecretKey(foundIn: "") == nil)
        #expect(SecretKey(foundIn: String(key.formatted.dropLast())) == nil)
        #expect(SecretKey(foundIn: key.formatted + "9") == nil)
        #expect(SecretKey(foundIn: "RC-ABCDE-FGHJK-MNPQR-STVWX-YZ234-56789") == nil)
    }
}
