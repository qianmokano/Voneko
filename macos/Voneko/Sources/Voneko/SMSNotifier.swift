import AppKit
import SwiftUI
import UserNotifications
import VonekoKit

/// Posts a system notification for each new incoming SMS. vonekod has no push
/// event for messages, so this compares successive polls of the conversation
/// list; the first poll after launch only records what is already there.
@MainActor
@Observable
final class SMSNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = SMSNotifier()

    /// Called with a conversation ID when the user clicks a notification.
    @ObservationIgnored var onOpen: ((String) -> Void)?

    /// What macOS allows; nil until read, and in builds without a bundle.
    private(set) var permission: UNAuthorizationStatus?

    @ObservationIgnored private var seen: [String: Int64]?

    /// UNUserNotificationCenter needs a bundle identifier; a bare SwiftPM
    /// build has none and would crash.
    private var available: Bool { Bundle.main.bundleIdentifier != nil }

    /// Doesn't ask for permission: at launch nobody knows yet what for.
    func start() {
        guard available else { return }
        UNUserNotificationCenter.current().delegate = self
        Task { await refreshPermission() }
    }

    func refreshPermission() async {
        guard available else { return }
        permission = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    /// Shows the system prompt; macOS does so only the first time.
    func requestPermission() async {
        guard available else { return }
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        await refreshPermission()
    }

    func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func update(_ contacts: [SMSContact]) {
        defer { seen = SMSContact.latestIDs(contacts) }
        guard let seen, available, permission == .authorized || permission == .provisional else { return }
        for contact in SMSContact.newIncoming(contacts, since: seen) {
            post(contact, smsID: contact.lastSmsId ?? 0)
        }
    }

    private func post(_ contact: SMSContact, smsID: Int64) {
        let content = UNMutableNotificationContent()
        content.title = contact.title
        if let device = contact.deviceName, !device.isEmpty { content.subtitle = device }
        content.body = contact.lastMessage ?? ""
        content.sound = .default
        content.threadIdentifier = contact.id
        content.userInfo = ["contact": contact.id]
        let request = UNNotificationRequest(identifier: "sms-\(smsID)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard let contact = response.notification.request.content.userInfo["contact"] as? String else { return }
        // onOpen activates the app, which has to be in the Dock before that.
        await MainActor.run { onOpen?(contact) }
    }
}

/// Whether new messages show up as macOS notifications, and the button to
/// change that. Used in the setup assistant and in Settings.
struct SMSNotificationRow: View {
    @Environment(\.scenePhase) private var scenePhase
    private let notifier = SMSNotifier.shared

    var body: some View {
        HStack(spacing: 12) {
            IconTile(systemImage: "bell.badge.fill", color: .red, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text("新短信通知").fontWeight(.medium)
                Text("收到短信时在这台 Mac 上提醒。").font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            switch notifier.permission {
            case .authorized, .provisional:
                StatusChip(title: "已启用", status: .good)
            case .notDetermined:
                Button("允许通知") { Task { await notifier.requestPermission() } }.vonekoButton()
            case .denied:
                Button("打开系统设置") { notifier.openSystemSettings() }.vonekoButton()
            default:
                StatusChip(title: "不可用", status: .neutral)
            }
        }
        .task { await notifier.refreshPermission() }
        // The user may be coming back from System Settings.
        .onChange(of: scenePhase) {
            if scenePhase == .active { Task { await notifier.refreshPermission() } }
        }
    }
}
