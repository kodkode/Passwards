import Testing
import Foundation
@testable import PasswardsCore

@Suite("Password generator")
struct GeneratorTests {
    @Test func randomRespectsLengthAndCharsets() {
        for length in [8, 20, 50, 100] {
            let pw = PasswordGenerator.random(.init(length: length, includeNumbers: true, includeSymbols: true))
            #expect(pw.count == length)
            #expect(pw.contains { $0.isNumber })
            #expect(pw.contains { !$0.isLetter && !$0.isNumber })
        }
        let lettersOnly = PasswordGenerator.random(.init(length: 30, includeNumbers: false, includeSymbols: false))
        #expect(lettersOnly.allSatisfy { $0.isLetter })
    }

    @Test func lengthIsClamped() {
        #expect(PasswordGenerator.random(.init(length: 2)).count == 8)
        #expect(PasswordGenerator.random(.init(length: 500)).count == 100)
    }

    @Test func memorablePassphrases() {
        let pw = PasswordGenerator.memorable(.init(wordCount: 4, separator: .periods, capitalize: false, fullWords: true))
        let words = pw.split(separator: ".") // a few words contain "-"
        #expect(words.count == 4)
        #expect(words.allSatisfy { Wordlist.words.contains(String($0)) })

        let capitalized = PasswordGenerator.memorable(.init(wordCount: 3, separator: .spaces, capitalize: true, fullWords: true))
        #expect(capitalized.split(separator: " ").allSatisfy { $0.first!.isUppercase })
    }

    @Test func wordlistLoaded() {
        #expect(Wordlist.words.count == 7776)
    }

    @Test func memorableDegradesWhenWordlistInadequate() {
        // If the bundled list ever failed to load, a passphrase must NOT fall
        // back to a tiny guessable word set — it degrades to a strong random
        // password (length 24) instead.
        let degraded = PasswordGenerator.memorable(
            .init(wordCount: 4, separator: .hyphens), wordlist: ["correct", "horse", "battery", "staple"])
        #expect(degraded.count == 24)
        // The real list still yields a proper multi-word passphrase.
        let real = PasswordGenerator.memorable(.init(wordCount: 4, separator: .periods))
        #expect(real.split(separator: ".").count == 4)
    }

    @Test func pinIsNumeric() {
        for length in [3, 6, 12] {
            let pin = PasswordGenerator.pin(length: length)
            #expect(pin.count == length)
            #expect(pin.allSatisfy { $0.isNumber })
        }
    }

    @Test("PINs anyone would guess are never suggested")
    func obviousPINs() {
        for pin in ["111", "123", "1234", "4321", "7890", "2468", "0000", "1212", "1122", "1221", "2580", "1987", "2026",
                    "123456", "654321", "123123", "121212", "112233", "123321", "147258", "19900101", "01011990"] {
            #expect(PasswordGenerator.isObviousPIN(pin), "\(pin)")
        }
        for pin in ["4071", "830274", "59170364", "927"] { #expect(!PasswordGenerator.isObviousPIN(pin), "\(pin)") }
        for length in 3...12 {
            for _ in 0..<200 { #expect(!PasswordGenerator.isObviousPIN(PasswordGenerator.pin(length: length))) }
        }
    }

    @Test("History is sealed on disk and unreadable while locked")
    func history() async throws {
        let env = try await TestEnvironment.make()
        let store = GeneratorHistoryStore(database: env.database, keyStore: env.keyStore)
        #expect(try await store.load().isEmpty)

        var list: [GeneratedPassword] = []
        for i in 0..<30 { list = GeneratorHistoryStore.adding("secret-\(i)", to: list) }
        list = GeneratorHistoryStore.adding("secret-20", to: list)
        #expect(list.count == GeneratorHistoryStore.limit)
        #expect(list.map(\.value).prefix(3) == ["secret-20", "secret-29", "secret-28"])
        #expect(Set(list.map(\.value)).count == list.count)

        try await store.save(list)
        let blob = try #require(try await env.database.syncMetaValue(key: GeneratorHistoryStore.key))
        #expect(!String(decoding: blob, as: UTF8.self).contains("secret"))
        #expect(try await store.load().map(\.value) == list.map(\.value))

        let key = try #require(await env.keyStore.masterKey)
        await env.keyStore.lock()
        await #expect(throws: (any Error).self) { try await store.load() }
        await #expect(throws: (any Error).self) { try await store.save(list) }
        await env.keyStore.setMasterKey(key)
        try await store.clear()
        #expect(try await store.load().isEmpty)
    }

    @Test func uniqueness() {
        let passwords = (0..<100).map { _ in PasswordGenerator.random(.init(length: 20)) }
        #expect(Set(passwords).count == 100)
    }
}

@Suite("Password strength")
struct StrengthTests {
    @Test func commonPasswordsScoreTerrible() {
        #expect(PasswordStrength.commonPasswords.count > 90_000)
        #expect(PasswordStrength.score("123456") == .terrible)
        #expect(PasswordStrength.score("password") == .terrible)
        #expect(PasswordStrength.score("qwerty") == .terrible)
    }

    @Test func generatedPasswordsScoreHighly() {
        #expect(PasswordStrength.score(PasswordGenerator.random(.init(length: 20))) == .excellent)
        #expect(PasswordStrength.score(PasswordGenerator.memorable(.init(wordCount: 5))) >= .good)
    }

    @Test("Word passwords are rated by word, not by letter")
    func wordEntropy() {
        // Four words in the list have a hyphen ("t-shirt") and would count as two.
        let words = { (count: Int, separator: PasswordGenerator.Separator, full: Bool) -> String in
            while true {
                let password = PasswordGenerator.memorable(.init(wordCount: count, separator: separator, capitalize: true, fullWords: full))
                if password.split(whereSeparator: { !$0.isLetter }).count == count { return password }
            }
        }
        for _ in 0..<20 {
            #expect(abs(PasswordStrength.entropy(of: words(5, .hyphens, true)) - 5 * log2(7776)) < 0.01)
            let short = PasswordStrength.entropy(of: words(5, .hyphens, false))
            #expect((50..<60).contains(short))
            #expect(PasswordStrength.score(words(3, .spaces, true)) <= .weak)
            #expect(PasswordStrength.score(words(4, .hyphens, true)) == .fair)
            #expect(PasswordStrength.score(words(7, .hyphens, true)) == .excellent)
        }
        #expect(PasswordStrength.wordEntropy(of: "zk9!Lm#qR2vX$5") == nil)
        #expect(PasswordStrength.wordEntropy(of: "1234") == nil)
        #expect(PasswordStrength.Score.excellent.label == "Fantastic")
    }

    @Test func gradient() {
        #expect(PasswordStrength.score("") == .terrible)
        #expect(PasswordStrength.score("aaaaaaaaaaaa") == .terrible)
        #expect(PasswordStrength.score("zk9!Lm") < PasswordStrength.score("zk9!Lm#qR2vX$5"))
    }
}
