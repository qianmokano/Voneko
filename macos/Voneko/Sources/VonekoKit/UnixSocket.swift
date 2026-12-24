import Darwin
import Foundation

/// A source of bytes. An empty result means end of stream.
public protocol ByteSource: AnyObject {
    func read(maxLength: Int) throws -> [UInt8]
}

/// A connected AF_UNIX stream socket.
///
/// Reads block, so callers run them off the main actor. `shutdown()` may be
/// called from any thread to wake a blocked read (used for task cancellation);
/// the owner closes the descriptor with `close()` once it is done reading.
final class UnixSocket: ByteSource, @unchecked Sendable {
    private let fd: Int32
    private let lock = NSLock()
    private var closed = false

    init(path: String, timeout: TimeInterval?) throws {
        var address = sockaddr_un()
        let pathBytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard pathBytes.count < capacity else {
            throw VonekoError.transport("socket path is too long: \(path)")
        }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw VonekoError.posix("socket", errno) }
        fd = descriptor

        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        if let timeout {
            var value = timeval(
                tv_sec: Int(timeout),
                tv_usec: Int32((timeout - timeout.rounded(.down)) * 1_000_000)
            )
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &value, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &value, socklen_t(MemoryLayout<timeval>.size))
        }

        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: pathBytes)
            raw[pathBytes.count] = 0
        }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if result != 0 {
            let code = errno
            Darwin.close(fd)
            closed = true
            if code == ENOENT || code == ECONNREFUSED {
                throw VonekoError.daemonUnavailable(path)
            }
            throw VonekoError.posix("connect", code)
        }
    }

    deinit { close() }

    func write(_ bytes: [UInt8]) throws {
        var offset = 0
        while offset < bytes.count {
            let written = bytes[offset...].withUnsafeBytes { raw in
                Darwin.write(fd, raw.baseAddress, raw.count)
            }
            if written < 0 {
                if errno == EINTR { continue }
                throw VonekoError.posix("write", errno)
            }
            offset += written
        }
    }

    func read(maxLength: Int) throws -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: maxLength)
        while true {
            let count = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress, raw.count)
            }
            if count >= 0 { return Array(buffer.prefix(count)) }
            if errno == EINTR { continue }
            if errno == EAGAIN || errno == EWOULDBLOCK { throw VonekoError.timeout }
            throw VonekoError.posix("read", errno)
        }
    }

    /// Wakes any blocked read; safe to call concurrently with `read`.
    func shutdown() {
        lock.lock()
        defer { lock.unlock() }
        if !closed { Darwin.shutdown(fd, SHUT_RDWR) }
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        if !closed {
            closed = true
            Darwin.close(fd)
        }
    }
}
