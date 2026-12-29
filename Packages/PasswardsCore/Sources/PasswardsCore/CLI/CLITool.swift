import Foundation

/// The `passwards` command-line tool, minus the process around it: arguments in,
/// text and exit code out.
public struct CLITool {
    public struct Output: Equatable, Sendable {
        public var stdout = ""
        public var stderr = ""
        public var exitCode: Int32 = 0
    }

    /// First words that make the app's binary act as this tool. Anything else that
    /// isn't an option is treated as a mistyped command, not a reason to open the app.
    public static func handles(firstArgument: String) -> Bool {
        if firstArgument.hasPrefix("-") { return ["--help", "-h", "--version", "-v"].contains(firstArgument) }
        return !firstArgument.isEmpty && !firstArgument.hasPrefix("/")
    }

    private let version: String
    private let agentSocketPath: String
    /// nil when the app can't be reached.
    private let send: (CLIRequest) -> CLIResponse?
    private let sshIdentities: () -> [SSHAgentClient.Identity]?

    public init(version: String, agentSocketPath: String,
                send: @escaping (CLIRequest) -> CLIResponse?,
                sshIdentities: @escaping () -> [SSHAgentClient.Identity]?) {
        self.version = version
        self.agentSocketPath = agentSocketPath
        self.send = send
        self.sshIdentities = sshIdentities
    }

    public func run(_ arguments: [String]) -> Output {
        do {
            return try execute(arguments)
        } catch {
            return Output(stderr: error.message + "\n", exitCode: error.code.rawValue)
        }
    }

    private func execute(_ arguments: [String]) throws(CLIFailure) -> Output {
        var words = arguments
        let command = words.isEmpty ? "help" : words.removeFirst()
        switch command {
        case "help", "--help", "-h": return Output(stdout: Self.help(for: words))
        case "version", "--version", "-v": return Output(stdout: "passwards \(version)\n")
        default: break
        }
        if words.prefix(while: { $0 != "--" }).contains(where: { $0 == "--help" || $0 == "-h" }) {
            return Output(stdout: Self.help(for: [command] + words))
        }
        switch command {
        case "item":
            let action = words.isEmpty ? "" : words.removeFirst()
            switch action {
            case "list", "ls": return try itemList(words)
            case "get": return try itemGet(words)
            default: throw Self.unknown(action, after: "passwards item", choices: "list, get")
            }
        case "vault":
            let action = words.isEmpty ? "" : words.removeFirst()
            guard ["list", "ls"].contains(action) else { throw Self.unknown(action, after: "passwards vault", choices: "list") }
            return try vaultList(words)
        case "read": return try read(words)
        case "generate": return try generate(words)
        case "ssh-agent":
            _ = try Arguments(words, command: command, maxPositional: 0)
            return Output(stdout: "\(agentSocketPath)\nexport SSH_AUTH_SOCK=\(ShellText.quoted(agentSocketPath))\n")
        case "ssh-keys": return try sshKeys(words)
        default:
            throw CLIFailure(.usage, "There is no command “\(command)”. Run “passwards help” to see them all.")
        }
    }

    private static func unknown(_ word: String, after prefix: String, choices: String) -> CLIFailure {
        CLIFailure(.usage, (word.isEmpty ? "“\(prefix)” needs one more word: " : "There is no “\(prefix) \(word)”. Use one of: ") + choices + ".")
    }

    // MARK: Commands that read the vault

    private func vaultList(_ words: [String]) throws(CLIFailure) -> Output {
        let options = try Arguments(words, command: "vault list", values: ["format"], maxPositional: 0)
        let json = try options.wantsJSON()
        let vaults = try ask(CLIRequest(command: .vaults)).vaults ?? []
        return json ? try Self.json(vaults) : Output(stdout: Self.table(vaults.map { [$0.id, $0.name] }))
    }

    private func itemList(_ words: [String]) throws(CLIFailure) -> Output {
        let options = try Arguments(words, command: "item list", values: ["vault", "category", "tag", "format"],
                                    flags: ["favorite"], maxPositional: 0)
        let json = try options.wantsJSON()
        let request = CLIRequest(command: .list, vault: options["vault"], category: options["category"],
                                 tag: options["tag"], favorite: options.has("favorite") ? true : nil)
        let items = try ask(request).items ?? []
        if json { return try Self.json(items) }
        return Output(stdout: Self.table(items.map { [$0.id, $0.title, $0.username, $0.category, $0.vault.name] }),
                      stderr: items.isEmpty ? "No items found.\n" : "")
    }

    private func itemGet(_ words: [String]) throws(CLIFailure) -> Output {
        let options = try Arguments(words, command: "item get", values: ["vault", "fields", "format"], flags: ["otp"], maxPositional: 2)
        let json = try options.wantsJSON()
        guard let item = options.positional.first, !item.isEmpty else {
            throw CLIFailure(.usage, "Name an item: passwards item get <item>. Run “passwards help item get” for more.")
        }
        var names = options.positional.dropFirst().map(\.self)
        if let list = options["fields"] {
            guard names.isEmpty else { throw CLIFailure(.usage, "Name the fields either after the item or with --fields, not both.") }
            names = list.split(separator: ",").map { name in
                let name = name.trimmingCharacters(in: .whitespaces)
                return name.hasPrefix("label=") ? String(name.dropFirst("label=".count)) : name
            }
            guard !names.isEmpty, !names.contains("") else {
                throw CLIFailure(.usage, "--fields needs field names, such as --fields username,password.")
            }
        }
        let selection: CLIRequest.Selection
        if options.has("otp") {
            guard names.isEmpty else { throw CLIFailure(.usage, "Use either --otp or field names, not both.") }
            selection = .oneTimePassword
        } else if !names.isEmpty {
            selection = .fields(names, section: nil, attribute: nil)
        } else {
            selection = json ? .all : .primary
        }
        return try get(CLIRequest(command: .get, vault: options["vault"], item: item, selection: selection), json: json)
    }

    private func read(_ words: [String]) throws(CLIFailure) -> Output {
        let options = try Arguments(words, command: "read", flags: ["no-newline"], short: ["n": "no-newline"], maxPositional: 1)
        guard let text = options.positional.first else {
            throw CLIFailure(.usage, "Give a secret reference: passwards read op://vault/item/field")
        }
        let reference = try SecretReference.parse(text)
        let request = CLIRequest(command: .get, vault: reference.vault, item: reference.item,
                                 selection: .fields([reference.field], section: reference.section, attribute: reference.attribute))
        var output = try get(request, json: false)
        if options.has("no-newline") { output.stdout = String(output.stdout.unicodeScalars.dropLast()) }
        return output
    }

    private func get(_ request: CLIRequest, json: Bool) throws(CLIFailure) -> Output {
        var request = request
        if !json { request.needsValues = true }
        let response = try ask(request)
        guard let item = response.item, let fields = response.fields, !fields.isEmpty else {
            throw CLIFailure(.failed, "Passwards sent no answer.")
        }
        if json {
            struct Item: Encodable {
                let id, title, category: String
                let vault: CLIVaultSummary
                let tags: [String]
                let favorite: Bool
                let fields: [CLIFieldValue]
            }
            return try Self.json(Item(id: item.id, title: item.title, category: item.category, vault: item.vault,
                                      tags: item.tags, favorite: item.favorite, fields: fields))
        }
        // The app has checked this, unless an older one is still running after an update.
        try CLIResolver.refuseEmpty(fields)
        // Values go to stdout, ready to pipe; which item they came from to stderr.
        return Output(stdout: fields.map(\.value).joined(separator: "\n") + "\n",
                      stderr: "# \(fields.map(\.label).joined(separator: ", ").singleLine) of \(item.title.singleLine) (\(item.vault.name.singleLine))\n")
    }

    private func ask(_ request: CLIRequest) throws(CLIFailure) -> CLIResponse {
        guard let response = send(request) else {
            throw CLIFailure(.unreachable, "Can’t reach Passwards. Open the app and turn on command-line access: Developer, then Command Line.")
        }
        if let failure = response.failure { throw failure }
        return response
    }

    // MARK: Commands that don't

    private func generate(_ words: [String]) throws(CLIFailure) -> Output {
        let options = try Arguments(words, command: "generate", values: ["length", "words", "separator", "pin"],
                                    flags: ["no-numbers", "no-symbols", "capitalize"], maxPositional: 0)
        func only(_ allowed: Set<String>) throws(CLIFailure) {
            if let extra = options.names.subtracting(allowed).min() {
                throw CLIFailure(.usage, "--\(extra) can’t be combined with \(allowed.sorted().first { options.has($0) }.map { "--\($0)" } ?? "a random password").")
            }
        }
        if options.has("pin") {
            try only(["pin"])
            return Output(stdout: PasswordGenerator.pin(length: try options.number("pin", in: 3...12, default: 6)) + "\n")
        }
        if options.has("words") {
            try only(["words", "separator", "capitalize"])
            let separators: [String: PasswordGenerator.Separator] = [
                "-": .hyphens, " ": .spaces, ".": .periods, ",": .commas, "_": .underscores, "number": .numbers,
            ]
            guard let separator = separators[options["separator"] ?? "-"] else {
                throw CLIFailure(.usage, "--separator can be “-”, “.”, “,”, “_”, “ ” or “number”.")
            }
            return Output(stdout: PasswordGenerator.memorable(.init(
                wordCount: try options.number("words", in: 3...15, default: 5), separator: separator,
                capitalize: options.has("capitalize"))) + "\n")
        }
        try only(["length", "no-numbers", "no-symbols"])
        return Output(stdout: PasswordGenerator.random(.init(
            length: try options.number("length", in: 8...100, default: 20),
            includeNumbers: !options.has("no-numbers"), includeSymbols: !options.has("no-symbols"))) + "\n")
    }

    private func sshKeys(_ words: [String]) throws(CLIFailure) -> Output {
        _ = try Arguments(words, command: "ssh-keys", maxPositional: 0)
        guard let identities = sshIdentities() else {
            throw CLIFailure(.unreachable, "Can’t reach the Passwards SSH agent. Open the app and turn it on: Developer, then SSH Agent.")
        }
        return Output(stdout: identities.map { $0.authorizedKeyLine + "\n" }.joined(),
                      stderr: identities.isEmpty
                          ? "No keys are being offered. Unlock Passwards, and check that your vault has SSH Key items.\n"
                          : identities.map { "  \($0.fingerprintSHA256)\n" }.joined())
    }

    // MARK: Output

    /// Tab-separated, one row per line. Titles can hold anything, so control
    /// characters are removed: they could redraw the terminal or fake a row.
    private static func table(_ rows: [[String]]) -> String {
        rows.map { $0.map(\.singleLine).joined(separator: "\t") + "\n" }.joined()
    }

    private static func json(_ value: some Encodable) throws(CLIFailure) -> Output {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { throw CLIFailure(.failed, "Couldn’t write JSON.") }
        return Output(stdout: String(decoding: data, as: UTF8.self) + "\n")
    }

    // MARK: Help

    private static func help(for words: [String]) -> String {
        let topic = words.filter { !$0.hasPrefix("-") }
        if topic.starts(with: ["item", "list"]) { return itemListHelp }
        if topic.starts(with: ["item", "get"]) { return itemGetHelp }
        switch topic.first {
        case "item": return itemListHelp + "\n" + itemGetHelp
        case "read": return readHelp
        case "generate": return generateHelp
        case "vault": return "Usage: passwards vault list [--format json]\n\nLists your vaults: ID and name.\n"
        case "ssh-agent": return "Usage: passwards ssh-agent\n\nPrints the SSH agent’s socket, and the line that points ssh and git at it.\n"
        case "ssh-keys": return "Usage: passwards ssh-keys\n\nLists the public keys the SSH agent offers.\n"
        default: return overview
        }
    }

    private static let overview = """
        Passwards on the command line

        Usage: passwards <command> [options]

        Your vault
          vault list                 List your vaults.
          item list                  List items. Filter by vault, category, tag, or favorites.
          item get <item>            Read an item’s password, or the fields you name.
          read <reference>           Read one field: op://vault/item/field

        Tools
          generate                   Make a password, passphrase, or PIN.
          ssh-agent                  Show how to point ssh and git at Passwards.
          ssh-keys                   List the public keys the SSH agent offers.

          help [command]             Show help. “passwards item get --help” works too.
          version                    Show the version.

        “item”, “vault” and “read” need Passwards open and unlocked, with command-line
        access turned on (Developer, then Command Line). Every read asks for Touch ID.

        Exit codes
          0 done   1 failed   2 wrong usage   3 can’t reach Passwards   4 locked
          5 not found   6 name fits more than one   7 not approved

        """

    private static let itemListHelp = """
        Usage: passwards item list [options]

        Lists items: ID, title, username, category, vault. Archived and deleted items
        are left out.

          --vault <name or ID>       Only this vault.
          --category <name>          Only this category, such as “login” or “SSH Key”.
          --tag <tag>                Only items with this tag or one nested in it.
          --favorite                 Only favorites.
          --format json              Print JSON.

        """

    private static let itemGetHelp = """
        Usage: passwards item get <item> [field] [options]

        Reads from the item with this title or ID. Prints its password unless you name
        something else. A one-time password prints as the current code.

          --vault <name or ID>       Look in this vault only.
          --fields <a,b,…>           Read these fields, one per line. If one of them is
                                     empty, nothing is printed (exit code 5).
          --otp                      Read the current one-time password.
          --format json              Print JSON. Without --fields, the whole item.
                                     Shows empty fields too, if another has a value.

        Examples
          passwards item get GitHub
          passwards item get GitHub --vault Work --fields username,password
          passwards item get GitHub --otp

        """

    private static let readHelp = """
        Usage: passwards read [-n] op://vault/item/[section/]field[?…]

        Reads one field. Names ignore case; use an ID where a name contains “/” or “?”,
        or fits more than one thing.

          -n, --no-newline           Don’t end with a line break.
          ?attribute=otp             The current one-time password.
          ?attribute=otp-secret      The setup secret behind a one-time password.
          ?ssh-format=openssh        An SSH private key in OpenSSH format.

        Examples
          passwards read op://Personal/GitHub/password
          passwards read "op://Personal/GitHub/one-time password?attribute=otp"

        """

    private static let generateHelp = """
        Usage: passwards generate [options]

        Makes a password. It isn’t saved anywhere.

          --length <8–100>           Characters. 20 if left out.
          --no-numbers               Leave out numbers.
          --no-symbols               Leave out symbols.

          --words <3–15>             A passphrase of this many words instead.
          --separator <character>    Between words: “-”, “.”, “,”, “_”, “ ” or “number”.
          --capitalize               Capitalize each word.

          --pin <3–12>               A PIN of this many digits instead.

        """
}

/// A command's words, split into options and the rest.
private struct Arguments {
    private(set) var positional: [String] = []
    private var values: [String: String] = [:]
    private var flags: Set<String> = []

    /// Accepts `--name value`, `--name=value`, and `--` before words that start with “-”.
    init(_ words: [String], command: String, values allowedValues: Set<String> = [], flags allowedFlags: Set<String> = [],
         short: [String: String] = [:], maxPositional: Int) throws(CLIFailure) {
        let help = "Run “passwards help \(command)” to see how it works."
        var rest = words[...]
        while let word = rest.popFirst() {
            if word == "--" {
                positional += rest
                break
            }
            guard word.hasPrefix("-"), word != "-" else {
                positional.append(word)
                continue
            }
            let halves = word.drop { $0 == "-" }.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            var name = halves.first ?? ""
            if !word.hasPrefix("--") { name = short[name] ?? "" }
            if allowedFlags.contains(name) {
                guard halves.count == 1 else { throw CLIFailure(.usage, "--\(name) doesn’t take a value. \(help)") }
                flags.insert(name)
            } else if allowedValues.contains(name) {
                guard let value = halves.count == 2 ? halves[1] : rest.popFirst() else {
                    throw CLIFailure(.usage, "--\(name) needs a value. \(help)")
                }
                guard values.updateValue(value, forKey: name) == nil else {
                    throw CLIFailure(.usage, "--\(name) is given twice.")
                }
            } else {
                throw CLIFailure(.usage, "“passwards \(command)” has no option “\(word)”. \(help)")
            }
        }
        guard positional.count <= maxPositional else {
            throw CLIFailure(.usage, "“\(positional[maxPositional])” is one word too many. Put names with spaces in quotes. \(help)")
        }
    }

    subscript(_ name: String) -> String? { values[name] }
    func has(_ name: String) -> Bool { names.contains(name) }
    var names: Set<String> { flags.union(values.keys) }

    func wantsJSON() throws(CLIFailure) -> Bool {
        switch values["format"]?.lowercased() {
        case nil, "text": return false
        case "json": return true
        case let other?: throw CLIFailure(.usage, "“\(other)” isn’t a format. Use --format json.")
        }
    }

    func number(_ name: String, in range: ClosedRange<Int>, default fallback: Int) throws(CLIFailure) -> Int {
        guard let text = values[name] else { return fallback }
        guard let number = Int(text), range.contains(number) else {
            throw CLIFailure(.usage, "--\(name) must be a number from \(range.lowerBound) to \(range.upperBound).")
        }
        return number
    }
}

/// Lines to paste into a shell or a config file.
public enum ShellText {
    /// Quoted, if it needs it, so the shell takes it literally.
    public static func quoted(_ text: String) -> String {
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/._-")
        return !text.isEmpty && text.unicodeScalars.allSatisfy(plain.contains) ? text :
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func agentExport(socketPath: String) -> String { "export SSH_AUTH_SOCK=\(quoted(socketPath))" }

    /// For ~/.ssh/config. ssh allows double quotes there, with no way to escape one.
    public static func sshConfig(socketPath: String) -> String { "Host *\n  IdentityAgent \"\(socketPath)\"" }

    /// One server for ~/.ssh/config, under its own name. The port is left out if nil.
    public static func sshConfig(host: String, user: String?, port: Int?, socketPath: String) -> String {
        // ssh knows double quotes here, but there is no way to write one inside them.
        func value(_ text: String) -> String {
            quoted(text) == text ? text : "\"" + text.singleLine.replacingOccurrences(of: "\"", with: "") + "\""
        }
        return (["Host \(value(host))"] + [user.map { "User \(value($0))" }, port.map { "Port \($0)" },
                                          "IdentityAgent \(value(socketPath))"].compactMap(\.self))
            .joined(separator: "\n  ")
    }

    public static func alias(toolPath: String) -> String { "alias passwards=\(quoted(quoted(toolPath)))" }

    /// Installs a small script on the PATH, which scripts can use and an alias can't.
    /// (A link to the binary wouldn't do: the app couldn't find its own files.)
    public static func installScript(toolPath: String) -> String {
        "sudo mkdir -p /usr/local/bin && printf '#!/bin/sh\\nexec %s \"$@\"\\n' \(quoted(quoted(toolPath))) | sudo tee /usr/local/bin/passwards >/dev/null && sudo chmod 755 /usr/local/bin/passwards"
    }
}
