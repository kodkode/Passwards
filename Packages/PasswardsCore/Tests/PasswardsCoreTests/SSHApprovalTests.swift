import Foundation
import Testing
@testable import PasswardsCore

@Suite("SSH approvals and callers")
struct SSHApprovalTests {
    private let key = Data("key".utf8)
    private let now = Date(timeIntervalSince1970: 1_000_000)
    private let tab1 = SSHClientIdentity(app: "Terminal:1", session: "a")
    private let tab2 = SSHClientIdentity(app: "Terminal:1", session: "b")
    private let editor = SSHClientIdentity(app: "Editor:7", session: "c")

    private func approvals(_ scope: SSHApprovalScope, duration: TimeInterval? = nil, by client: SSHClientIdentity?) -> SSHApprovals {
        var approvals = SSHApprovals()
        approvals.remember(keyBlob: key, scope: scope, client: client, duration: duration, now: now, lockCount: 0)
        return approvals
    }

    @Test func scopes() {
        for (scope, expected) in [(SSHApprovalScope.everyRequest, [false, false, false]), (.session, [true, false, false]),
                                  (.app, [true, true, false]), (.allApps, [true, true, true])] {
            let approvals = approvals(scope, by: tab1)
            let covered = [tab1, tab2, editor].map { approvals.covers(keyBlob: key, client: $0, now: now, lockCount: 0) }
            #expect(covered == expected, "\(scope)")
            #expect(!approvals.covers(keyBlob: Data("other key".utf8), client: tab1, now: now, lockCount: 0))
        }
    }

    @Test func endsOnLock() {
        var approvals = approvals(.allApps, by: tab1)
        #expect(!approvals.covers(keyBlob: key, client: tab1, now: now, lockCount: 1))
        approvals.clear()
        #expect(!approvals.covers(keyBlob: key, client: tab1, now: now, lockCount: 0))
    }

    @Test func endsWhenItsTimeIsUp() {
        let approvals = approvals(.app, duration: 60, by: tab1)
        #expect(approvals.covers(keyBlob: key, client: tab1, now: now + 59, lockCount: 0))
        #expect(!approvals.covers(keyBlob: key, client: tab1, now: now + 60, lockCount: 0))
    }

    @Test func unknownCallersAreNotRemembered() {
        #expect(!approvals(.app, by: nil).covers(keyBlob: key, client: nil, now: now, lockCount: 0))
        #expect(!approvals(.session, by: tab1).covers(keyBlob: key, client: nil, now: now, lockCount: 0))
        #expect(approvals(.allApps, by: nil).covers(keyBlob: key, client: nil, now: now, lockCount: 0))
    }

    @Test func findsTheCaller() throws {
        let chain = ClientProcess.ancestry(of: getpid())
        let me = try #require(chain.first)
        #expect(me.pid == getpid() && me.parentPID == getppid())
        #expect(me.path != nil && !me.name.isEmpty)
        #expect(chain.count > 1 && !chain.contains { $0.pid <= 1 })
        #expect(ClientProcess.lookup(getpid())?.instance == me.instance)
        #expect(ClientProcess.lookup(-5) == nil)
    }

    private func process(_ pid: pid_t, _ path: String, session: pid_t = 50, terminal: Bool = true) -> ClientProcess {
        ClientProcess(pid: pid, parentPID: 0, startTime: Int64(1000 - pid), sessionID: session, hasTerminal: terminal,
                      path: path, name: (path as NSString).lastPathComponent)
    }

    @Test func namesTheApp() throws {
        let own = "/Applications/Passwards.app"
        let terminal = process(10, "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal", terminal: false)
        let shell = [process(30, "/bin/zsh"), process(20, "/usr/bin/login"), terminal]

        let git = try #require(ClientApp(chain: [process(50, "/usr/bin/ssh"), process(40, "/usr/bin/git")] + shell, ownBundlePath: own))
        #expect(git.name == "Terminal" && git.command == "git › ssh" && git.hasTerminal)
        #expect(git.bundlePath == "/System/Applications/Utilities/Terminal.app")
        #expect(git.identity.app == terminal.instance)

        // Another tab: same app, other session.
        let tab = try #require(ClientApp(chain: [process(51, "/usr/bin/ssh", session: 60)] + shell, ownBundlePath: own))
        #expect(tab.identity.app == git.identity.app && tab.identity.session != git.identity.session)

        // A new tab that was given the ID of a closed one is still another session.
        let reused = ClientProcess(pid: 30, parentPID: 0, startTime: 7, sessionID: 30, hasTerminal: true, path: "/bin/zsh", name: "zsh")
        let before = try #require(ClientApp(chain: [process(51, "/usr/bin/ssh", session: 30)] + shell, ownBundlePath: own))
        let after = try #require(ClientApp(chain: [process(52, "/usr/bin/ssh", session: 30), reused, terminal], ownBundlePath: own))
        #expect(before.identity.app == after.identity.app && before.identity.session != after.identity.session)

        // Without a known session, "this terminal window" can't be offered.
        #expect(try !#require(ClientApp(chain: [process(51, "/usr/bin/ssh", session: -1)] + shell, ownBundlePath: own)).hasTerminal)

        // Our own tool isn't the app that asks.
        let tool = try #require(ClientApp(chain: [process(52, own + "/Contents/MacOS/Passwards")] + shell, ownBundlePath: own))
        #expect(tool.name == "Terminal")

        // A helper belongs to the app around it, and to that app's main process.
        let code = "/Applications/Visual Studio Code.app/Contents/"
        let main = process(12, code + "MacOS/Electron", terminal: false)
        let editor = try #require(ClientApp(chain: [
            process(53, "/usr/bin/ssh", terminal: false),
            process(41, code + "Frameworks/Code Helper (Plugin).app/Contents/MacOS/Code Helper (Plugin)", terminal: false), main,
        ], ownBundlePath: own))
        #expect(editor.name == "Visual Studio Code" && editor.identity.app == main.instance && !editor.hasTerminal)

        // No app at all.
        let job = try #require(ClientApp(chain: [process(54, "/usr/bin/ssh"), process(42, "/opt/backup")], ownBundlePath: own))
        #expect(job.name == "backup" && job.bundlePath == nil && job.identity.app == process(42, "").instance)
        #expect(ClientApp(chain: [], ownBundlePath: own) == nil)
    }

    @Test func activityIsCappedAndForgotten() async {
        let log = MemoryActivityLog()
        for index in 0..<(MemoryActivityLog.capacity + 5) {
            await log.append(DeveloperActivity(tool: .ssh, app: "\(index)", command: "ssh", outcome: .approved))
        }
        #expect(await log.recent(limit: 2).map(\.app) == ["504", "503"])
        #expect(await log.recent(limit: .max).count == MemoryActivityLog.capacity)
        await log.vaultDidLock()
        #expect(await log.recent(limit: 2).isEmpty)
    }
}

@Suite("Unix socket server")
struct UnixSocketServerTests {
    private let path = "/tmp/2pw-sock-\(UUID().uuidString.prefix(8)).sock"

    private func ask(_ text: String) async -> String? {
        let path = path
        return await Task.detached { UnixSocketClient.request(Data(text.utf8), socketPath: path) }.value
            .map { String(decoding: $0, as: UTF8.self) }
    }

    @Test func tellsWhoIsAskingAndStaysPrivate() async throws {
        let server = UnixSocketServer(path: path) { message, peer in
            Data("\(String(decoding: message, as: UTF8.self)) \(peer.pid ?? 0) \(peer.isConnected())".utf8)
        }
        try server.start()
        defer { server.stop() }
        let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(await ask("hello") == "hello \(getpid()) true")
        async let first = ask("a"), second = ask("b")
        #expect(await [first, second] == ["a \(getpid()) true", "b \(getpid()) true"])
    }

    @Test func noticesThatTheCallerLeft() async throws {
        let (reports, report) = AsyncStream.makeStream(of: Bool.self)
        var events = reports.makeAsyncIterator()
        let server = UnixSocketServer(path: path) { _, peer in
            report.yield(peer.isConnected())
            for _ in 0..<100 where peer.isConnected() { try? await Task.sleep(for: .milliseconds(10)) }
            report.yield(!peer.isConnected())
            return Data([1])
        }
        try server.start()
        defer { server.stop() }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = try #require(sockaddr_un(path: path))
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        #expect(connected == 0 && UnixSocketClient.writeMessage(fd, Data([1])))
        #expect(await events.next() == true) // the request is being handled
        close(fd)
        #expect(await events.next() == true) // and noticed the hang-up
        // The answer went nowhere, and the server is still there.
        #expect(await ask("?") != nil)
    }

    /// Turning the feature off and on again quickly must not leave it dead.
    @Test func anOldServerLeavesANewOnesSocketAlone() async throws {
        let old = UnixSocketServer(path: path) { _, _ in Data("old".utf8) }
        let new = UnixSocketServer(path: path) { _, _ in Data("new".utf8) }
        try old.start()
        try new.start()
        old.stop()
        #expect(await ask("?") == "new")
        new.stop()
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(await ask("?") == nil)
        try new.start()
        #expect(await ask("?") == "new")
        new.stop()
    }

    @Test func refusesAPathThatIsTooLong() {
        let server = UnixSocketServer(path: "/tmp/" + String(repeating: "x", count: 120)) { _, _ in Data() }
        #expect(throws: POSIXError.self) { try server.start() }
    }
}
