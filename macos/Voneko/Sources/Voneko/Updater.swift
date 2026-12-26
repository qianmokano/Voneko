import Combine
import Sparkle
import SwiftUI

/// Checks for new versions of the app with Sparkle, which also shows the
/// update windows, verifies the download and swaps the bundle. The background
/// services notice their replaced binaries and restart on their own (see
/// internal/binwatch).
@MainActor
@Observable
final class Updater {
    /// Nil in development builds: build-app.sh writes the feed URL only when a
    /// version is given, so a release never replaces a build under test.
    @ObservationIgnored private let controller: SPUStandardUpdaterController?
    /// Sparkle keeps only a weak reference.
    @ObservationIgnored private let dockPresence = UpdateDockPresence()
    @ObservationIgnored private var observers: Set<AnyCancellable> = []

    private(set) var canCheck = false
    private(set) var lastCheck: Date?
    private var checksAutomatically = false
    private var installsAutomatically = false

    init(bundle: Bundle = .main) {
        guard Self.isConfigured(isApp: bundle.bundleURL.pathExtension == "app", info: bundle.infoDictionary ?? [:]) else {
            controller = nil
            return
        }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: dockPresence)
        self.controller = controller
        // Sparkle changes these too, e.g. from the checkbox in its update
        // window, and always on the main thread.
        let updater = controller.updater
        updater.publisher(for: \.canCheckForUpdates).sink { [weak self] value in
            MainActor.assumeIsolated { self?.canCheck = value }
        }.store(in: &observers)
        updater.publisher(for: \.lastUpdateCheckDate).sink { [weak self] value in
            MainActor.assumeIsolated { self?.lastCheck = value }
        }.store(in: &observers)
        updater.publisher(for: \.automaticallyChecksForUpdates).sink { [weak self] value in
            MainActor.assumeIsolated { self?.checksAutomatically = value }
        }.store(in: &observers)
        updater.publisher(for: \.automaticallyDownloadsUpdates).sink { [weak self] value in
            MainActor.assumeIsolated { self?.installsAutomatically = value }
        }.store(in: &observers)
    }

    var available: Bool { controller != nil }

    /// Setting these stores the user's choice, so only controls may do it.
    var automaticChecks: Bool {
        get { checksAutomatically }
        set { controller?.updater.automaticallyChecksForUpdates = newValue }
    }

    var automaticInstalls: Bool {
        get { installsAutomatically }
        set { controller?.updater.automaticallyDownloadsUpdates = newValue }
    }

    func check() { controller?.checkForUpdates(nil) }

    nonisolated static func isConfigured(isApp: Bool, info: [String: Any]) -> Bool {
        isApp && info["SUFeedURL"] is String && info["SUPublicEDKey"] is String
    }
}

/// Keeps Voneko in the Dock from the moment Sparkle shows an update until it is
/// done with it. Without a Dock icon, Sparkle opens the alert for a scheduled
/// check behind the other apps, where nobody would find it.
private final class UpdateDockPresence: NSObject, SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    // Sparkle calls these on the main thread.
    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        MainActor.assumeIsolated {
            let wasInDock = NSApp.activationPolicy() == .regular
            AppDelegate.showingUpdate = true
            if !wasInDock { NSApp.requestUserAttention(.informationalRequest) }
        }
    }

    /// "No update" and errors come as alerts, after the last window has closed.
    func standardUserDriverWillShowModalAlert() {
        MainActor.assumeIsolated { AppDelegate.showingUpdate = true }
    }

    func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated { AppDelegate.showingUpdate = false }
    }
}

/// The app menu's "Check for Updates…".
struct CheckForUpdatesButton: View {
    let updater: Updater

    var body: some View {
        Button("检查更新…") { updater.check() }.disabled(!updater.canCheck)
    }
}

/// Settings → General → Updates.
struct UpdateSection: View {
    @Environment(Updater.self) private var updater

    var body: some View {
        @Bindable var updater = updater
        Section {
            LabeledContent("当前版本", value: Self.version)
            if updater.available {
                Toggle("自动检查更新", isOn: $updater.automaticChecks)
                Toggle("自动下载并安装", isOn: $updater.automaticInstalls)
                    .disabled(!updater.automaticChecks)
                LabeledContent {
                    CheckForUpdatesButton(updater: updater)
                } label: {
                    Text("上次检查")
                    if let date = updater.lastCheck {
                        Text(date, format: .dateTime)
                    } else {
                        Text("从未")
                    }
                }
            }
        } header: {
            Text("更新")
        } footer: {
            Group {
                if updater.available {
                    Text("安装更新时后台服务会重新启动，VoWiFi 和蜂窝数据会短暂断开。")
                } else {
                    Text("这是开发版本，不会检查更新。")
                }
            }
            .foregroundStyle(.secondary)
        }
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        guard let version = info?["CFBundleShortVersionString"] as? String else { return "—" }
        guard let build = info?["CFBundleVersion"] as? String else { return version }
        return "\(version) (\(build))"
    }
}
