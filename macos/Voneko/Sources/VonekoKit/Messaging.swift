import Foundation

// MARK: SMS

public struct SMSContact: Codable, Sendable, Equatable, Identifiable {
    public var deviceId: String
    public var deviceName: String?
    public var modemImei: String?
    public var iccid: String?
    public var imsi: String?
    public var localPhone: String?
    public var peer: String
    public var displayName: String?
    public var lastMessage: String?
    public var lastTimestamp: String?
    public var direction: String?
    public var lastSmsId: Int64?
    public var unreadCount: Int
    public var messageCount: Int?

    /// A conversation is one peer on one subscription of one device.
    public var id: String {
        [deviceId, iccid ?? "", imsi ?? "", peer].joined(separator: "\u{1F}")
    }

    public var title: String {
        if let displayName, !displayName.isEmpty { return displayName }
        return peer
    }

    public var lastDate: Date? { lastTimestamp.flatMap(VonekoDate.parse) }
}

public struct SMSMessage: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64
    public var messageId: String?
    public var deviceId: String
    public var iccid: String?
    public var imsi: String?
    public var peer: String
    public var direction: String
    public var body: String?
    public var decodeStatus: String?
    public var decodeError: String?
    public var timestamp: String
    public var status: String?
    public var source: String?
    public var partsTotal: Int?
    public var deliveryState: String?

    public var isOutgoing: Bool { direction == "outbound" || direction == "sent" }
    public var date: Date? { VonekoDate.parse(timestamp) }
}

public struct SMSSendRequest: Codable, Sendable {
    public var deviceId: String?
    public var phone: String
    public var message: String

    public init(deviceId: String?, phone: String, message: String) {
        self.deviceId = deviceId
        self.phone = phone
        self.message = message
    }
}

public struct SMSSendResult: Codable, Sendable, Equatable {
    public var id: Int64?
    public var partsTotal: Int?
    public var partsAccepted: Int?
    public var outcome: String?
    public var transport: String?
    public var warning: String?

    /// `delivered` or `accepted_unconfirmed` both mean the network took it.
    public var accepted: Bool { outcome == "delivered" || outcome == "accepted_unconfirmed" }
}

// MARK: Logs

public struct LogEntry: Codable, Sendable, Equatable {
    public var time: String
    public var level: String
    public var message: String
    public var caller: String?
    public var fields: JSONValue?

    public var date: Date? { VonekoDate.parse(time) }
}

private struct LogHistory: Decodable {
    var logs: [LogEntry]
}

// MARK: eSIM

public struct ESIMProfile: Codable, Sendable, Equatable, Identifiable {
    public var iccid: String
    public var name: String
    public var serviceProviderName: String?
    public var state: Int
    public var stateText: String?
    public var classText: String?

    public var id: String { iccid }
    /// SGP.22 ProfileState: 1 = enabled.
    public var isEnabled: Bool { state == 1 }
}

public struct ESIMCard: Codable, Sendable, Equatable, Identifiable {
    public var eid: String
    public var aidHex: String
    public var profiles: [ESIMProfile]

    public var id: String { aidHex + eid }
}

public struct ESIMChipEID: Codable, Sendable, Equatable {
    public var eid: String?
    public var manufacturer: String?
    public var freeNvramBytes: Int64?
}

public struct ESIMChipInfo: Codable, Sendable, Equatable {
    public var firmware: String?
    public var eids: [ESIMChipEID]?
}

public struct ESIMOverview: Codable, Sendable, Equatable {
    public var available: Bool?
    public var reason: String?
    public var chipInfo: ESIMChipInfo?
    public var profiles: [ESIMCard]
}

private struct ESIMSwitchRequest: Encodable {
    var iccid: String
    var aidHex: String

    enum CodingKeys: String, CodingKey {
        case iccid
        // The daemon accepts aid_hex or aidHex; send the snake_case form the
        // encoder would produce anyway, explicitly.
        case aidHex = "aid_hex"
    }
}

// MARK: Dates

public enum VonekoDate {
    /// Parses RFC 3339 timestamps with or without fractional seconds, as Go's
    /// `time.Time` marshals them.
    public static func parse(_ text: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: text) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: text) { return date }
        // Go may emit more than millisecond precision; trim to milliseconds.
        if let dot = text.firstIndex(of: "."),
           let zone = text[dot...].firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" }) {
            let digits = text[text.index(after: dot)..<zone]
            let trimmed = String(text[..<dot]) + "." + String(digits.prefix(3)) + String(text[zone...])
            return fractional.date(from: trimmed)
        }
        return nil
    }
}

// MARK: Endpoints

public extension VonekoClient {
    func smsContacts(deviceID: String? = nil, limit: Int = 200) async throws -> [SMSContact] {
        var query = [URLQueryItem(name: "limit", value: String(limit))]
        if let deviceID { query.append(URLQueryItem(name: "device_id", value: deviceID)) }
        return try await get("/sms/contacts" + Self.query(query))
    }

    /// Fetches a thread oldest-first; the daemon marks the returned inbound
    /// messages as read.
    func smsThread(_ contact: SMSContact, limit: Int = 100) async throws -> [SMSMessage] {
        try await get("/sms/thread" + Self.query(Self.threadQuery(contact) + [URLQueryItem(name: "limit", value: String(limit))]))
    }

    func sendSMS(_ request: SMSSendRequest) async throws -> SMSSendResult {
        try await send("POST", "/sms/send", body: request)
    }

    func deleteSMS(id: Int64) async throws {
        let _: EmptyResponse = try await send("DELETE", "/sms/messages/\(id)")
    }

    func deleteSMSThread(_ contact: SMSContact) async throws {
        let _: EmptyResponse = try await send("DELETE", "/sms/thread" + Self.query(Self.threadQuery(contact)))
    }

    func logHistory(lines: Int = 500) async throws -> [LogEntry] {
        let history: LogHistory = try await get("/logs/history?lines=\(lines)")
        return history.logs
    }

    /// Live log lines at or above `level` (debug, info, warn, error).
    func logStream(level: String? = nil) -> AsyncThrowingStream<ServerSentEvent, Error> {
        events("/logs/stream" + Self.query(level.map { [URLQueryItem(name: "level", value: $0)] } ?? []))
    }

    func esimOverview(deviceID: String) async throws -> ESIMOverview {
        try await get("/devices/\(Self.escape(deviceID))/esim")
    }

    /// Enables a profile. RF is turned off for the switch and the call returns
    /// only after the modem reports the new ICCID, which can take a minute.
    func switchESIMProfile(deviceID: String, iccid: String, aidHex: String) async throws {
        // A switch takes about a minute; give it its own generous timeout.
        let slow = VonekoClient(socketPath: socketPath, timeout: 240)
        let _: EmptyResponse = try await slow.send(
            "POST",
            "/devices/\(Self.escape(deviceID))/esim/actions/switch",
            body: ESIMSwitchRequest(iccid: iccid, aidHex: aidHex)
        )
    }

    static func threadQuery(_ contact: SMSContact) -> [URLQueryItem] {
        var items = [
            URLQueryItem(name: "peer", value: contact.peer),
            URLQueryItem(name: "device_id", value: contact.deviceId),
        ]
        if let imei = contact.modemImei, !imei.isEmpty { items.append(URLQueryItem(name: "modem_imei", value: imei)) }
        if let iccid = contact.iccid, !iccid.isEmpty { items.append(URLQueryItem(name: "iccid", value: iccid)) }
        if let imsi = contact.imsi, !imsi.isEmpty { items.append(URLQueryItem(name: "imsi", value: imsi)) }
        return items
    }

    /// Percent-encodes a query; `+` is escaped so phone numbers survive.
    static func query(_ items: [URLQueryItem]) -> String {
        guard !items.isEmpty else { return "" }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=?#")
        return "?" + items.map { item in
            let name = item.name.addingPercentEncoding(withAllowedCharacters: allowed) ?? item.name
            let value = (item.value ?? "").addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
            return "\(name)=\(value)"
        }.joined(separator: "&")
    }
}

extension SMSContact {
    /// The latest message ID per conversation, to compare successive polls.
    public static func latestIDs(_ contacts: [SMSContact]) -> [String: Int64] {
        Dictionary(contacts.map { ($0.id, $0.lastSmsId ?? 0) }, uniquingKeysWith: max)
    }

    /// Conversations whose latest message is an unread incoming one that
    /// wasn't there at the previous poll.
    public static func newIncoming(_ contacts: [SMSContact], since previous: [String: Int64]) -> [SMSContact] {
        contacts.filter { contact in
            guard let id = contact.lastSmsId, contact.unreadCount > 0,
                  contact.direction != "outbound", contact.direction != "sent" else { return false }
            return id > (previous[contact.id] ?? 0)
        }
    }
}
