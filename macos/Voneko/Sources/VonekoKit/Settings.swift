import Foundation

public struct SMSSettings: Codable, Sendable, Equatable {
    public var autoClearModemStorage: Bool
    /// Delete received one-time codes after a while. Both are nil when the
    /// daemon could not read the setting.
    public var autoDeleteOtpEnabled: Bool?
    /// 5 minutes to 30 days.
    public var autoDeleteOtpTtlMinutes: Int?
}

public struct VoWiFiSettings: Codable, Sendable, Equatable {
    public var imsApn: String
    public var mtuCompatibility: Bool
}

public struct LoggingSettings: Codable, Sendable, Equatable {
    /// `unlimited`, `count` or `days`.
    public var mode: String
    public var count: Int
    public var days: Int
    /// Minimum stored level: `debug`, `info`, `warn` or `error`.
    public var level: String
    public var storedLogs: Int?
    public var maxLogs: Int?
}

public struct UIPreferences: Codable, Sendable, Equatable {
    /// `zh` or `en`; also the language of daemon-generated text.
    public var language: String

    public init(language: String) {
        self.language = language
    }
}

/// One notification channel's stored config, keys exactly as the daemon uses
/// them. Secrets come back as the daemon's mask; sending the mask back keeps
/// the stored secret.
public typealias NotificationDocument = [String: JSONValue]

public struct USSDReply: Codable, Sendable, Equatable {
    public struct Result: Codable, Sendable, Equatable {
        public var status: String?
        public var text: String?
        public var raw: String?
        public var dcs: Int?
        public var continueable: Bool?
    }

    public var result: Result
    public var sessionId: String?

    /// The network is waiting for the user's next menu choice.
    public var awaitingInput: Bool {
        result.status == "awaiting_input" || result.continueable == true
    }
}

public struct ATReply: Codable, Sendable, Equatable {
    public var response: String
    public var final: String?
    public var durationMs: Int?
    public var urcs: [String]?

    public var succeeded: Bool { final == "OK" }

    /// The response text without the trailing final result, which the
    /// daemon appends to `response`.
    public var lines: String {
        var text = response.trimmingCharacters(in: .whitespacesAndNewlines)
        if let final, !final.isEmpty, text.hasSuffix(final) {
            text = String(text.dropLast(final.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }
}

private struct ATRequest: Codable, Sendable {
    var cmd: String
    var timeoutMs: Int
    var force: Bool
}

private struct USSDStart: Codable, Sendable {
    var command: String
    var timeoutMs: Int
}

private struct USSDContinue: Codable, Sendable {
    var sessionId: String
    var input: String
    var timeoutMs: Int
}

private struct USSDCancel: Codable, Sendable {
    var sessionId: String
}

public extension VonekoClient {
    func smsSettings() async throws -> SMSSettings { try await get("/settings/sms") }
    func saveSMSSettings(_ value: SMSSettings) async throws -> SMSSettings {
        try await send("PUT", "/settings/sms", body: value)
    }

    func vowifiSettings() async throws -> VoWiFiSettings { try await get("/settings/vowifi") }
    func saveVoWiFiSettings(_ value: VoWiFiSettings) async throws -> VoWiFiSettings {
        try await send("PUT", "/settings/vowifi", body: value)
    }

    func loggingSettings() async throws -> LoggingSettings { try await get("/settings/logging") }
    func saveLoggingSettings(_ value: LoggingSettings) async throws -> LoggingSettings {
        try await send("PUT", "/settings/logging", body: value)
    }

    func preferences() async throws -> UIPreferences { try await get("/settings/preferences") }
    func savePreferences(_ value: UIPreferences) async throws {
        let _: EmptyResponse = try await send("PUT", "/settings/preferences", body: value)
    }

    func notificationSettings() async throws -> [String: NotificationDocument] {
        try await document("GET", "/settings/notifications")
    }

    /// Saves one channel and returns every channel as stored.
    func saveNotification(channel: String, _ config: NotificationDocument) async throws -> [String: NotificationDocument] {
        try await document("PUT", "/settings/notifications", body: [channel: JSONValue.object(config)])
    }

    /// Sends a test message with the given (possibly unsaved) config.
    func testNotification(channel: String, _ config: NotificationDocument) async throws {
        let _: EmptyResponse = try await document(
            "POST", "/settings/notifications/\(Self.escape(channel))/test", body: JSONValue.object(config)
        )
    }

    /// Runs one AT command. Commands the daemon treats as disruptive are
    /// refused with `unsafe_at_command` unless `force` is set.
    func executeAT(deviceID: String, command: String, timeoutMs: Int = 10_000, force: Bool = false) async throws -> ATReply {
        try await send(
            "POST", "/devices/\(Self.escape(deviceID))/actions/at",
            body: ATRequest(cmd: command, timeoutMs: timeoutMs, force: force)
        )
    }

    func startUSSD(deviceID: String, command: String, timeoutMs: Int = 45_000) async throws -> USSDReply {
        try await slowClient.send(
            "POST", "/devices/\(Self.escape(deviceID))/actions/ussd",
            body: USSDStart(command: command, timeoutMs: timeoutMs)
        )
    }

    func continueUSSD(deviceID: String, sessionID: String, input: String, timeoutMs: Int = 45_000) async throws -> USSDReply {
        try await slowClient.send(
            "POST", "/devices/\(Self.escape(deviceID))/actions/ussd/continue",
            body: USSDContinue(sessionId: sessionID, input: input, timeoutMs: timeoutMs)
        )
    }

    func cancelUSSD(deviceID: String, sessionID: String) async throws {
        let _: EmptyResponse = try await send(
            "POST", "/devices/\(Self.escape(deviceID))/actions/ussd/cancel",
            body: USSDCancel(sessionId: sessionID)
        )
    }

    /// USSD round trips can exceed the default 30 s request timeout.
    internal var slowClient: VonekoClient { VonekoClient(socketPath: socketPath, timeout: 90) }
}
