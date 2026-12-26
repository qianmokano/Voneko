import Foundation
import Observation
import VonekoKit

enum ConnectionState: Equatable {
    case connecting
    case online
    /// The socket is missing or refused: vonekod is not running.
    case daemonStopped
    case failed(String)
}

struct Sample: Identifiable, Equatable {
    let id: Int
    let date: Date
    let value: Double
}

/// App-wide state. Devices and SMS follow the daemon's /api/events stream for
/// the life of the app so the menu bar stays current; while the stream is down
/// they are polled every 5 s and the stream is retried. Host metrics are
/// polled only while the overview is on screen (every 2 s).
@MainActor
@Observable
final class AppModel {
    let client: VonekoClient
    private(set) var connection: ConnectionState = .connecting
    private(set) var devices: [Device] = []
    private(set) var deviceLimit: Int?
    private(set) var host: DashboardHost?
    private(set) var system: SystemInfo?
    private(set) var cpuHistory: [Sample] = []
    private(set) var rxHistory: [Sample] = []
    private(set) var txHistory: [Sample] = []
    private(set) var smsContacts: [SMSContact] = []
    /// Bumped on every SMS change the daemon reports; open threads reload on it.
    private(set) var smsRevision = 0
    /// Installed plugins; empty with `pluginsAvailable == false` when the
    /// daemon runs without its plugin manager (developer mode off).
    private(set) var plugins: [InstalledPlugin] = []
    private(set) var pluginsAvailable = false
    var lastActionError: String?
    /// A conversation to show, set when the user clicks an SMS notification.
    var openSMSContact: String?
    /// A sidebar page to switch to, set from the overview and the menu bar.
    var openSection: SidebarItem?
    /// A device whose detail to show; the devices page picks it up.
    var openDevice: Device.ID?
    /// Ask the SMS page to open its compose sheet.
    var composeSMS = false
    /// Opens the main window; set by a view that has openWindow.
    var openMainWindow: (() -> Void)?

    /// Whether the main window shows the setup assistant.
    private(set) var onboarding: OnboardingPhase
    private let defaults: UserDefaults
    private static let onboardedKey = "onboardingCompleted"

    /// Set for a while after the app was updated. The daemon notices its new
    /// binary, restarts and waits for the modem, which takes up to a minute;
    /// being unreachable meanwhile is no fault.
    private(set) var finishingUpdate: Bool
    private var restartSeen = false
    private let build: String?
    private static let lastBuildKey = "lastLaunchedBuild"
    static let updateGrace: Duration = .seconds(90)

    private var sampleCounter = 0
    private var pollTask: Task<Void, Never>?
    private var lastEventAt = ContinuousClock.now
    /// The daemon sends at least a ping every 25 s; silence this long means the
    /// stream is stuck and is dropped.
    static let eventSilenceLimit: Duration = .seconds(60)
    static let historyLength = 60

    init(
        client: VonekoClient = VonekoClient(),
        defaults: UserDefaults = .standard,
        build: String? = Bundle.main.infoDictionary?["CFBundleVersion"] as? String
    ) {
        self.client = client
        self.defaults = defaults
        self.build = build
        // Versions that didn't record their build had finished onboarding.
        let onboarded = defaults.bool(forKey: Self.onboardedKey)
        let previous = defaults.string(forKey: Self.lastBuildKey)
        finishingUpdate = build != nil && build != previous && (previous != nil || onboarded)
        onboarding = onboarded ? .finished : .undecided
    }

    func start() {
        guard pollTask == nil else { return }
        if let build { defaults.set(build, forKey: Self.lastBuildKey) }
        if finishingUpdate {
            Task { [weak self] in
                try? await Task.sleep(for: Self.updateGrace)
                self?.finishingUpdate = false
            }
        }
        pollTask = Task { [weak self] in
            await self?.refreshPlugins()
            while !Task.isCancelled {
                // Returns when the stream ends or could not be opened. Poll once
                // so the state (and connection status) stays current, then retry:
                // quickly after a working stream dropped, every 5 s otherwise.
                let streamed = await self?.followEvents() ?? false
                await self?.refreshDevices()
                await self?.refreshSMSContacts()
                try? await Task.sleep(for: .seconds(streamed ? 1 : 5))
            }
        }
    }

    /// Applies /api/events until it ends. Returns whether any event arrived.
    private func followEvents() async -> Bool {
        lastEventAt = .now
        let reader = Task { @MainActor [weak self] () -> Bool in
            guard let self else { return false }
            var received = false
            do {
                for try await event in client.events("/events") {
                    received = true
                    lastEventAt = .now
                    try await handle(event)
                }
            } catch {
                if !received { record(error) }
            }
            return received
        }
        let watchdog = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard let self, !Task.isCancelled else { return }
                if ContinuousClock.now - lastEventAt > Self.eventSilenceLimit {
                    reader.cancel()
                    return
                }
            }
        }
        defer { watchdog.cancel() }
        return await withTaskCancellationHandler {
            await reader.value
        } onCancel: {
            reader.cancel()
        }
    }

    private func handle(_ event: ServerSentEvent) async throws {
        switch event.event {
        case "devices":
            await apply(try event.decode(DevicesResponse.self))
        case "sms":
            await refreshSMSContacts()
            smsRevision &+= 1
        default:
            break
        }
    }

    private func apply(_ response: DevicesResponse) async {
        devices = response.devices
        deviceLimit = response.deviceLimit
        connection = .online
        // The old daemon may still answer at first; it's over once a new one does.
        if restartSeen { finishingUpdate = false }
        decideOnboarding()
        if system == nil { system = try? await client.systemInfo() }
    }

    func refreshDevices() async {
        do {
            await apply(try await client.devices())
        } catch {
            record(error)
            decideOnboarding()
        }
    }

    /// Once per launch, when the daemon first answered or turned out not to.
    private func decideOnboarding() {
        guard onboarding == .undecided,
              let needed = OnboardingPhase.isNeeded(connection: connection, hasDevices: !devices.isEmpty) else { return }
        if needed {
            onboarding = .active
        } else {
            // Set up before the assistant existed; that version asked for
            // notifications at launch.
            finishOnboarding()
            Task { await SMSNotifier.shared.requestPermission() }
        }
    }

    /// The assistant was completed or skipped; it doesn't come back by itself.
    func finishOnboarding() {
        onboarding = .finished
        defaults.set(true, forKey: Self.onboardedKey)
    }

    func restartOnboarding() { onboarding = .active }

    func refreshHost() async {
        do {
            let value = try await client.dashboardHost()
            host = value
            sampleCounter += 1
            let now = Date()
            append(&cpuHistory, Sample(id: sampleCounter, date: now, value: value.perf.cpuPercent))
            append(&rxHistory, Sample(id: sampleCounter, date: now, value: value.perf.netRxBps))
            append(&txHistory, Sample(id: sampleCounter, date: now, value: value.perf.netTxBps))
        } catch {
            record(error)
        }
    }

    /// Conversations, newest first; drives the SMS list and the unread badge.
    func refreshPlugins() async {
        do {
            plugins = try await client.plugins().sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            pluginsAvailable = true
        } catch VonekoError.api(_, "extensions_unavailable", _) {
            plugins = []
            pluginsAvailable = false
        } catch {
            // Keep the last list on transient failures.
        }
    }

    /// Enabled contributions at `location`, with their plugin.
    func pluginContributions(at location: String) -> [(plugin: InstalledPlugin, contribution: PluginContribution)] {
        plugins.filter(\.enabled).flatMap { plugin in
            (plugin.contributions ?? []).filter { $0.location == location }.map { (plugin, $0) }
        }
    }

    func refreshSMSContacts() async {
        guard connection == .online else { return }
        do {
            smsContacts = try await client.smsContacts()
            SMSNotifier.shared.update(smsContacts)
        } catch {
            record(error)
        }
    }

    var unreadSMS: Int { smsContacts.reduce(0) { $0 + $1.unreadCount } }

    func setVoWiFi(_ device: Device, enabled: Bool) async {
        do {
            try await client.setVoWiFi(deviceID: device.id, enabled: enabled)
            lastActionError = nil
            await refreshDevices()
        } catch {
            lastActionError = error.userMessage
        }
    }

    func setFlightMode(_ device: Device, enabled: Bool) async {
        do {
            try await client.setFlightMode(deviceID: device.id, enabled: enabled)
            lastActionError = nil
        } catch VonekoError.api(_, "vowifi_owns_airplane_mode", _) {
            lastActionError = String(localized: "VoWiFi 开启时飞行模式保持开启。请先关闭 VoWiFi。")
        } catch {
            lastActionError = error.userMessage
        }
        await refreshDevices()
    }

    func device(id: Device.ID?) -> Device? {
        guard let id else { return nil }
        return devices.first { $0.id == id }
    }

    private func append(_ history: inout [Sample], _ sample: Sample) {
        history.append(sample)
        if history.count > Self.historyLength { history.removeFirst(history.count - Self.historyLength) }
    }

    private func record(_ error: Error) {
        if error is CancellationError { return }
        if case VonekoError.daemonUnavailable = error { restartSeen = true }
        switch error {
        case VonekoError.daemonUnavailable:
            connection = .daemonStopped
        default:
            connection = .failed(error.userMessage)
        }
    }
}
