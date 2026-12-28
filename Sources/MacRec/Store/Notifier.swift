import Foundation
@preconcurrency import UserNotifications

/// "Recording ready" and similar notifications, when Settings allows them.
enum Notifier {
    /// `always`: also when "Notify when done" is off (warnings that can't wait, like the disk filling up).
    @MainActor static func post(_ title: String, _ body: String, always: Bool = false) {
        guard always || SettingsStore.shared.s.notifyWhenDone, Bundle.main.bundleIdentifier != nil else { return }   // no bundle (dev CLI runs) → no notifications
        let c = UNUserNotificationCenter.current()
        c.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            guard ok else { return }
            let n = UNMutableNotificationContent(); n.title = title; n.body = body
            c.add(UNNotificationRequest(identifier: UUID().uuidString, content: n, trigger: nil))
        }
    }
}
