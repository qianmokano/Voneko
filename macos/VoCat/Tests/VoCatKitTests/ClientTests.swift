import Darwin
import Foundation
import Testing
@testable import VoCatKit

@Suite struct DecodingTests {
    @Test func unwrapsDataEnvelope() throws {
        let info = try VoCatClient.decode(SystemInfo.self, status: 200, body: Array(#"{"data":{"version":"1.2","build_time":"t","developer":false}}"#.utf8))
        #expect(info.version == "1.2")
        #expect(info.buildTime == "t")
        #expect(info.developer == false)
    }

    @Test func decodesBareObjects() throws {
        let response = try VoCatClient.decode(DevicesResponse.self, status: 200, body: Array(#"{"devices":[],"device_limit":3}"#.utf8))
        #expect(response.deviceLimit == 3)
    }

    @Test func mapsErrorEnvelope() {
        #expect(throws: VoCatError.api(status: 409, code: "esim_recovering", message: "wait")) {
            try VoCatClient.decode(EmptyResponse.self, status: 409, body: Array(#"{"error":{"code":"esim_recovering","message":"wait"}}"#.utf8))
        }
        #expect(throws: VoCatError.api(status: 502, code: "http_502", message: "Bad Gateway")) {
            try VoCatClient.decode(EmptyResponse.self, status: 502, body: Array("Bad Gateway".utf8))
        }
    }

    @Test func apiPaths() {
        #expect(VoCatClient.apiPath("/devices") == "/api/devices")
        #expect(VoCatClient.apiPath("devices") == "/api/devices")
        #expect(VoCatClient.apiPath("/api/devices") == "/api/devices")
        #expect(VoCatClient.escape("usb-2c7c/0125") == "usb-2c7c%2F0125")
    }

    /// Shapes copied from a live daemon (values replaced).
    @Test func decodesLiveShapes() throws {
        let devices = try VoCatClient.decode(DevicesResponse.self, status: 200, body: Array(Fixtures.devices.utf8))
        let device = try #require(devices.devices.first)
        #expect(device.id == "usb-2c7c-0125-1-1")
        #expect(device.publicIp == "203.0.113.7")
        #expect(device.modem?.operator == "Vodafone UK")
        #expect(device.modem?.signalRsrp == -95)
        #expect(device.vowifiRuntime?.tunnel?.epdg == "epdg.example")
        #expect(device.vowifiRuntime?.imscore?.registrationState == "registered")
        #expect(device.vowifiRuntime?.smsReady == true)

        let host = try VoCatClient.decode(DashboardHost.self, status: 200, body: Array(Fixtures.host.utf8))
        #expect(host.perf.netRxBps == 1536.5)
        #expect(host.host.cpuModel == "Apple M4")
    }
}

enum Fixtures {
    static let devices = #"""
    {"data":{"device_limit":3,"devices":[{"id":"usb-2c7c-0125-1-1","name":"EC25","device_type":"pcie_ec20_ec25",
    "healthy":true,"control_online":true,"public_ip":"203.0.113.7","interface":"utun312","esim_transport":"qmi",
    "network_connected":true,"vowifi_enabled":true,"vowifi_active":true,"registration_state_label":"registered",
    "unknown_future_field":{"x":1},
    "modem":{"operator":"Vodafone UK","card_mcc":"234","network_mode":"LTE","radio_band":"B3","radio_channel":1300,
    "signal_dbm":-71,"signal_rsrp":-95,"signal_rsrq":-10,"signal_sinr":12,"imei":"000000000000000","sim_inserted":true},
    "vowifi_runtime":{"phase":"sms_ready","enabled":true,"sim_ready":true,"access_ready":true,"tunnel_ready":true,
    "ims_ready":true,"sms_ready":true,"tunnel":{"epdg":"epdg.example","established":true,"proxy_mode":"direct"},
    "imscore":{"registered":true,"registration_state":"registered"}}}]}}
    """#

    static let host = #"""
    {"data":{"host":{"cpu_model":"Apple M4","board_model":"Mac16,1","memory_model":"","disk_model":""},
    "perf":{"cpu_percent":12.5,"memory_percent":40,"memory_used_bytes":1,"memory_total_bytes":2,"disk_percent":3,
    "disk_used_bytes":4,"disk_total_bytes":5,"net_rx_bps":1536.5,"net_tx_bps":0}}}
    """#
}

/// A one-request-per-connection HTTP server on a temporary Unix socket.
final class TestSocketServer: @unchecked Sendable {
    let path: String
    private let listener: Int32
    private let respond: @Sendable (String, Int32) -> Void

    init(respond: @escaping @Sendable (_ request: String, _ client: Int32) -> Void) throws {
        path = "/tmp/vocatkit-\(UUID().uuidString.prefix(8)).sock"
        self.respond = respond
        listener = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            let bytes = Array(path.utf8)
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, listen(listener, 8) == 0 else { throw VoCatError.posix("bind", errno) }
        Thread.detachNewThread { [self] in serve() }
    }

    private func serve() {
        while true {
            let client = accept(listener, nil, nil)
            if client < 0 { return }
            var one: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            Thread.detachNewThread { [self] in
                var request = [UInt8]()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while !String(decoding: request, as: UTF8.self).contains("\r\n\r\n") {
                    let count = read(client, &buffer, buffer.count)
                    if count <= 0 { break }
                    request += buffer.prefix(count)
                }
                respond(String(decoding: request, as: UTF8.self), client)
                close(client)
            }
        }
    }

    static func write(_ client: Int32, _ text: String) {
        let bytes = Array(text.utf8)
        _ = bytes.withUnsafeBytes { Darwin.write(client, $0.baseAddress, $0.count) }
    }

    func stop() {
        shutdown(listener, SHUT_RDWR)
        close(listener)
        unlink(path)
    }
}

@Suite struct SocketClientTests {
    @Test func roundTripsOverUnixSocket() async throws {
        let server = try TestSocketServer { request, client in
            let line = request.split(separator: "\r\n").first.map(String.init) ?? ""
            let body = #"{"data":{"version":"\#(line)"}}"#
            TestSocketServer.write(client, "HTTP/1.1 200 OK\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)")
        }
        defer { server.stop() }
        let info = try await VoCatClient(socketPath: server.path).systemInfo()
        #expect(info.version == "GET /api/system/info HTTP/1.1")
    }

    @Test func missingSocketMeansDaemonUnavailable() async {
        let path = "/tmp/vocatkit-missing-\(UUID().uuidString.prefix(8)).sock"
        await #expect(throws: VoCatError.daemonUnavailable(path)) {
            try await VoCatClient(socketPath: path).systemInfo()
        }
    }

    @Test func streamsEventsAndStopsOnCancel() async throws {
        let server = try TestSocketServer { _, client in
            TestSocketServer.write(client, "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n")
            let event = "event: tick\ndata: {\"n\":1}\n\n"
            TestSocketServer.write(client, String(event.utf8.count, radix: 16) + "\r\n" + event + "\r\n")
            // Hold the stream open like a real event source.
            Thread.sleep(forTimeInterval: 5)
        }
        defer { server.stop() }
        let started = Date()
        var received: [ServerSentEvent] = []
        for try await event in VoCatClient(socketPath: server.path).events("/stream") {
            received.append(event)
            break // ends iteration, which cancels the stream
        }
        #expect(received == [ServerSentEvent(event: "tick", data: #"{"n":1}"#)])
        #expect(Date().timeIntervalSince(started) < 4)
    }

    @Test func requestCancellationUnblocksRead() async throws {
        let server = try TestSocketServer { _, _ in Thread.sleep(forTimeInterval: 5) }
        defer { server.stop() }
        let started = Date()
        let task = Task { try await VoCatClient(socketPath: server.path, timeout: 30).systemInfo() }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(Date().timeIntervalSince(started) < 4)
    }
}

/// Opt-in: `VOCAT_LIVE=1 swift test --filter LiveDaemon` decodes every endpoint
/// the app uses from the running vocatd.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["VOCAT_LIVE"] == "1"))
struct LiveDaemonTests {
    @Test func decodesEveryEndpoint() async throws {
        let client = VoCatClient()
        _ = try await client.systemInfo()
        _ = try await client.dashboardHost()
        _ = try await client.dashboardDevices()
        let devices = try await client.devices()
        #expect(!devices.devices.isEmpty)
    }

    @Test func overviewStreamDeliversAnEvent() async throws {
        let client = VoCatClient()
        let id = try #require(try await client.devices().devices.first?.id)
        for try await event in client.events("/devices/\(VoCatClient.escape(id))/overview/stream") {
            #expect(!event.data.isEmpty)
            break
        }
    }
}
