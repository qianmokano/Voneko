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

/// App-wide state. Device polling runs for the life of the app so the menu
/// bar stays current; host metrics are polled only while the overview is on
/// screen (same cadences as the web UI: devices 5 s, host 2 s).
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

    private var sampleCounter = 0
    private var pollTask: Task<Void, Never>?
    static let historyLength = 60

    init(client: VonekoClient = VonekoClient(), defaults: UserDefaults = .standard) {
        self.client = client
        self.defaults = defaults
        onboarding = defaults.bool(forKey: Self.onboardedKey) ? .finished : .undecided
    }

    func start() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            await self?.refreshPlugins()
            while !Task.isCancelled {
                await self?.refreshDevices()
                await self?.refreshSMSContacts()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    func refreshDevices() async {
        do {
            let response = try await client.devices()
            devices = response.devices
            deviceLimit = response.deviceLimit
            connection = .online
            if system == nil { system = try? await client.systemInfo() }
        } catch {
            record(error)
        }
        decideOnboarding()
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
        switch error {
        case VonekoError.daemonUnavailable:
            connection = .daemonStopped
        default:
            connection = .failed(error.userMessage)
        }
    }
}
