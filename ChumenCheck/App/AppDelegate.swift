import UIKit
import UserNotifications

/// Handles early launch setup and notification responses.
/// No network or push registration happens here: notifications are local only.
@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        PreferenceKeys.registerDefaults()
        PersistenceController.shared.seedDefaultsIfNeeded()
        UNUserNotificationCenter.current().delegate = self
        DepartureCoordinator.shared.start()
        return true
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let supportedCategories: Set<String> = [
            NotificationService.categoryIdentifier,
            NotificationService.welcomeCategoryIdentifier,
        ]
        guard supportedCategories.contains(notification.request.content.categoryIdentifier) else {
            completionHandler([])
            return
        }

        let soundEnabled = UserDefaults.standard.bool(forKey: PreferenceKeys.notificationSoundEnabled)
        let isDepartureNotice = notification.request.content.categoryIdentifier == NotificationService.categoryIdentifier
        Task { @MainActor in
            var options: UNNotificationPresentationOptions = [.banner, .list]
            if soundEnabled {
                options.insert(.sound)
            }
            DepartureCoordinator.shared.handleForegroundNotification(isDepartureNotice: isDepartureNotice)
            completionHandler(options)
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        let rawSessionID = userInfo[NotificationService.sessionIDKey] as? String
        let sessionID = rawSessionID.flatMap(UUID.init(uuidString:))

        let actionIdentifier = response.actionIdentifier
        Task { @MainActor in
            DepartureCoordinator.shared.handleNotificationResponse(
                actionIdentifier: actionIdentifier,
                sessionID: sessionID
            )
            completionHandler()
        }
    }
}
