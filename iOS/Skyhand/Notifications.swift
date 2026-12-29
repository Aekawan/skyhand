import RemoteProtocol
import UIKit
import UserNotifications

/// Shows notifications the Mac sends (a watched part of the screen changed, `SkyhandHost --notify`) as iOS
/// notifications. They arrive while the app is connected; ones sent while it is not wait on the Mac until
/// the phone connects. (The full build adds the agents' questions, with Allow and Deny, and Apple's push.)
enum Notifications {
    final class Delegate: NSObject, UNUserNotificationCenterDelegate {
        func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                    withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
            done([.banner, .sound, .list])
        }

    }

    private static let delegate = Delegate()

    static func setUp() {
        let center = UNUserNotificationCenter.current()
        center.delegate = delegate
        #if DEBUG
        // Scripted simulator tests: no permission prompt over the screen.
        if UserDefaults.standard.string(forKey: "SkyhandTestAction") != nil { return }
        #endif
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    static func show(_ n: HostNotification) {
        let content = UNMutableNotificationContent()
        content.title = n.title
        content.body = n.body
        content.sound = .default
        if let s = n.source { content.subtitle = s }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: n.id, content: content, trigger: nil))
    }

    /// Takes a notification off the lock screen (what it was about is settled).
    static func remove(_ id: String) {
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [id])
        center.removePendingNotificationRequests(withIdentifiers: [id])
    }
}
