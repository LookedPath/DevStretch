import Foundation
import UserNotifications

@MainActor
protocol ReminderNotificationSending: AnyObject {
    func configureCategoriesAndRequestPermission()
    func sendReminderNotification(duration: String)
    func clearReminderNotifications()
}

@MainActor
final class NotificationManager: NSObject, ObservableObject, ReminderNotificationSending {
    static let categoryIdentifier = "DEVSTRETCH_REMINDER_CATEGORY"
    static let snoozeActionIdentifier = "DEVSTRETCH_SNOOZE_10_ACTION"
    static let startActionIdentifier = "DEVSTRETCH_START_SESSION_ACTION"
    static let skipActionIdentifier = "DEVSTRETCH_SKIP_ACTION"
    static let activeReminderIdentifier = "com.devstretch.notification.hourly"
    static let testReminderIdentifier = "com.devstretch.notification.test"

    @Published private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined

    var onStartSessionFromNotification: (() -> Void)?
    var onSnoozeFromNotification: (() -> Void)?
    var onSkipFromNotification: (() -> Void)?

    @Published private(set) var deliveryError: String?
    @Published private(set) var testResult: String?

    nonisolated static func canSchedule(_ status: UNAuthorizationStatus) -> Bool {
        status == .authorized || status == .provisional
    }

    static func acceptsAction(for id: String) -> Bool { id == activeReminderIdentifier }

    private var isBundledApp: Bool {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
    }

    func configureCategoriesAndRequestPermission() {
        guard isBundledApp else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self

        let startAction = UNNotificationAction(
            identifier: Self.startActionIdentifier,
            title: "Start Stretch",
            options: [.foreground]
        )
        let snoozeAction = UNNotificationAction(
            identifier: Self.snoozeActionIdentifier,
            title: "Snooze",
            options: []
        )
        let skipAction = UNNotificationAction(
            identifier: Self.skipActionIdentifier,
            title: "Skip",
            options: []
        )

        let category = UNNotificationCategory(
            identifier: Self.categoryIdentifier,
            actions: [startAction, snoozeAction, skipAction],
            intentIdentifiers: [],
            options: [.customDismissAction]
        )
        center.setNotificationCategories([category])

        Task {
            do {
                _ = try await center.requestAuthorization(options: [.alert, .sound])
            } catch {
                deliveryError = error.localizedDescription
            }
            await refreshAuthorizationStatus()
        }
    }

    func refreshAuthorizationStatus() async {
        guard isBundledApp else { return }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        if authorizationStatus != settings.authorizationStatus { deliveryError = nil }
        authorizationStatus = settings.authorizationStatus
    }

    func sendReminderNotification(duration: String) {
        guard isBundledApp else { return }
        if authorizationStatus == .denied {
            deliveryError = "Notifications are blocked. The menu still shows when a stretch is due."
            return
        }
        let center = UNUserNotificationCenter.current()

        // Ensure single-flight: replace any existing active reminder without stacking.
        center.removePendingNotificationRequests(withIdentifiers: [Self.activeReminderIdentifier])
        center.removeDeliveredNotifications(withIdentifiers: [Self.activeReminderIdentifier])

        let content = UNMutableNotificationContent()
        content.title = "Time to stretch · \(duration)"
        content.subtitle = "Your desk routine is ready"
        content.body = "Click to open your guided routine, or snooze until later."
        content.sound = .default
        content.categoryIdentifier = Self.categoryIdentifier
        content.interruptionLevel = .active

        let request = UNNotificationRequest(
            identifier: Self.activeReminderIdentifier,
            content: content,
            trigger: nil
        )

        deliveryError = nil
        center.add(request) { [weak self] error in
            if let error {
                Task { @MainActor in self?.deliveryError = error.localizedDescription }
            }
        }
    }

    func sendTestNotification() async {
        guard isBundledApp else { testResult = "Run the installed app to test notifications."; return }
        await refreshAuthorizationStatus()
        guard Self.canSchedule(authorizationStatus) else {
            testResult = "Allow notifications in System Settings first."
            return
        }
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = "DevStretch test"
        content.body = "Notifications are working. Your reminder schedule is unchanged."
        content.sound = .default
        let request = UNNotificationRequest(identifier: Self.testReminderIdentifier, content: content, trigger: nil)
        do {
            try await center.add(request)
            testResult = "Test scheduled. Check Notification Center."
        } catch { testResult = error.localizedDescription }
    }

    func clearReminderNotifications() {
        guard isBundledApp else { return }
        let center = UNUserNotificationCenter.current()
        let ids = [Self.activeReminderIdentifier]
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }
}

extension NotificationManager: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let id = response.notification.request.identifier
        let actionIdentifier = response.actionIdentifier
        Task { @MainActor [weak self] in
            defer { completionHandler() }
            guard let self, Self.acceptsAction(for: id) else { return }
            switch actionIdentifier {
            case Self.snoozeActionIdentifier:
                self.onSnoozeFromNotification?()
            case Self.skipActionIdentifier:
                self.onSkipFromNotification?()
            case UNNotificationDefaultActionIdentifier, Self.startActionIdentifier:
                self.onStartSessionFromNotification?()
            default:
                // User dismissed notification banner explicitly: stay in AWAITING_USER without re-firing.
                break
            }
        }
    }
}
