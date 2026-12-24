import Testing
@testable import VonekoKit

/// Serves a fixed byte string in small pieces to exercise buffer boundaries.
final class PieceSource: ByteSource {
    private var bytes: [UInt8]
    private let pieceSize: Int

    init(_ text: String, pieceSize: Int = 3) {
        bytes = Array(text.utf8)
        self.pieceSize = pieceSize
    }

    func read(maxLength: Int) throws -> [UInt8] {
        let count = min(pieceSize, maxLength, bytes.count)
        defer { bytes.removeFirst(count) }
        return Array(bytes.prefix(count))
    }
}

@Suite struct HTTPReaderTests {
    @Test func contentLengthBody() throws {
        var reader = HTTPReader(source: PieceSource(
            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 11\r\n\r\n{\"data\":42}trailing-garbage"
        ))
        let head = try reader.readHead()
        #expect(head.status == 200)
        #expect(head.headers["content-type"] == "application/json")
        #expect(String(decoding: try reader.readBody(), as: UTF8.self) == "{\"data\":42}")
    }

    @Test(arguments: [1, 2, 5, 64])
    func chunkedBody(pieceSize: Int) throws {
        let raw = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"
            + "4;ext=1\r\nWiki\r\n" + "5\r\npedia\r\n" + "E\r\n in\r\n\r\nchunks.\r\n" + "0\r\nX-Trailer: 1\r\n\r\n"
        var reader = HTTPReader(source: PieceSource(raw, pieceSize: pieceSize))
        _ = try reader.readHead()
        #expect(String(decoding: try reader.readBody(), as: UTF8.self) == "Wikipedia in\r\n\r\nchunks.")
    }

    @Test func bodyUntilCloseAndNoContent() throws {
        var reader = HTTPReader(source: PieceSource("HTTP/1.1 500 Internal\r\n\r\nboom"))
        #expect(try reader.readHead().status == 500)
        #expect(try reader.readBody() == Array("boom".utf8))

        var empty = HTTPReader(source: PieceSource("HTTP/1.1 204 No Content\r\n\r\n"))
        #expect(try empty.readHead().status == 204)
        #expect(try empty.readBody().isEmpty)
    }

    @Test func truncatedResponsesFail() {
        var head = HTTPReader(source: PieceSource("HTTP/1.1 200 OK\r\nContent-Le"))
        #expect(throws: VonekoError.self) { try head.readHead() }

        var body = HTTPReader(source: PieceSource("HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nabc"))
        _ = try? body.readHead()
        #expect(throws: VonekoError.self) { try body.readBody() }

        var chunk = HTTPReader(source: PieceSource("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\n"))
        _ = try? chunk.readHead()
        #expect(throws: VonekoError.self) { try chunk.readBody() }
    }

    @Test func rejectsNonHTTP() {
        var reader = HTTPReader(source: PieceSource("SSH-2.0-OpenSSH\r\n"))
        #expect(throws: VonekoError.self) { try reader.readHead() }
    }

    @Test func requestEncoding() {
        let request = String(decoding: HTTPRequest.encode(method: "PATCH", path: "/api/x", body: Array("{}".utf8), accept: "application/json"), as: UTF8.self)
        #expect(request.hasPrefix("PATCH /api/x HTTP/1.1\r\n"))
        #expect(request.contains("Content-Length: 2\r\n"))
        #expect(request.contains("Connection: close\r\n"))
        #expect(request.hasSuffix("\r\n\r\n{}"))
    }
}

@Suite struct ServerSentEventParserTests {
    @Test func parsesVonekoFramingAcrossArbitrarySplits() {
        let stream = "event: overview\ndata: {\"a\":1}\n\n: keep-alive\n\nevent: log\r\ndata: line1\r\ndata: line2\r\n\r\ndata: plain\n\n"
        for split in 1...stream.utf8.count {
            var parser = ServerSentEventParser()
            let bytes = Array(stream.utf8)
            var events = parser.feed(Array(bytes[..<split]))
            events += parser.feed(Array(bytes[split...]))
            #expect(events == [
                ServerSentEvent(event: "overview", data: "{\"a\":1}"),
                ServerSentEvent(event: "log", data: "line1\nline2"),
                ServerSentEvent(event: "message", data: "plain"),
            ], "split at \(split)")
        }
    }

    @Test func incompleteEventIsNotDispatched() {
        var parser = ServerSentEventParser()
        #expect(parser.feed(Array("event: x\ndata: half".utf8)).isEmpty)
        #expect(parser.feed(Array("\n\n".utf8)) == [ServerSentEvent(event: "x", data: "half")])
    }
}
