import Foundation
import PasswardsCore

/// Headless CLI: the same binary, invoked from a terminal with a subcommand
/// instead of launching the GUI. The commands themselves are `CLITool` in
/// PasswardsCore; the vault is only ever opened by the running app, behind its
/// sockets.
nonisolated enum CLIMode {
    /// What `Boot` asks before opening the app. A mistyped command gets an error
    /// in the terminal instead of a second copy of the app.
    struct Commands {
        func contains(_ argument: String) -> Bool { CLITool.handles(firstArgument: argument) }
    }
    static let commands = Commands()

    static func run(_ arguments: [String]) -> Never {
        let agentSocket = SSHAgentServer.defaultSocketPath()
        let tool = CLITool(
            version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev",
            agentSocketPath: agentSocket,
            send: { CLIControlClient.send($0, socketPath: CLIControlServer.defaultSocketPath()) },
            sshIdentities: { SSHAgentClient.listIdentities(socketPath: agentSocket) })
        let output = tool.run(arguments)
        try? FileHandle.standardError.write(contentsOf: Data(output.stderr.utf8))
        try? FileHandle.standardOutput.write(contentsOf: Data(output.stdout.utf8))
        exit(output.exitCode)
    }
}
