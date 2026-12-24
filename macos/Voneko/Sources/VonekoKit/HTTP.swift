import Foundation

public struct HTTPResponseHead: Sendable, Equatable {
    public var status: Int
    /// Header names are lowercased.
    public var headers: [String: String]
}

/// Buffered reader for an HTTP/1.1 response over any `ByteSource`.
struct HTTPReader {
    private let source: ByteSource
    private var buffer: [UInt8] = []
    private var eof = false
    private var body: BodyFraming?
    private var chunkRemaining = 0
    private var finished = false

    private enum BodyFraming {
        case length(Int)
        case chunked
        case untilClose
    }

    static let maxHeaderBytes = 64 * 1024

    init(source: ByteSource) {
        self.source = source
    }

    @discardableResult
    private mutating func fill() throws -> Bool {
        if eof { return false }
        let bytes = try source.read(maxLength: 16 * 1024)
        if bytes.isEmpty {
            eof = true
            return false
        }
        buffer.append(contentsOf: bytes)
        return true
    }

    /// Reads one CRLF- (or LF-) terminated line without its terminator.
    private mutating func readLine(limit: Int = maxHeaderBytes) throws -> String? {
        var searched = 0
        while true {
            if let index = buffer[searched...].firstIndex(of: UInt8(ascii: "\n")) {
                var line = buffer[..<index]
                if line.last == UInt8(ascii: "\r") { line = line.dropLast() }
                let text = String(decoding: line, as: UTF8.self)
                buffer.removeSubrange(...index)
                return text
            }
            searched = buffer.count
            if buffer.count > limit { throw VonekoError.protocolError("HTTP line is too long") }
            if try !fill() {
                if buffer.isEmpty { return nil }
                throw VonekoError.protocolError("connection closed mid-line")
            }
        }
    }

    private mutating func take(upTo count: Int) throws -> [UInt8] {
        if buffer.isEmpty, try !fill() { return [] }
        let size = min(count, buffer.count)
        let chunk = Array(buffer.prefix(size))
        buffer.removeFirst(size)
        return chunk
    }

    mutating func readHead() throws -> HTTPResponseHead {
        guard let statusLine = try readLine() else {
            throw VonekoError.protocolError("connection closed before the response")
        }
        let parts = statusLine.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2, parts[0].hasPrefix("HTTP/1."), let status = Int(parts[1]) else {
            throw VonekoError.protocolError("bad status line: \(statusLine)")
        }
        var headers: [String: String] = [:]
        var total = 0
        while let line = try readLine(), !line.isEmpty {
            total += line.utf8.count
            if total > Self.maxHeaderBytes { throw VonekoError.protocolError("headers too large") }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = headers[name].map { "\($0), \(value)" } ?? value
        }

        if status == 204 || status == 304 || (100..<200).contains(status) {
            body = .length(0)
        } else if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
            body = .chunked
        } else if let length = headers["content-length"].flatMap({ Int($0) }), length >= 0 {
            body = .length(length)
        } else {
            body = .untilClose
        }
        return HTTPResponseHead(status: status, headers: headers)
    }

    /// Returns the next piece of decoded body, or nil once the body is complete.
    mutating func nextBodyChunk() throws -> [UInt8]? {
        guard !finished, let body else { return nil }
        switch body {
        case .length(let remaining):
            if remaining == 0 {
                finished = true
                return nil
            }
            let chunk = try take(upTo: remaining)
            if chunk.isEmpty { throw VonekoError.protocolError("connection closed mid-body") }
            self.body = .length(remaining - chunk.count)
            return chunk
        case .untilClose:
            let chunk = try take(upTo: 64 * 1024)
            if chunk.isEmpty {
                finished = true
                return nil
            }
            return chunk
        case .chunked:
            if chunkRemaining == 0 {
                guard let sizeLine = try readLine() else {
                    throw VonekoError.protocolError("connection closed before chunk size")
                }
                let hex = sizeLine.split(separator: ";", maxSplits: 1).first.map(String.init) ?? ""
                guard let size = Int(hex.trimmingCharacters(in: .whitespaces), radix: 16), size >= 0 else {
                    throw VonekoError.protocolError("bad chunk size: \(sizeLine)")
                }
                if size == 0 {
                    // Trailer section ends with an empty line.
                    while let line = try readLine(), !line.isEmpty {}
                    finished = true
                    return nil
                }
                chunkRemaining = size
            }
            let chunk = try take(upTo: chunkRemaining)
            if chunk.isEmpty { throw VonekoError.protocolError("connection closed mid-chunk") }
            chunkRemaining -= chunk.count
            if chunkRemaining == 0 {
                guard let terminator = try readLine(), terminator.isEmpty else {
                    throw VonekoError.protocolError("missing chunk terminator")
                }
            }
            return chunk
        }
    }

    mutating func readBody(limit: Int = 32 * 1024 * 1024) throws -> [UInt8] {
        var data: [UInt8] = []
        while let chunk = try nextBodyChunk() {
            data.append(contentsOf: chunk)
            if data.count > limit { throw VonekoError.protocolError("response body too large") }
        }
        return data
    }
}

enum HTTPRequest {
    static func encode(
        method: String, path: String, body: [UInt8]?, accept: String, contentType: String = "application/json"
    ) -> [UInt8] {
        var head = "\(method) \(path) HTTP/1.1\r\n"
        head += "Host: vonekod\r\n"
        head += "User-Agent: Voneko-macOS\r\n"
        head += "Accept: \(headerValue(accept))\r\n"
        head += "Connection: close\r\n"
        if let body {
            head += "Content-Type: \(headerValue(contentType))\r\n"
            head += "Content-Length: \(body.count)\r\n"
        }
        head += "\r\n"
        return Array(head.utf8) + (body ?? [])
    }

    /// Header values come partly from plugin pages; never let one end the
    /// header line.
    static func headerValue(_ value: String) -> String {
        String(value.unicodeScalars.filter { $0 != "\r" && $0 != "\n" && $0 != "\0" })
    }
}
