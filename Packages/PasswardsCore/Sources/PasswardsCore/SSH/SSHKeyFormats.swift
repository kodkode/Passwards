import CommonCrypto
import CryptoKit
import Foundation

/// Why pasted or imported text can't be used as an SSH key. The descriptions are
/// shown to the user.
public enum SSHKeyError: LocalizedError, Equatable {
    case notAPrivateKey
    case publicKeyOnly
    case puttyFormat
    case needsPassphrase
    case wrongPassphrase
    case unsupportedKeyType(String)
    case unsupportedEncryption(String)
    case damaged

    public var errorDescription: String? {
        switch self {
        case .notAPrivateKey:
            "This isn’t an SSH private key. It should start with “-----BEGIN” and include every line up to “-----END”."
        case .publicKeyOnly:
            "This is a public key. Import the private key instead: the file of the same name without “.pub”."
        case .puttyFormat:
            "This is a PuTTY key. In PuTTYgen, use Conversions, then Export OpenSSH key, and import that file."
        case .needsPassphrase: "This key is protected by a passphrase."
        case .wrongPassphrase: "That passphrase doesn’t open this key."
        case .unsupportedKeyType(let type):
            "Keys of type “\(type)” aren’t supported. Use Ed25519, RSA, or ECDSA."
        case .unsupportedEncryption(let name):
            "This key is encrypted with “\(name)”, which isn’t supported. Remove its passphrase with “ssh-keygen -p -f <file>”, then import it."
        case .damaged: "This key is damaged or incomplete."
        }
    }
}

extension SSHKey {
    /// Reads a private key from pasted text or a file's contents. Accepts OpenSSH,
    /// PKCS#1, PKCS#8 and SEC1 (EC) keys, with or without a passphrase.
    ///
    /// Throws `SSHKeyError.needsPassphrase` when one is required: ask for it, then
    /// call again. A passphrase makes this slow on purpose, so call it off the main actor.
    public static func parse(_ text: String, passphrase: String? = nil) throws(SSHKeyError) -> SSHKey {
        do {
            return try parse(PEM(text), passphrase: passphrase.map { Data($0.utf8) })
        } catch let error as SSHKeyError {
            throw error
        } catch SSHWireError.unsupportedKeyType(let type) {
            throw .unsupportedKeyType(type)
        } catch {
            throw .damaged
        }
    }

    private static func parse(_ pem: PEM, passphrase: Data?) throws -> SSHKey {
        switch pem.label {
        case "OPENSSH PRIVATE KEY": return try parseOpenSSH(pem.body, passphrase: passphrase)
        case "RSA PRIVATE KEY": return try pkcs1(pem.decrypted(passphrase))
        case "EC PRIVATE KEY": return try sec1(pem.decrypted(passphrase), algorithm: nil)
        case "PRIVATE KEY": return try pkcs8(pem.body)
        case "ENCRYPTED PRIVATE KEY": return try pkcs8(PBES2.decrypt(pem.body, passphrase: passphrase))
        case "DSA PRIVATE KEY": throw SSHKeyError.unsupportedKeyType("DSA")
        case let label where label.hasSuffix("PUBLIC KEY"): throw SSHKeyError.publicKeyOnly
        default: throw SSHKeyError.notAPrivateKey
        }
    }

    // MARK: OpenSSH

    private static let magic = Data("openssh-key-v1\0".utf8)

    private static func parseOpenSSH(_ raw: Data, passphrase: Data?) throws -> SSHKey {
        guard raw.starts(with: magic) else { throw SSHWireError.malformedKey }
        var reader = SSHWireReader(raw.dropFirst(magic.count))
        let cipherName = try reader.readStringUTF8()
        let kdf = try reader.readStringUTF8()
        var kdfOptions = SSHWireReader(try reader.readString())
        guard try reader.readUInt32() == 1 else { throw SSHWireError.malformedKey }
        _ = try reader.readString() // the public key; derived from the private one instead
        var section = try reader.readString()

        if cipherName != "none" {
            guard let cipher = SSHCipher(openSSHName: cipherName) else {
                throw SSHKeyError.unsupportedEncryption(cipherName)
            }
            guard kdf == "bcrypt" else { throw SSHKeyError.unsupportedEncryption(kdf) }
            guard let passphrase, !passphrase.isEmpty else { throw SSHKeyError.needsPassphrase }
            let salt = try kdfOptions.readString()
            let rounds = try kdfOptions.readUInt32()
            // The cap keeps a crafted file from hanging the app.
            guard !salt.isEmpty, (1...2048).contains(rounds) else { throw SSHWireError.malformedKey }
            let secret = BcryptPBKDF.derive(passphrase: passphrase, salt: salt, rounds: Int(rounds),
                                            count: cipher.keyLength + cipher.ivLength)
            section = try cipher.decrypt(section, key: secret.prefix(cipher.keyLength),
                                         iv: secret.suffix(cipher.ivLength), tag: reader.remaining)
        }

        var priv = SSHWireReader(section)
        guard try priv.readUInt32() == priv.readUInt32() else {
            throw cipherName == "none" ? SSHKeyError.damaged : .wrongPassphrase
        }
        let keyType = try priv.readStringUTF8()
        switch Algorithm(rawValue: keyType) {
        case .ed25519:
            _ = try priv.readString()
            let seedAndPublic = try priv.readString()
            guard seedAndPublic.count == 64 else { throw SSHWireError.malformedKey }
            return try .ed25519(seed: seedAndPublic.prefix(32), comment: priv.readStringUTF8())
        case .ecdsaP256, .ecdsaP384, .ecdsaP521:
            _ = try priv.readString() // curve name
            _ = try priv.readString() // public point
            let scalar = try priv.readString()
            return try .ecdsa(Algorithm(rawValue: keyType)!, scalar: scalar, comment: priv.readStringUTF8())
        case .rsa:
            let n = try priv.readString(), e = try priv.readString(), d = try priv.readString()
            let iqmp = try priv.readString(), p = try priv.readString(), q = try priv.readString()
            return try .rsa(n: n, e: e, d: d, p: p, q: q, iqmp: iqmp, comment: priv.readStringUTF8())
        case nil:
            throw SSHWireError.unsupportedKeyType(keyType)
        }
    }

    /// The key as an OpenSSH private-key file, encrypted when a passphrase is
    /// given. Slow with a passphrase: call it off the main actor.
    public func openSSHPrivateKey(passphrase: String? = nil) throws -> String {
        var section = SSHWireWriter()
        let check = UInt32.random(in: .min ... .max)
        section.writeUInt32(check)
        section.writeUInt32(check)
        var publicFields = SSHWireReader(publicKeyBlob)
        section.writeString(try publicFields.readString()) // key type
        switch material {
        case .raw(let secret) where algorithm == .ed25519:
            let publicKey = try publicFields.readString()
            section.writeString(publicKey)
            section.writeString(secret + publicKey)
        case .raw(let secret):
            section.writeString(try publicFields.readString()) // curve name
            section.writeString(try publicFields.readString()) // public point
            section.writeMPInt(secret)
        case .rsa(let n, let e, let d, let p, let q, let iqmp):
            for number in [n, e, d, iqmp, p, q] { section.writeMPInt(number) }
        }
        section.writeString(comment)

        let secret = passphrase.map { Data($0.utf8) } ?? Data()
        let cipher = secret.isEmpty ? nil : SSHCipher(openSSHName: "aes256-ctr")
        var padding: UInt8 = 1
        while section.data.count % (cipher == nil ? 8 : 16) != 0 {
            section.writeByte(padding)
            padding += 1
        }

        var file = SSHWireWriter()
        file.append(Self.magic)
        if let cipher {
            let salt = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })
            let rounds: UInt32 = 24 // what ssh-keygen uses
            let derived = BcryptPBKDF.derive(passphrase: secret, salt: salt, rounds: Int(rounds),
                                             count: cipher.keyLength + cipher.ivLength)
            var options = SSHWireWriter()
            options.writeString(salt)
            options.writeUInt32(rounds)
            file.writeString("aes256-ctr")
            file.writeString("bcrypt")
            file.writeString(options.data)
            file.writeUInt32(1)
            file.writeString(publicKeyBlob)
            file.writeString(try cipher.crypt(section.data, key: derived.prefix(cipher.keyLength),
                                              iv: derived.suffix(cipher.ivLength), encrypt: true))
        } else {
            file.writeString("none")
            file.writeString("none")
            file.writeString("")
            file.writeUInt32(1)
            file.writeString(publicKeyBlob)
            file.writeString(section.data)
        }
        return PEM.text(label: "OPENSSH PRIVATE KEY", body: file.data)
    }

    // MARK: PKCS#1, SEC1, PKCS#8

    static func pkcs1(_ der: Data) throws -> SSHKey {
        var fields = try DERReader.root(der)
        _ = try fields.integer() // version
        let n = try fields.integer(), e = try fields.integer(), d = try fields.integer()
        let p = try fields.integer(), q = try fields.integer()
        _ = try fields.integer() // d mod p-1
        _ = try fields.integer() // d mod q-1
        return try .rsa(n: n, e: e, d: d, p: p, q: q, iqmp: fields.integer(), comment: "")
    }

    /// Names the curve in a key's parameters. macOS's own ssh-keygen spells the whole
    /// curve out instead of naming it; the prime then tells which one it is.
    private static func curve(_ parameters: DERReader) throws -> Algorithm {
        var reader = parameters
        if reader.nextTag == 0x06 {
            switch try reader.read(tag: 0x06) {
            case Data([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07]): return .ecdsaP256
            case Data([0x2B, 0x81, 0x04, 0x00, 0x22]): return .ecdsaP384
            case Data([0x2B, 0x81, 0x04, 0x00, 0x23]): return .ecdsaP521
            default: throw SSHWireError.unsupportedKeyType("EC")
            }
        }
        var fields = try reader.sequence()
        _ = try fields.integer() // version
        var field = try fields.sequence()
        _ = try field.read(tag: 0x06)
        func repeated(_ byte: UInt8, _ count: Int) -> Data { Data(repeating: byte, count: count) }
        switch Data(try field.integer().drop { $0 == 0 }) {
        case repeated(0xFF, 4) + [0, 0, 0, 1] + repeated(0, 12) + repeated(0xFF, 12): return .ecdsaP256
        case repeated(0xFF, 31) + [0xFE] + repeated(0xFF, 4) + repeated(0, 8) + repeated(0xFF, 4): return .ecdsaP384
        case [0x01] + repeated(0xFF, 65): return .ecdsaP521
        default: throw SSHWireError.unsupportedKeyType("EC")
        }
    }

    private static func sec1(_ der: Data, algorithm: Algorithm?) throws -> SSHKey {
        var fields = try DERReader.root(der)
        _ = try fields.integer() // version
        let scalar = try fields.read(tag: 0x04)
        let algorithm = try algorithm ?? curve(DERReader(fields.read(tag: 0xA0)))
        return try .ecdsa(algorithm, scalar: scalar, comment: "")
    }

    private static func pkcs8(_ der: Data) throws -> SSHKey {
        var fields = try DERReader.root(der)
        _ = try fields.integer() // version
        var algorithm = try fields.sequence()
        let oid = try algorithm.read(tag: 0x06)
        let key = try fields.read(tag: 0x04)
        switch oid {
        case Data([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01]): return try pkcs1(key)
        case Data([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01]): return try sec1(key, algorithm: curve(algorithm))
        case Data([0x2B, 0x65, 0x70]):
            var inner = DERReader(key)
            return try .ed25519(seed: inner.read(tag: 0x04), comment: "")
        default: throw SSHWireError.unsupportedKeyType("PKCS#8")
        }
    }
}

// MARK: - PEM

private struct PEM {
    let label: String
    let body: Data
    /// `DEK-Info` of an old-style encrypted key, e.g. "AES-128-CBC,0A1B…".
    private let encryption: String?

    init(_ text: String) throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let begin = trimmed.range(of: "-----BEGIN "),
              let labelEnd = trimmed.range(of: "-----", range: begin.upperBound..<trimmed.endIndex),
              let end = trimmed.range(of: "-----END \(trimmed[begin.upperBound..<labelEnd.lowerBound])-----",
                                      range: labelEnd.upperBound..<trimmed.endIndex) else {
            if trimmed.hasPrefix("PuTTY-User-Key-File") { throw SSHKeyError.puttyFormat }
            let isPublic = ["ssh-", "ecdsa-", "sk-"].contains { trimmed.hasPrefix($0) }
            throw isPublic ? SSHKeyError.publicKeyOnly : .notAPrivateKey
        }
        label = String(trimmed[begin.upperBound..<labelEnd.lowerBound])
        // Old-style encrypted keys carry "Name: value" lines before the data.
        var base64 = ""
        var encryption: String?
        var isEncrypted = false
        for line in trimmed[labelEnd.upperBound..<end.lowerBound].split(whereSeparator: \.isNewline) {
            if line.hasPrefix("DEK-Info:") {
                encryption = line.dropFirst("DEK-Info:".count).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("Proc-Type:") {
                isEncrypted = line.contains("ENCRYPTED")
            } else {
                // Drop all whitespace: pasting into a one-line field loses the line breaks.
                base64 += line.filter { !$0.isWhitespace }
            }
        }
        guard let data = Data(base64Encoded: base64), encryption != nil || !isEncrypted else {
            throw SSHWireError.malformedKey
        }
        body = data
        self.encryption = encryption
    }

    /// The DER inside, undoing OpenSSL's old encryption if it was used.
    func decrypted(_ passphrase: Data?) throws -> Data {
        guard let encryption else { return body }
        let parts = encryption.split(separator: ",").map(String.init)
        guard parts.count == 2, let iv = Data(hex: parts[1]) else { throw SSHWireError.malformedKey }
        guard let cipher = SSHCipher(dekName: parts[0]) else { throw SSHKeyError.unsupportedEncryption(parts[0]) }
        guard iv.count == cipher.ivLength else { throw SSHWireError.malformedKey }
        guard let passphrase, !passphrase.isEmpty else { throw SSHKeyError.needsPassphrase }
        var key = Data(), last = Data()
        while key.count < cipher.keyLength {
            last = Data(Insecure.MD5.hash(data: last + passphrase + iv.prefix(8)))
            key += last
        }
        return try cipher.decryptDER(body, key: key.prefix(cipher.keyLength), iv: iv)
    }

    static func text(label: String, body: Data) -> String {
        let base64 = Array(body.base64EncodedString())
        let lines = stride(from: 0, to: base64.count, by: 70).map { String(base64[$0..<min($0 + 70, base64.count)]) }
        return (["-----BEGIN \(label)-----"] + lines + ["-----END \(label)-----", ""]).joined(separator: "\n")
    }
}

private extension Data {
    init?(hex: String) {
        let digits = hex.compactMap(\.hexDigitValue)
        guard digits.count == hex.count, digits.count.isMultiple(of: 2) else { return nil }
        self.init(stride(from: 0, to: digits.count, by: 2).map { UInt8(digits[$0] << 4 | digits[$0 + 1]) })
    }
}

// MARK: - Encryption

/// The ciphers private-key files use, all from CommonCrypto and CryptoKit.
private struct SSHCipher {
    enum Mode { case ctr, cbc, gcm }
    let mode: Mode
    let algorithm: Int
    let keyLength: Int
    let ivLength: Int

    private init(_ mode: Mode, algorithm: Int = kCCAlgorithmAES, key: Int, iv: Int) {
        self.mode = mode
        self.algorithm = algorithm
        keyLength = key
        ivLength = iv
    }

    init?(openSSHName: String) {
        switch openSSHName {
        case "aes256-ctr": self.init(.ctr, key: 32, iv: 16)
        case "aes192-ctr": self.init(.ctr, key: 24, iv: 16)
        case "aes128-ctr": self.init(.ctr, key: 16, iv: 16)
        case "aes256-cbc": self.init(.cbc, key: 32, iv: 16)
        case "aes192-cbc": self.init(.cbc, key: 24, iv: 16)
        case "aes128-cbc": self.init(.cbc, key: 16, iv: 16)
        case "aes256-gcm@openssh.com": self.init(.gcm, key: 32, iv: 12)
        case "aes128-gcm@openssh.com": self.init(.gcm, key: 16, iv: 12)
        default: return nil
        }
    }

    init?(dekName: String) {
        switch dekName.uppercased() {
        case "AES-128-CBC": self.init(.cbc, key: 16, iv: 16)
        case "AES-192-CBC": self.init(.cbc, key: 24, iv: 16)
        case "AES-256-CBC": self.init(.cbc, key: 32, iv: 16)
        case "DES-EDE3-CBC": self.init(.cbc, algorithm: kCCAlgorithm3DES, key: 24, iv: 8)
        default: return nil
        }
    }

    init?(oid: Data) {
        let aes = Data([0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x01])
        switch oid {
        case aes + [0x02]: self.init(.cbc, key: 16, iv: 16)
        case aes + [0x16]: self.init(.cbc, key: 24, iv: 16)
        case aes + [0x2A]: self.init(.cbc, key: 32, iv: 16)
        case Data([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x03, 0x07]):
            self.init(.cbc, algorithm: kCCAlgorithm3DES, key: 24, iv: 8)
        default: return nil
        }
    }

    func decrypt(_ data: Data, key: Data, iv: Data, tag: Data) throws -> Data {
        guard mode == .gcm else { return try crypt(data, key: key, iv: iv, encrypt: false) }
        do {
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: iv), ciphertext: data, tag: tag)
            return try AES.GCM.open(box, using: SymmetricKey(data: key))
        } catch {
            throw SSHKeyError.wrongPassphrase
        }
    }

    /// CTR or CBC, without padding.
    func crypt(_ data: Data, key: Data, iv: Data, encrypt: Bool) throws -> Data {
        var cryptor: CCCryptorRef?
        let status = key.withUnsafeBytes { key in
            iv.withUnsafeBytes { iv in
                CCCryptorCreateWithMode(
                    CCOperation(encrypt ? kCCEncrypt : kCCDecrypt), CCMode(mode == .ctr ? kCCModeCTR : kCCModeCBC),
                    CCAlgorithm(algorithm), CCPadding(ccNoPadding), iv.baseAddress, key.baseAddress, key.count,
                    nil, 0, 0, 0, &cryptor)
            }
        }
        guard status == kCCSuccess, let cryptor else { throw SSHWireError.malformedKey }
        defer { CCCryptorRelease(cryptor) }
        var output = Data(count: data.count)
        var written = 0
        let result = output.withUnsafeMutableBytes { output in
            data.withUnsafeBytes { input in
                CCCryptorUpdate(cryptor, input.baseAddress, input.count, output.baseAddress, output.count, &written)
            }
        }
        guard result == kCCSuccess, written == data.count else { throw SSHWireError.malformedKey }
        return output
    }

    /// Decrypts a padded DER key. A wrong passphrase shows as bad padding or as
    /// something that isn't one complete DER sequence.
    func decryptDER(_ data: Data, key: Data, iv: Data) throws -> Data {
        let plain = try crypt(data, key: key, iv: iv, encrypt: false)
        guard let padding = plain.last.map(Int.init), (1...ivLength).contains(padding), padding < plain.count,
              plain.suffix(padding).allSatisfy({ Int($0) == padding }) else { throw SSHKeyError.wrongPassphrase }
        let der = Data(plain.dropLast(padding))
        guard (try? DERReader.root(der)) != nil else { throw SSHKeyError.wrongPassphrase }
        return der
    }
}

/// Passphrase-protected PKCS#8 (PBES2 with PBKDF2).
private enum PBES2 {
    static func decrypt(_ der: Data, passphrase: Data?) throws -> Data {
        var fields = try DERReader.root(der)
        var scheme = try fields.sequence()
        guard try scheme.read(tag: 0x06) == Data([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x05, 0x0D]) else {
            throw SSHKeyError.unsupportedEncryption("PKCS#8 (old)")
        }
        var parameters = try scheme.sequence()
        var kdf = try parameters.sequence()
        guard try kdf.read(tag: 0x06) == Data([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x05, 0x0C]) else {
            throw SSHKeyError.unsupportedEncryption("PKCS#8 (scrypt)")
        }
        var kdfFields = try kdf.sequence()
        let salt = try kdfFields.read(tag: 0x04)
        let roundBytes = try kdfFields.integer()
        guard roundBytes.count <= 4 else { throw SSHWireError.malformedKey }
        let rounds = roundBytes.reduce(0) { $0 << 8 | Int($1) }
        if kdfFields.nextTag == 0x02 { _ = try kdfFields.integer() } // key length, implied by the cipher
        var prf = CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1)
        if var digest = try? kdfFields.sequence() {
            let hmac = Data([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x02])
            switch try digest.read(tag: 0x06) {
            case hmac + [0x07]: break
            case hmac + [0x09]: prf = CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256)
            case hmac + [0x0A]: prf = CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA384)
            case hmac + [0x0B]: prf = CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA512)
            default: throw SSHKeyError.unsupportedEncryption("PKCS#8")
            }
        }
        var encryption = try parameters.sequence()
        guard let cipher = SSHCipher(oid: try encryption.read(tag: 0x06)) else {
            throw SSHKeyError.unsupportedEncryption("PKCS#8")
        }
        let iv = try encryption.read(tag: 0x04)
        let ciphertext = try fields.read(tag: 0x04)
        guard iv.count == cipher.ivLength, !salt.isEmpty, (1...10_000_000).contains(rounds) else {
            throw SSHWireError.malformedKey
        }
        guard let passphrase, !passphrase.isEmpty else { throw SSHKeyError.needsPassphrase }

        var key = Data(count: cipher.keyLength)
        let status = key.withUnsafeMutableBytes { key in
            salt.withUnsafeBytes { salt in
                passphrase.withUnsafeBytes { passphrase in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2), passphrase.bindMemory(to: CChar.self).baseAddress, passphrase.count,
                        salt.bindMemory(to: UInt8.self).baseAddress, salt.count, prf, UInt32(rounds),
                        key.bindMemory(to: UInt8.self).baseAddress, key.count)
                }
            }
        }
        guard status == kCCSuccess else { throw SSHWireError.malformedKey }
        return try cipher.decryptDER(ciphertext, key: key, iv: iv)
    }
}

// MARK: - DER

/// Reads the few ASN.1 DER shapes private keys are made of.
struct DERReader {
    private var data: Data

    init(_ data: Data) { self.data = Data(data) }

    var nextTag: UInt8? { data.first }

    mutating func read(tag: UInt8) throws -> Data {
        guard data.count >= 2, data[data.startIndex] == tag else { throw SSHWireError.malformedKey }
        var length = Int(data[data.startIndex + 1])
        var header = 2
        if length & 0x80 != 0 {
            let size = length & 0x7F
            guard (1...4).contains(size), data.count >= 2 + size else { throw SSHWireError.malformedKey }
            length = data.dropFirst(2).prefix(size).reduce(0) { $0 << 8 | Int($1) }
            header += size
        }
        guard data.count - header >= length else { throw SSHWireError.truncated }
        defer { data = Data(data.dropFirst(header + length)) }
        return Data(data.dropFirst(header).prefix(length))
    }

    mutating func integer() throws -> Data { try read(tag: 0x02) }

    mutating func sequence() throws -> DERReader { DERReader(try read(tag: 0x30)) }

    /// The fields of the sequence that `der` consists of.
    static func root(_ der: Data) throws -> DERReader {
        var reader = DERReader(der)
        return try reader.sequence()
    }
}
