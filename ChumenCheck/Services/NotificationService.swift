import Foundation
import UserNotifications
import Combine

enum NotificationDeliveryResult {
    case scheduled
    case cancelled
    case notAuthorized
    case failed(String)
}

/// Local notifications with original chimes, scheduled on-device.
/// Sound is on by default (the user can turn it off in Settings); Focus modes,
/// the ringer switch or a disconnected audio route may still suppress it.
@MainActor
final class NotificationService: ObservableObject {
    static let shared = NotificationService()

    nonisolated static let categoryIdentifier = "CHUMEN_DEPARTURE_CHECK"
    nonisolated static let welcomeCategoryIdentifier = "CHUMEN_WELCOME"
    nonisolated static let welcomeNotificationIdentifier = "CHUMEN_WELCOME"
    nonisolated static let openCheckActionIdentifier = "CHUMEN_OPEN_CHECK"
    nonisolated static let markAllActionIdentifier = "CHUMEN_MARK_ALL_PACKED"
    nonisolated static let sessionIDKey = "sessionID"

    @Published private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined

    private let center = UNUserNotificationCenter.current()
    private static let departureSoundFile = "departure-chime.wav"
    private static let welcomeSoundFile = "welcome-chime.wav"
    /// Extra alerts used by the "strong alert" mode when no headphones are
    /// connected and the app is not in the foreground. The primary alert is
    /// scheduled at 0.5s; these two add roughly +3.5s and +7.5s.
    private static let followUpDelays: [TimeInterval] = [4.0, 8.0]

    private init() {}

    /// Must be called during early launch so notification actions are already
    /// registered when iOS launches the app in the background.
    func bootstrap() {
        registerCategories()
        Task { await refreshAuthorizationStatus() }
    }

    func registerCategories() {
        // Tapping this action brings the app to the foreground and opens the
        // full-screen check page. Tapping the notification body does the same.
        let openCheck = UNNotificationAction(
            identifier: Self.openCheckActionIdentifier,
            title: "去核对",
            options: [.foreground]
        )
        let markAll = UNNotificationAction(
            identifier: Self.markAllActionIdentifier,
            title: "都带了",
            options: []
        )
        let category = UNNotificationCategory(
            identifier: Self.categoryIdentifier,
            actions: [openCheck, markAll],
            intentIdentifiers: [],
            options: []
        )
        // A welcome-back notice has no action; tapping it simply opens the app.
        let welcomeCategory = UNNotificationCategory(
            identifier: Self.welcomeCategoryIdentifier,
            actions: [],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([category, welcomeCategory])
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

    private func isAuthorized(_ status: UNAuthorizationStatus) -> Bool {
        switch status {
        case .authorized, .provisional, .ephemeral:
            return true
        case .denied, .notDetermined:
            return false
        @unknown default:
            return false
        }
    }

    /// Uses the bundled original chime; falls back to the system sound if the
    /// resource is ever missing so the notification is never accidentally mute
    /// while sound is enabled.
    private static func chime(
        named filename: String,
        fallback: UNNotificationSound
    ) -> UNNotificationSound {
        let nsName = filename as NSString
        guard Bundle.main.url(
            forResource: nsName.deletingPathExtension,
            withExtension: nsName.pathExtension
        ) != nil else {
            return fallback
        }
        return UNNotificationSound(named: UNNotificationSoundName(rawValue: filename))
    }

    /// Schedules an immediate departure check notification.
    /// Sound uses the original departure chime when enabled; Focus modes may
    /// still change how it is presented.
    func deliverDeparture(
        session: ActiveCheck,
        soundEnabled: Bool,
        strongAlert: Bool = false,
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
        content.sound = soundEnabled
            ? Self.chime(named: Self.departureSoundFile, fallback: .default)
            : nil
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
            if strongAlert {
                for (offset, delay) in Self.followUpDelays.enumerated() {
                    guard isStillCurrent() else {
                        removeNotification(sessionID: session.id)
                        return .cancelled
                    }
                    let followUp = UNNotificationRequest(
                        identifier: "\(session.id.uuidString)-\(offset + 2)",
                        content: content,
                        trigger: UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)
                    )
                    // The primary alert is already scheduled; a failed
                    // follow-up must not turn the whole delivery into a
                    // failure. Best effort is enough for the extra pulses.
                    try? await center.add(followUp)
                }
            }
            return .scheduled
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Schedules the location-aware "welcome back" notice. The title is built
    /// from the place name: 家 → 欢迎回家, 宿舍 → 欢迎回宿舍, 公司 → 欢迎回公司.
    /// A fixed identifier replaces any previous welcome notice instead of
    /// stacking them.
    func deliverWelcome(
        placeName: String?,
        soundEnabled: Bool
    ) async -> NotificationDeliveryResult {
        let settings = await center.notificationSettings()
        let status = settings.authorizationStatus
        authorizationStatus = status
        guard isAuthorized(status) else { return .notAuthorized }

        let trimmed = placeName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title: String
        let body: String
        if trimmed.isEmpty {
            title = "欢迎回来"
            body = "已重新连接，清单状态为“未核对”。"
        } else {
            title = "欢迎回\(trimmed)"
            body = "已回到\(trimmed)，清单状态已重置为“未核对”。"
        }

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.categoryIdentifier = Self.welcomeCategoryIdentifier
        content.threadIdentifier = "chumen.welcome"
        content.sound = soundEnabled
            ? Self.chime(named: Self.welcomeSoundFile, fallback: .default)
            : nil
        content.interruptionLevel = .active

        let request = UNNotificationRequest(
            identifier: Self.welcomeNotificationIdentifier,
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 0.5, repeats: false)
        )

        do {
            center.removeDeliveredNotifications(withIdentifiers: [Self.welcomeNotificationIdentifier])
            try await center.add(request)
            return .scheduled
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    func removeNotification(sessionID: UUID) {
        let identifiers = [sessionID.uuidString]
            + Self.followUpDelays.indices.map { "\(sessionID.uuidString)-\($0 + 2)" }
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    /// Stops only the not-yet-delivered follow-ups; the primary notification
    /// stays available (for example after the user opens the check page or
    /// dismisses it before the second/third alert fires).
    func cancelFollowUps(sessionID: UUID) {
        let identifiers = Self.followUpDelays.indices.map { "\(sessionID.uuidString)-\($0 + 2)" }
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    func removeWelcomeNotification() {
        let identifiers = [Self.welcomeNotificationIdentifier]
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }
}
