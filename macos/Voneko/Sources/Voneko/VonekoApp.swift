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
                model.openMainWindow = {
                    AppDelegate.showInDock()
                    openWindow(id: "main")
                    NSApp.activate()
                }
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

/// Keeps the Dock icon only while a window is open; without one the app is
/// just the menu bar item.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Whether Sparkle is showing an update. It closes each of its windows
    /// before it opens the next, so in between there is no window to go by.
    static var showingUpdate = false {
        didSet { if showingUpdate { showInDock() } else { leaveDockIfUnused() } }
    }

    private static var checkAfterUnhide = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Launched as a bare SwiftPM executable there is no Info.plist, so ask
        // for a regular app (Dock icon, key window) explicitly.
        Self.showInDock()
        NSApp.activate()
        // Any window counts: main, Settings and Sparkle's update windows.
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(windowBecameMain), name: NSWindow.didBecomeMainNotification, object: nil)
        center.addObserver(self, selector: #selector(windowWillClose), name: NSWindow.willCloseNotification, object: nil)
    }

    /// Call before opening a window: a process that turns regular only once it
    /// is active may not get its menu bar until the user switches apps.
    static func showInDock() {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
    }

    /// Opened again from Finder or Spotlight; SwiftUI then shows the window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        Self.showInDock()
        return true
    }

    @objc private func windowBecameMain(_ notification: Notification) {
        Self.showInDock()
    }

    @objc private func windowWillClose(_ notification: Notification) {
        Self.leaveDockIfUnused()
    }

    func applicationDidUnhide(_ notification: Notification) {
        if Self.checkAfterUnhide { Self.leaveDockIfUnused() }
    }

    private static func leaveDockIfUnused() {
        // A closing window still counts as visible, so look afterwards.
        Task { @MainActor in
            guard !showingUpdate else { return }
            // No window of a hidden app counts as visible, open or not.
            checkAfterUnhide = NSApp.isHidden
            guard !checkAfterUnhide else { return }
            // Leaves out the menu bar panel, which cannot become main.
            let hasWindow = NSApp.windows.contains { $0.isMiniaturized || ($0.isVisible && $0.canBecomeMain) }
            if !hasWindow { NSApp.setActivationPolicy(.accessory) }
        }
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
