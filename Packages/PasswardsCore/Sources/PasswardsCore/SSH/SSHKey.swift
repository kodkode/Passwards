import Foundation
import CryptoKit
import Security

/// An SSH key: the public-key blob and the private material. It can sign an SSH
/// challenge and describe itself (`fingerprintSHA256`, `typeDescription`,
/// `authorizedKeyLine`).
///
/// Ed25519 and ECDSA (P-256/384/521) use CryptoKit, RSA the Security framework.
/// Get one from `generate` or `parse` (see SSHKeyFormats.swift).
public struct SSHKey: Sendable, Equatable {
    public enum Algorithm: String, Sendable {
        case ed25519 = "ssh-ed25519"
        case ecdsaP256 = "ecdsa-sha2-nistp256"
        case ecdsaP384 = "ecdsa-sha2-nistp384"
        case ecdsaP521 = "ecdsa-sha2-nistp521"
        case rsa = "ssh-rsa"
    }

    enum Material: Sendable, Equatable {
        case raw(Data)   // Ed25519 seed or EC private scalar
        case rsa(n: Data, e: Data, d: Data, p: Data, q: Data, iqmp: Data)
    }

    public let algorithm: Algorithm
    /// The SSH public-key blob (`string keytype` + key fields), exactly as it
    /// appears in an `authorized_keys` line and the agent identities answer.
    public let publicKeyBlob: Data
    public var comment: String
    let material: Material

    // MARK: Public surface

    /// `SHA256:base64` fingerprint, matching `ssh-keygen -lf`.
    public var fingerprintSHA256: String {
        let digest = SHA256.hash(data: publicKeyBlob)
        let b64 = Data(digest).base64EncodedString().trimmingCharacters(in: CharacterSet(charactersIn: "="))
        return "SHA256:\(b64)"
    }

    /// `authorized_keys`-style one-liner: "<type> <base64 blob> <comment>".
    public var authorizedKeyLine: String {
        // A line break in the comment would add a second entry to authorized_keys.
        "\(algorithm.rawValue) \(publicKeyBlob.base64EncodedString()) \(comment.singleLine)"
            .trimmingCharacters(in: .whitespaces)
    }

    /// "Ed25519", "RSA 4096" or "ECDSA P-256".
    public var typeDescription: String {
        switch material {
        case .rsa(let n, _, _, _, _, _):
            let digits = n.drop { $0 == 0 }
            return "RSA \(digits.count * 8 - (digits.first?.leadingZeroBitCount ?? 0))"
        case .raw:
            return switch algorithm {
            case .ecdsaP256: "ECDSA P-256"
            case .ecdsaP384: "ECDSA P-384"
            case .ecdsaP521: "ECDSA P-521"
            default: "Ed25519"
            }
        }
    }

    /// Produces an SSH signature blob (`string sig-format` + `string signature`)
    /// over `challenge`, as required by an agent SIGN_REQUEST response. `flags`
    /// are the agent SIGN_REQUEST flags (SSH_AGENT_RSA_SHA2_256/512); they only
    /// affect RSA, which can sign as ssh-rsa / rsa-sha2-256 / rsa-sha2-512.
    public func sign(_ challenge: Data, flags: UInt32 = 0) throws -> Data {
        var writer = SSHWireWriter()
        switch algorithm {
        case .ed25519:
            let key = try Curve25519.Signing.PrivateKey(rawRepresentation: rawScalar())
            writer.writeString("ssh-ed25519")
            writer.writeString(try key.signature(for: challenge))
        case .ecdsaP256:
            let key = try P256.Signing.PrivateKey(rawRepresentation: rawScalar())
            writer.writeString("ecdsa-sha2-nistp256")
            writer.writeString(Self.encodeECDSASignature(try key.signature(for: challenge).rawRepresentation))
        case .ecdsaP384:
            let key = try P384.Signing.PrivateKey(rawRepresentation: rawScalar())
            writer.writeString("ecdsa-sha2-nistp384")
            writer.writeString(Self.encodeECDSASignature(try key.signature(for: challenge).rawRepresentation))
        case .ecdsaP521:
            let key = try P521.Signing.PrivateKey(rawRepresentation: rawScalar())
            writer.writeString("ecdsa-sha2-nistp521")
            writer.writeString(Self.encodeECDSASignature(try key.signature(for: challenge).rawRepresentation))
        case .rsa:
            guard case let .rsa(n, e, d, p, q, iqmp) = material else { throw SSHWireError.malformedKey }
            let (secAlgorithm, format) = Self.rsaVariant(flags: flags)
            let signature = try SSHRSA.sign(data: challenge, n: n, e: e, d: d, p: p, q: q, iqmp: iqmp,
                                            algorithm: secAlgorithm)
            writer.writeString(format)
            writer.writeString(signature)
        }
        return writer.data
    }

    private func rawScalar() throws -> Data {
        guard case let .raw(scalar) = material else { throw SSHWireError.malformedKey }
        return scalar
    }

    /// Map the agent SIGN_REQUEST flags to the RSA hash + SSH signature format.
    private static func rsaVariant(flags: UInt32) -> (SecKeyAlgorithm, String) {
        if flags & 0x04 != 0 { return (.rsaSignatureMessagePKCS1v15SHA512, "rsa-sha2-512") }
        if flags & 0x02 != 0 { return (.rsaSignatureMessagePKCS1v15SHA256, "rsa-sha2-256") }
        return (.rsaSignatureMessagePKCS1v15SHA1, "ssh-rsa")
    }

    /// ECDSA raw signature (r||s) → SSH ECDSA signature blob (mpint r, mpint s).
    private static func encodeECDSASignature(_ raw: Data) -> Data {
        let half = raw.count / 2
        var writer = SSHWireWriter()
        writer.writeMPInt(Data(raw.prefix(half)))
        writer.writeMPInt(Data(raw.suffix(from: raw.startIndex + half)))
        return writer.data
    }

    // MARK: Making keys

    public enum NewKeyType: Hashable, Sendable {
        case ed25519
        /// 2048, 3072 or 4096 bits.
        case rsa(bits: Int)
    }

    /// Makes a new key. RSA takes a moment, so call it off the main actor.
    public static func generate(_ type: NewKeyType, comment: String = "") throws -> SSHKey {
        switch type {
        case .ed25519:
            return try ed25519(seed: Curve25519.Signing.PrivateKey().rawRepresentation, comment: comment)
        case .rsa(let bits):
            precondition([2048, 3072, 4096].contains(bits))
            var key = try pkcs1(SSHRSA.generate(bits: bits))
            key.comment = comment
            return key
        }
    }

    // The public half is always computed from the private one, so a file whose two
    // halves don't belong together can't be imported.

    static func ed25519(seed: Data, comment: String) throws -> SSHKey {
        let publicKey = try Curve25519.Signing.PrivateKey(rawRepresentation: seed).publicKey.rawRepresentation
        var blob = SSHWireWriter()
        blob.writeString(Algorithm.ed25519.rawValue)
        blob.writeString(publicKey)
        return SSHKey(algorithm: .ed25519, publicKeyBlob: blob.data, comment: comment, material: .raw(Data(seed)))
    }

    static func ecdsa(_ algorithm: Algorithm, scalar: Data, comment: String) throws -> SSHKey {
        let (width, curve) = switch algorithm {
        case .ecdsaP256: (32, "nistp256")
        case .ecdsaP384: (48, "nistp384")
        default: (66, "nistp521")
        }
        // An mpint has no fixed width; CryptoKit wants exactly the curve's.
        let digits = scalar.drop { $0 == 0 }
        guard digits.count <= width else { throw SSHWireError.malformedKey }
        let secret = Data(repeating: 0, count: width - digits.count) + digits
        let point = switch algorithm {
        case .ecdsaP256: try P256.Signing.PrivateKey(rawRepresentation: secret).publicKey.x963Representation
        case .ecdsaP384: try P384.Signing.PrivateKey(rawRepresentation: secret).publicKey.x963Representation
        default: try P521.Signing.PrivateKey(rawRepresentation: secret).publicKey.x963Representation
        }
        var blob = SSHWireWriter()
        blob.writeString(algorithm.rawValue)
        blob.writeString(curve)
        blob.writeString(point)
        return SSHKey(algorithm: algorithm, publicKeyBlob: blob.data, comment: comment, material: .raw(secret))
    }

    static func rsa(n: Data, e: Data, d: Data, p: Data, q: Data, iqmp: Data, comment: String) throws -> SSHKey {
        // Signing divides by p-1 and q-1.
        guard [n, e, d, iqmp].allSatisfy({ $0.contains { $0 != 0 } }), n.count <= 2049,
              [p, q].allSatisfy({ SSHBigInt.compare([UInt8]($0), [1]) > 0 }) else { throw SSHWireError.malformedKey }
        _ = try SSHRSA.privateKey(n: n, e: e, d: d, p: p, q: q, iqmp: iqmp) // Security checks the rest
        var blob = SSHWireWriter()
        blob.writeString(Algorithm.rsa.rawValue)
        blob.writeMPInt(e)
        blob.writeMPInt(n)
        return SSHKey(algorithm: .rsa, publicKeyBlob: blob.data, comment: comment,
                      material: .rsa(n: n, e: e, d: d, p: p, q: q, iqmp: iqmp))
    }
}

extension ItemDetails {
    /// Fills an SSH Key item's fields from `key`: the private key in OpenSSH
    /// format, and the public key, fingerprint and type derived from it.
    public mutating func setSSHKey(_ key: SSHKey) throws {
        let values = [
            ItemField(label: "private key", kind: .sshKey, value: try key.openSSHPrivateKey(), purpose: .password),
            ItemField(label: "public key", kind: .text, value: key.authorizedKeyLine),
            ItemField(label: "fingerprint", kind: .text, value: key.fingerprintSHA256),
            ItemField(label: "key type", kind: .text, value: key.typeDescription),
        ]
        if sections.isEmpty { sections = [ItemSection()] }
        for new in values {
            func isSame(_ field: ItemField) -> Bool {
                new.kind == .sshKey ? field.kind == .sshKey : field.label.lowercased() == new.label
            }
            if let s = sections.firstIndex(where: { $0.fields.contains(where: isSame) }),
               let f = sections[s].fields.firstIndex(where: isSame) {
                sections[s].fields[f].value = new.value
            } else {
                sections[0].fields.append(new)
            }
        }
    }
}
