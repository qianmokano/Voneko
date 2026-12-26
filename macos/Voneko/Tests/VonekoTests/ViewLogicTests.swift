import CoreImage
import Foundation
import Testing
import VonekoKit
@testable import Voneko

private func decode<T: Decodable>(_ json: String) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(json.utf8))
}

@Suite struct LogDayTests {
    private func row(_ id: Int, _ time: String) throws -> LogRow {
        LogRow(id: id, entry: try decode(#"{"time":"\#(time)","level":"info","message":"m"}"#))
    }

    @Test func sectionKeepsItsIDWhenOldRowsAreTrimmed() throws {
        let rows = try (0..<5).map { try row($0, "2026-12-23T12:00:0\($0)Z") }
        let before = LogDay.group(rows)
        let after = LogDay.group(Array(rows.dropFirst()))
        #expect(rows[0].day != nil)
        #expect(before.count == 1)
        #expect(before.map(\.id) == after.map(\.id))
    }

    @Test func repeatedDayGetsDistinctIDs() throws {
        let days = LogDay.group([
            try row(0, "2026-12-23T12:00:00Z"), try row(1, "2026-12-20T12:00:00Z"), try row(2, "2026-12-23T12:00:01Z"),
        ])
        #expect(days.count == 3)
        #expect(Set(days.map(\.id)).count == 3)
    }
}

@Suite struct DeliveryStateTests {
    private func message(_ state: String) throws -> SMSMessage {
        try decode(#"{"id":1,"deviceId":"d","peer":"1","direction":"outbound","body":"x","timestamp":"2026-12-23T12:00:00Z","status":"\#(state)"}"#)
    }

    @Test func unsentStatesNeedAttention() throws {
        for state in ["failed", "rejected_by_modem", "setup_failed", "region_blocked", "partially_accepted_by_modem"] {
            #expect(SMSOutcome.needsAttention(try message(state)), "\(state)")
        }
        for state in ["delivered", "accepted_by_modem", "accepted_by_ims", "unknown", ""] {
            #expect(!SMSOutcome.needsAttention(try message(state)), "\(state)")
        }
    }
}

@Suite struct ChannelDraftTests {
    private let telegram = NotificationChannel.all[0]
    private let stored: NotificationDocument = [
        "enabled": .bool(true), "bot_token": .string(SecretMask.value), "chat_id": .string("1"), "hidden": .string("kept"),
    ]

    @Test func untouchedDraftIsCleanAndUnchanged() {
        let draft = ChannelDraft(channel: telegram, original: stored)
        #expect(!draft.dirty)
        #expect(draft.composed() == stored)
    }

    @Test func editChangesOnlyItsField() {
        var draft = ChannelDraft(channel: telegram, original: stored)
        draft.texts["chat_id"] = "2"
        var expected = stored
        expected["chat_id"] = .string("2")
        #expect(draft.dirty)
        #expect(draft.composed() == expected)
    }

    @Test func clearingSecretsIsAskedForOnlyWhenOn() {
        var draft = ChannelDraft(channel: telegram, original: stored)
        draft.document[ChannelDraft.clearSecretsKey] = .bool(true)
        #expect(draft.dirty && draft.composed()[ChannelDraft.clearSecretsKey] == .bool(true))
        draft.document[ChannelDraft.clearSecretsKey] = .bool(false)
        #expect(!draft.dirty)
    }
}

@MainActor
@Suite struct SettingsDraftTests {
    @Test func reloadKeepsUnsavedEdits() async {
        let draft = SettingsDraft<String>()
        await draft.load { "stored" }
        #expect(draft.value == "stored")
        draft.value = "edited"
        await draft.load { "newer" }
        #expect(draft.value == "edited")
        draft.revert()
        await draft.load { "newer" }
        #expect(draft.value == "newer")
    }

    @Test func editMadeDuringReloadWins() async {
        let draft = SettingsDraft<String>()
        await draft.load { "stored" }
        await draft.load {
            await MainActor.run { draft.value = "edited" }
            return "newer"
        }
        #expect(draft.value == "edited")
        #expect(draft.dirty)
    }
}

@MainActor @Suite struct QQBotBindingTests {
    @Test func qrCodeCanBeRead() throws {
        let link = "https://q.qq.com/qqbot/openclaw/connect.html?task_id=abc&source=voneko"
        let image = try #require(QQBotBindingSection.qrCode(link))
        let bitmap = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let scaled = CIImage(cgImage: bitmap).samplingNearest().transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: nil)
        #expect((detector?.features(in: scaled).first as? CIQRCodeFeature)?.messageString == link)
    }
}

@MainActor
@Suite struct OnboardingTests {
    private func setup(_ change: (inout ServiceSetup.Input) -> Void) -> ServiceSetup {
        var input = ServiceSetup.Input()
        change(&input)
        return ServiceSetup(input)
    }

    @Test func shownOnlyWithoutDevices() {
        #expect(OnboardingPhase.isNeeded(connection: .connecting, hasDevices: false) == nil)
        #expect(OnboardingPhase.isNeeded(connection: .online, hasDevices: true) == false)
        #expect(OnboardingPhase.isNeeded(connection: .online, hasDevices: false) == true)
        #expect(OnboardingPhase.isNeeded(connection: .daemonStopped, hasDevices: false) == true)
        #expect(OnboardingPhase.isNeeded(connection: .failed("x"), hasDevices: false) == true)
    }

    @Test func finishingIsRemembered() async throws {
        let name = "voneko-onboarding-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let client = VonekoClient(socketPath: "/tmp/\(UUID().uuidString).sock")

        let first = AppModel(client: client, defaults: defaults)
        #expect(first.onboarding == .undecided)
        await first.refreshDevices()
        #expect(first.onboarding == .active)
        first.finishOnboarding()

        let second = AppModel(client: client, defaults: defaults)
        #expect(second.onboarding == .finished)
        await second.refreshDevices()
        #expect(second.onboarding == .finished)
        second.restartOnboarding()
        #expect(second.onboarding == .active)
    }

    @Test func servicesFromInstallToReady() {
        #expect(setup { _ in } == .notEnabled)
        #expect(setup { $0.agent = .requiresApproval } == .agentNeedsApproval)
        #expect(setup { $0.agent = .enabled } == .starting)
        #expect(setup { $0.agent = .enabled; $0.waitedLong = true } == .unreachable)
        #expect(setup { $0.agent = .enabled; $0.online = true } == .helperMissing)
        #expect(setup { $0.agent = .enabled; $0.helper = .requiresApproval; $0.online = true } == .helperNeedsApproval)
        #expect(setup { $0.agent = .enabled; $0.helper = .enabled; $0.online = true } == .ready)
    }

    @Test func blockersComeBeforeEnabling() {
        // Nothing may be registered from the disk image.
        #expect(setup { $0.onReadOnlyVolume = true } == .needsInstall)
        #expect(setup { $0.onReadOnlyVolume = true; $0.online = true } == .needsInstall)
    }

    @Test func developmentBuildNeedsOnlyTheDaemon() {
        #expect(setup { $0.inAppBundle = false } == .developer)
        #expect(setup { $0.inAppBundle = false; $0.online = true } == .ready)
    }

    @Test func helperIsOptionalToContinue() {
        #expect(ServiceSetup.helperNeedsApproval.canContinue && ServiceSetup.helperMissing.canContinue)
        #expect(!ServiceSetup.starting.canContinue && !ServiceSetup.unreachable.canContinue)
    }

    @Test func scanSelectsTheOnlyNewModem() throws {
        let known: DiscoveredDevice = try decode(#"{"discoveryKey":"a","configured":true}"#)
        let new: DiscoveredDevice = try decode(#"{"discoveryKey":"usb-1","deviceType":"ml307"}"#)
        let pending: DiscoveredDevice = try decode(#"{"discoveryKey":"usb-2","discoveryIssue":"at_probe_pending"}"#)
        let scan = DeviceScan()
        scan.show([known])
        #expect(scan.selected == nil && scan.worthRescanning && scan.knownCount == 1)
        scan.show([known, pending])
        #expect(scan.selected?.id == "usb-2" && !scan.canSave && scan.worthRescanning)
        scan.show([known, new])
        #expect(scan.selected?.id == "usb-1" && scan.canSave && !scan.worthRescanning)
        #expect(scan.deviceType == "ml307" && scan.deviceID == "usb-1")
        // Edits survive a rescan.
        scan.name = "Mine"
        scan.show([known, new, pending])
        #expect(scan.selected?.id == "usb-1" && scan.name == "Mine")
    }
}

@Suite struct UpdaterTests {
    @Test func onlyReleaseBundlesCheckForUpdates() {
        let info = ["SUFeedURL": "https://example.com/appcast.xml", "SUPublicEDKey": "key"]
        #expect(Updater.isConfigured(isApp: true, info: info))
        #expect(!Updater.isConfigured(isApp: false, info: info))
        #expect(!Updater.isConfigured(isApp: true, info: [:]))
        #expect(!Updater.isConfigured(isApp: true, info: ["SUFeedURL": "https://example.com/appcast.xml"]))
    }

    @MainActor @Test func developmentBuildIsUnavailable() {
        let updater = Updater()
        #expect(!updater.available)
        #expect(!updater.canCheck)
    }
}

@MainActor
@Suite struct FinishingUpdateTests {
    private func withDefaults(_ body: @MainActor (UserDefaults) async throws -> Void) async throws {
        let name = "voneko-update-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try await body(defaults)
    }

    private func model(_ defaults: UserDefaults, build: String?) -> AppModel {
        AppModel(client: VonekoClient(socketPath: "/tmp/\(UUID().uuidString).sock"), defaults: defaults, build: build)
    }

    @Test func onlyTheFirstLaunchOfANewBuild() async throws {
        try await withDefaults { defaults in
            let fresh = model(defaults, build: "1")
            #expect(!fresh.finishingUpdate)
            fresh.start()
            #expect(!model(defaults, build: "1").finishingUpdate)
            let updated = model(defaults, build: "2")
            #expect(updated.finishingUpdate)
            updated.start()
            #expect(!model(defaults, build: "2").finishingUpdate)
        }
    }

    @Test func updateFromAVersionThatRecordedNoBuild() async throws {
        try await withDefaults { defaults in
            defaults.set(true, forKey: "onboardingCompleted")
            #expect(model(defaults, build: "2").finishingUpdate)
            #expect(!model(defaults, build: nil).finishingUpdate)
        }
    }

    @Test func outageDuringTheUpdateIsNoFault() async throws {
        try await withDefaults { defaults in
            defaults.set(true, forKey: "onboardingCompleted")
            let updated = model(defaults, build: "2")
            await updated.refreshDevices()
            #expect(updated.connection == .daemonStopped)
            #expect(updated.finishingUpdate)
            #expect(updated.menuBarSymbol == nil)
        }
    }
}
