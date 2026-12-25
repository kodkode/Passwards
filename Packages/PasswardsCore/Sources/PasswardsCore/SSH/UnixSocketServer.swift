import Foundation
import Synchronization

/// The program at the other end of a local socket.
public struct SocketPeer: Sendable {
    /// Its process ID when it connected; nil if the system didn't say.
    public let pid: pid_t?
    /// Whether it is still waiting for an answer.
    public let isConnected: @Sendable () -> Bool

    public init(pid: pid_t?, isConnected: @escaping @Sendable () -> Bool = { true }) {
        self.pid = pid
        self.isConnected = isConnected
    }
}

/// A request/response server on a Unix-domain socket, shared by the SSH agent and
/// the command-line channel. Messages are a 4-byte big-endian length plus body.
///
/// Plain sockets rather than Network.framework, which can't tell us which program
/// connected. Only this user may connect: the socket is mode 0600 and the peer's
/// user ID is checked.
final class UnixSocketServer: Sendable {
    typealias Handler = @Sendable (Data, SocketPeer) async -> Data

    /// Requests are tiny; the cap keeps a local program from exhausting memory.
    static let maxMessageLength = 256 * 1024
    private static let maxConnections = 64

    private struct State {
        var listener: DispatchSourceRead?
        /// Identifies the socket file we made, so `stop` can't remove a newer one.
        var inode: ino_t = 0
        var connections: [ObjectIdentifier: SocketConnection] = [:]
    }

    private let path: String
    private let handler: Handler
    private let state = Mutex(State())

    init(path: String, handler: @escaping Handler) {
        self.path = path
        self.handler = handler
    }

    deinit { stop() }

    func start() throws {
        try state.withLock { state in
            guard state.listener == nil else { return }
            try? FileManager.default.createDirectory(
                atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)

            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { throw POSIXError.last }
            do {
                guard var address = sockaddr_un(path: path) else { throw POSIXError(.ENAMETOOLONG) }
                unlink(path) // a stale socket file blocks bind
                let bound = withUnsafePointer(to: &address) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                    }
                }
                // Nobody can connect before `listen`, so the mode is never too open.
                guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 16) == 0 else { throw POSIXError.last }
            } catch {
                close(fd)
                throw error
            }
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            _ = fcntl(fd, F_SETFL, O_NONBLOCK)

            var info = stat()
            state.inode = lstat(path, &info) == 0 ? info.st_ino : 0
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue(label: "unix-socket-server"))
            source.setEventHandler { [weak self] in self?.acceptAll(fd) }
            source.setCancelHandler { close(fd) }
            source.resume()
            state.listener = source
        }
    }

    func stop() {
        let connections = state.withLock { state -> [SocketConnection] in
            guard let listener = state.listener else { return [] }
            listener.cancel()
            state.listener = nil
            var info = stat()
            if lstat(path, &info) == 0, info.st_ino == state.inode { unlink(path) }
            defer { state.connections = [:] }
            return Array(state.connections.values)
        }
        connections.forEach { $0.hangUp() }
    }

    private func acceptAll(_ listener: Int32) {
        while true {
            let fd = accept(listener, nil, nil)
            guard fd >= 0 else { return }
            var user = uid_t.max, group = gid_t.max
            guard getpeereid(fd, &user, &group) == 0, user == getuid() else {
                close(fd)
                continue
            }
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            _ = fcntl(fd, F_SETFL, 0) // inherits non-blocking from the listener
            // Fails if the caller has already hung up; answering it would then kill the app.
            guard UnixSocketClient.ignoreBrokenPipe(fd) else {
                close(fd)
                continue
            }

            let connection = SocketConnection(fd: fd)
            let id = ObjectIdentifier(connection)
            let accepted = state.withLock { state in
                guard state.listener != nil, state.connections.count < Self.maxConnections else { return false }
                state.connections[id] = connection
                return true
            }
            guard accepted else {
                connection.close()
                continue
            }
            var pid: pid_t = 0
            var size = socklen_t(MemoryLayout<pid_t>.size)
            let known = getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0 && pid > 0
            let peer = SocketPeer(pid: known ? pid : nil, isConnected: { [weak connection] in connection?.isPeerWaiting ?? false })

            Task { [weak self, handler] in
                while let message = await connection.read() {
                    let response = await handler(message, peer)
                    guard await connection.write(response) else { break }
                }
                connection.close()
                self?.state.withLock { _ = $0.connections.removeValue(forKey: id) }
            }
        }
    }
}

/// One accepted connection. Reads and writes block, so they run on its own queue.
private final class SocketConnection: Sendable {
    private let fd: Int32
    private let queue = DispatchQueue(label: "unix-socket-connection")
    private let isClosed = Mutex(false)

    init(fd: Int32) { self.fd = fd }

    /// Ends the connection and wakes a blocked read; `close` still has to follow.
    func hangUp() {
        isClosed.withLock { if !$0 { _ = shutdown(fd, SHUT_RDWR) } }
    }

    func close() {
        isClosed.withLock {
            if !$0 { Darwin.close(fd) }
            $0 = true
        }
    }

    var isPeerWaiting: Bool {
        isClosed.withLock { closed in
            guard !closed else { return false }
            var byte: UInt8 = 0
            return recv(fd, &byte, 1, MSG_PEEK | MSG_DONTWAIT) != 0 // 0 = hung up
        }
    }

    func read() async -> Data? {
        await onQueue { UnixSocketClient.readMessage(self.fd, maxLength: UnixSocketServer.maxMessageLength) }
    }

    func write(_ body: Data) async -> Bool {
        await onQueue { UnixSocketClient.writeMessage(self.fd, body) }
    }

    private func onQueue<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }
}

extension sockaddr_un {
    /// nil when the path is too long for a socket address (104 bytes).
    init?(path: String) {
        self.init()
        sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let fits = withUnsafeMutableBytes(of: &sun_path) { buffer in
            guard bytes.count < buffer.count else { return false }
            buffer.copyBytes(from: bytes)
            return true
        }
        guard fits else { return nil }
    }
}

private extension POSIXError {
    static var last: POSIXError { POSIXError(Code(rawValue: errno) ?? .EIO) }
}
