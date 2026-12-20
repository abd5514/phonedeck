import Darwin
import Foundation

enum SocketError: Error, LocalizedError {
    case create(Int32), connect(Int32), io(Int32), closed

    var errorDescription: String? {
        switch self {
        case .create(let e): return "socket() failed: \(String(cString: strerror(e)))"
        case .connect(let e): return "connect() failed: \(String(cString: strerror(e)))"
        case .io(let e): return "socket I/O failed: \(String(cString: strerror(e)))"
        case .closed: return "connection closed"
        }
    }
}

/// A small blocking TCP client for 127.0.0.1. Reads and writes block the calling
/// thread, so use it from a background thread. `close()` from any thread
/// unblocks a pending read.
final class TCPConnection: @unchecked Sendable {   // fd access is lock-guarded
    private let lock = NSLock()
    private var fd: Int32

    private init(fd: Int32) { self.fd = fd }

    static func connect(host: String = "127.0.0.1", port: UInt16) throws -> TCPConnection {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError.create(errno) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &on, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr(host)
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 else {
            let e = errno
            Darwin.close(fd)
            throw SocketError.connect(e)
        }
        return TCPConnection(fd: fd)
    }

    /// Reads exactly `count` bytes, or throws if the connection ends first.
    func readExactly(_ count: Int) throws -> Data {
        var data = Data(count: count)
        var done = 0
        while done < count {
            let n = data.withUnsafeMutableBytes { buf in
                Darwin.read(currentFD(), buf.baseAddress! + done, count - done)
            }
            if n == 0 { throw SocketError.closed }
            if n < 0 {
                if errno == EINTR { continue }
                throw SocketError.io(errno)
            }
            done += n
        }
        return data
    }

    func write(_ data: Data) throws {
        var done = 0
        while done < data.count {
            let n = data.withUnsafeBytes { buf in
                Darwin.write(currentFD(), buf.baseAddress! + done, data.count - done)
            }
            if n < 0 {
                if errno == EINTR { continue }
                throw SocketError.io(errno)
            }
            done += n
        }
    }

    func close() {
        lock.lock(); defer { lock.unlock() }
        guard fd >= 0 else { return }
        shutdown(fd, SHUT_RDWR)
        Darwin.close(fd)
        fd = -1
    }

    private func currentFD() -> Int32 {
        lock.lock(); defer { lock.unlock() }
        return fd
    }

    deinit { close() }

    /// Asks the OS for a free local TCP port.
    static func freePort() -> UInt16 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { Darwin.close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { p -> Int32 in
                bind(fd, p, len)
                return getsockname(fd, p, &len)
            }
        }
        return UInt16(bigEndian: addr.sin_port)
    }
}

extension Data {
    func bigEndianUInt32(at offset: Int) -> UInt32 {
        var v: UInt32 = 0
        for i in 0..<4 { v = v << 8 | UInt32(self[startIndex + offset + i]) }
        return v
    }

    func bigEndianUInt64(at offset: Int) -> UInt64 {
        var v: UInt64 = 0
        for i in 0..<8 { v = v << 8 | UInt64(self[startIndex + offset + i]) }
        return v
    }
}
