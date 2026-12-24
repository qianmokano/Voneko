import Darwin
import Foundation
import Testing
@testable import VonekoKit

@Suite struct DecodingTests {
    @Test func unwrapsDataEnvelope() throws {
        let info = try VonekoClient.decode(SystemInfo.self, status: 200, body: Array(#"{"data":{"version":"1.2","build_time":"t","developer":false}}"#.utf8))
        #expect(info.version == "1.2")
        #expect(info.buildTime == "t")
        #expect(info.developer == false)
    }

    @Test func decodesBareObjects() throws {
        let response = try VonekoClient.decode(DevicesResponse.self, status: 200, body: Array(#"{"devices":[],"device_limit":3}"#.utf8))
        #expect(response.deviceLimit == 3)
    }

    @Test func mapsErrorEnvelope() {
        #expect(throws: VonekoError.api(status: 409, code: "esim_recovering", message: "wait")) {
            try VonekoClient.decode(EmptyResponse.self, status: 409, body: Array(#"{"error":{"code":"esim_recovering","message":"wait"}}"#.utf8))
        }
        #expect(throws: VonekoError.api(status: 502, code: "http_502", message: "Bad Gateway")) {
            try VonekoClient.decode(EmptyResponse.self, status: 502, body: Array("Bad Gateway".utf8))
        }
    }

    @Test func apiPaths() {
        #expect(VonekoClient.apiPath("/devices") == "/api/devices")
        #expect(VonekoClient.apiPath("devices") == "/api/devices")
        #expect(VonekoClient.apiPath("/api/devices") == "/api/devices")
        #expect(VonekoClient.escape("usb-2c7c/0125") == "usb-2c7c%2F0125")
    }

    /// Shapes copied from a live daemon (values replaced).
    @Test func decodesLiveShapes() throws {
        let devices = try VonekoClient.decode(DevicesResponse.self, status: 200, body: Array(Fixtures.devices.utf8))
        let device = try #require(devices.devices.first)
        #expect(device.id == "usb-2c7c-0125-1-1")
        #expect(device.publicIp == "203.0.113.7")
        #expect(device.modem?.operator == "Vodafone UK")
        #expect(device.modem?.signalRsrp == -95)
        #expect(device.vowifiRuntime?.tunnel?.epdg == "epdg.example")
        #expect(device.vowifiRuntime?.imscore?.registrationState == "registered")
        #expect(device.vowifiRuntime?.smsReady == true)

        let host = try VonekoClient.decode(DashboardHost.self, status: 200, body: Array(Fixtures.host.utf8))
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
    private let lock = NSLock()
    private var stopped = false

    init(respond: @escaping @Sendable (_ request: String, _ client: Int32) -> Void) throws {
        path = "/tmp/vonekokit-\(UUID().uuidString.prefix(8)).sock"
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
        guard bound == 0, listen(listener, 8) == 0 else { throw VonekoError.posix("bind", errno) }
        Thread.detachNewThread { [self] in serve() }
    }

    private func serve() {
        // Only this thread closes the listener. Closed elsewhere, its number
        // could go to another test's server while accept() still uses it here,
        // and this server would take that test's connections.
        defer { close(listener) }
        while true {
            let client = accept(listener, nil, nil)
            if client < 0 { return }
            if lock.withLock({ stopped }) {
                close(client)
                return
            }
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
        lock.withLock { stopped = true }
        // Wake accept() with one last connection.
        _ = VonekoClient.legacyServiceIsRunning(socketPath: path)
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
        let info = try await VonekoClient(socketPath: server.path).systemInfo()
        #expect(info.version == "GET /api/system/info HTTP/1.1")
    }

    @Test func detectsTheServiceFromBeforeTheRename() throws {
        let server = try TestSocketServer { _, _ in }
        defer { server.stop() }
        #expect(VonekoClient.legacyServiceIsRunning(socketPath: server.path))
        #expect(!VonekoClient.legacyServiceIsRunning(socketPath: "/tmp/vonekokit-missing.sock"))
    }

    @Test func missingSocketMeansDaemonUnavailable() async {
        let path = "/tmp/vonekokit-missing-\(UUID().uuidString.prefix(8)).sock"
        await #expect(throws: VonekoError.daemonUnavailable(path)) {
            try await VonekoClient(socketPath: path).systemInfo()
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
        for try await event in VonekoClient(socketPath: server.path).events("/stream") {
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
        let task = Task { try await VonekoClient(socketPath: server.path, timeout: 30).systemInfo() }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(Date().timeIntervalSince(started) < 4)
    }
}

/// Opt-in: `VONEKO_LIVE=1 swift test --filter LiveDaemon` decodes every endpoint
/// the app uses from the running vonekod.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["VONEKO_LIVE"] == "1"))
struct LiveDaemonTests {
    @Test func decodesEveryEndpoint() async throws {
        let client = VonekoClient()
        _ = try await client.systemInfo()
        _ = try await client.dashboardHost()
        _ = try await client.dashboardDevices()
        let devices = try await client.devices()
        #expect(!devices.devices.isEmpty)
        let contacts = try await client.smsContacts()
        if let contact = contacts.first { _ = try await client.smsThread(contact, limit: 5) }
        #expect(try await !client.logHistory(lines: 20).isEmpty)
        if let id = devices.devices.first?.id { _ = try await client.esimOverview(deviceID: id) }
        _ = try await client.smsSettings()
        _ = try await client.vowifiSettings()
        _ = try await client.loggingSettings()
        _ = try await client.preferences()
        let notifications = try await client.notificationSettings()
        #expect(notifications["telegram"] != nil)
    }

    /// Saving each channel exactly as read (masked secrets included) must
    /// leave the stored settings unchanged.
    @Test func unchangedNotificationSaveKeepsSecrets() async throws {
        let client = VonekoClient()
        let before = try await client.notificationSettings()
        for (channel, document) in before {
            let after = try await client.saveNotification(channel: channel, document)
            #expect(after[channel] == document, "\(channel) changed on a no-op save")
        }
        #expect(try await client.notificationSettings() == before)
    }

    @Test func readsAutomationAndProxyEndpoints() async throws {
        let client = VonekoClient()
        _ = try await client.automaticTasks()
        _ = try await client.automaticTaskRuns(limit: 5)
        let proxies = try await client.upstreamProxies()
        _ = try await client.profileProxyBindings()
        _ = try await client.countryRules()
        #expect(try await !client.proxyCountries().isEmpty)
        if let proxy = proxies.first {
            #expect(try await client.probeUpstreamProxy(id: proxy.id).status == "probed")
        }
        let developer = try await client.systemInfo().developer == true
        do {
            _ = try await client.exportProxies()
            _ = try await client.exportProxyStatus()
            #expect(developer)
        } catch VonekoError.api(_, let code, _) {
            #expect(!developer && code == "developer_mode_required")
        }
    }

    /// Saving the configuration exactly as read (masked PIN included) must
    /// change nothing. The setters it triggers only update in-memory state.
    @Test func unchangedDeviceConfigSaveIsANoOp() async throws {
        let client = VonekoClient()
        let id = try #require(try await client.devices().devices.first?.id)
        let before = try await client.deviceConfig(id: id)
        #expect(before["id"] == .string(id))
        let saved = try await client.saveDeviceConfig(id: id, before)
        #expect(saved == before)
        #expect(try await client.deviceConfig(id: id) == before)
    }

    @Test func pluginsFollowDeveloperMode() async throws {
        let client = VonekoClient()
        let developer = try await client.systemInfo().developer == true
        do {
            _ = try await client.plugins()
        } catch VonekoError.api(_, let code, _) {
            #expect(!developer && code == "extensions_unavailable")
        }
    }

    /// Read-only modem queries plus a stored (unused) APN profile round trip.
    @Test func readsRadioAndCardSettings() async throws {
        let client = VonekoClient()
        let device = try #require(try await client.devices().devices.first)
        _ = try await client.operatorSelection(deviceID: device.id)
        _ = try await client.cellLock(deviceID: device.id)
        _ = try await client.cells(deviceID: device.id)
        _ = try await client.cellularIMS(deviceID: device.id)
        _ = try await client.modemAPNs(deviceID: device.id)
        let iccid = try #require(device.modem?.iccid)
        let before = try await client.cardPolicy(iccid: iccid)
        let created = try await client.saveCardAPNProfile(iccid: iccid, id: nil, CardAPNProfileDraft(apn: "vonekokit.test"))
        do {
            #expect(created.apn == "vonekokit.test")
            var draft = CardAPNProfileDraft(created)
            draft.authType = "PAP"
            draft.username = "u"
            #expect(try await client.saveCardAPNProfile(iccid: iccid, id: created.id, draft).authType == "PAP")
        } catch {
            try await client.deleteCardAPNProfile(iccid: iccid, id: created.id)
            throw error
        }
        try await client.deleteCardAPNProfile(iccid: iccid, id: created.id)
        #expect(try await !client.cardAPNProfiles(iccid: iccid).contains { $0.id == created.id })
        // Profiles are only candidates; the policy's APN is unchanged.
        #expect(try await client.cardPolicy(iccid: iccid).apn == before.apn)
    }

    /// E911 is for US SIMs; others are refused after reading the identity.
    @Test func e911RefusesNonUSSIM() async throws {
        let client = VonekoClient()
        let device = try #require(try await client.devices().devices.first)
        do {
            let session = try await client.openE911(deviceID: device.id)
            if let id = session.id { try await client.closeE911(deviceID: device.id, session: id) }
        } catch VonekoError.api(_, let code, _) {
            #expect(code == "e911_not_us")
        }
    }

    /// With VoWiFi enabled the daemon refuses airplane-mode changes before
    /// touching the modem. Skipped otherwise, since it would toggle the radio.
    @Test func flightModeLockedWhileVoWiFiEnabled() async throws {
        let client = VonekoClient()
        guard let device = try await client.devices().devices.first(where: { $0.vowifiEnabled == true }) else { return }
        await #expect(throws: VonekoError.api(status: 409, code: "vowifi_owns_airplane_mode", message: "airplane mode is locked on while VoWiFi is enabled")) {
            try await client.setFlightMode(deviceID: device.id, enabled: false)
        }
    }

    /// A disabled task never runs, so creating one sends nothing.
    @Test func disabledTaskRoundTrips() async throws {
        let client = VonekoClient()
        let device = try #require(try await client.devices().devices.first)
        let iccid = try #require(device.modem?.iccid)
        var task = AutomaticTask(taskType: "cellular_attach", environment: "cellular", startDate: "2030-01-01")
        task.name = "VonekoKit live test"
        task.enabled = false
        task.deviceId = device.id
        task.profileIccid = iccid
        let created = try await client.saveAutomaticTask(task)
        #expect(created.id > 0)
        #expect(created.enabled == false)
        do {
            var edited = created
            edited.intervalDays = 7
            #expect(try await client.saveAutomaticTask(edited).intervalDays == 7)
        } catch {
            try await client.deleteAutomaticTask(id: created.id)
            throw error
        }
        try await client.deleteAutomaticTask(id: created.id)
        #expect(try await !client.automaticTasks().contains { $0.id == created.id })
    }

    /// `AT+CSQ` only reads signal quality.
    @Test func runsHarmlessATCommand() async throws {
        let client = VonekoClient()
        let id = try #require(try await client.devices().devices.first?.id)
        let reply = try await client.executeAT(deviceID: id, command: "AT+CSQ")
        #expect(reply.succeeded)
        #expect(reply.lines.hasPrefix("+CSQ:"))
    }

    @Test func refusesDisruptiveATWithoutForce() async throws {
        let client = VonekoClient()
        let id = try #require(try await client.devices().devices.first?.id)
        // validateATCommand rejects this before it reaches the modem.
        do {
            _ = try await client.executeAT(deviceID: id, command: "AT+CFUN=1,1")
            Issue.record("daemon accepted a guarded command")
        } catch VonekoError.api(_, let code, _) {
            #expect(code == "unsafe_at_command")
        }
    }

    @Test func logStreamConnects() async throws {
        for try await event in VonekoClient().logStream(level: "debug") {
            #expect(event.event == "connected")
            break
        }
    }

    @Test func overviewStreamDeliversAnEvent() async throws {
        let client = VonekoClient()
        let id = try #require(try await client.devices().devices.first?.id)
        for try await event in client.events("/devices/\(VonekoClient.escape(id))/overview/stream") {
            #expect(!event.data.isEmpty)
            break
        }
    }
}

@Suite struct MessagingTests {
    @Test func decodesContactsAndMessages() throws {
        let contacts = try VonekoClient.decode([SMSContact].self, status: 200, body: Array(#"""
        {"data":[{"device_id":"d1","device_name":"EC25","iccid":"8944","imsi":"23415","peer":"+447700900123",
        "display_name":"","last_message":"hi","last_timestamp":"2026-11-07T13:05:27.188652+08:00","direction":"inbound",
        "last_sms_id":7,"unread_count":2,"message_count":5}]}
        """#.utf8))
        let contact = try #require(contacts.first)
        #expect(contact.title == "+447700900123")
        #expect(contact.unreadCount == 2)
        #expect(contact.lastDate != nil)

        let messages = try VonekoClient.decode([SMSMessage].self, status: 200, body: Array(#"""
        {"data":[{"id":7,"device_id":"d1","peer":"+447700900123","direction":"outbound","body":"ok",
        "decode_status":"decoded","timestamp":"2026-11-07T05:05:27Z","status":"accepted_by_ims","parts_total":1}]}
        """#.utf8))
        #expect(messages.first?.isOutgoing == true)
        #expect(messages.first?.date == Date(timeIntervalSince1970: 1_794_027_927))
    }

    @Test func decodesLogFieldsOfEitherShape() throws {
        let logs = try JSONDecoder().decode([LogEntry].self, from: Data(#"""
        [{"time":"t","level":"info","message":"a","fields":{"socket":"/x","n":3}},
         {"time":"t","level":"warn","message":"b","fields":"k=v"},
         {"time":"t","level":"error","message":"c"}]
        """#.utf8))
        #expect(logs[0].fields?.displayText == "n=3 socket=/x")
        #expect(logs[1].fields?.displayText == "k=v")
        #expect(logs[2].fields == nil)
    }

    @Test func decodesCamelCaseESIMOverview() throws {
        let overview = try VonekoClient.decode(ESIMOverview.self, status: 200, body: Array(#"""
        {"data":{"chipInfo":{"firmware":"1","eids":[{"eid":"89","freeNvramBytes":4096}]},
        "profiles":[{"aidHex":"A0000005591010FFFFFFFF8900050500","eid":"89","profiles":[
        {"iccid":"8944","name":"Vodafone UK eSIM","serviceProviderName":"Vodafone UK","state":1,"stateText":"已启用"}]}]}}
        """#.utf8))
        #expect(overview.profiles.first?.aidHex == "A0000005591010FFFFFFFF8900050500")
        #expect(overview.profiles.first?.profiles.first?.isEnabled == true)
        #expect(overview.chipInfo?.eids?.first?.freeNvramBytes == 4096)

        let empty = try VonekoClient.decode(ESIMOverview.self, status: 200, body: Array(#"{"data":{"chipInfo":null,"profiles":[]}}"#.utf8))
        #expect(empty.profiles.isEmpty)
    }

    @Test func parsesGoTimestamps() {
        #expect(VonekoDate.parse("2026-11-07T05:05:27Z") == Date(timeIntervalSince1970: 1_794_027_927))
        #expect(VonekoDate.parse("2026-11-07T13:05:27.5+08:00") == Date(timeIntervalSince1970: 1_794_027_927.5))
        // Go marshals up to nanoseconds.
        let nanos = VonekoDate.parse("2026-11-07T05:05:27.123456789Z")
        #expect(nanos.map { abs($0.timeIntervalSince1970 - 1_794_027_927.123) < 0.001 } == true)
        #expect(VonekoDate.parse("yesterday") == nil)
    }

    @Test func queryEscapesPhoneNumbers() {
        let query = VonekoClient.query([URLQueryItem(name: "peer", value: "+44 7700&x=1")])
        #expect(query == "?peer=%2B44%207700%26x%3D1")
    }

    @Test func smsSegments() {
        #expect(SMSLength.segments(String(repeating: "a", count: 160)) == (1, 160, false))
        #expect(SMSLength.segments(String(repeating: "a", count: 161)) == (2, 161, false))
        #expect(SMSLength.segments("€") == (1, 2, false))
        #expect(SMSLength.segments(String(repeating: "中", count: 70)) == (1, 70, true))
        #expect(SMSLength.segments(String(repeating: "中", count: 71)) == (2, 71, true))
    }
}

@Suite struct ToolsAndSettingsTests {
    @Test func decodesATReplyAndStripsFinal() throws {
        let reply = try VonekoClient.decode(ATReply.self, status: 200, body: Array(#"{"data":{"response":"+CSQ: 20,99\nOK","final":"OK","duration_ms":42,"urcs":null}}"#.utf8))
        #expect(reply.succeeded)
        #expect(reply.lines == "+CSQ: 20,99")
        #expect(reply.durationMs == 42)
        let failed = try VonekoClient.decode(ATReply.self, status: 200, body: Array(#"{"data":{"response":"+CME ERROR: 10","final":"+CME ERROR: 10","duration_ms":0,"urcs":[]}}"#.utf8))
        #expect(!failed.succeeded)
        #expect(failed.lines.isEmpty)
    }

    @Test func decodesUSSDDialog() throws {
        let open = try VonekoClient.decode(USSDReply.self, status: 200, body: Array(#"{"data":{"result":{"status":"awaiting_input","text":"1. Balance","raw":"","dcs":15,"continueable":true},"session_id":"s1"}}"#.utf8))
        #expect(open.awaitingInput)
        #expect(open.sessionId == "s1")
        let done = try VonekoClient.decode(USSDReply.self, status: 200, body: Array(#"{"data":{"result":{"status":"final","text":"£5.00","raw":"","dcs":null,"continueable":false},"session_id":""}}"#.utf8))
        #expect(!done.awaitingInput)
    }

    @Test func notificationDocumentsKeepSnakeCaseKeys() throws {
        let body = Array(#"{"data":{"telegram":{"enabled":true,"bot_token":"********","device_ids":null}}}"#.utf8)
        let documents = try VonekoClient.decode([String: NotificationDocument].self, status: 200, body: body, decoder: JSONDecoder())
        #expect(documents["telegram"]?["bot_token"] == .string("********"))
        #expect(documents["telegram"]?["device_ids"] == .null)
    }
}

@Suite struct AutomationTests {
    @Test func decodesTasksWithGoZeroTimes() throws {
        let body = #"{"data":{"tasks":[{"id":3,"name":"Keep alive","enabled":true,"device_id":"usb-1","profile_iccid":"8900000000000000001","profile_aid":"A000","task_type":"sms","environment":"vowifi","interval_days":30,"start_date":"2026-11-01","run_time":"10:00","timezone":"Europe/London","payload":{"phone":"+447700900000","message":"hi"},"retry_count":2,"notify":true,"revert_profile":true,"next_run_at":"2026-12-01T10:00:00Z","last_run_at":"0001-01-01T00:00:00Z","last_status":"","last_error":"","created_at":"2026-11-01T00:00:00Z","updated_at":"2026-11-01T00:00:00Z"}]}}"#
        struct Envelope: Decodable { var tasks: [AutomaticTask] }
        let task = try #require(try VonekoClient.decode(Envelope.self, status: 200, body: Array(body.utf8)).tasks.first)
        #expect(task.profileIccid == "8900000000000000001")
        #expect(task.payload.phone == "+447700900000")
        #expect(task.nextRun != nil)
        #expect(task.lastRun == nil)
    }

    @Test func encodesTaskWithDaemonKeys() throws {
        var task = AutomaticTask(taskType: "call", startDate: "2026-11-07")
        task.profileIccid = "8900000000000000001"
        task.payload = AutomaticTaskPayload(phone: "+1", durationSeconds: 15)
        let object = try #require(JSONSerialization.jsonObject(with: VonekoJSON.encoder.encode(task)) as? [String: Any])
        #expect(object["profile_iccid"] as? String == "8900000000000000001")
        #expect(object["task_type"] as? String == "call")
        #expect(object["revert_profile"] as? Bool == true)
        #expect((object["payload"] as? [String: Any])?["duration_seconds"] as? Int == 15)
        // The daemon's decoder disallows unknown fields.
        #expect(object["id"] == nil)
        #expect(object["next_run_at"] == nil)
        #expect(object["last_status"] == nil)
    }

    @Test func decodesEmptyRunPage() throws {
        let page = try VonekoClient.decode(AutomaticTaskRunPage.self, status: 200, body: Array(#"{"data":{"runs":null,"total":0}}"#.utf8))
        #expect(page.runs == nil)
    }

    @Test func decodesProxyShapes() throws {
        let probe = try VonekoClient.decode(ProxyProbeResult.self, status: 200, body: Array(#"{"data":{"status":"probed","message":"ok","probe":{"reachable":true,"handshake_ok":true,"udp_associate_ok":true,"udp_exchange_ok":true,"round_trip_ms":730,"diagnosis":"ready"}}}"#.utf8))
        #expect(probe.probe.readyForVoWiFi)
        #expect(probe.probe.roundTripMs == 730)
        let noUDP = try VonekoClient.decode(ProxyProbe.self, status: 200, body: Array(#"{"reachable":true,"handshake_ok":true,"udp_associate_ok":false,"udp_exchange_ok":false,"error":"udp associate refused"}"#.utf8))
        #expect(!noUDP.readyForVoWiFi)
        let bindings = try VonekoClient.decode([ProfileProxyBinding].self, status: 200, body: Array(#"{"data":[{"device_id":"usb-1","iccid":"8900000000000000001","profile_name":"8900000000000000001","upstream_proxy_id":"p"}]}"#.utf8))
        #expect(bindings.first?.upstreamProxyId == "p")
        let countries = try VonekoClient.decode([ProxyCountry].self, status: 200, body: Array(#"{"data":[{"country_code":"AE","country_name":"United Arab Emirates","mccs":["424","430"]}]}"#.utf8))
        #expect(countries.first?.mccs == ["424", "430"])
    }
}

@Suite struct ExtensionTests {
    private func path(_ url: String, _ method: String = "GET") -> String? {
        PluginRoute.daemonPath(for: URL(string: url)!, pluginID: "demo-plugin", method: method)
    }

    @Test func mapsPluginPagesOntoDaemonPaths() {
        #expect(PluginRoute.pageURL(pluginID: "demo-plugin", entry: "ui/index.html")?.absoluteString == "vocat-plugin://demo-plugin/ui/index.html")
        #expect(path("vocat-plugin://demo-plugin/ui/index.html") == "/plugin-assets/demo-plugin/ui/index.html")
        #expect(path("vocat-plugin://demo-plugin/app.js?v=2") == "/plugin-assets/demo-plugin/app.js?v=2")
        #expect(path("vocat-plugin://demo-plugin/plugin-assets/demo-plugin/a.css") == "/plugin-assets/demo-plugin/a.css")
        #expect(path("vocat-plugin://demo-plugin/api/devices") == "/api/devices")
        #expect(path("vocat-plugin://demo-plugin/api/extensions/demo-plugin/backend/run", "POST") == "/api/extensions/demo-plugin/backend/run")
    }

    @Test func refusesEscapesAndOtherPlugins() {
        #expect(path("vocat-plugin://other-plugin/index.html") == nil)
        #expect(path("vocat-plugin://demo-plugin/plugin-assets/other-plugin/index.html") == nil)
        #expect(path("vocat-plugin://demo-plugin/a/%2E%2E/b") == nil)
        #expect(path("https://demo-plugin/index.html") == nil)
        #expect(path("vocat-plugin://demo-plugin/") == nil)
        #expect(path("vocat-plugin://demo-plugin/index.html", "POST") == nil)
    }

    @Test func multipartCarriesPackageAndChecksum() {
        let form = MultipartForm(fields: ["sha256": "abc", "empty": ""], file: (name: "package", filename: "p\".zip", data: Data([1, 2, 3])), boundary: "B")
        let text = String(decoding: form.body, as: UTF8.self)
        #expect(form.contentType == "multipart/form-data; boundary=B")
        #expect(text.contains("name=\"sha256\"\r\n\r\nabc\r\n"))
        #expect(!text.contains("name=\"empty\""))
        #expect(text.contains("name=\"package\"; filename=\"p.zip\""))
        #expect(form.body.suffix(9) == Array("\r\n--B--\r\n".utf8))
    }

    @Test func headerValuesCannotEndTheLine() {
        let request = String(decoding: HTTPRequest.encode(method: "POST", path: "/x", body: [], accept: "a\r\nX-Evil: 1", contentType: "text/plain\nX: y"), as: UTF8.self)
        #expect(!request.contains("\r\nX-Evil"))
        #expect(!request.contains("\nX: y"))
    }

    @Test func decodesPlugins() throws {
        let body = #"{"data":[{"schema_version":1,"id":"demo-plugin","name":"Demo","version":"1.0","contributions":[{"id":"main","label":"Demo","label_zh":"演示","location":"sidebar","entry":"index.html"}],"enabled":true,"backend_available":false,"backend_running":false,"installed_at":"2026-11-07T00:00:00Z","sha256":"ff"}]}"#
        let plugin = try #require(try VonekoClient.decode([InstalledPlugin].self, status: 200, body: Array(body.utf8)).first)
        #expect(plugin.contributions?.first?.title(chinese: true) == "演示")
        #expect(plugin.contributions?.first?.title(chinese: false) == "Demo")
    }
}

@Suite struct RadioTests {
    @Test func decodesRadioShapes() throws {
        let selection = try VonekoClient.decode(OperatorSelection.self, status: 200, body: Array(#"{"data":{"access_technology":"","mode":"automatic","plmn":""}}"#.utf8))
        #expect(selection.mode == "automatic")
        let manual = try VonekoClient.decode(OperatorSelection.self, status: 200, body: Array(#"{"data":{"access_technology":7,"mode":"manual","plmn":"23415"}}"#.utf8))
        #expect(manual.accessTechnology == .number(7))
        let cells = try VonekoClient.decode(CellList.self, status: 200, body: Array(#"{"data":{"items":[{"earfcn":1300,"pci":12,"plmn":"23415","source":"serving","rsrp":-95}],"neighborsStatus":"available"}}"#.utf8))
        #expect(cells.items?.first?.target == CellLockTarget(earfcn: 1300, pci: 12))
        let unlocked = try VonekoClient.decode(CellLockStatus.self, status: 200, body: Array(#"{"data":{"target":null}}"#.utf8))
        #expect(unlocked.target == nil)
        let ims = try VonekoClient.decode(CellularIMSStatus.self, status: 200, body: Array(#"{"data":{"changed":false,"configured":false,"cs_registered":false,"mode":"mbn_default","rebooting":false,"registered":false,"supported":true,"volte_capable":true}}"#.utf8))
        #expect(ims.voltecapable == true)
        #expect(ims.mode == "mbn_default")
    }

    @Test func decodesScanEvents() throws {
        let event = ServerSentEvent(event: "operator_scan", data: #"{"scanId":"scan-1","status":"complete","candidates":[{"status":"current","operatorName":"vodafone UK","shortName":"voda","plmn":"23415","countryCode":"GB","rats":["LTE"],"includesPcsDigit":false}]}"#)
        let update = try event.decode(OperatorScanEvent.self)
        #expect(update.candidates?.first?.displayName == "vodafone UK")
    }

    @Test func cardPolicyChangeSendsOnlySetFields() throws {
        let object = try #require(JSONSerialization.jsonObject(with: VonekoJSON.encoder.encode(CardPolicyChange(mbnProfile: ""))) as? [String: Any])
        #expect(object.keys.sorted() == ["mbn_profile"])
        var draft = CardAPNProfileDraft(apn: "internet")
        draft.clearPassword = true
        let body = try #require(JSONSerialization.jsonObject(with: VonekoJSON.encoder.encode(draft)) as? [String: Any])
        #expect(body["password"] == nil)
        #expect(body["clear_password"] as? Bool == true)
        #expect(body["roaming_ip_version"] as? String == "IP")
        #expect(body["auth_type"] as? String == "NONE")
    }

    @Test func decodesE911Sessions() throws {
        let fallback = try VonekoClient.decode(E911Session.self, status: 200, body: Array(#"{"data":{"carrier":{"id":"tmo","name":"T-Mobile","method":"ts43_websheet","verified":false,"portal_url":"https://example.com"},"setup_error":"entitlement refused"}}"#.utf8))
        #expect(fallback.id == nil)
        #expect(fallback.setupError == "entitlement refused")
        let open = try VonekoClient.decode(E911Session.self, status: 200, body: Array(#"{"data":{"id":"abc","carrier":{"id":"att","name":"AT&T","method":"att_nsds","verified":true},"expires_at":"2026-11-07T10:00:00Z","terms":"Terms","status":{"address":{"street":"1 Main St","unit":"","city":"Austin","state":"TX","zip":"78701"},"address_status":"valid","wifi_calling":true,"location_accepted":true,"terms_accepted":true,"confirmed":true},"portal_available":false}}"#.utf8))
        #expect(open.status?.address?.singleLine == "1 Main St, Austin, TX 78701")
        #expect(open.status?.confirmed == true)
    }
}

@Suite struct SMSNotificationTests {
    private func contact(_ peer: String, id: Int64?, unread: Int, direction: String = "inbound") -> SMSContact {
        SMSContact(deviceId: "d", peer: peer, lastMessage: "hi", direction: direction, lastSmsId: id, unreadCount: unread)
    }

    @Test func reportsOnlyNewUnreadIncomingMessages() {
        let before = [contact("a", id: 5, unread: 1), contact("b", id: 7, unread: 0)]
        let previous = SMSContact.latestIDs(before)
        let after = [
            contact("a", id: 9, unread: 2),                        // new incoming
            contact("b", id: 7, unread: 0),                        // unchanged
            contact("c", id: 3, unread: 1),                        // new conversation
            contact("d", id: 11, unread: 0),                       // already read elsewhere
            contact("e", id: 12, unread: 1, direction: "outbound"), // our own reply
        ]
        #expect(SMSContact.newIncoming(after, since: previous).map(\.peer) == ["a", "c"])
        #expect(SMSContact.newIncoming(before, since: previous).isEmpty)
    }
}

@Suite struct RadioReadingTests {
    private func modem(_ json: String) throws -> ModemSummary {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(ModemSummary.self, from: Data(json.utf8))
    }

    @Test func radioOffZerosAreMissing() throws {
        let off = try modem(#"{"radio_band":"","radio_channel":0,"signal_dbm":0,"signal_rsrp":0,"signal_rsrq":0,"signal_sinr":0,"network_mode":"","network_duplex":"","operator":""}"#)
        #expect(off.bandDescription == nil)
        #expect(off.lteMetrics == nil)
        #expect(off.currentSignalDbm == nil)
        #expect(off.networkDescription == nil)
        #expect(off.servingOperator == nil)
    }

    @Test func liveReadingsAreShown() throws {
        let on = try modem(#"{"radio_band":"B20","radio_channel":6300,"signal_dbm":-85,"signal_rsrp":-101,"signal_rsrq":-11,"signal_sinr":0,"network_mode":"LTE","network_duplex":"FDD","operator":"vodafone UK"}"#)
        #expect(on.bandDescription == "B20 · 6300")
        #expect(on.lteMetrics == "-101 / -11 / —")
        #expect(on.currentSignalDbm == -85)
        #expect(on.networkDescription == "LTE FDD")
        #expect(on.servingOperator == "vodafone UK")
    }
}
