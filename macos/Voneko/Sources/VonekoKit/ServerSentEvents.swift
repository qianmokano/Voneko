import Foundation

public struct ServerSentEvent: Sendable, Equatable {
    public var event: String
    public var data: String
    public var id: String?

    public init(event: String = "message", data: String, id: String? = nil) {
        self.event = event
        self.data = data
        self.id = id
    }

    public func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try VonekoJSON.decoder.decode(T.self, from: Data(data.utf8))
    }
}

/// Incremental text/event-stream parser (WHATWG event-stream rules).
struct ServerSentEventParser {
    private var pending: [UInt8] = []
    private var event = ""
    private var dataLines: [String] = []
    private var id: String?

    mutating func feed(_ bytes: [UInt8]) -> [ServerSentEvent] {
        pending.append(contentsOf: bytes)
        var events: [ServerSentEvent] = []
        while let newline = pending.firstIndex(where: { $0 == UInt8(ascii: "\n") || $0 == UInt8(ascii: "\r") }) {
            let line = String(decoding: pending[..<newline], as: UTF8.self)
            var consumed = newline + 1
            if pending[newline] == UInt8(ascii: "\r") {
                // A lone CR at the end of the buffer may be the first half of CRLF.
                if consumed == pending.count { break }
                if pending[consumed] == UInt8(ascii: "\n") { consumed += 1 }
            }
            pending.removeFirst(consumed)
            if let dispatched = process(line) { events.append(dispatched) }
        }
        return events
    }

    private mutating func process(_ line: String) -> ServerSentEvent? {
        if line.isEmpty {
            defer {
                event = ""
                dataLines = []
            }
            guard !dataLines.isEmpty else { return nil }
            return ServerSentEvent(
                event: event.isEmpty ? "message" : event,
                data: dataLines.joined(separator: "\n"),
                id: id
            )
        }
        if line.hasPrefix(":") { return nil }
        let field: Substring
        var value: Substring
        if let colon = line.firstIndex(of: ":") {
            field = line[..<colon]
            value = line[line.index(after: colon)...]
            if value.hasPrefix(" ") { value = value.dropFirst() }
        } else {
            field = Substring(line)
            value = ""
        }
        switch field {
        case "event": event = String(value)
        case "data": dataLines.append(String(value))
        case "id": id = String(value)
        default: break
        }
        return nil
    }
}
