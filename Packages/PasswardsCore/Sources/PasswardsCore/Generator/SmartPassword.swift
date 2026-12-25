extension PasswordGenerator {
    /// A strong password that nearly every website accepts: 20 characters that start
    /// and end with a letter, with capitals, digits and two common symbols, and without
    /// characters that look alike (0 O o, 1 l I).
    public static func smart() -> String {
        let lower = Array("abcdefghijkmnpqrstuvwxyz"), upper = Array("ABCDEFGHJKLMNPQRSTUVWXYZ"), numbers = Array("23456789")
        while true {
            var characters = (0..<20).map { _ in SecureRandom.element(of: lower + upper + numbers) }
            let first = 4 + SecureRandom.int(below: 5), second = 11 + SecureRandom.int(below: 5)
            for place in [first, second] { characters[place] = SecureRandom.element(of: Array("-_.!@*")) }
            func count(_ set: [Character]) -> Int { characters.count { set.contains($0) } }
            if characters[0].isLetter, characters[19].isLetter, count(lower) > 1, count(upper) > 1, count(numbers) > 1 {
                return String(characters)
            }
        }
    }
}
