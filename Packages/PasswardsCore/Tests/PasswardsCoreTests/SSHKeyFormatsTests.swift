import CryptoKit
import Foundation
import Testing
@testable import PasswardsCore

/// Keys made by the system's own `ssh-keygen`, and ours read back by it.
/// Everything happens in a temporary folder that is removed again.
@Suite("SSH key formats")
struct SSHKeyFormatsTests {
    /// Runs ssh-keygen in `folder` and returns what it printed.
    @discardableResult
    private func keygen(_ arguments: [String], in folder: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
        process.arguments = arguments
        process.currentDirectoryURL = folder
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "ssh-keygen \(arguments)")
        return String(decoding: data, as: UTF8.self)
    }

    private func withFolder(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ssh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }

    /// What ssh-keygen says the fingerprint of `file` is.
    private func fingerprint(_ file: String, in folder: URL) throws -> String {
        let words = try keygen(["-l", "-f", file], in: folder).split(separator: " ")
        return try #require(words.count > 1 ? String(words[1]) : nil)
    }

    struct Example: CustomTestStringConvertible {
        var arguments: [String]
        var type: String
        var testDescription: String { arguments.joined(separator: " ") }
    }

    static let examples: [Example] = [
        Example(arguments: ["-t", "ed25519"], type: "Ed25519"),
        Example(arguments: ["-t", "ed25519", "-Z", "aes256-cbc"], type: "Ed25519"),
        Example(arguments: ["-t", "ed25519", "-Z", "aes256-gcm@openssh.com"], type: "Ed25519"),
        Example(arguments: ["-t", "ecdsa", "-b", "384"], type: "ECDSA P-384"),
        Example(arguments: ["-t", "ecdsa", "-b", "521"], type: "ECDSA P-521"),
        Example(arguments: ["-t", "rsa", "-b", "2048"], type: "RSA 2048"),
        Example(arguments: ["-t", "rsa", "-b", "2048", "-m", "PEM"], type: "RSA 2048"),
        Example(arguments: ["-t", "rsa", "-b", "3072", "-m", "PKCS8"], type: "RSA 3072"),
        Example(arguments: ["-t", "ecdsa", "-b", "256", "-m", "PEM"], type: "ECDSA P-256"),
        Example(arguments: ["-t", "ecdsa", "-b", "256", "-m", "PKCS8"], type: "ECDSA P-256"),
    ]

    @Test(arguments: examples, ["", "correct horse ✓"])
    func readsWhatSSHKeygenWrites(_ example: Example, passphrase: String) throws {
        try withFolder { folder in
            try keygen(example.arguments + ["-q", "-a", "2", "-N", passphrase, "-C", "me@mac", "-f", "key"], in: folder)
            let text = try String(contentsOf: folder.appendingPathComponent("key"), encoding: .utf8)
            if !passphrase.isEmpty {
                #expect(throws: SSHKeyError.needsPassphrase) { try SSHKey.parse(text) }
                #expect(throws: SSHKeyError.needsPassphrase) { try SSHKey.parse(text, passphrase: "") }
                #expect(throws: SSHKeyError.wrongPassphrase) { try SSHKey.parse(text, passphrase: "wrong") }
            }
            let key = try SSHKey.parse(text, passphrase: passphrase.isEmpty ? nil : passphrase)
            #expect(key.typeDescription == example.type)
            #expect(try key.fingerprintSHA256 == fingerprint("key.pub", in: folder))
            let publicLine = try String(contentsOf: folder.appendingPathComponent("key.pub"), encoding: .utf8)
            #expect(publicLine.hasPrefix("\(key.algorithm.rawValue) \(key.publicKeyBlob.base64EncodedString())"))
        }
    }

    /// Every kind we can make, written by us and opened by ssh-keygen.
    @Test(arguments: [nil, "open sesame"]) func sshKeygenReadsWhatWeWrite(passphrase: String?) throws {
        let keys = [
            try SSHKey.generate(.ed25519, comment: "new@passwards"),
            try SSHKey.generate(.rsa(bits: 2048), comment: "new@passwards"),
            try SSHKey.parse(SSHKeyTests.ecdsaPEM),
        ]
        try withFolder { folder in
            for (index, key) in keys.enumerated() {
                let name = "key\(index)"
                #expect(FileManager.default.createFile(
                    atPath: folder.appendingPathComponent(name).path,
                    contents: Data(try key.openSSHPrivateKey(passphrase: passphrase).utf8), attributes: [.posixPermissions: 0o600]))
                // -y opens the private key and prints its public half and comment.
                let line = try keygen(["-y", "-P", passphrase ?? "", "-f", name], in: folder)
                #expect(line.trimmingCharacters(in: .newlines) == key.authorizedKeyLine)
                #expect(try SSHKey.parse(key.openSSHPrivateKey(passphrase: passphrase), passphrase: passphrase).material == key.material)
            }
        }
    }

    /// A signature made with a generated key is accepted by OpenSSH's own check.
    @Test func generatedKeysSign() throws {
        for key in [try SSHKey.generate(.ed25519), try SSHKey.generate(.rsa(bits: 2048))] {
            try withFolder { folder in
                // The "SSHSIG" format: what gets signed, then the file around the signature.
                let message = Data("signed by Passwards".utf8)
                var signed = SSHWireWriter()
                signed.append(Data("SSHSIG".utf8))
                signed.writeString("test")
                signed.writeString("")
                signed.writeString("sha512")
                signed.writeString(Data(SHA512.hash(data: message)))
                var file = SSHWireWriter()
                file.append(Data("SSHSIG".utf8))
                file.writeUInt32(1)
                file.writeString(key.publicKeyBlob)
                file.writeString("test")
                file.writeString("")
                file.writeString("sha512")
                file.writeString(try key.sign(signed.data, flags: 4))
                let armored = "-----BEGIN SSH SIGNATURE-----\n\(file.data.base64EncodedString(options: .lineLength64Characters))\n-----END SSH SIGNATURE-----\n"
                try Data(armored.utf8).write(to: folder.appendingPathComponent("sig"))
                try message.write(to: folder.appendingPathComponent("message"))
                let script = Process()
                script.executableURL = URL(fileURLWithPath: "/bin/sh")
                script.arguments = ["-c", "/usr/bin/ssh-keygen -Y check-novalidate -n test -s sig < message"]
                script.currentDirectoryURL = folder
                script.standardOutput = Pipe()
                script.standardError = Pipe()
                try script.run()
                script.waitUntilExit()
                #expect(script.terminationStatus == 0)
            }
        }
    }

    /// The example key in RFC 8410, section 10.3. macOS's ssh-keygen can't write this format.
    @Test func readsPKCS8Ed25519() throws {
        let key = try SSHKey.parse("-----BEGIN PRIVATE KEY-----\nMC4CAQAwBQYDK2VwBCIEINTuctv5E1hK1bbY8fdp+K06/nwoy/HU++CXqI9EdVhC\n-----END PRIVATE KEY-----")
        #expect(key.typeDescription == "Ed25519")
        #expect(key.publicKeyBlob.suffix(32).map { String(format: "%02x", $0) }.joined()
                == "19bf44096984cdfe8541bac167dc3b96c85086aa30b6b6cb0c5c38ad703166e1")
    }

    @Test func bookmarks() throws {
        func bookmark(_ address: String) -> SSHBookmark? { SSHBookmark(address: address, itemID: "I", keyTitle: "Key") }
        let server = try #require(bookmark(" ssh://deploy@example.com:2222/path?x=1 "))
        #expect(server.command == "ssh deploy@example.com -p 2222" && server.url.absoluteString == "ssh://deploy@example.com:2222")
        #expect(bookmark("SSH://example.com")?.command == "ssh example.com")
        #expect(bookmark("ssh://me@[::1]")?.command == "ssh me@'::1'")
        #expect(bookmark("ssh://a%20b@example.com")?.command == "ssh 'a b'@example.com")
        #expect(bookmark("ssh://me:secret@example.com")?.url.absoluteString == "ssh://me@example.com")
        for bad in ["https://example.com", "example.com", "ssh://", "ssh://-oProxyCommand=x@example.com", "ssh://a%0Ab@example.com"] {
            #expect(bookmark(bad) == nil, "\(bad)")
        }

        // Read back by ssh itself, which only prints what it would do.
        try withFolder { folder in
            let file = folder.appendingPathComponent("config")
            try Data(try #require(bookmark("ssh://a%20b@example.com:2222")).config(socketPath: "/x y/agent.sock").utf8).write(to: file)
            let ssh = Process(), output = Pipe()
            ssh.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            ssh.arguments = ["-G", "-F", file.path, "example.com"]
            ssh.standardOutput = output
            try ssh.run()
            let lines = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n")
            #expect(Set(["user a b", "port 2222", "identityagent /x y/agent.sock"]).isSubset(of: lines.map(String.init)))
        }
    }

    /// The published Blowfish constants: the digits of pi.
    @Test func blowfishStartsFromPi() {
        let state = Blowfish.initialState
        #expect(state.count == 1042)
        #expect(state[0] == 0x243F6A88 && state[17] == 0x8979FB1B)
        #expect(state[18] == 0xD1310BA6 && state[1041] == 0x3AC372E6)
    }

    @Test func fillsAnItem() throws {
        let key = try SSHKey.generate(.ed25519, comment: "deploy")
        var details = ItemDetails(sections: CategoryTemplates.template(for: .sshKey))
        let labels = details.sections[0].fields.map(\.label)
        try details.setSSHKey(key)
        #expect(details.sections.count == 1 && details.sections[0].fields.map(\.label) == labels)
        let values = Dictionary(uniqueKeysWithValues: details.sections[0].fields.map { ($0.label, $0.value) })
        #expect(values["public key"] == key.authorizedKeyLine)
        #expect(values["fingerprint"] == key.fingerprintSHA256)
        #expect(values["key type"] == "Ed25519")
        #expect(try SSHKey.parse(values["private key"] ?? "") == key)

        var empty = ItemDetails()
        try empty.setSSHKey(key)
        #expect(empty.firstField(ofKind: .sshKey) != nil && empty.sections[0].fields.count == 4)
    }

    @Test func commentCannotAddALine() throws {
        let key = try SSHKey.generate(.ed25519, comment: "me\nssh-ed25519 AAAA attacker")
        #expect(!key.authorizedKeyLine.contains("\n"))
    }
}
