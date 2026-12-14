import Foundation
import UserNotifications

// Worker callback handling and app-owned notification delivery.

/// Receives background-worker URLs and posts notifications as the Elephanto app.
enum NotificationBridge {
    private static let deliveredNotificationReleaseKey = "deliveredNotificationRelease"

    /// Ask once for the native notification permission associated with Elephanto's bundle.
    static func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// Validate the private callback URL before presenting its message.
    static func deliver(from url: URL) {
        guard url.scheme == "elephanto", url.host == "notification",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let message = components.queryItems?.first(where: { $0.name == "message" })?.value,
              !message.isEmpty else { return }

        post(message)
    }

    /// The running UI can deliver manual-backup feedback without reopening its own URL.
    static func post(_ message: String, sound: UNNotificationSound? = .default) {
        let content = UNMutableNotificationContent()
        content.title = "Elephanto"
        content.body = message
        content.sound = sound
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    /// Foreground schedule actions already play the in-app alert sound. Keep their
    /// matching Notification Center record silent so one action does not chime twice.
    static func postSilently(_ message: String) {
        post(message, sound: nil)
    }

    /// Existing notifications keep the icon of the app version that delivered them.
    /// Clear this app's delivered notifications once per upgrade so all visible entries
    /// are subsequently recreated with the current bundle icon.
    static func refreshPresentationAfterUpgrade(
        appURL: URL,
        releaseIdentifier: String,
        defaults: UserDefaults,
        registerCurrentApp: (URL) -> Void,
        removeDeliveredNotifications: () -> Void
    ) {
        guard defaults.string(forKey: deliveredNotificationReleaseKey) != releaseIdentifier else { return }
        registerCurrentApp(appURL)
        defaults.set(releaseIdentifier, forKey: deliveredNotificationReleaseKey)
        removeDeliveredNotifications()
    }
}
