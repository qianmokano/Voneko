import Foundation

// MARK: Automatic tasks (`internal/server/automatic_tasks.go`)

public struct AutomaticTaskPayload: Codable, Sendable, Equatable {
    public var phone: String?
    public var message: String?
    public var durationSeconds: Int?

    public init(phone: String? = nil, message: String? = nil, durationSeconds: Int? = nil) {
        self.phone = phone
        self.message = message
        self.durationSeconds = durationSeconds
    }
}

/// A scheduled task. The same shape is sent back to create or update one;
/// the daemon ignores the read-only fields (`next_run_at`, `last_*`).
public struct AutomaticTask: Codable, Sendable, Equatable, Identifiable {
    /// `sms`, `call`, `cellular_attach`, or `public_ip` (developer mode).
    public var taskType: String
    /// `vowifi` or `cellular`.
    public var environment: String
    public var id: Int64
    public var name: String
    public var enabled: Bool
    public var deviceId: String
    public var profileIccid: String
    public var profileAid: String
    public var intervalDays: Int
    /// `YYYY-MM-DD` in `timezone`.
    public var startDate: String
    /// `HH:MM` in `timezone`.
    public var runTime: String
    public var timezone: String
    public var payload: AutomaticTaskPayload
    public var retryCount: Int
    public var notify: Bool
    public var revertProfile: Bool
    public var nextRunAt: String?
    public var lastRunAt: String?
    public var lastStatus: String?
    public var lastError: String?

    public init(
        taskType: String = "sms", environment: String = "vowifi", id: Int64 = 0, name: String = "",
        enabled: Bool = true, deviceId: String = "", profileIccid: String = "", profileAid: String = "",
        intervalDays: Int = 30, startDate: String, runTime: String = "10:00",
        timezone: String = TimeZone.current.identifier, payload: AutomaticTaskPayload = AutomaticTaskPayload(),
        retryCount: Int = 2, notify: Bool = true, revertProfile: Bool = true
    ) {
        self.taskType = taskType
        self.environment = environment
        self.id = id
        self.name = name
        self.enabled = enabled
        self.deviceId = deviceId
        self.profileIccid = profileIccid
        self.profileAid = profileAid
        self.intervalDays = intervalDays
        self.startDate = startDate
        self.runTime = runTime
        self.timezone = timezone
        self.payload = payload
        self.retryCount = retryCount
        self.notify = notify
        self.revertProfile = revertProfile
    }

    public var nextRun: Date? { VonekoDate.parseSet(nextRunAt) }
    public var lastRun: Date? { VonekoDate.parseSet(lastRunAt) }

    /// The daemon rejects unknown keys, so only the writable fields are sent
    /// (the id travels in the URL).
    private enum WritableKeys: String, CodingKey {
        case name, enabled, deviceId, profileIccid, profileAid, taskType, environment
        case intervalDays, startDate, runTime, timezone, payload, retryCount, notify, revertProfile
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: WritableKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(deviceId, forKey: .deviceId)
        try container.encode(profileIccid, forKey: .profileIccid)
        try container.encode(profileAid, forKey: .profileAid)
        try container.encode(taskType, forKey: .taskType)
        try container.encode(environment, forKey: .environment)
        try container.encode(intervalDays, forKey: .intervalDays)
        try container.encode(startDate, forKey: .startDate)
        try container.encode(runTime, forKey: .runTime)
        try container.encode(timezone, forKey: .timezone)
        try container.encode(payload, forKey: .payload)
        try container.encode(retryCount, forKey: .retryCount)
        try container.encode(notify, forKey: .notify)
        try container.encode(revertProfile, forKey: .revertProfile)
    }
}

public struct AutomaticTaskRun: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64
    public var taskId: Int64
    public var deviceId: String
    public var scheduledAt: String?
    public var startedAt: String?
    public var finishedAt: String?
    /// `queued`, `running`, `succeeded`, `failed`, …
    public var status: String
    public var attempts: Int
    public var output: String?
    public var error: String?

    public var scheduled: Date? { VonekoDate.parseSet(scheduledAt) }
    public var finished: Date? { VonekoDate.parseSet(finishedAt) }
}

public struct AutomaticTaskRunPage: Codable, Sendable, Equatable {
    public var runs: [AutomaticTaskRun]?
    public var total: Int
}

private struct TasksEnvelope: Codable, Sendable {
    var tasks: [AutomaticTask]?
}

// MARK: Upstream proxies (`internal/server/proxy_api.go`)

/// A SOCKS5 front proxy for VoWiFi. `password` reads back as the mask;
/// sending the mask (or nothing) keeps the stored one.
public struct UpstreamProxy: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var addr: String
    public var username: String
    public var password: String
    public var enabled: Bool

    public init(id: String = "", name: String = "", addr: String = "", username: String = "", password: String = "", enabled: Bool = true) {
        self.id = id
        self.name = name
        self.addr = addr
        self.username = username
        self.password = password
        self.enabled = enabled
    }
}

public struct ProxyProbe: Codable, Sendable, Equatable {
    public var reachable: Bool?
    public var handshakeOk: Bool?
    public var udpAssociateOk: Bool?
    public var udpExchangeOk: Bool?
    public var authMethod: String?
    public var relayAddr: String?
    public var roundTripMs: Int?
    public var diagnosis: String?
    public var hint: String?
    public var error: String?

    /// VoWiFi needs a real UDP round trip through the proxy.
    public var readyForVoWiFi: Bool { udpExchangeOk == true && error == nil }
}

public struct ProxyProbeResult: Codable, Sendable, Equatable {
    public var status: String
    public var proxy: UpstreamProxy?
    public var probe: ProxyProbe
    public var message: String?
}

public struct ProxyCountry: Codable, Sendable, Equatable, Identifiable {
    public var countryCode: String
    public var countryName: String
    public var mccs: [String]

    public var id: String { countryCode }
}

/// Routes every profile whose MCC belongs to the country through a proxy.
public struct CountryRule: Codable, Sendable, Equatable, Identifiable {
    public var countryCode: String
    public var countryName: String?
    public var upstreamProxyId: String
    public var enabled: Bool

    public var id: String { countryCode }
}

/// One eSIM profile (by ICCID) routed through a proxy; overrides country rules.
public struct ProfileProxyBinding: Codable, Sendable, Equatable, Identifiable {
    public var deviceId: String
    public var iccid: String
    public var profileName: String?
    public var upstreamProxyId: String

    public var id: String { iccid }

    public init(deviceId: String, iccid: String, profileName: String?, upstreamProxyId: String) {
        self.deviceId = deviceId
        self.iccid = iccid
        self.profileName = profileName
        self.upstreamProxyId = upstreamProxyId
    }
}

public struct ProxyRouteChange: Codable, Sendable, Equatable {
    public var reconnectRequested: Bool?
    public var reconnectError: String?
}

private struct BindRequest: Codable, Sendable {
    struct Item: Codable, Sendable {
        var deviceId: String
        var iccid: String
        var profileName: String
    }
    var upstreamProxyId: String
    var bindings: [Item]
}

private struct UnbindRequest: Codable, Sendable {
    var upstreamProxyId: String
    var iccids: [String]
}

private struct CountryRuleRequest: Codable, Sendable {
    var upstreamProxyId: String
    var enabled: Bool
}

// MARK: Export proxy (`internal/exportproxy`, developer mode only)

/// Serves an HTTP or SOCKS5 proxy whose traffic leaves through one
/// device's cellular interface.
public struct ExportProxyConfig: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var deviceId: String
    public var interface: String
    /// `http` or `socks5`.
    public var mode: String
    public var listenHost: String
    public var listenPort: Int
    public var enabled: Bool
    public var authEnabled: Bool
    public var username: String
    public var password: String

    public init(
        id: String = "", name: String = "", deviceId: String = "", interface: String = "", mode: String = "socks5",
        listenHost: String = "127.0.0.1", listenPort: Int = 1080, enabled: Bool = true,
        authEnabled: Bool = false, username: String = "", password: String = ""
    ) {
        self.id = id
        self.name = name
        self.deviceId = deviceId
        self.interface = interface
        self.mode = mode
        self.listenHost = listenHost
        self.listenPort = listenPort
        self.enabled = enabled
        self.authEnabled = authEnabled
        self.username = username
        self.password = password
    }
}

public struct ExportProxyStatus: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String?
    public var mode: String?
    public var enabled: Bool
    public var running: Bool
    public var listen: String?
    public var error: String?
}

private struct ExportConfigs<T: Codable & Sendable>: Codable, Sendable {
    var configs: [T]?
}

// MARK: Endpoints

public extension VonekoClient {
    func automaticTasks() async throws -> [AutomaticTask] {
        let envelope: TasksEnvelope = try await get("/automatic-tasks")
        return envelope.tasks ?? []
    }

    func automaticTaskRuns(limit: Int = 50, offset: Int = 0) async throws -> AutomaticTaskRunPage {
        try await get("/automatic-tasks/runs?limit=\(limit)&offset=\(offset)")
    }

    /// Creates the task when `id` is 0, otherwise replaces it.
    func saveAutomaticTask(_ task: AutomaticTask) async throws -> AutomaticTask {
        task.id == 0
            ? try await send("POST", "/automatic-tasks", body: task)
            : try await send("PUT", "/automatic-tasks/\(task.id)", body: task)
    }

    func deleteAutomaticTask(id: Int64) async throws {
        let _: EmptyResponse = try await send("DELETE", "/automatic-tasks/\(id)")
    }

    /// Queues the task now; the returned run is `queued`.
    func runAutomaticTask(id: Int64) async throws -> AutomaticTaskRun {
        try await send("POST", "/automatic-tasks/\(id)/run")
    }

    func upstreamProxies() async throws -> [UpstreamProxy] {
        try await get("/upstream-proxies")
    }

    /// Saves the proxy and probes it in one round trip (the probe can take
    /// several seconds).
    func saveUpstreamProxy(_ proxy: UpstreamProxy, isNew: Bool) async throws -> ProxyProbeResult {
        isNew
            ? try await slowClient.send("POST", "/upstream-proxies", body: proxy)
            : try await slowClient.send("PUT", "/upstream-proxies/\(Self.escape(proxy.id))", body: proxy)
    }

    func setUpstreamProxy(id: String, enabled: Bool) async throws -> ProxyRouteChange {
        try await send("PATCH", "/upstream-proxies/\(Self.escape(id))", body: EnabledRequest(enabled: enabled))
    }

    func deleteUpstreamProxy(id: String) async throws {
        let _: EmptyResponse = try await send("DELETE", "/upstream-proxies/\(Self.escape(id))")
    }

    /// Probes a stored proxy, or unsaved form values when `draft` is given.
    func probeUpstreamProxy(id: String, draft: UpstreamProxy? = nil) async throws -> ProxyProbeResult {
        if let draft {
            return try await slowClient.send("POST", "/upstream-proxy-probe", body: draft)
        }
        return try await slowClient.send("POST", "/upstream-proxies/\(Self.escape(id))/actions/probe")
    }

    func proxyCountries() async throws -> [ProxyCountry] {
        try await get("/upstream-proxy-countries")
    }

    func countryRules() async throws -> [CountryRule] {
        try await get("/upstream-proxy-country-rules")
    }

    func saveCountryRule(countryCode: String, proxyID: String, enabled: Bool) async throws -> CountryRule {
        try await send(
            "PUT", "/upstream-proxy-country-rules/\(Self.escape(countryCode))",
            body: CountryRuleRequest(upstreamProxyId: proxyID, enabled: enabled)
        )
    }

    func deleteCountryRule(countryCode: String) async throws {
        let _: EmptyResponse = try await send("DELETE", "/upstream-proxy-country-rules/\(Self.escape(countryCode))")
    }

    func profileProxyBindings() async throws -> [ProfileProxyBinding] {
        try await get("/upstream-proxy-profile-bindings")
    }

    func bindProfiles(_ bindings: [ProfileProxyBinding], to proxyID: String) async throws -> ProxyRouteChange {
        try await send("POST", "/upstream-proxy-profile-bindings", body: BindRequest(
            upstreamProxyId: proxyID,
            bindings: bindings.map { .init(deviceId: $0.deviceId, iccid: $0.iccid, profileName: $0.profileName ?? "") }
        ))
    }

    func unbindProfiles(iccids: [String], from proxyID: String) async throws -> ProxyRouteChange {
        try await send("DELETE", "/upstream-proxy-profile-bindings", body: UnbindRequest(upstreamProxyId: proxyID, iccids: iccids))
    }

    func exportProxies() async throws -> [ExportProxyConfig] {
        let envelope: ExportConfigs<ExportProxyConfig> = try await get("/export-proxies")
        return envelope.configs ?? []
    }

    func exportProxyStatus() async throws -> [ExportProxyStatus] {
        let envelope: ExportConfigs<ExportProxyStatus> = try await get("/export-proxies/status")
        return envelope.configs ?? []
    }

    /// Creates the proxy when `isNew`, otherwise replaces it. Saving starts
    /// or restarts its listener.
    func saveExportProxy(_ config: ExportProxyConfig, isNew: Bool) async throws -> ExportProxyConfig {
        isNew
            ? try await send("POST", "/export-proxies", body: config)
            : try await send("PUT", "/export-proxies/\(Self.escape(config.id))", body: config)
    }

    func deleteExportProxy(id: String) async throws {
        let _: EmptyResponse = try await send("DELETE", "/export-proxies/\(Self.escape(id))")
    }
}

public extension VonekoDate {
    /// Parses a Go timestamp, treating Go's zero time as unset.
    static func parseSet(_ text: String?) -> Date? {
        guard let text, let date = parse(text), date.timeIntervalSince1970 > 0 else { return nil }
        return date
    }
}
