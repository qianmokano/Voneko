import Foundation

// Wire types for vonekod's JSON API. Keys arrive in snake_case and are mapped
// with `.convertFromSnakeCase`, so property names are the camelCase form of
// the JSON key (`public_ip` → `publicIp`). Fields the daemon may omit are
// optional so a newer daemon never breaks decoding.

public struct SystemInfo: Codable, Sendable, Equatable {
    public var version: String
    public var buildTime: String?
    public var os: String?
    public var architecture: String?
    public var uptime: String?
    public var developer: Bool?
}

public struct HostInfo: Codable, Sendable, Equatable {
    public var cpuModel: String?
    public var boardModel: String?
    public var memoryModel: String?
    public var diskModel: String?
}

public struct HostPerformance: Codable, Sendable, Equatable {
    public var cpuPercent: Double
    public var memoryPercent: Double
    public var memoryUsedBytes: Int64
    public var memoryTotalBytes: Int64
    public var diskPercent: Double
    public var diskUsedBytes: Int64
    public var diskTotalBytes: Int64
    public var netRxBps: Double
    public var netTxBps: Double
}

public struct DashboardHost: Codable, Sendable, Equatable {
    public var host: HostInfo
    public var perf: HostPerformance
}

public struct VoWiFiTunnel: Codable, Sendable, Equatable {
    public var name: String?
    public var epdg: String?
    public var established: Bool?
    public var proxyMode: String?
    public var dataplaneMode: String?
}

public struct VoWiFiIMSCore: Codable, Sendable, Equatable {
    public var registered: Bool?
    public var registrationState: String?
}

public struct VoWiFiRuntime: Codable, Sendable, Equatable {
    public var phase: String
    public var enabled: Bool?
    public var active: Bool?
    public var carrierProfile: String?
    public var dataplaneMode: String?
    public var simReady: Bool?
    public var accessReady: Bool?
    public var tunnelReady: Bool?
    public var imsReady: Bool?
    public var smsReady: Bool?
    public var networkMode: String?
    public var regStatusText: String?
    public var lastError: String?
    public var lastErrorClass: String?
    public var lastReason: String?
    public var updatedAt: String?
    public var tunnel: VoWiFiTunnel?
    public var imscore: VoWiFiIMSCore?
}

public struct ModemSummary: Codable, Sendable, Equatable {
    public var `operator`: String?
    public var operatorCountryCode: String?
    public var homeCarrierName: String?
    public var cardMcc: String?
    public var cardMnc: String?
    public var cardCountry: String?
    public var serviceBlocked: Bool?
    public var blockedReason: String?
    public var networkMode: String?
    public var networkDuplex: String?
    public var radioBand: String?
    public var radioChannel: Int?
    public var signalDbm: Int?
    public var signalRsrp: Int?
    public var signalRsrq: Int?
    public var signalSinr: Int?
    public var imei: String?
    public var iccid: String?
    public var imsi: String?
    public var firmware: String?
    public var model: String?
    public var regStatus: Int?
    public var regStatusText: String?
    public var psAttached: Bool?
    public var simInserted: Bool?
    public var operatingMode: Int?
    public var phoneNumber: String?
}

public struct PublicIPInfo: Codable, Sendable, Equatable {
    public var ip: String?
    public var countryCode: String?
    public var city: String?
    public var organization: String?
}

public struct Device: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var deviceType: String?
    public var healthy: Bool
    public var running: Bool?
    public var controlOnline: Bool?
    public var physicalPresent: Bool?
    public var dataConnected: Bool?
    public var radioRegistered: Bool?
    public var publicIp: String?
    public var privateIp: String?
    public var interface: String?
    public var esimTransport: String?
    public var smsEnabled: Bool?
    public var networkEnabled: Bool?
    public var networkConnected: Bool?
    public var networkPhase: String?
    public var networkError: String?
    public var vowifiEnabled: Bool?
    public var vowifiActive: Bool?
    public var vowifiRuntime: VoWiFiRuntime?
    public var modem: ModemSummary?
    public var publicIpInfo: PublicIPInfo?
    public var registrationStateLabel: String?
    public var flightMode: Bool?
}

public struct DevicesResponse: Codable, Sendable, Equatable {
    public var deviceLimit: Int?
    public var devices: [Device]
}

public struct DashboardDevice: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var deviceType: String?
    public var model: String?
    public var interface: String?
    public var healthy: Bool
    public var `operator`: String?
    public var signalDbm: Int?
    public var networkMode: String?
    public var networkDuplex: String?
    public var networkConnected: Bool?
    public var publicIp: String?
    public var proxyPort: Int?
    public var vowifiActive: Bool?
    public var vowifiRuntime: VoWiFiRuntime?
}

public struct EnabledRequest: Codable, Sendable {
    public var enabled: Bool

    public init(enabled: Bool) {
        self.enabled = enabled
    }
}

// MARK: Endpoints

public extension VonekoClient {
    func systemInfo() async throws -> SystemInfo {
        try await get("/system/info")
    }

    func dashboardHost() async throws -> DashboardHost {
        try await get("/dashboard/host")
    }

    func dashboardDevices() async throws -> [DashboardDevice] {
        try await get("/dashboard/devices")
    }

    func devices() async throws -> DevicesResponse {
        try await get("/devices")
    }

    /// Persists the per-device VoWiFi switch; the runtime follows asynchronously.
    func setVoWiFi(deviceID: String, enabled: Bool) async throws {
        let _: EmptyResponse = try await send(
            "PATCH",
            "/devices/\(Self.escape(deviceID))/vowifi",
            body: EnabledRequest(enabled: enabled)
        )
    }

    /// Turns the modem's airplane mode (radio off) on or off. The daemon
    /// refuses while VoWiFi is enabled (`vowifi_owns_airplane_mode`), since
    /// VoWiFi keeps the radio off itself.
    func setFlightMode(deviceID: String, enabled: Bool) async throws {
        let _: EmptyResponse = try await send(
            "PATCH",
            "/devices/\(Self.escape(deviceID))/flight-mode",
            body: EnabledRequest(enabled: enabled)
        )
    }

    static func escape(_ component: String) -> String {
        component.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(["/"])) ?? component
    }

    /// For query values, where a bare `+` means a space (phone numbers!) and
    /// `&` or `=` would end the value.
    static func escapeQuery(_ value: String) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
    }
}

extension ModemSummary {
    /// The daemon reports 0 for readings the modem doesn't have (radio off,
    /// no service); treat those as missing.
    private static func reading(_ value: Int?) -> Int? { value == 0 ? nil : value }

    public var currentSignalDbm: Int? { Self.reading(signalDbm) }

    /// RSRP / RSRQ / SINR, or nil when none is reported.
    public var lteMetrics: String? {
        let values = [signalRsrp, signalRsrq, signalSinr].map(Self.reading)
        guard values.contains(where: { $0 != nil }) else { return nil }
        return values.map { $0.map(String.init) ?? "—" }.joined(separator: " / ")
    }

    /// "Band · channel", or nil when neither is reported.
    public var bandDescription: String? {
        let band = radioBand.flatMap { $0.isEmpty ? nil : $0 }
        let channel = Self.reading(radioChannel).map(String.init)
        let parts = [band, channel].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    public var networkDescription: String? {
        let parts = [networkMode, networkDuplex].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// The network the modem is registered on, if any.
    public var servingOperator: String? { `operator`.flatMap { $0.isEmpty ? nil : $0 } }
}
