import Foundation
import Testing
@testable import PasswardsCore

/// A small made-up vault for the command-line tests.
private enum Sample {
    static let vaults = [
        Vault(id: "V-1", attributes: VaultAttributes(name: "Personal")),
        Vault(id: "V-2", attributes: VaultAttributes(name: "Work")),
        Vault(id: "V-3", attributes: VaultAttributes(name: "A/B")),
    ]

    static func item(_ id: String, _ title: String, vault: String = "V-1", category: PasswardsCore.Category = .login,
                     tags: [String] = [], favorite: Bool = false, archived: Bool = false, trashed: Bool = false) -> ItemSummary {
        ItemSummary(id: id, vaultID: vault,
                    overview: ItemOverview(title: title, subtitle: "me", tags: tags, isFavorite: favorite,
                                           isArchived: archived, category: category),
                    createdAt: .now, updatedAt: .now, trashedAt: trashed ? .now : nil)
    }

    static let items = [
        item("I-1", "GitHub", tags: ["Dev/Code"], favorite: true),
        item("I-2", "GitHub", vault: "V-2"),
        item("I-3", "GitLab"),
        item("I-4", "Deploy key", vault: "V-2", category: .sshKey, tags: ["dev"]),
        item("I-5", "Old", archived: true),
        item("I-6", "Gone", trashed: true),
        item("I-7", "Twice"), item("I-8", "twice"),
    ]

    static let otpSecret = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ" // RFC 6238
    static let details = ItemDetails(sections: [
        ItemSection(fields: [
            ItemField(label: "username", kind: .text, value: "me", purpose: .username),
            ItemField(label: "password", kind: .concealed, value: "hunter2", purpose: .password),
            ItemField(label: "one-time password", kind: .otp, value: otpSecret),
            ItemField(label: "website", kind: .url),
        ]),
        ItemSection(title: "Admin", fields: [
            ItemField(label: "Password", kind: .concealed, value: "admin-secret"),
            ItemField(label: "PIN", kind: .concealed, value: "1234"),
        ]),
        ItemSection(title: "Backup", fields: [ItemField(label: "pin", kind: .concealed, value: "9876")]),
    ], notes: "a note")

    static let resolver = CLIResolver(vaults: vaults, items: items)
    static let rfcTime = Date(timeIntervalSince1970: 1_111_111_109)
}

private func code(_ body: () throws -> Void) -> CLIFailure.Code? {
    do { try body() } catch { return (error as? CLIFailure)?.code }
    return nil
}

@Suite("Secret references")
struct SecretReferenceTests {
    @Test func parses() throws {
        #expect(try SecretReference.parse("op://Personal/GitHub/password")
                == SecretReference(vault: "Personal", item: "GitHub", field: "password"))
        #expect(try SecretReference.parse("op://GitHub/password") == SecretReference(item: "GitHub", field: "password"))
        #expect(try SecretReference.parse("OP://My Vault/Git Hub/Admin/one-time password?attribute=otp")
                == SecretReference(vault: "My Vault", item: "Git Hub", section: "Admin", field: "one-time password", attribute: .otp))
        #expect(try SecretReference.parse("op://a/b/c?attribute=otp-secret").attribute == .otpSecret)
        #expect(try SecretReference.parse("op://a/b/c?ATTR=OTP").attribute == .otp)
        for attribute in SecretReference.Attribute.allCases {
            let reference = SecretReference(vault: "a", item: "b", field: "c", attribute: attribute)
            #expect(try SecretReference.parse(reference.text) == reference)
        }
    }

    @Test(arguments: ["op://GitHub", "op://a//c", "op://", "https://x/y/z", "op://a/b/c/d/e", "op://a/b/c?", "op://a/b/c?attribute=", "op://a/b/c?attribute=secret", "op://a/b/c?attribute=openssh", "op://a/b/c?ssh-format=pem", "op://a/b/c?x=otp"])
    func refuses(_ text: String) {
        #expect(code { _ = try SecretReference.parse(text) } == .usage)
    }

    /// Whatever the app puts on the clipboard must lead back to the same field.
    @Test func copiedReferencesLeadBack() throws {
        for summary in Sample.items.prefix(4) + Sample.items.suffix(2) + [Sample.item("I-9", "a/b?c", vault: "V-3")] {
            let item = VaultItem(id: summary.id, vaultID: summary.vaultID, overview: summary.overview, details: Sample.details)
            let resolver = CLIResolver(vaults: Sample.vaults, items: Sample.items + [Sample.item("I-9", "a/b?c", vault: "V-3")])
            for field in item.details.sections.flatMap(\.fields) where !field.value.isEmpty {
                let reference = try SecretReference.parse(resolver.reference(to: field, in: item).text)
                #expect(try resolver.item(reference.item, vault: reference.vault).id == item.id)
                let found = try CLIResolver.fields(.fields([reference.field], section: reference.section, attribute: reference.attribute),
                                                   of: item.details, category: .login)
                #expect(found.map(\.id) == [field.id.uuidString], "\(reference.text)")
            }
        }
        let github = VaultItem(id: "I-1", vaultID: "V-1", overview: Sample.items[0].overview, details: Sample.details)
        #expect(Sample.resolver.reference(to: Sample.details.sections[1].fields[1], in: github).text == "op://Personal/GitHub/Admin/PIN")
    }
}

@Suite("CLI lookups")
struct CLIResolverTests {
    private func ids(_ request: CLIRequest) throws -> [String] { try Sample.resolver.itemList(request).map(\.id).sorted() }

    @Test func listFilters() throws {
        #expect(try ids(CLIRequest(command: .list)) == ["I-1", "I-2", "I-3", "I-4", "I-7", "I-8"]) // no archive, no trash
        #expect(try ids(CLIRequest(command: .list, vault: "work")) == ["I-2", "I-4"])
        #expect(try ids(CLIRequest(command: .list, category: "ssh-key")) == ["I-4"])
        #expect(try ids(CLIRequest(command: .list, tag: "Dev")) == ["I-1", "I-4"]) // nested tags too
        #expect(try ids(CLIRequest(command: .list, favorite: true)) == ["I-1"])
        #expect(try ids(CLIRequest(command: .list, vault: "V-1", tag: "dev")) == ["I-1"])
        #expect(code { _ = try ids(CLIRequest(command: .list, vault: "Nope")) } == .notFound)
        #expect(code { _ = try ids(CLIRequest(command: .list, category: "logins")) } == .usage)
    }

    @Test func theVaultDecidesBetweenEqualTitles() throws {
        #expect(try Sample.resolver.item("github", vault: "Personal").id == "I-1")
        #expect(try Sample.resolver.item("GitHub", vault: "Work").id == "I-2")
        #expect(try Sample.resolver.item("I-2", vault: nil).id == "I-2")
        #expect(code { _ = try Sample.resolver.item("GitLab", vault: "Work") } == .notFound)
        #expect(code { _ = try Sample.resolver.item("I-1", vault: "Work") } == .notFound)
    }

    @Test func neverGuesses() {
        #expect(code { _ = try Sample.resolver.item("GitHub", vault: nil) } == .ambiguous)
        #expect(code { _ = try Sample.resolver.item("Twice", vault: "Personal") } == .ambiguous)
        #expect(code { _ = try Sample.resolver.item("Git", vault: nil) } == .notFound) // part of a title
        #expect(code { _ = try Sample.resolver.item("Old", vault: nil) } == .notFound)
        #expect(code { _ = try Sample.resolver.item("Gone", vault: nil) } == .notFound)
        let doubled = CLIResolver(vaults: Sample.vaults + [Vault(id: "V-9", attributes: VaultAttributes(name: "work"))], items: [])
        #expect(code { _ = try doubled.item("x", vault: "Work") } == .ambiguous)
    }

    private func values(_ selection: CLIRequest.Selection, category: PasswardsCore.Category = .login) throws -> [String] {
        try CLIResolver.fields(selection, of: Sample.details, category: category, at: Sample.rfcTime).map(\.value)
    }

    @Test func fields() throws {
        #expect(try values(.primary) == ["hunter2"])
        #expect(try values(.fields(["username", "notes"], section: nil, attribute: nil)) == ["me", "a note"])
        #expect(try values(.fields(["password"], section: "admin", attribute: nil)) == ["admin-secret"])
        #expect(try values(.fields([Sample.details.sections[2].fields[0].id.uuidString], section: nil, attribute: nil)) == ["9876"])
        #expect(code { _ = try values(.fields(["password"], section: nil, attribute: nil)) } == .ambiguous)
        #expect(code { _ = try values(.fields(["pin"], section: nil, attribute: nil)) } == .ambiguous)
        #expect(code { _ = try values(.fields(["PIN"], section: "Nope", attribute: nil)) } == .notFound)
        #expect(code { _ = try values(.fields(["website"], section: nil, attribute: nil)) } == .notFound) // empty
        #expect(code { _ = try values(.fields(["nope"], section: nil, attribute: nil)) } == .notFound)
    }

    /// A card number is stored as the card's "password"; asking for one by that name isn't asking for the other.
    @Test func passwordMeansAPassword() throws {
        let card = ItemDetails(sections: [ItemSection(fields: [ItemField(label: "number", kind: .concealed, value: "4111", purpose: .password)])])
        #expect(code { _ = try CLIResolver.fields(.fields(["password"], section: nil, attribute: nil), of: card, category: .creditCard) } == .notFound)
        #expect(try CLIResolver.fields(.fields(["password"], section: nil, attribute: nil), of: card, category: .login).map(\.value) == ["4111"])
    }

    @Test func oneTimePasswordsGiveTheCodeNotTheSecret() throws {
        let code6 = "081804" // RFC 6238, last six digits of 07081804
        let name = "one-time password"
        #expect(try values(.oneTimePassword) == [code6])
        #expect(try values(.fields([name], section: nil, attribute: nil)) == [code6])
        #expect(try values(.fields([name], section: nil, attribute: .otp)) == [code6])
        #expect(try values(.all).contains(code6))
        #expect(try !values(.all).contains(Sample.otpSecret))
        #expect(try values(.fields([name], section: nil, attribute: .otpSecret)) == [Sample.otpSecret])
        #expect(code { _ = try values(.fields(["username"], section: nil, attribute: .otp)) } == .usage)

        var broken = Sample.details
        broken.sections[0].fields[2].value = "not base32!"
        #expect(code { _ = try CLIResolver.fields(.oneTimePassword, of: broken, category: .login) } == .failed)
        #expect(try !CLIResolver.fields(.all, of: broken, category: .login).contains { $0.value == "not base32!" })
    }

    @Test func readsAPrivateKeyInOpenSSHFormat() throws {
        let key = try SSHKey.parse(SSHKeyTests.ecdsaPEM)
        func read(_ value: String, _ name: String = "private key") throws -> String {
            let details = ItemDetails(sections: [ItemSection(fields: [
                ItemField(label: "private key", kind: .sshKey, value: value), ItemField(label: "comment", kind: .text, value: "x"),
            ])], notes: "a note")
            return try CLIResolver.fields(.fields([name], section: nil, attribute: .openSSH), of: details, category: .sshKey)[0].value
        }
        // Saved without line breaks, as a one-line text field would.
        let text = try read(SSHKeyTests.ecdsaPEM.replacingOccurrences(of: "\n", with: " "))
        #expect(text.hasPrefix("-----BEGIN OPENSSH PRIVATE KEY-----\n") && text.hasSuffix("-----END OPENSSH PRIVATE KEY-----"))
        #expect(try SSHKey.parse(text) == key)
        #expect(code { _ = try read("not a key") } == .failed)
        #expect(code { _ = try read("") } == .notFound)
        #expect(code { _ = try read("x", "comment") } == .usage)
        #expect(code { _ = try read("x", "notes") } == .usage)
    }

    @Test func promptNamesEverything() throws {
        let item = Sample.resolver.summary(Sample.items[0])
        let secret = CLIRequest.Selection.fields(["one-time password"], section: nil, attribute: .otpSecret)
        let fields = try CLIResolver.fields(secret, of: Sample.details, category: .login)
        let reason = CLIResolver.promptReason(app: "Terminal", selection: secret, fields: fields, item: item)
        #expect(reason == "let Terminal read the one-time password setup secret (one-time password) of “GitHub” in the vault “Personal”")
        #expect(!reason.contains(Sample.otpSecret))
        #expect(CLIResolver.promptReason(app: "a\nb", selection: .all, fields: [], item: item)
                == "let a b read every field, secrets included, of “GitHub” in the vault “Personal”")
    }
}

@Suite("CLI tool")
struct CLIToolTests {
    /// PW-08: a script would carry on with an empty secret.
    @Test func plainTextFailsIfAnyFieldIsEmpty() throws {
        for words in [["--fields", "username,website"], ["--fields", "website,username"], ["website"], ["--fields", "website,website"]] {
            let output = CLITool(version: "", agentSocketPath: "", send: Self.app, sshIdentities: { nil })
                .run(["item", "get", "GitLab"] + words)
            #expect(output.exitCode == 5 && output.stdout.isEmpty, "\(words)")
            #expect(output.stderr.contains("“website”") && !output.stderr.contains("username"), "\(output.stderr)")
        }
        #expect(run("read", "op://GitLab/website").exitCode == 5)
        #expect(run("item", "get", "GitLab", "--fields", "username,notes").stdout == "me\na note\n")
    }

    /// In JSON an empty value is there to see, so nothing changes.
    @Test func jsonShowsEmptyFields() throws {
        struct Item: Decodable { let fields: [CLIFieldValue] }
        let output = run("item", "get", "GitLab", "--fields", "username,website", "--format", "json")
        #expect(output.exitCode == 0)
        #expect(try JSONDecoder().decode(Item.self, from: Data(output.stdout.utf8)).fields.map(\.value) == ["me", ""])
        #expect(run("item", "get", "GitLab", "website", "--format", "json").exitCode == 5) // nothing at all, as before
    }

    /// The app decides before it asks for Touch ID. One from before the fix doesn't, so
    /// the command looks too.
    @Test func emptyFieldsAreRefusedByAppAndCommand() throws {
        let text = CLIRequest.Selection.fields(["username", "website"], section: nil, attribute: nil)
        #expect(code { _ = try CLIResolver.fields(text, of: Sample.details, category: .login, needsValues: true) } == .notFound)
        #expect(try CLIResolver.fields(text, of: Sample.details, category: .login).map(\.value) == ["me", ""])
        // The command never asks for nothing, but another program could.
        for needsValues in [true, false] {
            #expect(code { _ = try CLIResolver.fields(.fields([], section: nil, attribute: nil), of: Sample.details,
                                                      category: .login, needsValues: needsValues) } == .notFound)
        }

        var asked: [CLIRequest] = []
        func olderApp(_ request: CLIRequest) -> CLIResponse {
            asked.append(request)
            var older = request
            older.needsValues = nil
            return Self.app(older)
        }
        let output = run("item", "get", "GitLab", "--fields", "username,website", send: olderApp)
        #expect(output.exitCode == 5 && output.stdout.isEmpty && !output.stderr.contains("me\n"))
        #expect(run("item", "get", "GitLab", "--fields", "username,website", "--format=json", send: olderApp).exitCode == 0)
        #expect(asked.map(\.needsValues) == [true, nil])
    }

    /// What the command prints if `pending` happens to the item while the user is being asked.
    @MainActor
    private func get(_ words: [String], first: (inout VaultItem) -> Void = { _ in },
                     pending: (inout VaultItem) -> Void) async -> (output: CLITool.Output, asked: Int) {
        var request: CLIRequest?
        _ = CLITool(version: "", agentSocketPath: "", send: { request = $0; return nil }, sshIdentities: { nil }).run(words)
        let summary = Sample.items[2]
        var item: VaultItem? = VaultItem(id: summary.id, vaultID: summary.vaultID, overview: summary.overview, details: Sample.details)
        first(&item!)
        var asked = 0, response: CLIResponse
        do {
            response = try await Sample.resolver.get(request!, app: "Terminal", read: { $0 == summary.id ? item : nil }) { _, _ in
                asked += 1
                await Task.yield()
                pending(&item!)
            }
        } catch {
            response = CLIResponse(failure: error as? CLIFailure ?? CLIFailure(.failed, ""))
        }
        return (CLITool(version: "", agentSocketPath: "", send: { _ in response }, sshIdentities: { nil }).run(words), asked)
    }

    private static let gets = [[], ["--fields", "username,notes"], ["--otp"]].flatMap { words in
        [[], ["--format", "json"]].map { ["item", "get", "GitLab"] + words + $0 }
    } + [["read", "op://GitLab/Admin/PIN"], ["item", "get", "GitLab", "--vault", "Personal"]]

    @Test("Nothing is printed of an item that is no longer offered (PW-08A)", arguments: gets)
    @MainActor func noLongerOffered(words: [String]) async {
        let changes: [@MainActor (inout VaultItem) -> Void] = [
            { $0.overview.isArchived = true }, { $0.trashedAt = .now }, { $0.vaultID = "V-2" },
        ]
        for change in changes {
            for (output, asked) in [await get(words, pending: change), await get(words, first: change, pending: { _ in })] {
                #expect(output.exitCode == 5 && output.stdout.isEmpty && asked <= 1, "\(words)")
                for secret in ["hunter2", "admin-secret", "1234", "9876"] { #expect(!output.stderr.contains(secret)) }
            }
            // Known before asking: then there is no prompt either.
            #expect(await get(words, first: change, pending: { _ in }).asked == 0)
        }
    }

    @Test("Other changes while the user is being asked count, but don't stop it")
    @MainActor func changedWhilePending() async {
        #expect(await get(["item", "get", "GitLab"], pending: { _ in }).output.stdout == "hunter2\n")
        let renamed = await get(["item", "get", "GitLab"]) {
            $0.overview.title = "Renamed"
            $0.overview.isFavorite = true
            $0.details.sections[0].fields[1].value = "newer"
        }
        #expect(renamed.output.stdout == "newer\n" && renamed.output.exitCode == 0 && renamed.asked == 1)
        let emptied = await get(["item", "get", "GitLab"]) { $0.details.sections[0].fields[1].value = "" }
        #expect(emptied.output.stdout.isEmpty && emptied.output.exitCode == 5)
        // In a login "password" also finds the field by its purpose, in a card it doesn't.
        let converted = await get(["item", "get", "GitLab", "--fields", "password"], first: {
            $0.details.sections = [ItemSection(fields: [ItemField(label: "number", kind: .concealed, value: "4111", purpose: .password)])]
        }, pending: { $0.overview.category = .creditCard })
        #expect(converted.output.stdout.isEmpty && converted.output.exitCode == 5 && converted.asked == 1)
    }

    /// Answers like the app does, with every request approved.
    private static func app(_ request: CLIRequest) -> CLIResponse {
        do {
            switch request.command {
            case .vaults: return CLIResponse(vaults: Sample.resolver.vaultList())
            case .list: return CLIResponse(items: try Sample.resolver.itemList(request))
            case .get:
                let item = try Sample.resolver.item(request.item ?? "", vault: request.vault)
                return CLIResponse(item: Sample.resolver.summary(item), fields: try CLIResolver.fields(
                    request.selection ?? .primary, of: Sample.details, category: item.overview.category, at: Sample.rfcTime,
                    needsValues: request.needsValues ?? false))
            }
        } catch {
            return CLIResponse(failure: error)
        }
    }

    private func run(_ words: String..., send: @escaping (CLIRequest) -> CLIResponse? = app) -> CLITool.Output {
        CLITool(version: "1.2", agentSocketPath: "/x y/agent.sock", send: send, sshIdentities: { nil }).run(words)
    }

    @Test func reads() {
        let get = run("item", "get", "github", "--vault", "work", "--fields=username,label=notes")
        #expect(get.stdout == "me\na note\n" && get.exitCode == 0)
        #expect(get.stderr == "# username, notes of GitHub (Work)\n")
        #expect(run("item", "get", "GitLab").stdout == "hunter2\n")
        #expect(run("item", "get", "GitLab", "username").stdout == "me\n")
        #expect(run("item", "get", "GitLab", "--otp").stdout == "081804\n")
        #expect(run("read", "op://Work/GitHub/Admin/PIN").stdout == "1234\n")
        #expect(run("read", "-n", "op://Work/GitHub/Admin/PIN").stdout == "1234")
        #expect(run("read", "op://GitLab/one-time password?attribute=otp-secret").stdout == Sample.otpSecret + "\n")
    }

    @Test func json() throws {
        struct Item: Decodable { let id: String; let vault: CLIVaultSummary; let fields: [CLIFieldValue] }
        let whole = run("item", "get", "GitLab", "--format", "json").stdout
        let item = try JSONDecoder().decode(Item.self, from: Data(whole.utf8))
        #expect(item.id == "I-3" && item.vault.name == "Personal" && item.fields.count == 7)
        #expect(!whole.contains(Sample.otpSecret))
        let list = try JSONDecoder().decode([CLIItemSummary].self, from: Data(run("item", "list", "--format=json").stdout.utf8))
        #expect(list.count == 6)
        #expect(run("vault", "list").stdout == "V-1\tPersonal\nV-2\tWork\nV-3\tA/B\n")
    }

    @Test func listIsSafeToPrint() {
        let output = run("item", "list") { _ in
            CLIResponse(items: [CLIResolver(vaults: Sample.vaults, items: []).summary(Sample.item("I-1", "a\u{1B}[2J\nfake\trow"))])
        }
        #expect(output.stdout == "I-1\ta [2J fake row\tme\tlogin\tPersonal\n")
    }

    @Test func exitCodes() {
        #expect(run("item", "get", "GitHub").exitCode == 6)
        #expect(run("item", "get", "Nope").exitCode == 5)
        #expect(run("item", "list", send: { _ in nil }).exitCode == 3)
        #expect(run("item", "list", send: { _ in CLIResponse(failure: .locked) }).exitCode == 4)
        #expect(run("item", "get", "x", send: { _ in CLIResponse(failure: CLIFailure(.denied, "No.")) }).exitCode == 7)
        #expect(run("ssh-keys").exitCode == 3)
        for words in [["itm"], ["item"], ["item", "delete"], ["vault"], ["read"], ["read", "x"], ["item", "get"], ["item", "list", "x"],
                      ["item", "get", "a", "b", "c"], ["item", "list", "--nope"], ["item", "list", "--vault"],
                      ["item", "list", "--favorite=yes"], ["item", "list", "--format", "xml"], ["item", "list", "--vault=a", "--vault=b"],
                      ["item", "get", "a", "b", "--fields", "c"], ["item", "get", "a", "b", "--otp"], ["item", "get", "a", "--fields", ","],
                      ["generate", "--length", "5"], ["generate", "--pin", "x"], ["generate", "--pin", "6", "--words", "4"],
                      ["generate", "--no-symbols", "--words", "4"], ["generate", "--words", "4", "--separator", "x"]] {
            let output = CLITool(version: "", agentSocketPath: "", send: { _ in Issue.record("\(words) reached the app"); return nil },
                                 sshIdentities: { nil }).run(words)
            #expect(output.exitCode == 2 && output.stdout.isEmpty && !output.stderr.isEmpty, "\(words)")
        }
    }

    @Test func helpAndVersion() {
        #expect(run().stdout == run("--help").stdout && run().exitCode == 0)
        #expect(run("item", "get", "--help").stdout == run("help", "item", "get").stdout)
        #expect(run("item", "get", "--help").stdout.contains("--otp"))
        #expect(run("-v").stdout == "passwards 1.2\n")
        #expect(CLITool.handles(firstArgument: "item") && CLITool.handles(firstArgument: "--help") && CLITool.handles(firstArgument: "itm"))
        for argument in ["-testReset", "--browser-host", "-NSDocumentRevisionsDebugMode", "-psn_0_1", "/a/file", ""] {
            #expect(!CLITool.handles(firstArgument: argument))
        }
    }

    @Test func generates() {
        #expect(run("generate").stdout.count == 21)
        #expect(run("generate", "--length", "40", "--no-symbols").stdout.dropLast().allSatisfy { $0.isLetter || $0.isNumber })
        #expect(run("generate", "--pin", "8").stdout.dropLast().allSatisfy { $0.isNumber })
        #expect(run("generate", "--words", "5", "--separator", ".").stdout.split(separator: ".").count == 5)
    }

    /// The lines the app offers to copy, tried in a real shell.
    @Test func shellLines() throws {
        func shell(_ script: String) throws -> String {
            let process = Process(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-f", "-c", script]
            process.standardOutput = output
            try process.run()
            return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        }
        let path = "/a b/it's $HOME/agent.sock"
        #expect(try shell(ShellText.agentExport(socketPath: path) + "; printf %s \"$SSH_AUTH_SOCK\"") == path)

        #expect(ShellText.alias(toolPath: "/Applications/Passwards.app/Contents/MacOS/Passwards")
                == "alias passwards=/Applications/Passwards.app/Contents/MacOS/Passwards")

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cli it's \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let tool = folder.appendingPathComponent("tool").path
        try Data("#!/bin/sh\necho \"$#:$2\"\n".utf8).write(to: URL(fileURLWithPath: tool))
        chmod(tool, 0o755)
        #expect(try shell(ShellText.alias(toolPath: tool) + "\neval 'passwards get \"a b\"'") == "2:a b\n")

        let installed = folder.appendingPathComponent("installed").path
        let install = ShellText.installScript(toolPath: tool)
            .replacingOccurrences(of: "sudo ", with: "").replacingOccurrences(of: "mkdir -p /usr/local/bin && ", with: "").replacingOccurrences(of: "/usr/local/bin/passwards", with: ShellText.quoted(installed))
        #expect(try shell(install + " && \(ShellText.quoted(installed)) get 'a b'") == "2:a b\n")
    }

    /// After an update, the old app may still be running, or an old command may
    /// still be on its way. Neither may be taken for something else.
    @Test func messagesFromBeforeTheUpdate() throws {
        let get = try JSONDecoder().decode(CLIRequest.self, from: Data(#"{"command":"get","query":"GitHub","field":"password"}"#.utf8))
        #expect(get == CLIRequest(command: .get)) // no item, so the app refuses it
        #expect(try JSONDecoder().decode(CLIRequest.self, from: Data(#"{"command":"list"}"#.utf8)) == CLIRequest(command: .list))

        let reply = try JSONDecoder().decode(CLIResponse.self, from: Data(#"{"value":"hunter2","itemTitle":"GitHub","fieldLabel":"password"}"#.utf8))
        let output = CLITool(version: "", agentSocketPath: "", send: { _ in reply }, sshIdentities: { nil }).run(["item", "get", "GitHub"])
        #expect(output.exitCode != 0 && output.stdout.isEmpty && !output.stderr.isEmpty)
    }

    @Test func endToEndOverUnixSocket() async throws {
        struct Backend: CLIControlBackend {
            func handle(_ request: CLIRequest, peer: SocketPeer) async -> CLIResponse { CLIToolTests.app(request) }
        }
        let path = "/tmp/2pw-cli-\(UUID().uuidString.prefix(8)).sock"
        let server = CLIControlServer(socketPath: path, backend: Backend())
        try server.start()
        defer { server.stop() }
        let output = await Task.detached {
            CLITool(version: "", agentSocketPath: "", send: { CLIControlClient.send($0, socketPath: path) }, sshIdentities: { nil })
                .run(["item", "get", "GitHub", "--vault", "Work"])
        }.value
        #expect(output.stdout == "hunter2\n")
    }
}
