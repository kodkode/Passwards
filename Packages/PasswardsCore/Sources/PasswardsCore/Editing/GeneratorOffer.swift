extension Category {
    /// Whether the editor offers the password generator for `field`. Only where the
    /// user picks the value: a card number, a PIN, or the key of a one-time password
    /// comes from someone else, and replacing it would lose it.
    public func offersGenerator(for field: ItemField) -> Bool {
        guard field.kind == .concealed else { return false }
        let label = field.label.lowercased()
        if label.contains("password") || label.contains("passphrase") { return true }
        let words = Set(label.split { !$0.isLetter }.map(String.init))
        guard words.isDisjoint(with: Self.issuedWords) else { return false }
        if field.purpose == .password { return holdsPassword }
        // A field the user added, not one of this category's own.
        return !CategoryTemplates.template(for: self).flatMap(\.fields).contains { $0.label.lowercased() == label }
    }

    private static let issuedWords: Set<String> = [
        "pin", "number", "cvv", "cvc", "cvv2", "code", "id", "iban", "swift", "ssn", "key", "token", "phrase", "seed", "secret",
    ]
}
