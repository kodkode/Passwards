import Foundation
import CryptoKit

/// `bcrypt_pbkdf`, the key derivation OpenSSH uses for passphrase-protected
/// private keys. Apple ships no bcrypt, and no third-party code may touch key
/// material, so it is written out here. Checked against keys made by `ssh-keygen`.
///
/// Deliberately slow (tens of milliseconds and up): call it off the main actor.
enum BcryptPBKDF {
    static func derive(passphrase: Data, salt: Data, rounds: Int, count: Int) -> Data {
        precondition(rounds > 0 && count > 0 && !passphrase.isEmpty && !salt.isEmpty)
        let hashLength = 32
        let stride = (count + hashLength - 1) / hashLength
        let perBlock = (count + stride - 1) / stride
        let password = words(SHA512.hash(data: passphrase))
        var result = [UInt8](repeating: 0, count: count)

        for block in 1...stride {
            var hasher = SHA512()
            hasher.update(data: salt)
            withUnsafeBytes(of: UInt32(block).bigEndian) { hasher.update(bufferPointer: $0) }
            var round = hash(password: password, salt: words(hasher.finalize()))
            var output = round
            for _ in 1..<rounds {
                round = hash(password: password, salt: words(SHA512.hash(data: round)))
                for i in 0..<hashLength { output[i] ^= round[i] }
            }
            // The output is spread across the blocks, not concatenated.
            for i in 0..<perBlock {
                let position = i * stride + block - 1
                if position < count { result[position] = output[i] }
            }
        }
        return Data(result)
    }

    private static func words(_ digest: SHA512.Digest) -> [UInt32] {
        let bytes = Array(digest)
        return (0..<16).map { i in
            bytes[i * 4..<i * 4 + 4].reduce(0) { $0 << 8 | UInt32($1) }
        }
    }

    private static func hash(password: [UInt32], salt: [UInt32]) -> [UInt8] {
        var box = Blowfish.initialState
        var block: [UInt32] = [ // "OxychromaticBlowfishSwatDynamite"
            0x4F787963, 0x68726F6D, 0x61746963, 0x426C6F77,
            0x66697368, 0x53776174, 0x44796E61, 0x6D697465,
        ]
        box.withUnsafeMutableBufferPointer { state in
            password.withUnsafeBufferPointer { password in
                salt.withUnsafeBufferPointer { salt in
                    Blowfish.expand(state, key: password, salt: salt)
                    for _ in 0..<64 {
                        Blowfish.expand(state, key: salt, salt: nil)
                        Blowfish.expand(state, key: password, salt: nil)
                    }
                }
            }
            for _ in 0..<64 {
                for i in Swift.stride(from: 0, to: 8, by: 2) {
                    (block[i], block[i + 1]) = Blowfish.encipher(state, block[i], block[i + 1])
                }
            }
        }
        return block.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8(truncatingIfNeeded: $0 >> 8),
                                UInt8(truncatingIfNeeded: $0 >> 16), UInt8(truncatingIfNeeded: $0 >> 24)] }
    }
}

/// Just the parts of Blowfish that bcrypt needs. The state is one array: the 18
/// round keys, then the four 256-word S-boxes.
enum Blowfish {
    typealias State = UnsafeMutableBufferPointer<UInt32>

    /// Blowfish starts from the fractional digits of pi, so compute those
    /// instead of carrying a table of 1042 constants.
    static let initialState = Array(piFraction(words: 18 + 4 * 256))

    @inline(__always)
    static func encipher(_ s: State, _ left: UInt32, _ right: UInt32) -> (UInt32, UInt32) {
        var l = left, r = right
        var i = 0
        while i < 16 {
            l ^= s[i]
            r ^= mix(s, l) ^ s[i &+ 1]
            l ^= mix(s, r)
            i &+= 2
        }
        return (r ^ s[17], l ^ s[16])
    }

    @inline(__always)
    private static func mix(_ s: State, _ x: UInt32) -> UInt32 {
        let a = s[18 &+ Int(x >> 24)], b = s[274 &+ Int(x >> 16 & 0xFF)]
        let c = s[530 &+ Int(x >> 8 & 0xFF)], d = s[786 &+ Int(x & 0xFF)]
        return ((a &+ b) ^ c) &+ d
    }

    /// `key` and `salt` are 16 words each and repeat.
    static func expand(_ s: State, key: UnsafeBufferPointer<UInt32>, salt: UnsafeBufferPointer<UInt32>?) {
        for i in 0..<18 { s[i] ^= key[i & 15] }
        var l: UInt32 = 0, r: UInt32 = 0
        var i = 0
        while i < s.count {
            if let salt {
                l ^= salt[i & 15]
                r ^= salt[(i &+ 1) & 15]
            }
            (l, r) = encipher(s, l, r)
            s[i] = l
            s[i &+ 1] = r
            i &+= 2
        }
    }

    /// Fraction of pi in 32-bit words, by Machin: pi = 16·atan(1/5) − 4·atan(1/239).
    private static func piFraction(words: Int) -> ArraySlice<UInt32> {
        let size = words + 3 // integer word first, two spare words for rounding

        func divide(_ number: inout [UInt32], by divisor: UInt32) {
            var remainder: UInt64 = 0
            for i in number.indices {
                let value = remainder << 32 | UInt64(number[i])
                number[i] = UInt32(value / UInt64(divisor))
                remainder = value % UInt64(divisor)
            }
        }
        func accumulate(_ sum: inout [UInt32], _ term: [UInt32], subtract: Bool) {
            var carry: Int64 = 0
            for i in sum.indices.reversed() {
                let value = Int64(sum[i]) + (subtract ? -Int64(term[i]) : Int64(term[i])) + carry
                sum[i] = UInt32(truncatingIfNeeded: value)
                carry = value >> 32
            }
        }
        /// numerator · atan(1/x)
        func arctan(_ numerator: UInt32, inverse x: UInt32) -> [UInt32] {
            var power = [UInt32](repeating: 0, count: size)
            power[0] = numerator
            divide(&power, by: x)
            var sum = power
            var k: UInt32 = 1
            while power.contains(where: { $0 != 0 }) {
                divide(&power, by: x * x)
                var term = power
                divide(&term, by: 2 * k + 1)
                accumulate(&sum, term, subtract: k % 2 == 1)
                k += 1
            }
            return sum
        }
        var pi = arctan(16, inverse: 5)
        accumulate(&pi, arctan(4, inverse: 239), subtract: true)
        return pi[1...words]
    }
}
