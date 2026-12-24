import AppKit
import UserNotifications
import VonekoKit

/// Posts a system notification for each new incoming SMS. vonekod has no push
/// event for messages, so this compares successive polls of the conversation
/// list; the first poll after launch only records what is already there.
@MainActor
final class SMSNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = SMSNotifier()

    /// Called with a conversation ID when the user clicks a notification.
    var onOpen: ((String) -> Void)?

    private var seen: [String: Int64]?
    private var authorized = false

    /// UNUserNotificationCenter needs a bundle identifier; a bare SwiftPM
    /// build has none and would crash.
    private var available: Bool { Bundle.main.bundleIdentifier != nil }

    func start() {
        guard available else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        Task {
            authorized = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        }
    }

    func update(_ contacts: [SMSContact]) {
        defer { seen = SMSContact.latestIDs(contacts) }
        guard let seen, available, authorized else { return }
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
        await MainActor.run {
            NSApp.activate()
            onOpen?(contact)
        }
    }
}
