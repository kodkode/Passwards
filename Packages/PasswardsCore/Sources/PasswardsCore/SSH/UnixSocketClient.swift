import Foundation

/// One blocking, framed (4-byte big-endian length + body) request/response over
/// a Unix-domain socket, for the short-lived command-line process.
enum UnixSocketClient {
    static func request(_ message: Data, socketPath: String, maxResponse: Int = 16_000_000) -> Data? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard ignoreBrokenPipe(fd), var address = sockaddr_un(path: socketPath) else { return nil }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0, writeMessage(fd, message) else { return nil }
        return readMessage(fd, maxLength: maxResponse)
    }

    /// Writing to a closed connection reports an error instead of ending the process.
    static func ignoreBrokenPipe(_ fd: Int32) -> Bool {
        var on: Int32 = 1
        return setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) == 0
    }

    static func writeMessage(_ fd: Int32, _ body: Data) -> Bool {
        let framed = withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0) } + body
        return framed.withUnsafeBytes { raw in
            var written = 0
            while written < raw.count {
                let n = write(fd, raw.baseAddress!.advanced(by: written), raw.count - written)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { return false }
                written += n
            }
            return true
        }
    }

    static func readMessage(_ fd: Int32, maxLength: Int) -> Data? {
        guard let header = readExactly(fd, 4) else { return nil }
        let length = header.reduce(0) { $0 << 8 | Int($1) }
        guard length > 0, length <= maxLength else { return nil }
        return readExactly(fd, length)
    }

    private static func readExactly(_ fd: Int32, _ count: Int) -> Data? {
        var buffer = Data(count: count)
        let complete = buffer.withUnsafeMutableBytes { raw in
            var got = 0
            while got < count {
                let n = read(fd, raw.baseAddress!.advanced(by: got), count - got)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { return false }
                got += n
            }
            return true
        }
        return complete ? buffer : nil
    }
}
