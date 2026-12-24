import Darwin
import Foundation

public enum VonekoError: Error, Equatable, LocalizedError {
    /// The socket does not exist or nothing is listening: vonekod is not running.
    case daemonUnavailable(String)
    case transport(String)
    case timeout
    case protocolError(String)
    /// The daemon answered with `{"error":{"code","message"}}`.
    case api(status: Int, code: String, message: String)

    static func posix(_ call: String, _ code: Int32) -> VonekoError {
        .transport("\(call): \(String(cString: strerror(code)))")
    }

    public var errorDescription: String? {
        switch self {
        case .daemonUnavailable(let path): "Voneko service is not running (\(path))"
        case .transport(let detail): detail
        case .timeout: "The Voneko service did not respond in time"
        case .protocolError(let detail): "Unexpected response: \(detail)"
        case .api(_, _, let message): message
        }
    }
}

public enum VonekoJSON {
    public static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    public static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return encoder
    }
}

/// Decodes any body; for requests whose response carries nothing useful.
public struct EmptyResponse: Decodable, Sendable {
    public init() {}
    public init(from decoder: Decoder) throws {}
}

private struct DataEnvelope<T: Decodable>: Decodable {
    let data: T
}

private struct ErrorEnvelope: Decodable {
    struct Detail: Decodable {
        let code: String?
        let message: String?
    }
    let error: Detail?
}

/// Client for vonekod's HTTP/JSON API on its Unix socket.
public final class VonekoClient: Sendable {
    public let socketPath: String
    public let timeout: TimeInterval

    public init(socketPath: String = VonekoClient.defaultSocketPath(), timeout: TimeInterval = 30) {
        self.socketPath = socketPath
        self.timeout = timeout
    }

    /// Whether the service from before the rename to Voneko (VoCat) still runs.
    /// vonekod won't start next to it: both would claim the same modem.
    public static func legacyServiceIsRunning(
        socketPath: String = URL.applicationSupportDirectory
            .appending(path: "VoCat/run/vocatd.sock").path(percentEncoded: false)
    ) -> Bool {
        guard let socket = try? UnixSocket(path: socketPath, timeout: 1) else { return false }
        socket.close()
        return true
    }

    /// `$VONEKO_SOCKET`, else `~/Library/Application Support/Voneko/run/vonekod.sock`.
    public static func defaultSocketPath() -> String {
        if let override = ProcessInfo.processInfo.environment["VONEKO_SOCKET"], !override.isEmpty {
            return override
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appending(path: "Voneko/run/vonekod.sock").path(percentEncoded: false)
    }

    // MARK: Requests

    public func get<T: Decodable & Sendable>(_ path: String, as type: T.Type = T.self) async throws -> T {
        try await request("GET", path, body: nil, as: T.self)
    }

    public func send<T: Decodable & Sendable>(
        _ method: String,
        _ path: String,
        as type: T.Type = T.self
    ) async throws -> T {
        try await request(method, path, body: nil, as: T.self)
    }

    public func send<T: Decodable & Sendable, Body: Encodable>(
        _ method: String,
        _ path: String,
        body: Body,
        as type: T.Type = T.self
    ) async throws -> T {
        let encoded = try Array(VonekoJSON.encoder.encode(body))
        return try await request(method, path, body: encoded, as: T.self)
    }

    private func request<T: Decodable & Sendable>(
        _ method: String,
        _ path: String,
        body: [UInt8]?,
        as type: T.Type,
        decoder: JSONDecoder = VonekoJSON.decoder
    ) async throws -> T {
        let (head, payload) = try await perform(method: method, path: Self.apiPath(path), body: body)
        return try Self.decode(T.self, status: head.status, body: payload, decoder: decoder)
    }

    /// Like `get`/`send`, but keys are passed through untouched. For free-form
    /// documents (notification configs) whose keys must round-trip exactly.
    public func document<T: Decodable & Sendable>(
        _ method: String,
        _ path: String,
        body: (any Encodable & Sendable)? = nil,
        as type: T.Type = T.self
    ) async throws -> T {
        let encoded = try body.map { try Array(JSONEncoder().encode($0)) }
        return try await request(method, path, body: encoded, as: T.self, decoder: JSONDecoder())
    }

    static func apiPath(_ path: String) -> String {
        if path.hasPrefix("/api/") { return path }
        return "/api" + (path.hasPrefix("/") ? path : "/" + path)
    }

    static func decode<T: Decodable>(
        _ type: T.Type,
        status: Int,
        body: [UInt8],
        decoder: JSONDecoder = VonekoJSON.decoder
    ) throws -> T {
        let data = Data(body)
        guard (200..<300).contains(status) else {
            let detail = (try? VonekoJSON.decoder.decode(ErrorEnvelope.self, from: data))?.error
            let text = String(decoding: body.prefix(512), as: UTF8.self)
            throw VonekoError.api(
                status: status,
                code: detail?.code ?? "http_\(status)",
                message: detail?.message ?? (text.isEmpty ? "HTTP \(status)" : text)
            )
        }
        if T.self == EmptyResponse.self, let empty = EmptyResponse() as? T { return empty }
        let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        do {
            if let dictionary = object as? [String: Any], dictionary.keys.contains("data") {
                return try decoder.decode(DataEnvelope<T>.self, from: data).data
            }
            return try decoder.decode(T.self, from: data)
        } catch {
            throw VonekoError.protocolError("decode \(T.self): \(error)")
        }
    }

    /// A request whose response is returned undecoded. `path` is used as
    /// given (no `/api` prefix), for plugin assets and plugin API calls.
    public func raw(
        _ method: String, _ path: String, body: [UInt8]? = nil,
        contentType: String = "application/json", accept: String = "*/*"
    ) async throws -> (head: HTTPResponseHead, body: [UInt8]) {
        try await perform(method: method, path: path, body: body, contentType: contentType, accept: accept)
    }

    /// POSTs a body that is not JSON (multipart uploads) and decodes the
    /// JSON reply.
    public func upload<T: Decodable & Sendable>(
        _ path: String, body: [UInt8], contentType: String, as type: T.Type = T.self
    ) async throws -> T {
        let (head, payload) = try await perform(
            method: "POST", path: Self.apiPath(path), body: body, contentType: contentType, accept: "application/json"
        )
        return try Self.decode(T.self, status: head.status, body: payload)
    }

    private func perform(
        method: String, path: String, body: [UInt8]?,
        contentType: String = "application/json", accept: String = "application/json"
    ) async throws -> (HTTPResponseHead, [UInt8]) {
        let socketPath = socketPath
        let timeout = timeout
        let holder = SocketHolder()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let socket = try UnixSocket(path: socketPath, timeout: timeout)
                        holder.set(socket)
                        defer { socket.close() }
                        try socket.write(HTTPRequest.encode(
                            method: method, path: path, body: body, accept: accept, contentType: contentType
                        ))
                        var reader = HTTPReader(source: socket)
                        let head = try reader.readHead()
                        let payload = try reader.readBody()
                        continuation.resume(returning: (head, payload))
                    } catch {
                        continuation.resume(throwing: holder.cancelled ? CancellationError() : error)
                    }
                }
            }
        } onCancel: {
            holder.cancel()
        }
    }

    // MARK: Server-sent events

    /// Streams events from an SSE endpoint until the server ends the stream,
    /// an error occurs, or the consuming task is cancelled.
    public func events(_ path: String) -> AsyncThrowingStream<ServerSentEvent, Error> {
        let socketPath = socketPath
        let fullPath = Self.apiPath(path)
        return AsyncThrowingStream { continuation in
            let holder = SocketHolder()
            continuation.onTermination = { _ in holder.cancel() }
            DispatchQueue.global(qos: .utility).async {
                do {
                    // No read timeout: event streams are idle between events.
                    let socket = try UnixSocket(path: socketPath, timeout: nil)
                    holder.set(socket)
                    defer { socket.close() }
                    try socket.write(HTTPRequest.encode(method: "GET", path: fullPath, body: nil, accept: "text/event-stream"))
                    var reader = HTTPReader(source: socket)
                    let head = try reader.readHead()
                    guard head.status == 200 else {
                        let body = (try? reader.readBody(limit: 64 * 1024)) ?? []
                        _ = try Self.decode(EmptyResponse.self, status: head.status, body: body)
                        throw VonekoError.protocolError("HTTP \(head.status)")
                    }
                    var parser = ServerSentEventParser()
                    while let chunk = try reader.nextBodyChunk() {
                        for event in parser.feed(chunk) { continuation.yield(event) }
                    }
                    continuation.finish()
                } catch {
                    if holder.cancelled {
                        continuation.finish()
                    } else {
                        continuation.finish(throwing: error)
                    }
                }
            }
        }
    }
}

/// Lets a cancellation handler on another thread wake a blocked socket read.
private final class SocketHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var socket: UnixSocket?
    private var isCancelled = false

    var cancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isCancelled
    }

    func set(_ socket: UnixSocket) {
        lock.lock()
        self.socket = socket
        let cancelNow = isCancelled
        lock.unlock()
        if cancelNow { socket.shutdown() }
    }

    func cancel() {
        lock.lock()
        isCancelled = true
        let socket = socket
        lock.unlock()
        socket?.shutdown()
    }
}
