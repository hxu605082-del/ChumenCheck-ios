import Foundation
import UserNotifications
import Combine

enum NotificationDeliveryResult {
    case scheduled
    case cancelled
    case notAuthorized
    case failed(String)
}

/// Silent-by-default local notifications. Everything is scheduled on-device.
@MainActor
final class NotificationService: ObservableObject {
    static let shared = NotificationService()

    nonisolated static let categoryIdentifier = "CHUMEN_DEPARTURE_CHECK"
    nonisolated static let markAllActionIdentifier = "CHUMEN_MARK_ALL_PACKED"
    nonisolated static let sessionIDKey = "sessionID"

    @Published private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined

    private let center = UNUserNotificationCenter.current()

    private init() {}

    /// Must be called during early launch so notification actions are already
    /// registered when iOS launches the app in the background.
    func bootstrap() {
        registerCategories()
        Task { await refreshAuthorizationStatus() }
    }

    func registerCategories() {
        let markAll = UNNotificationAction(
            identifier: Self.markAllActionIdentifier,
            title: "都带了",
            options: []
        )
        let category = UNNotificationCategory(
            identifier: Self.categoryIdentifier,
            actions: [markAll],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([category])
    }

    func refreshAuthorizationStatus() async {
        let settings = await center.notificationSettings()
        authorizationStatus = settings.authorizationStatus
    }

    func requestAuthorization() async -> UNAuthorizationStatus {
        do {
            _ = try await center.requestAuthorization(options: [.alert, .sound])
        } catch {
            print("通知权限请求失败：\(error)")
        }
        await refreshAuthorizationStatus()
        return authorizationStatus
    }

    /// Schedules an immediate local notification with no sound by default.
    /// If the user opted in to sound in Settings, the system default sound is
    /// attached instead. Focus modes may still change how it is presented.
    func deliverDeparture(
        session: ActiveCheck,
        soundEnabled: Bool,
        isStillCurrent: () -> Bool
    ) async -> NotificationDeliveryResult {
        let settings = await center.notificationSettings()
        let status = settings.authorizationStatus
        authorizationStatus = status

        switch status {
        case .authorized, .provisional, .ephemeral:
            break
        case .denied, .notDetermined:
            return .notAuthorized
        @unknown default:
            return .notAuthorized
        }

        let content = UNMutableNotificationContent()
        content.title = "出门核对"
        if let placeName = session.placeName, !placeName.isEmpty {
            content.subtitle = "离开\(placeName)"
        }

        let names = session.items.map(\.name)
        let visibleNames = names.prefix(8).joined(separator: " / ")
        let suffix = names.count > 8 ? " …等 \(names.count) 件" : ""
        content.body = visibleNames + suffix
        content.categoryIdentifier = Self.categoryIdentifier
        content.threadIdentifier = "chumen.departure"
        content.userInfo = [Self.sessionIDKey: session.id.uuidString]
        content.sound = soundEnabled ? .default : nil
        content.interruptionLevel = .active

        let request = UNNotificationRequest(
            identifier: session.id.uuidString,
            content: content,
            // A very short interval leaves a cancellation window for the
            // return-home race while still feeling immediate to the user.
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 0.5, repeats: false)
        )

        guard isStillCurrent() else { return .cancelled }
        do {
            try await center.add(request)
            return .scheduled
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    func removeNotification(sessionID: UUID) {
        let identifiers = [sessionID.uuidString]
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }
}
