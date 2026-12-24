import Foundation

/// What the daemon does with an incoming call on a SIM.
public enum IncomingCallAction: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Log the call and let it ring.
    case ignore
    case reject
    /// Answer and record the caller, for up to five minutes.
    case record

    public var id: Self { self }
}

public struct IncomingCall: Codable, Sendable, Equatable, Hashable, Identifiable {
    public enum Status: String, Sendable {
        case received, rejected, recording, recorded, unsupported, canceled, failed
    }

    public enum Transcription: String, Sendable {
        case pending, processing, completed, failed
    }

    public var id: Int64
    public var deviceId: String
    public var iccid: String?
    public var caller: String?
    public var receivedAt: String
    /// `cellular` or `vowifi`.
    public var environment: String
    /// Raw wire values, so an unknown one does not make the whole list fail.
    public var action: String
    public var status: String
    public var hasAudio: Bool
    /// `wav`, `amr` or `awb`.
    public var audioFormat: String?
    public var durationMs: Int64?
    public var transcriptionStatus: String?
    public var transcript: String?

    public var date: Date? { VonekoDate.parse(receivedAt) }
    public var state: Status? { Status(rawValue: status) }
    public var policy: IncomingCallAction? { IncomingCallAction(rawValue: action) }
    public var transcription: Transcription? { transcriptionStatus.flatMap(Transcription.init) }

    /// The daemon refuses to delete a call it is still handling.
    public var inProgress: Bool {
        state == .recording || (state == .received && policy != .ignore)
    }

    /// Whether the call's record is still going to change by itself.
    public var isChanging: Bool {
        inProgress || transcription == .pending || transcription == .processing
    }

    /// Replaces the newest part of a paged list (newest first) with a fresh
    /// first page. Older pages that were already loaded are kept.
    public static func merge(_ loaded: [IncomingCall], firstPage: [IncomingCall], pageSize: Int) -> [IncomingCall] {
        guard firstPage.count >= pageSize, let oldest = firstPage.last?.id else { return firstPage }
        return firstPage + loaded.filter { $0.id < oldest }
    }
}

public struct IncomingCallQuery: Sendable, Equatable {
    public enum Filter: String, Sendable, CaseIterable, Identifiable {
        case all, recorded, rejected
        public var id: Self { self }
    }

    public var filter: Filter
    public var deviceID: String?
    public var search: String

    public init(filter: Filter = .all, deviceID: String? = nil, search: String = "") {
        self.filter = filter
        self.deviceID = deviceID
        self.search = search
    }

    /// An API path for the page of calls older than `before`.
    func path(before: Int64?, limit: Int) -> String {
        var parts = ["limit=\(limit)"]
        if filter != .all { parts.append("filter=\(filter.rawValue)") }
        if let deviceID { parts.append("device_id=\(VonekoClient.escapeQuery(deviceID))") }
        let text = search.trimmingCharacters(in: .whitespaces)
        if !text.isEmpty { parts.append("q=\(VonekoClient.escapeQuery(text))") }
        if let before { parts.append("before_id=\(before)") }
        return "/calls?" + parts.joined(separator: "&")
    }
}

/// Retention and transcription of recorded calls.
public struct VoiceSettings: Codable, Sendable, Equatable {
    /// Days to keep recordings and call records; 0 keeps them.
    public var audioRetentionDays: Int
    public var historyRetentionDays: Int
    public var deleteAfterTranscription: Bool
    public var transcriptionEnabled: Bool
    public var cloudflareAccountId: String
    public var hasCloudflareToken: Bool

    public init(
        audioRetentionDays: Int = 0, historyRetentionDays: Int = 0, deleteAfterTranscription: Bool = false,
        transcriptionEnabled: Bool = false, cloudflareAccountId: String = "", hasCloudflareToken: Bool = false
    ) {
        self.audioRetentionDays = audioRetentionDays
        self.historyRetentionDays = historyRetentionDays
        self.deleteAfterTranscription = deleteAfterTranscription
        self.transcriptionEnabled = transcriptionEnabled
        self.cloudflareAccountId = cloudflareAccountId
        self.hasCloudflareToken = hasCloudflareToken
    }

    /// The checks the daemon makes. The stored token only counts for the
    /// account it was saved with.
    public func isValid(token: String, stored: VoiceSettings) -> Bool {
        let account = cloudflareAccountId.trimmingCharacters(in: .whitespaces)
        let token = token.trimmingCharacters(in: .whitespaces)
        guard account.isEmpty || (account.count == 32 && account.allSatisfy(\.isHexDigit)) else { return false }
        if !token.isEmpty && account.isEmpty { return false }
        guard transcriptionEnabled else { return true }
        return !account.isEmpty && (!token.isEmpty || (stored.hasCloudflareToken && stored.cloudflareAccountId == account))
    }
}

private struct VoiceSettingsRequest: Encodable {
    var audioRetentionDays: Int
    var historyRetentionDays: Int
    var deleteAfterTranscription: Bool
    var transcriptionEnabled: Bool
    var cloudflareAccountId: String
    var cloudflareToken: String
}

private struct IncomingCallList: Codable {
    var items: [IncomingCall]
}

private struct IncomingCallPolicyDocument: Codable {
    var incomingCallAction: IncomingCallAction
}

/// One attempt to find out which QQ user the bot should message.
public struct QQBotBinding: Codable, Sendable, Equatable, Identifiable {
    public enum Mode: String, Sendable { case qr, code }

    public var id: String
    public var mode: String
    /// The text to send to the bot, in `code` mode.
    public var code: String?
    /// What the QR code to scan contains, in `qr` mode.
    public var qrUrl: String?
    public var expiresAt: String
    /// `connecting`, `waiting`, `bound`, `expired`, `failed` or `canceled`.
    public var status: String
    public var error: String?

    public var isActive: Bool { status == "connecting" || status == "waiting" }
}

public extension VonekoClient {
    static let callPageSize = 50

    /// Calls newest first, starting with those older than `before`.
    func incomingCalls(_ query: IncomingCallQuery, before: Int64? = nil) async throws -> [IncomingCall] {
        let list: IncomingCallList = try await get(query.path(before: before, limit: Self.callPageSize))
        return list.items
    }

    /// The current state of one call; nil once it is deleted.
    func incomingCall(id: Int64) async throws -> IncomingCall? {
        let list: IncomingCallList = try await get(IncomingCallQuery().path(before: id + 1, limit: 1))
        return list.items.first { $0.id == id }
    }

    func incomingCallAudio(id: Int64) async throws -> Data {
        let (head, body) = try await raw("GET", "/api/calls/\(id)/audio")
        guard head.status == 200 else {
            // Throws the daemon's error.
            _ = try Self.decode(EmptyResponse.self, status: head.status, body: body)
            throw VonekoError.protocolError("audio status \(head.status)")
        }
        return Data(body)
    }

    func deleteIncomingCall(id: Int64) async throws {
        let _: EmptyResponse = try await send("DELETE", "/calls/\(id)")
    }

    /// Deletes only the recording; the call and its transcript stay.
    func deleteIncomingCallAudio(id: Int64) async throws {
        let _: EmptyResponse = try await send("DELETE", "/calls/\(id)/audio")
    }

    func incomingCallAction(iccid: String) async throws -> IncomingCallAction {
        let document: IncomingCallPolicyDocument = try await get("/cards/\(Self.escape(iccid))/incoming-call-policy")
        return document.incomingCallAction
    }

    func setIncomingCallAction(iccid: String, _ action: IncomingCallAction) async throws -> IncomingCallAction {
        let document: IncomingCallPolicyDocument = try await send(
            "PUT", "/cards/\(Self.escape(iccid))/incoming-call-policy",
            body: IncomingCallPolicyDocument(incomingCallAction: action)
        )
        return document.incomingCallAction
    }

    func voiceSettings() async throws -> VoiceSettings { try await get("/calls/settings") }

    /// An empty token keeps the stored one while the account is unchanged.
    func saveVoiceSettings(_ value: VoiceSettings, token: String) async throws -> VoiceSettings {
        try await send("PUT", "/calls/settings", body: VoiceSettingsRequest(
            audioRetentionDays: value.audioRetentionDays,
            historyRetentionDays: value.historyRetentionDays,
            deleteAfterTranscription: value.deleteAfterTranscription,
            transcriptionEnabled: value.transcriptionEnabled,
            cloudflareAccountId: value.cloudflareAccountId.trimmingCharacters(in: .whitespaces),
            cloudflareToken: token.trimmingCharacters(in: .whitespaces)
        ))
    }

    func qqBotBinding() async throws -> QQBotBinding? {
        try await get("/settings/notifications/qqbot/bind", as: QQBotBinding?.self)
    }

    /// Starts binding with the given (possibly unsaved) channel config. The
    /// daemon stores the config and the recipient once it succeeds.
    func startQQBotBinding(_ mode: QQBotBinding.Mode, config: NotificationDocument) async throws -> QQBotBinding {
        var body = config
        body["mode"] = .string(mode.rawValue)
        // Keys of the config must stay as they are; only the reply is mapped.
        let encoded = try Array(JSONEncoder().encode(body))
        let (head, reply) = try await raw("POST", "/api/settings/notifications/qqbot/bind", body: encoded)
        return try Self.decode(QQBotBinding.self, status: head.status, body: reply)
    }

    func cancelQQBotBinding(id: String) async throws {
        let _: EmptyResponse = try await send("DELETE", "/settings/notifications/qqbot/bind?id=\(Self.escapeQuery(id))")
    }
}
