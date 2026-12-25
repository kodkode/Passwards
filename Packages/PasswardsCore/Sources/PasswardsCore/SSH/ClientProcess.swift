#if os(macOS)
import Darwin
import Foundation

/// A running process, as far as the system lets a sandboxed app see it. Used to
/// tell the user which program is asking. Information only: a program running as
/// the same user can be started from, or pretend to be, another one.
public struct ClientProcess: Sendable, Equatable {
    public let pid: pid_t
    public let parentPID: pid_t
    /// Process IDs are reused, so an ID alone doesn't identify a process.
    public let startTime: Int64
    /// The leader of its terminal session: one per terminal window or tab.
    public let sessionID: pid_t
    /// Whether it runs in a terminal.
    public let hasTerminal: Bool
    public let path: String?
    public let name: String

    /// Unique for as long as the Mac runs.
    public var instance: String { "\(pid):\(startTime)" }

    public static func lookup(_ pid: pid_t) -> ClientProcess? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&query, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }

        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        let path = length > 0 ? String(decoding: buffer.prefix(Int(length)).map(UInt8.init(bitPattern:)), as: UTF8.self) : nil
        let command = withUnsafeBytes(of: info.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let start = info.kp_proc.p_un.__p_starttime
        return ClientProcess(
            pid: pid, parentPID: info.kp_eproc.e_ppid,
            startTime: Int64(start.tv_sec) * 1_000_000 + Int64(start.tv_usec),
            sessionID: getsid(pid), hasTerminal: info.kp_eproc.e_tdev != -1,
            path: path, name: path.map { ($0 as NSString).lastPathComponent } ?? command)
    }

    /// The process and the ones that started it, nearest first, up to but not
    /// including launchd.
    public static func ancestry(of pid: pid_t) -> [ClientProcess] {
        var chain: [ClientProcess] = []
        var next = pid
        while next > 1, chain.count < 32, let process = lookup(next) {
            // A "parent" younger than its child is a reused ID.
            if let child = chain.last, process.startTime > child.startTime { break }
            chain.append(process)
            next = process.parentPID
        }
        return chain
    }
}

/// The app behind a request, worked out from the asking process and what started it.
public struct ClientApp: Sendable, Equatable {
    /// "Terminal", or the program's own name when no app is involved.
    public let name: String
    /// The app's bundle, for its icon.
    public let bundlePath: String?
    /// What was run in it, such as "git › ssh".
    public let command: String
    public let identity: SSHClientIdentity
    public let hasTerminal: Bool

    private static let shells: Set<String> = ["zsh", "bash", "sh", "dash", "fish", "nu", "tcsh", "ksh", "login", "tmux", "screen"]

    /// `ownBundlePath` is skipped: our command-line tool is the app's own binary.
    public init?(chain: [ClientProcess], ownBundlePath: String) {
        guard let asking = chain.first, let last = chain.last else { return nil }
        let bundles = chain.map { process -> String? in
            // The outermost app, not a helper inside it.
            guard let path = process.path, let end = path.range(of: ".app/") else { return nil }
            let bundle = String(path[..<end.lowerBound]) + ".app"
            return bundle == ownBundlePath ? nil : bundle
        }
        let index = bundles.firstIndex { $0 != nil }
        let bundle = index.flatMap { bundles[$0] }
        // Without an app, whatever launchd started: a background job, tmux, a login over the network.
        let owner = bundle.flatMap { bundle in bundles.lastIndex { $0 == bundle }.map { chain[$0] } } ?? last

        name = bundle.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension } ?? owner.name
        bundlePath = bundle
        command = chain[..<(index ?? chain.count)].map(\.name).prefix { !Self.shells.contains($0) }
            .prefix(3).reversed().joined(separator: " › ")
        // The leader's instance, because a closed window's ID can be given to a new one.
        let leader = chain.first { $0.pid == asking.sessionID }?.instance ?? "\(asking.sessionID)"
        identity = SSHClientIdentity(app: owner.instance, session: "\(owner.instance)/\(leader)")
        hasTerminal = asking.hasTerminal && asking.sessionID > 0
    }
}
#endif
