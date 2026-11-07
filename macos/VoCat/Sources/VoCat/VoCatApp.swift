import AppKit
import SwiftUI

@main
struct VoCatApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("VoCat", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 880, minHeight: 560)
                .task { model.start() }
        }
        .defaultSize(width: 1120, height: 720)

        Settings {
            SettingsView()
                .environment(model)
                .task { model.start() }
        }

        MenuBarExtra {
            MenuBarContent()
                .environment(model)
                .task { model.start() }
        } label: {
            Image(systemName: model.menuBarSymbol)
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Launched as a bare SwiftPM executable there is no Info.plist, so ask
        // for a regular app (Dock icon, key window) explicitly.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    /// vocatd keeps forwarding SMS in the background; closing the window
    /// leaves the menu bar item running.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

extension AppModel {
    var menuBarSymbol: String {
        switch connection {
        case .online:
            devices.contains { $0.displayStatus == .bad } ? "exclamationmark.triangle" : "antenna.radiowaves.left.and.right"
        case .connecting: "antenna.radiowaves.left.and.right"
        case .daemonStopped, .failed: "antenna.radiowaves.left.and.right.slash"
        }
    }
}
