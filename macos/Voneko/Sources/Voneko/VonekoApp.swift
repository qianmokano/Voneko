import AppKit
import SwiftUI

@main
struct VonekoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()
    @State private var services = BackgroundServices()
    @State private var updater = Updater()

    var body: some Scene {
        Window("Voneko", id: "main") {
            MainWindowView()
                .environment(model)
                .environment(services)
                .environment(updater)
                .frame(minWidth: 880, minHeight: 560)
                .task { model.start() }
        }
        .defaultSize(width: 1120, height: 720)
        .commands {
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton(updater: updater)
            }
            CommandGroup(before: .help) {
                Button("设置助手…") {
                    model.restartOnboarding()
                    model.openMainWindow?()
                }
                .disabled(model.onboarding != .finished)
            }
        }

        Settings {
            SettingsView()
                .environment(model)
                .environment(services)
                .environment(updater)
                .task { model.start() }
        }

        MenuBarExtra {
            MenuBarContent()
                .environment(model)
                .environment(services)
                .environment(services)
                .task { model.start() }
        } label: {
            MenuBarLabel().environment(model)
        }
        .menuBarExtraStyle(.window)
    }
}

/// The menu bar icon. It lives as long as the app, so it also hands AppModel
/// the action that reopens the main window (for notification clicks).
private struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        icon
            .task {
                model.openMainWindow = { openWindow(id: "main") }
                SMSNotifier.shared.onOpen = { [model] contact in
                    model.openMainWindow?()
                    model.openSMSContact = contact
                }
                SMSNotifier.shared.start()
            }
    }

    @ViewBuilder private var icon: some View {
        if let symbol = model.menuBarSymbol {
            Image(systemName: symbol)
        } else {
            Image(nsImage: MenuBarIcon.cat).accessibilityLabel(Text(verbatim: "Voneko"))
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Launched as a bare SwiftPM executable there is no Info.plist, so ask
        // for a regular app (Dock icon, key window) explicitly.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    /// vonekod keeps forwarding SMS in the background; closing the window
    /// leaves the menu bar item running.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

extension AppModel {
    /// The symbol for a state that needs attention, or nil to show the cat.
    var menuBarSymbol: String? {
        switch connection {
        case .online:
            devices.contains { $0.displayStatus == .bad } ? "exclamationmark.triangle" : nil
        case .connecting: nil
        case .daemonStopped where finishingUpdate: nil
        case .daemonStopped, .failed: "antenna.radiowaves.left.and.right.slash"
        }
    }
}
