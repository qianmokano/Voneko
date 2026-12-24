import Foundation

// MARK: Operator selection (`AT+COPS`)

public struct OperatorSelection: Codable, Sendable, Equatable {
    /// `automatic` or `manual`.
    public var mode: String
    public var plmn: String?
    /// The AT+COPS access technology; the daemon sends a number or "".
    public var accessTechnology: JSONValue?
}

/// A network found by an operator scan. Scan events are already camelCase.
public struct OperatorCandidate: Codable, Sendable, Equatable, Identifiable {
    /// `available`, `current`, or `forbidden`.
    public var status: String?
    public var operatorName: String?
    public var shortName: String?
    public var plmn: String
    public var countryCode: String?
    public var rats: [String]?

    public var id: String { plmn + "/" + (rats?.joined(separator: ",") ?? "") }
    public var displayName: String { [operatorName, shortName].compactMap { $0 }.first { !$0.isEmpty } ?? plmn }
}

public struct OperatorScanEvent: Codable, Sendable, Equatable {
    /// `running`, `complete`, or `failed`.
    public var status: String
    public var candidates: [OperatorCandidate]?
    public var message: String?
}

private struct OperatorSelectionRequest: Codable, Sendable {
    var mode: String
    var plmn: String
    var rat: String
}

// MARK: Cell lock (LTE EARFCN + PCI)

public struct CellLockTarget: Codable, Sendable, Equatable, Hashable {
    public var earfcn: Int
    public var pci: Int

    public init(earfcn: Int, pci: Int) {
        self.earfcn = earfcn
        self.pci = pci
    }
}

public struct CellInfo: Codable, Sendable, Equatable, Identifiable {
    public var earfcn: Int
    public var pci: Int
    public var plmn: String?
    /// `serving` or `neighbor`.
    public var source: String?
    public var rsrp: Int?
    public var rsrq: Int?
    public var rssi: Int?
    public var sinr: Int?

    public var id: String { "\(earfcn)/\(pci)/\(source ?? "")" }
    public var target: CellLockTarget { CellLockTarget(earfcn: earfcn, pci: pci) }
}

public struct CellList: Codable, Sendable, Equatable {
    public var items: [CellInfo]?
    /// Whether the modem reports neighbours (`available`, `unsupported`, …).
    public var neighborsStatus: String?
}

public struct CellLockStatus: Codable, Sendable, Equatable {
    public var target: CellLockTarget?
}

// MARK: Cellular IMS (VoLTE) on the modem

public struct CellularIMSStatus: Codable, Sendable, Equatable {
    /// `mbn_default`, `force_enabled`, or `force_disabled`.
    public var mode: String?
    public var supported: Bool?
    public var configured: Bool?
    public var registered: Bool?
    public var voltecapable: Bool?
    public var csRegistered: Bool?
    public var rebooting: Bool?
    public var changed: Bool?

    enum CodingKeys: String, CodingKey {
        case mode, supported, configured, registered, csRegistered, rebooting, changed
        case voltecapable = "volteCapable"
    }
}

private struct IMSModeRequest: Codable, Sendable {
    var mode: String
}

/// A PDP context as the modem reports it (`AT+CGDCONT?`).
public struct ModemAPN: Codable, Sendable, Equatable, Identifiable {
    public var cid: Int
    public var apn: String
    public var ipVersion: String?

    public var id: Int { cid }
}

private struct ModemAPNList: Codable, Sendable {
    var items: [ModemAPN]?
}

// MARK: Card policy (per ICCID)

/// Settings that follow a SIM between devices.
public struct CardPolicy: Codable, Sendable, Equatable {
    public var iccid: String
    public var vowifiEnabled: Bool?
    public var airplaneEnabled: Bool?
    /// The APN used for cellular data; empty means the modem default.
    public var apn: String?
    public var ipVersion: String?
    public var customPhoneNumber: String?
    /// Empty selects the MBN by the card's home network.
    public var mbnProfile: String?
    public var source: String?
}

/// Only the fields present are changed.
public struct CardPolicyChange: Codable, Sendable, Equatable {
    public var apn: String?
    public var ipVersion: String?
    public var customPhoneNumber: String?
    public var mbnProfile: String?

    public init(apn: String? = nil, ipVersion: String? = nil, customPhoneNumber: String? = nil, mbnProfile: String? = nil) {
        self.apn = apn
        self.ipVersion = ipVersion
        self.customPhoneNumber = customPhoneNumber
        self.mbnProfile = mbnProfile
    }
}

public struct CardAPNProfile: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64
    public var apn: String
    public var username: String?
    public var hasPassword: Bool?
    public var proxy: String?
    public var mcc: String?
    public var mnc: String?
    public var ipVersion: String?
    public var roamingIpVersion: String?
    /// `NONE`, `PAP`, `CHAP`, or `PAP_OR_CHAP`.
    public var authType: String?
}

/// Body for creating or editing an APN profile. A nil password keeps the
/// stored one; `clearPassword` removes it.
public struct CardAPNProfileDraft: Codable, Sendable, Equatable {
    public var apn: String
    public var username: String
    public var password: String?
    public var clearPassword: Bool
    public var proxy: String
    public var mcc: String
    public var mnc: String
    public var ipVersion: String
    public var roamingIpVersion: String
    public var authType: String

    public init(
        apn: String = "", username: String = "", password: String? = nil, clearPassword: Bool = false,
        proxy: String = "", mcc: String = "", mnc: String = "", ipVersion: String = "IPV4V6",
        roamingIpVersion: String = "IP", authType: String = "NONE"
    ) {
        self.apn = apn
        self.username = username
        self.password = password
        self.clearPassword = clearPassword
        self.proxy = proxy
        self.mcc = mcc
        self.mnc = mnc
        self.ipVersion = ipVersion
        self.roamingIpVersion = roamingIpVersion
        self.authType = authType
    }

    public init(_ profile: CardAPNProfile) {
        self.init(
            apn: profile.apn, username: profile.username ?? "", proxy: profile.proxy ?? "",
            mcc: profile.mcc ?? "", mnc: profile.mnc ?? "", ipVersion: profile.ipVersion ?? "IPV4V6",
            roamingIpVersion: profile.roamingIpVersion ?? "IP", authType: profile.authType ?? "NONE"
        )
    }
}

private struct CardAPNList: Codable, Sendable {
    var items: [CardAPNProfile]?
}

// MARK: E911 (US SIMs; a short-lived carrier session per device)

public struct E911Carrier: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    /// `att_nsds`, `msp_websheet`, or `ts43_websheet`.
    public var method: String?
    public var verified: Bool?
    public var helpUrl: String?
    public var portalUrl: String?
}

public struct E911Address: Codable, Sendable, Equatable, Hashable {
    public var street: String
    public var unit: String
    public var city: String
    public var state: String
    public var zip: String

    public init(street: String = "", unit: String = "", city: String = "", state: String = "", zip: String = "") {
        self.street = street
        self.unit = unit
        self.city = city
        self.state = state
        self.zip = zip
    }

    public var singleLine: String {
        [street, unit, city, [state, zip].filter { !$0.isEmpty }.joined(separator: " ")]
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }
}

public struct E911Status: Codable, Sendable, Equatable {
    public var address: E911Address?
    public var addressStatus: String?
    public var wifiCalling: Bool?
    public var locationAccepted: Bool?
    public var termsAccepted: Bool?
    public var confirmed: Bool?
    public var confirmation: String?
    public var expiresAt: String?
}

/// The reply to opening E911 setup. Without `id` there is no in-app session
/// and the carrier's own portal (`carrier.portalUrl`) is the way forward.
public struct E911Session: Codable, Sendable, Equatable {
    public var id: String?
    public var carrier: E911Carrier
    public var expiresAt: String?
    public var terms: String?
    public var status: E911Status?
    public var portalAvailable: Bool?
    /// Set when the carrier rejected the module or SIM for in-app setup.
    public var setupError: String?
    public var reconnectScheduled: Bool?
}

public struct E911Candidate: Codable, Sendable, Equatable, Hashable {
    public var address: E911Address
    public var match: Bool?
}

private struct E911Candidates: Codable, Sendable {
    var candidates: [E911Candidate]?
}

private struct E911VerifyRequest: Codable, Sendable {
    var address: E911Address
}

private struct E911SubmitRequest: Codable, Sendable {
    var candidateIndex: Int
    var termsAccepted: Bool
}

// MARK: Endpoints

public extension VonekoClient {
    private func devicePath(_ id: String, _ tail: String) -> String {
        "/devices/\(Self.escape(id))/\(tail)"
    }

    func operatorSelection(deviceID: String) async throws -> OperatorSelection {
        try await get(devicePath(deviceID, "operator_selection"))
    }

    /// Selecting a network makes the modem deregister and search, which can
    /// take a minute.
    func selectOperator(deviceID: String, automatic: Bool, plmn: String = "", rat: String = "") async throws -> OperatorSelection {
        try await slowClient.send("POST", devicePath(deviceID, "operator_selection"), body: OperatorSelectionRequest(
            mode: automatic ? "automatic" : "manual", plmn: plmn, rat: rat
        ))
    }

    func reregisterOperator(deviceID: String) async throws -> OperatorSelection {
        try await slowClient.send("POST", devicePath(deviceID, "operator_selection/reregister"))
    }

    /// Streams scan progress; the last event is `complete` or `failed`.
    /// Scans take one to three minutes.
    func operatorScan(deviceID: String) -> AsyncThrowingStream<ServerSentEvent, Error> {
        events(devicePath(deviceID, "operator_selection/scan/stream"))
    }

    func cells(deviceID: String) async throws -> CellList {
        try await get(devicePath(deviceID, "cells"))
    }

    func cellLock(deviceID: String) async throws -> CellLockStatus {
        try await get(devicePath(deviceID, "cell-lock"))
    }

    /// Locks to `target`, or clears the lock when nil.
    func setCellLock(deviceID: String, _ target: CellLockTarget?) async throws -> CellLockStatus {
        if let target {
            return try await slowClient.send("PUT", devicePath(deviceID, "cell-lock"), body: target)
        }
        return try await slowClient.send("DELETE", devicePath(deviceID, "cell-lock"))
    }

    func cellularIMS(deviceID: String) async throws -> CellularIMSStatus {
        try await get(devicePath(deviceID, "cellular-ims"))
    }

    /// May reboot the modem (`rebooting` in the reply).
    func setCellularIMS(deviceID: String, mode: String) async throws -> CellularIMSStatus {
        try await slowClient.send("PATCH", devicePath(deviceID, "cellular-ims"), body: IMSModeRequest(mode: mode))
    }

    func modemAPNs(deviceID: String) async throws -> [ModemAPN] {
        let list: ModemAPNList = try await get(devicePath(deviceID, "network/apns"))
        return list.items ?? []
    }

    func cardPolicy(iccid: String) async throws -> CardPolicy {
        try await get("/cards/\(Self.escape(iccid))/policy")
    }

    func updateCardPolicy(iccid: String, _ change: CardPolicyChange) async throws -> CardPolicy {
        try await send("PUT", "/cards/\(Self.escape(iccid))/policy", body: change)
    }

    func cardAPNProfiles(iccid: String) async throws -> [CardAPNProfile] {
        let list: CardAPNList = try await get("/cards/\(Self.escape(iccid))/apns")
        return list.items ?? []
    }

    func saveCardAPNProfile(iccid: String, id: Int64?, _ draft: CardAPNProfileDraft) async throws -> CardAPNProfile {
        if let id {
            return try await send("PUT", "/cards/\(Self.escape(iccid))/apns/\(id)", body: draft)
        }
        return try await send("POST", "/cards/\(Self.escape(iccid))/apns", body: draft)
    }

    func deleteCardAPNProfile(iccid: String, id: Int64) async throws {
        let _: EmptyResponse = try await send("DELETE", "/cards/\(Self.escape(iccid))/apns/\(id)")
    }

    /// Opens a carrier session for the device's active SIM (US SIMs only;
    /// others get `e911_not_us`). Authenticates with the SIM, so it is slow.
    func openE911(deviceID: String) async throws -> E911Session {
        try await slowClient.send("POST", devicePath(deviceID, "vowifi/e911"))
    }

    func verifyE911(deviceID: String, session: String, address: E911Address) async throws -> [E911Candidate] {
        let reply: E911Candidates = try await slowClient.send(
            "POST", devicePath(deviceID, "vowifi/e911/\(Self.escape(session))/verify"), body: E911VerifyRequest(address: address)
        )
        return reply.candidates ?? []
    }

    func submitE911(deviceID: String, session: String, candidateIndex: Int, termsAccepted: Bool) async throws -> E911Session {
        try await slowClient.send(
            "POST", devicePath(deviceID, "vowifi/e911/\(Self.escape(session))/submit"),
            body: E911SubmitRequest(candidateIndex: candidateIndex, termsAccepted: termsAccepted)
        )
    }

    func refreshE911(deviceID: String, session: String) async throws -> E911Session {
        try await slowClient.send("POST", devicePath(deviceID, "vowifi/e911/\(Self.escape(session))/refresh"))
    }

    /// The daemon's hand-off page that forwards to the carrier's websheet.
    func e911PortalPage(deviceID: String, session: String) async throws -> String {
        let response = try await raw("GET", Self.apiPath(devicePath(deviceID, "vowifi/e911/\(Self.escape(session))/portal")), accept: "text/html")
        guard (200..<300).contains(response.head.status) else {
            _ = try Self.decode(EmptyResponse.self, status: response.head.status, body: response.body)
            throw VonekoError.protocolError("portal")
        }
        return String(decoding: response.body, as: UTF8.self)
    }

    func closeE911(deviceID: String, session: String) async throws {
        let _: EmptyResponse = try await send("DELETE", devicePath(deviceID, "vowifi/e911/\(Self.escape(session))"))
    }
}
