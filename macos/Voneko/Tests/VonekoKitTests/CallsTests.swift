import Foundation
import Testing
@testable import VonekoKit

@Suite struct CallsTests {
    private func call(_ id: Int64, status: String = "received", action: String = "ignore", transcription: String? = nil) -> IncomingCall {
        IncomingCall(
            id: id, deviceId: "d", receivedAt: "2026-12-24T08:00:00.123456789Z", environment: "vowifi",
            action: action, status: status, hasAudio: false, transcriptionStatus: transcription
        )
    }

    @Test func decodesCalls() throws {
        let json = #"{"items":[{"id":7,"device_id":"ec20","iccid":"8900","caller":"+15550000001","received_at":"2026-12-24T08:00:00.123456789Z","environment":"cellular","action":"record","status":"recorded","has_audio":true,"audio_format":"amr","duration_ms":1500,"transcription_status":"completed","transcript":"hi"},{"id":6,"device_id":"ec20","received_at":"2026-12-24T07:00:00Z","environment":"vowifi","action":"later","status":"new","has_audio":false}]}"#
        struct List: Decodable { let items: [IncomingCall] }
        let calls = try VonekoClient.decode(List.self, status: 200, body: Array(json.utf8)).items
        #expect(calls[0].state == .recorded && calls[0].policy == .record && calls[0].durationMs == 1500)
        #expect(calls[0].date != nil && calls[0].transcription == .completed)
        // Values from a newer daemon must not break the list.
        #expect(calls[1].state == nil && calls[1].policy == nil && calls[1].caller == nil)
    }

    @Test func buildsQueries() {
        #expect(IncomingCallQuery().path(before: nil, limit: 50) == "/calls?limit=50")
        let query = IncomingCallQuery(filter: .recorded, deviceID: "a&b", search: " +44 7 ")
        #expect(query.path(before: 9, limit: 1) == "/calls?limit=1&filter=recorded&device_id=a%26b&q=%2B44%207&before_id=9")
    }

    @Test func knowsWhichCallsStillChange() {
        #expect(!call(1).inProgress)
        #expect(call(1, action: "record").inProgress)
        #expect(call(1, status: "recording", action: "record").inProgress)
        let transcribing = call(1, status: "recorded", action: "record", transcription: "pending")
        #expect(!transcribing.inProgress && transcribing.isChanging)
        #expect(!call(1, status: "recorded", action: "record", transcription: "failed").isChanging)
    }

    @Test func refreshKeepsOlderPages() {
        let loaded = [6, 5, 4, 3, 2, 1].map { call($0) }
        // 5 was deleted and 7 is new; 3…1 came from later pages.
        #expect(IncomingCall.merge(loaded, firstPage: [7, 6, 4].map { call($0) }, pageSize: 3).map(\.id) == [7, 6, 4, 3, 2, 1])
        // A short page is the whole history.
        #expect(IncomingCall.merge(loaded, firstPage: [6].map { call($0) }, pageSize: 3).map(\.id) == [6])
        #expect(IncomingCall.merge(loaded, firstPage: [], pageSize: 3).isEmpty)
    }

    @Test func validatesVoiceSettings() {
        let account = String(repeating: "a1", count: 16)
        let stored = VoiceSettings(cloudflareAccountId: account, hasCloudflareToken: true)
        var value = stored
        #expect(value.isValid(token: "", stored: stored))
        value.transcriptionEnabled = true
        #expect(value.isValid(token: "", stored: stored))
        // The stored token belongs to the previous account.
        value.cloudflareAccountId = String(repeating: "b2", count: 16)
        #expect(!value.isValid(token: "", stored: stored))
        #expect(value.isValid(token: "t", stored: stored))
        value.cloudflareAccountId = "short"
        #expect(!value.isValid(token: "t", stored: stored))
        #expect(!VoiceSettings(transcriptionEnabled: true).isValid(token: "", stored: VoiceSettings()))
        #expect(!VoiceSettings().isValid(token: "t", stored: VoiceSettings()))
    }

    @Test func sendsVoiceSettingsWithoutReadOnlyFields() async throws {
        let server = try TestSocketServer { request, client in
            let ok = request.hasPrefix("PUT /api/calls/settings ") && request.contains(#""cloudflare_token":"t""#)
                && request.contains(#""audio_retention_days":7"#) && !request.contains("has_cloudflare_token")
            let body = #"{"data":{"audio_retention_days":7,"history_retention_days":0,"delete_after_transcription":false,"transcription_enabled":false,"cloudflare_account_id":"","has_cloudflare_token":true}}"#
            TestSocketServer.write(client, ok ? "HTTP/1.1 200 OK\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)" : "HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\n\r\n")
        }
        defer { server.stop() }
        let saved = try await VonekoClient(socketPath: server.path).saveVoiceSettings(VoiceSettings(audioRetentionDays: 7), token: " t ")
        #expect(saved.hasCloudflareToken && saved.audioRetentionDays == 7)
    }

    @Test func decodesQQBotBinding() throws {
        #expect(try VonekoClient.decode(QQBotBinding?.self, status: 200, body: Array(#"{"data":null}"#.utf8)) == nil)
        let body = #"{"data":{"id":"x","mode":"qr","qr_url":"https://q.qq.com/a?b=c","expires_at":"2026-12-24T08:05:00Z","status":"waiting"}}"#
        let binding = try #require(try VonekoClient.decode(QQBotBinding?.self, status: 202, body: Array(body.utf8)))
        #expect(binding.isActive && binding.qrUrl == "https://q.qq.com/a?b=c")
    }
}
