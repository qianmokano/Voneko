import Foundation

/// A modem or SIM reader found by a fresh hardware scan
/// (`GET /devices/discovered`). Entries already bound to a configured device
/// carry `configured == true`.
public struct DiscoveredDevice: Codable, Sendable, Equatable, Identifiable {
    public var discoveryKey: String
    public var hardwareKind: String?
    public var readerName: String?
    public var deviceType: String?
    public var controlPath: String?
    public var netInterface: String?
    public var usbPath: String?
    public var vendorId: Int?
    public var productId: Int?
    public var driverName: String?
    public var atPort: String?
    public var imei: String?
    public var mode: String?
    public var configured: Bool?
    public var configuredId: String?
    public var degraded: Bool?
    public var discoveryIssue: String?

    public var id: String { discoveryKey }

    public var isReader: Bool {
        hardwareKind == "pcsc" || mode?.lowercased() == "pcsc"
    }

    /// The backend the daemon should drive this hardware with, chosen the same
    /// way the web UI did.
    public var backend: String {
        let mode = (mode ?? "").lowercased()
        if isReader { return "pcsc" }
        if mode == "mbim" { return "mbim" }
        if mode == "qmi", !(controlPath ?? "").isEmpty { return "qmi" }
        return "at"
    }

    /// "2c7c:0125" for USB hardware.
    public var usbID: String? {
        guard let vendorId, let productId, vendorId > 0 else { return nil }
        return String(format: "%04x:%04x", vendorId, productId)
    }
}

public struct DiscoveredDevicesResponse: Codable, Sendable, Equatable {
    public var devices: [DiscoveredDevice]
}

/// The `config` object `POST /devices` takes.
public struct NewDeviceConfig: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var deviceType: String
    public var interface: String
    public var controlDevice: String
    public var atPort: String
    public var usbPath: String
    public var modemImei: String
    public var simPin: String
    public var deviceBackend: String
    public var esimTransport: String

    public init(discovered: DiscoveredDevice, id: String, name: String, deviceType: String, simPin: String = "") {
        self.id = id
        self.name = name
        self.deviceType = deviceType
        interface = discovered.netInterface ?? ""
        controlDevice = discovered.controlPath ?? ""
        atPort = discovered.atPort ?? ""
        usbPath = discovered.usbPath ?? ""
        modemImei = discovered.imei ?? ""
        self.simPin = simPin
        deviceBackend = discovered.backend
        esimTransport = discovered.backend
    }
}

public struct CreatedDevice: Codable, Sendable, Equatable {
    public var id: String
    public var warning: String?
}

private struct CreateDeviceRequest: Encodable {
    var config: NewDeviceConfig
}

public extension VonekoClient {
    /// Scans the hardware afresh; slower than `devices()`.
    func discoveredDevices() async throws -> [DiscoveredDevice] {
        let response: DiscoveredDevicesResponse = try await get("/devices/discovered")
        return response.devices
    }

    /// Adds a discovered modem as a configured device. The daemon starts it in
    /// airplane mode with VoWiFi enabled.
    func createDevice(_ config: NewDeviceConfig) async throws -> CreatedDevice {
        try await send("POST", "/devices", body: CreateDeviceRequest(config: config))
    }
}
