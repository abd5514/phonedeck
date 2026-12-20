import Foundation
import ImageIO

/// Reads WebDriverAgent's MJPEG stream (multipart: `--BoundaryString`, headers with
/// `Content-Length`, a blank line, then the JPEG) and hands out decoded frames.
///
/// Runs on its own thread with a blocking socket; `stop()` closes it.
final class MJPEGStream: @unchecked Sendable {
    private let port: UInt16
    private let onFrame: @Sendable (CGImage) -> Void
    private let onEnd: @Sendable (String?) -> Void
    private var connection: TCPConnection?
    private let lock = NSLock()
    private var stopped = false

    private let host: String

    init(host: String = "127.0.0.1", port: UInt16, onFrame: @escaping @Sendable (CGImage) -> Void, onEnd: @escaping @Sendable (String?) -> Void) {
        self.host = host
        self.port = port
        self.onFrame = onFrame
        self.onEnd = onEnd
    }

    func start() {
        Thread.detachNewThread { [self] in run() }
    }

    func stop() {
        lock.lock(); stopped = true; let c = connection; lock.unlock()
        c?.close()
    }

    private func run() {
        do {
            let conn = try TCPConnection.connect(host: host, port: port)
            lock.lock(); connection = conn; let isStopped = stopped; lock.unlock()
            if isStopped { conn.close(); return }

            // The server streams after any request line; send a minimal GET.
            try conn.write(Data("GET / HTTP/1.0\r\nHost: localhost\r\n\r\n".utf8))
            _ = try readHeaders(conn)   // HTTP response headers

            while true {
                let headers = try readHeaders(conn)
                guard let length = Self.contentLength(headers), length > 0, length < 20_000_000 else {
                    throw SessionError("Bad MJPEG part headers")
                }
                let jpeg = try conn.readExactly(length)
                if let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
                   let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                    onFrame(image)
                }
            }
        } catch {
            lock.lock(); let wasStopped = stopped; lock.unlock()
            onEnd(wasStopped ? nil : error.localizedDescription)
        }
    }

    /// Reads up to and including the next blank line ("\r\n\r\n"); skips leading CRLFs.
    private func readHeaders(_ conn: TCPConnection) throws -> String {
        var bytes = [UInt8]()
        while true {
            bytes.append(try conn.readExactly(1)[0])
            if bytes.count >= 4, bytes.suffix(4) == [13, 10, 13, 10] {
                let text = String(decoding: bytes, as: UTF8.self)
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { bytes.removeAll(); continue }
                return text
            }
            if bytes.count > 8192 { throw SessionError("MJPEG headers too long") }
        }
    }

    private static func contentLength(_ headers: String) -> Int? {
        for line in headers.split(separator: "\r\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
                return Int(parts[1].trimmingCharacters(in: .whitespaces))
            }
        }
        return nil
    }
}
