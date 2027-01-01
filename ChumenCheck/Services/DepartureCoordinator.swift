import Foundation
import SwiftData
import SwiftUI
import UIKit
import UserNotifications

/// The single source of truth for the live departure check.
///
/// Core Location callbacks, notification actions, manual checks and SwiftUI
/// all meet here. The live check is persisted in UserDefaults so an action
/// can be handled after iOS relaunches the app in the background.
@MainActor
final class DepartureCoordinator: ObservableObject {
    static let shared = DepartureCoordinator()

    @Published private(set) var activeSession: ActiveCheck?
    @Published private(set) var isCheckPresented = false
    @Published private(set) var lastEventMessage: String
    @Published private(set) var lastEventDate: Date?

    /// A geofence exit observed inside the reminder window. The automatic
    /// check waits here until Wi‑Fi is also disconnected (and, when enabled,
    /// the charger is unplugged), or until the short window expires.
    private struct PendingExit {
        let placeID: UUID
        let placeName: String
        let detectedAt: Date
    }
    private var pendingExit: PendingExit?
    private var pendingExpiryTask: Task<Void, Never>?
    private var lastExitAt: Date?
    private var lastWelcomeAt: Date?
    private var statusRevision = 0

    private let stateStore = CheckStateStore.shared
    private let notifications = NotificationService.shared
    private let regions = RegionMonitoringManager.shared
    private let auxiliary = AuxiliarySignalMonitor.shared
    private let persistence = PersistenceController.shared

    /// Only used when the user explicitly opens "我要出门了" again.
    private let manualStaleInterval: TimeInterval = 6 * 60 * 60
    /// A confirmed completion suppresses only a duplicate signal from the
    /// same just-finished trip. Timeouts and dismissals never suppress.
    private let recentConfirmedSuppression: TimeInterval = 10 * 60
    /// Duplicate-window for an already-delivered check at the same place.
    private let samePlacePendingSuppression: TimeInterval = 30 * 60
    /// After a geofence exit, a Wi‑Fi disconnect (and optional charger
    /// unplug) within this window can still complete the same departure.
    private let pendingExitWindow: TimeInterval = 2 * 60
    /// Wi‑Fi reconnecting can only welcome the user back while it still
    /// belongs to a recent departure, not every time the network toggles.
    private let welcomeContextWindow: TimeInterval = 6 * 60 * 60
    /// Region entry and Wi‑Fi reconnect usually arrive seconds apart; only
    /// one welcome is posted for the same place and trip.
    private let welcomeDedupeWindow: TimeInterval = 2 * 60
    /// An optional early cue may arrive just before the authoritative geofence
    /// exit. Carry it over briefly so the user is not notified twice.
    private let earlySignalCarryover: TimeInterval = 2 * 60
    /// A check the user was actively ticking is the same trip as a delayed
    /// geofence exit, even if the exit is what made them leave the manual page.
    private let activeInteractionGrace: TimeInterval = 2 * 60
    /// State-query reconciliation only applies to sessions left by a previous
    /// process, never to a live session created since this process launched.
    private let processStartedAt = Date()
    private var started = false

    private init() {
        activeSession = stateStore.loadActive()
        lastEventMessage = stateStore.loadLastEventMessage()
            ?? "还没有触发记录。添加物品并设好地点后，离开时会在这里显示状态。"
        lastEventDate = stateStore.loadLastEventDate()
        if let issue = persistence.startupIssue {
            lastEventMessage = issue
            lastEventDate = Date()
        }
    }

    // MARK: - Lifecycle

    func start() {
        guard !started else { return }
        started = true

        notifications.bootstrap()

        auxiliary.onSignal = { [weak self] signal, date in
            self?.handleAuxiliarySignal(signal, at: date)
        }
        auxiliary.start()

        refreshRegions()
    }

    func appDidBecomeActive() {
        Task { await notifications.refreshAuthorizationStatus() }
        expirePendingIfNeeded(at: Date())
        reconcileExpiredCheckIfNeeded()
        presentPendingAutomaticCheckIfNeeded()
        refreshRegions()
    }

    /// Opening the app for any reason while an automatic check is still
    /// waiting must land on the check page, not the checklist. Manual and
    /// already-finished checks never trigger this.
    private func presentPendingAutomaticCheckIfNeeded() {
        guard !isCheckPresented,
              let active = activeSession,
              !active.isFinished,
              active.trigger != .manual
        else { return }
        isCheckPresented = true
    }

    /// Reconciles Core Location's monitored circles with the enabled places.
    func refreshRegions() {
        do {
            let places = try persistence.container.mainContext.fetch(
                FetchDescriptor<TriggerPlace>(
                    sortBy: [SortDescriptor(\TriggerPlace.sortOrder)]
                )
            )
            regions.refreshRegions(places)
        } catch {
            updateStatus("读取地点失败：\(error.localizedDescription)", date: Date())
        }
    }

    // MARK: - Permissions

    func requestNotificationPermission() async {
        _ = await notifications.requestAuthorization()
    }

    func requestLocationProtection() {
        regions.requestAuthorizationForRegions()
    }

    /// Onboarding's explicit primary action. It asks for notification
    /// permission first, then starts the location authorization flow.
    func requestAutomaticSetup() async {
        _ = await notifications.requestAuthorization()
        regions.requestAuthorizationForRegions()
    }

    func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    // MARK: - Region events (primary signal)

    func handleRegionEnter(placeID: UUID) {
        guard let place = fetchPlace(id: placeID), place.isEnabled else { return }
        completeReturn(place: place, at: Date())
    }

    /// A real return (or a Wi‑Fi reconnect that completes the same trip)
    /// clears any pending departure/check and posts one location-aware
    /// welcome notice. The checklist is reset to "未核对" by clearing the
    /// active session; there is no separate persisted tick state.
    private func completeReturn(place: TriggerPlace, at date: Date) {
        clearPendingExit()
        lastExitAt = nil

        if let active = activeSession {
            notifications.removeNotification(sessionID: active.id)
            activeSession = nil
            stateStore.saveActive(nil)
        }
        if isCheckPresented {
            isCheckPresented = false
        }
        updateStatus("欢迎回\(place.name)，清单状态已重置为“未核对”。", date: date)
        postWelcome(place: place, at: date)
    }

    /// Called when `requestState(for:)` reports "inside". This is a state
    /// query, not necessarily a real entry, so it must never wipe a check
    /// created in this process (including a manual one being filled in).
    /// It only reconciles a session left over from a previous process:
    /// same-place automatic checks, or a previous-process manual check at home.
    func handleRegionStateDeterminedInside(placeID: UUID) {
        guard let place = fetchPlace(id: placeID), place.isEnabled else { return }
        // This answers a state query, not a real entry. Do not clear a pending
        // exit here: the query may have been sent before the exit callback and
        // arrive late with a stale "inside" answer.
        if let active = activeSession, !active.isFinished {
            // Do not let a later Wi‑Fi reconnect wipe a check the user is
            // filling in just because an earlier state query said "inside".
            lastExitAt = nil
        }
        guard let active = activeSession,
              active.startedAt < processStartedAt,
              active.placeID == nil || active.placeID == placeID
        else { return }

        notifications.removeNotification(sessionID: active.id)
        activeSession = nil
        stateStore.saveActive(nil)
        if isCheckPresented {
            isCheckPresented = false
        }
        updateStatus("已回到\(place.name)，清单状态已重置为“未核对”。", date: Date())
    }

    func handleRegionExit(placeID: UUID) {
        guard let place = fetchPlace(id: placeID), place.isEnabled else { return }
        let now = Date()
        clearPendingExit()

        // Leaving one circle while still inside another enabled circle is not
        // a departure from the user's managed area and must not remind.
        guard knownInsidePlace(excluding: place.id) == nil else {
            updateStatus(
                "检测到离开\(place.name)，但仍位于其他触发点内，本次不提醒。",
                date: now
            )
            return
        }

        lastExitAt = now

        guard ReminderWindow.allows(date: now) else {
            updateStatus(
                "检测到离开\(place.name)，但当前不在提醒时段，本次未发送提醒。",
                date: now
            )
            return
        }

        if departureConditionsMet {
            triggerAutomaticDeparture(trigger: .geofence, place: place, date: now)
        } else {
            pendingExit = PendingExit(
                placeID: place.id,
                placeName: place.name,
                detectedAt: now
            )
            armPendingExpiry(for: now)
            updateStatus(pendingStatus(for: place.name), date: now)
        }
    }

    // MARK: - Required Wi‑Fi condition, optional charger, welcome back

    private func handleAuxiliarySignal(_ signal: AuxiliarySignal, at date: Date) {
        expirePendingIfNeeded(at: date)
        let chargerEnabled = UserDefaults.standard.bool(forKey: PreferenceKeys.chargerSignalEnabled)

        switch signal {
        case .wifiDisconnected:
            attemptPendingDeparture(at: date)

        case .chargerUnplugged:
            guard chargerEnabled else { return }
            attemptPendingDeparture(at: date)

        case .wifiReconnected:
            // Reconnecting is only "coming home" when Core Location already
            // knows we are inside an enabled place AND we observed a recent
            // exit. Toggling Wi‑Fi while sitting at home stays quiet.
            guard let place = knownInsidePlace(),
                  let lastExitAt,
                  date.timeIntervalSince(lastExitAt) <= welcomeContextWindow
            else { return }
            if let active = activeSession, !active.isFinished {
                // A reconnect must never discard a check the user is ticking.
                self.lastExitAt = nil
                return
            }
            completeReturn(place: place, at: date)
        }
    }

    /// Wi‑Fi must be usable and use the Wi‑Fi interface. Cellular may stay
    /// connected; this is a link-level test, not SSID identification.
    private var isWiFiDisconnected: Bool {
        auxiliary.hasWiFiBaseline && !auxiliary.isOnWiFi
    }

    /// When "还需拔掉充电器" is on, it is a third required condition and is
    /// checked from the current battery state. It never triggers on its own.
    private var chargerConditionMet: Bool {
        guard UserDefaults.standard.bool(forKey: PreferenceKeys.chargerSignalEnabled) else {
            return true
        }
        return auxiliary.batteryState == .unplugged
    }

    private var departureConditionsMet: Bool {
        isWiFiDisconnected && chargerConditionMet
    }

    private func pendingStatus(for placeName: String) -> String {
        let waiting: String
        switch (!isWiFiDisconnected, !chargerConditionMet) {
        case (true, true): waiting = "等待 Wi‑Fi 断开并拔掉充电器后提醒。"
        case (true, false): waiting = "等待 Wi‑Fi 断开后提醒。"
        case (false, true): waiting = "等待拔掉充电器后提醒。"
        case (false, false): waiting = "正在发送提醒。"
        }
        return "已离开\(placeName)，\(waiting)"
    }

    private func attemptPendingDeparture(at date: Date) {
        guard let pending = pendingExit else { return }
        guard date.timeIntervalSince(pending.detectedAt) <= pendingExitWindow else {
            expirePendingIfNeeded(at: date)
            return
        }
        guard knownInsidePlace(excluding: pending.placeID) == nil else { return }
        guard ReminderWindow.allows(date: date) else {
            clearPendingExit()
            updateStatus(
                "离开\(pending.placeName)后等待期间已超出提醒时段，本次未提醒。",
                date: date
            )
            return
        }
        guard departureConditionsMet else {
            updateStatus(pendingStatus(for: pending.placeName), date: date)
            return
        }
        guard let place = fetchPlace(id: pending.placeID), place.isEnabled else {
            clearPendingExit()
            updateStatus("等待中的触发点已被删除或暂停，本次未提醒。", date: date)
            return
        }
        clearPendingExit()
        triggerAutomaticDeparture(
            trigger: .geofence,
            place: place,
            date: date
        )
    }

    private func armPendingExpiry(for detectedAt: Date) {
        pendingExpiryTask?.cancel()
        let window = pendingExitWindow
        pendingExpiryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((window + 0.5) * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            guard let pending = self.pendingExit,
                  pending.detectedAt == detectedAt else { return }
            self.expirePendingIfNeeded(at: Date())
        }
    }

    private func clearPendingExit() {
        pendingExit = nil
        pendingExpiryTask?.cancel()
        pendingExpiryTask = nil
    }

    private func expirePendingIfNeeded(at date: Date) {
        guard let pending = pendingExit,
              date.timeIntervalSince(pending.detectedAt) > pendingExitWindow else { return }
        clearPendingExit()
        // Do not overwrite an active check's completion message.
        if activeSession == nil {
            updateStatus(
                "离开\(pending.placeName)后 2 分钟内未满足提醒条件，本次未提醒。",
                date: date
            )
        }
    }

    private func postWelcome(place: TriggerPlace, at date: Date) {
        guard UserDefaults.standard.bool(forKey: PreferenceKeys.welcomeBackEnabled) else { return }
        // One welcome per trip: overlapping circles or a quick boundary
        // bounce must not chime twice, even if the place ID changes.
        if let lastWelcomeAt,
           date.timeIntervalSince(lastWelcomeAt) < welcomeDedupeWindow {
            return
        }
        lastWelcomeAt = date
        let revisionAtPost = statusRevision
        let soundEnabled = UserDefaults.standard.bool(forKey: PreferenceKeys.notificationSoundEnabled)
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.notifications.deliverWelcome(
                placeName: place.name,
                soundEnabled: soundEnabled
            )
            // A newer return may have replaced this welcome while the
            // notification was being scheduled; do not overwrite its status.
            guard self.lastWelcomeAt == date, self.statusRevision == revisionAtPost else { return }
            switch result {
            case .notAuthorized:
                self.updateStatus(
                    "欢迎回\(place.name)，但通知权限未开启，无法发送欢迎提示。",
                    date: Date()
                )
            case .failed(let reason):
                self.updateStatus("欢迎提示发送失败：\(reason)", date: Date())
            case .scheduled, .cancelled:
                break
            }
        }
    }

    private func knownInsidePlace(excluding excludedPlaceID: UUID? = nil) -> TriggerPlace? {
        fetchPlaces().first { place in
            guard place.isEnabled, place.id != excludedPlaceID else { return false }
            let identifier = RegionMonitoringManager.regionIdentifier(for: place.id)
            return regions.regionStates[identifier] == .inside
        }
    }

    // MARK: - Creating automatic checks

    private func wasObservedByUser(_ session: ActiveCheck) -> Bool {
        session.notificationDelivered == true || session.lastInteractionAt != nil
    }

    private func isActivelyInProgress(_ active: ActiveCheck, at date: Date) -> Bool {
        guard !active.isFinished, let lastInteraction = active.lastInteractionAt else {
            return false
        }
        return date.timeIntervalSince(lastInteraction) < activeInteractionGrace
    }

    /// True only when an existing check already represents this departure
    /// and should not be duplicated. Unfinished checks that were never
    /// delivered, manual checks, or a newer departure at another place must
    /// not block the authoritative geofence reminder.
    private func shouldSuppress(
        _ active: ActiveCheck,
        trigger: CheckTrigger,
        place: TriggerPlace?,
        date: Date
    ) -> Bool {
        if active.isFinished {
            let confirmed = active.finishReason == .allChecked
                || active.finishReason == .markedAllFromNotification
                || active.finishReason == .markedAllInApp
            guard confirmed,
                  let finishedAt = active.finishedAt,
                  date.timeIntervalSince(finishedAt) < recentConfirmedSuppression
            else { return false }
            // A manual check completed just before going out also counts as
            // this trip. A confirmed check for a different place does not.
            return active.placeID == nil || active.placeID == place?.id
        }

        // Do not replace a page the user is ticking right now (for example a
        // manual check started before walking out, or an aux check still open)
        // when the delayed geofence exit arrives.
        if isActivelyInProgress(active, at: date) {
            return true
        }

        // A pending check that was never delivered (permission denied,
        // scheduling failure, process suspended too early) must never block.
        guard active.notificationDelivered == true else { return false }
        guard let activePlaceID = active.placeID, activePlaceID == place?.id else {
            return false
        }
        let age = date.timeIntervalSince(active.startedAt)

        switch active.trigger {
        case .manual:
            return false
        case .geofence:
            // An already-delivered geofence reminder for this same place is
            // not stacked again. A late unresolved check is replaced after
            // the grace period.
            return age < samePlacePendingSuppression
        case .wifiDisconnected, .chargerUnplugged:
            switch trigger {
            case .geofence:
                return age < earlySignalCarryover
            case .wifiDisconnected, .chargerUnplugged:
                return age < samePlacePendingSuppression
            case .manual:
                return false
            }
        }
    }

    private func archivePendingAsReplaced(_ active: ActiveCheck, at date: Date) {
        var replaced = active
        replaced.finishedAt = date
        replaced.finishReason = .replaced
        // Never count an undelivered, unseen automatic check as a missed item.
        if wasObservedByUser(active) {
            _ = persistRecord(for: replaced)
        }
        notifications.removeNotification(sessionID: replaced.id)
    }

    private func triggerAutomaticDeparture(trigger: CheckTrigger, place: TriggerPlace?, date: Date) {
        if let active = activeSession {
            if shouldSuppress(active, trigger: trigger, place: place, date: date) {
                return
            }
            if !active.isFinished {
                // Manual or an earlier false-positive early cue must not
                // consume the real departure. Archive only if it was seen.
                activeSession = nil
                stateStore.saveActive(nil)
                archivePendingAsReplaced(active, at: date)
            }
        }

        let orderedItems = itemsOrderedForReminder()
        guard !orderedItems.isEmpty else {
            updateStatus(
                "检测到离开\(place?.name ?? "触发点")，但清单为空，未发送提醒。先添加要带的物品。",
                date: date
            )
            return
        }

        if let old = activeSession {
            notifications.removeNotification(sessionID: old.id)
        }

        let snapshots = orderedItems.map { item in
            CheckItemSnapshot(
                id: item.id,
                name: item.name,
                symbolName: item.symbolName,
                categoryRawValue: item.categoryRawValue
            )
        }
        let session = ActiveCheck(
            id: UUID(),
            placeID: place?.id,
            placeName: place?.name,
            trigger: trigger,
            startedAt: date,
            items: snapshots,
            checkedIDs: [],
            finishedAt: nil,
            finishReason: nil
        )

        activeSession = session
        stateStore.saveActive(session)

        let soundEnabled = UserDefaults.standard.bool(forKey: PreferenceKeys.notificationSoundEnabled)
        // Strong alert: only for a background/locked trigger without
        // headphones. The app asks iOS for two extra notifications; in the
        // foreground the check page opens and an in-app haptic burst is used
        // instead. Headphones keep the reminder to a single alert.
        let strongAlert = UserDefaults.standard.bool(forKey: PreferenceKeys.strongAlertEnabled)
            && !AudioRoute.hasHeadphonesConnected
            && UIApplication.shared.applicationState != .active
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard self.activeSession?.id == session.id else { return }

            let result = await self.notifications.deliverDeparture(
                session: session,
                soundEnabled: soundEnabled,
                strongAlert: strongAlert,
                isStillCurrent: { [weak self] in
                    guard let self else { return false }
                    return self.activeSession?.id == session.id
                        && self.activeSession?.isFinished == false
                }
            )

            guard self.activeSession?.id == session.id else {
                self.notifications.removeNotification(sessionID: session.id)
                return
            }

            switch result {
            case .cancelled:
                self.notifications.removeNotification(sessionID: session.id)
                return

            case .scheduled:
                if var current = self.activeSession, current.id == session.id {
                    current.notificationDelivered = true
                    self.activeSession = current
                    self.stateStore.saveActive(current)
                }
                let message: String
                switch trigger {
                case .geofence:
                    let placeName = place?.name ?? "触发点"
                    if UserDefaults.standard.bool(forKey: PreferenceKeys.chargerSignalEnabled) {
                        message = "已离开\(placeName)、断开 Wi‑Fi 并拔掉充电器，已发送出门核对提醒。"
                    } else {
                        message = "已离开\(placeName)并断开 Wi‑Fi，已发送出门核对提醒。"
                    }
                case .wifiDisconnected:
                    message = "已断开 Wi‑Fi，已发送出门核对提醒。"
                case .chargerUnplugged:
                    message = "已拔掉充电器，已发送出门核对提醒。"
                case .manual:
                    message = "已发送核对提醒。"
                }
                self.updateStatus(message, date: Date())
                // When the app is active, bring the checklist up directly
                // instead of making the user tap the notification. iOS does
                // not allow an app to seize the foreground from the
                // background or lock screen; there the notification is the
                // entry point and tapping it opens this same page.
                if UIApplication.shared.applicationState == .active,
                   self.activeSession?.id == session.id,
                   self.activeSession?.isFinished == false {
                    self.isCheckPresented = true
                    // The check page is already open; do not keep firing
                    // follow-up alerts over it.
                    self.notifications.cancelFollowUps(sessionID: session.id)
                }

            case .notAuthorized:
                self.updateStatus(
                    "已离开\(place?.name ?? "触发点")并断开 Wi‑Fi，但通知权限未开启，无法发送系统提醒。可在设置中允许通知，或使用“我要出门了”。",
                    date: Date()
                )
                if UIApplication.shared.applicationState == .active {
                    self.isCheckPresented = true
                }

            case .failed(let reason):
                self.updateStatus("提醒发送失败：\(reason)", date: Date())
                if UIApplication.shared.applicationState == .active {
                    self.isCheckPresented = true
                }
            }
        }
    }

    // MARK: - Manual check (always available)

    func startManualCheck() {
        let now = Date()

        if let active = activeSession, !active.isFinished {
            if now.timeIntervalSince(active.startedAt) < manualStaleInterval {
                isCheckPresented = true
                return
            }
            activeSession = nil
            stateStore.saveActive(nil)
            archivePendingAsReplaced(active, at: now)
        }

        let orderedItems = itemsOrderedForReminder()
        guard !orderedItems.isEmpty else {
            updateStatus("清单还是空的，先添加至少一件要带的物品。", date: now)
            return
        }

        if let old = activeSession {
            notifications.removeNotification(sessionID: old.id)
        }

        let snapshots = orderedItems.map { item in
            CheckItemSnapshot(
                id: item.id,
                name: item.name,
                symbolName: item.symbolName,
                categoryRawValue: item.categoryRawValue
            )
        }
        let session = ActiveCheck(
            id: UUID(),
            placeID: nil,
            placeName: nil,
            trigger: .manual,
            startedAt: now,
            items: snapshots,
            checkedIDs: [],
            finishedAt: nil,
            finishReason: nil
        )
        activeSession = session
        stateStore.saveActive(session)
        isCheckPresented = true
        updateStatus("已开始手动核对，共 \(snapshots.count) 件。", date: now)
    }

    func presentActiveCheck() {
        guard let active = activeSession, !active.isFinished else { return }
        isCheckPresented = true
    }

    // MARK: - Notification actions

    func handleNotificationResponse(actionIdentifier: String, sessionID: UUID?) {
        guard let sessionID,
              let active = activeSession,
              active.id == sessionID
        else { return }

        switch actionIdentifier {
        case NotificationService.markAllActionIdentifier:
            markAllPacked(sessionID: sessionID)
        case UNNotificationDismissActionIdentifier:
            return
        case NotificationService.openCheckActionIdentifier:
            openCheckFromNotification(active)
        default:
            openCheckFromNotification(active)
        }
    }

    private func openCheckFromNotification(_ active: ActiveCheck) {
        notifications.cancelFollowUps(sessionID: active.id)
        if active.isFinished {
            if active.finishReason == .timedOut || active.finishReason == .dismissed {
                // The 15-second timer closed the page but left the
                // notification so it can still be used to finish checking.
                var reopened = active
                reopened.finishedAt = nil
                reopened.finishReason = nil
                reopened.lastInteractionAt = Date()
                activeSession = reopened
                stateStore.saveActive(reopened)
                isCheckPresented = true
            } else {
                notifications.removeNotification(sessionID: active.id)
            }
        } else {
            var inProgress = active
            inProgress.lastInteractionAt = Date()
            activeSession = inProgress
            stateStore.saveActive(inProgress)
            isCheckPresented = true
        }
    }

    func handleForegroundNotification(isDepartureNotice: Bool) {
        // Only the departure reminder uses the strong foreground burst.
        // A welcome-back notice stays a single gentle arrival haptic.
        if isDepartureNotice {
            let strong = UserDefaults.standard.bool(forKey: PreferenceKeys.strongAlertEnabled)
                && !AudioRoute.hasHeadphonesConnected
            HapticService.alert(strong: strong)
        } else {
            HapticService.arrival()
        }
    }

    /// Called after a backup replaces the local checklist, places, history and
    /// preferences. Any live check/waiting exit belongs to the old data and
    /// must be discarded; regions are re-synchronised from the restored places.
    func handleBackupRestore(itemCount: Int, placeCount: Int, recordCount: Int) {
        if let active = activeSession {
            notifications.removeNotification(sessionID: active.id)
        }
        notifications.removeWelcomeNotification()
        clearPendingExit()
        activeSession = nil
        stateStore.saveActive(nil)
        isCheckPresented = false
        lastExitAt = nil
        refreshRegions()
        updateStatus(
            "已从备份恢复 \(itemCount) 件物品、\(placeCount) 个地点、\(recordCount) 条历史。",
            date: Date()
        )
    }

    /// In-app "全部带上" on the check page. It reuses the same completion
    /// path as the notification action but records a separate finish reason.
    func markAllPackedFromCheckPage(sessionID: UUID) {
        markAllPacked(sessionID: sessionID, inApp: true)
    }

    private func markAllPacked(sessionID: UUID, inApp: Bool = false) {
        guard var session = activeSession, session.id == sessionID else { return }
        if session.isFinished {
            switch session.finishReason ?? .dismissed {
            case .allChecked, .markedAllFromNotification, .markedAllInApp:
                // A late duplicate action must not rewrite an explicit
                // all-checked finish into another confirmation type.
                notifications.removeNotification(sessionID: session.id)
                return
            case .timedOut, .dismissed, .replaced:
                // A timed-out/dismissed check can still be confirmed from its
                // notification action; fall through and persist the update.
                break
            }
        }
        session.checkedIDs = Set(session.items.map(\.id))
        session.finishedAt = Date()
        session.finishReason = inApp ? .markedAllInApp : .markedAllFromNotification

        activeSession = session
        stateStore.saveActive(session)
        notifications.removeNotification(sessionID: session.id)
        if persistRecord(for: session) {
            let message = inApp
                ? "已在核对页选择“全部带上”：\(session.items.count) 件全部确认带上。"
                : "已回复“都带了”：\(session.items.count) 件全部确认带上。"
            updateStatus(message, date: Date())
        }
    }

    // MARK: - Check page interactions

    func toggleItem(_ itemID: UUID) {
        guard var session = activeSession,
              !session.isFinished,
              session.items.contains(where: { $0.id == itemID })
        else { return }

        if session.checkedIDs.contains(itemID) {
            session.checkedIDs.remove(itemID)
        } else {
            session.checkedIDs.insert(itemID)
        }

        if session.missedItems.isEmpty {
            session.finishedAt = Date()
            session.finishReason = .allChecked
        }
        session.lastInteractionAt = Date()

        activeSession = session
        stateStore.saveActive(session)

        if session.isFinished {
            notifications.removeNotification(sessionID: session.id)
            if persistRecord(for: session) {
                updateStatus("核对完成：\(session.items.count) 件都勾选了。", date: Date())
            }
        }
    }

    /// Called whenever the check page appears or its 15-second timer restarts.
    /// Keeping this timestamp in the persisted session lets the timeout be
    /// reconciled after suspension or relaunch instead of freezing with the view.
    func markCheckInteraction(sessionID: UUID) {
        guard var session = activeSession,
              session.id == sessionID,
              !session.isFinished
        else { return }
        session.lastInteractionAt = Date()
        activeSession = session
        stateStore.saveActive(session)
    }

    private func reconcileExpiredCheckIfNeeded() {
        guard let session = activeSession,
              !session.isFinished,
              let lastInteraction = session.lastInteractionAt,
              Date().timeIntervalSince(lastInteraction) >= 15
        else { return }
        closeUnfinishedSession(reason: .timedOut)
    }

    func handleInactivity(sessionID: UUID) {
        guard let session = activeSession, session.id == sessionID else {
            isCheckPresented = false
            return
        }
        if session.isFinished {
            // All items are checked. The short success message has been shown.
            isCheckPresented = false
            return
        }
        closeUnfinishedSession(reason: .timedOut)
    }

    func closeCheckByUser() {
        guard let session = activeSession else {
            isCheckPresented = false
            return
        }
        if session.isFinished {
            isCheckPresented = false
            return
        }
        closeUnfinishedSession(reason: .dismissed)
    }

    private func closeUnfinishedSession(reason: CheckFinishReason) {
        guard var session = activeSession, !session.isFinished else {
            isCheckPresented = false
            return
        }
        session.finishedAt = Date()
        session.finishReason = reason

        activeSession = session
        stateStore.saveActive(session)
        // Keep the delivered notification on timeout/dismiss. The user may
        // still answer "都带了" or tap it to reopen; re-entry/new checks remove it.
        notifications.cancelFollowUps(sessionID: session.id)
        isCheckPresented = false

        if persistRecord(for: session) {
            let message: String
            switch reason {
            case .timedOut:
                message = "核对页 15 秒无操作已自动收起；未勾选的物品已记入本地统计。"
            case .dismissed:
                message = "已主动收起核对；未勾选的物品已记入本地统计。"
            default:
                message = "核对已收起。"
            }
            updateStatus(message, date: Date())
        }
    }

    func forceDismissCheckWithoutRecording() {
        // Used only if SwiftUI clears the full-screen cover itself.
        if let active = activeSession {
            notifications.cancelFollowUps(sessionID: active.id)
        }
        isCheckPresented = false
    }

    // MARK: - SwiftData helpers

    private func fetchPlaces() -> [TriggerPlace] {
        do {
            return try persistence.container.mainContext.fetch(
                FetchDescriptor<TriggerPlace>(
                    sortBy: [SortDescriptor(\TriggerPlace.sortOrder)]
                )
            )
        } catch {
            return []
        }
    }

    private func fetchPlace(id: UUID) -> TriggerPlace? {
        fetchPlaces().first { $0.id == id }
    }

    private func itemsOrderedForReminder() -> [ChecklistItem] {
        let context = persistence.container.mainContext
        do {
            let items = try context.fetch(
                FetchDescriptor<ChecklistItem>(
                    sortBy: [SortDescriptor(\ChecklistItem.sortOrder)]
                )
            )
            let records = try context.fetch(FetchDescriptor<CheckRecord>())
            let missed = StatsCalculator.missedCounts(from: records)

            // P1 reinforcement: frequently missed items move to the front of
            // the notification and the check page. Ties keep the user's order.
            return items.sorted { lhs, rhs in
                let lhsCount = missed[lhs.name] ?? 0
                let rhsCount = missed[rhs.name] ?? 0
                if lhsCount != rhsCount { return lhsCount > rhsCount }
                if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                return lhs.createdAt < rhs.createdAt
            }
        } catch {
            return []
        }
    }

    /// Returns true only after SwiftData successfully commits. Callers must
    /// not show a success message when this returns false.
    @discardableResult
    private func persistRecord(for session: ActiveCheck) -> Bool {
        let context = persistence.container.mainContext
        let targetID = session.id
        do {
            var descriptor = FetchDescriptor<CheckRecord>(
                predicate: #Predicate<CheckRecord> { record in
                    record.id == targetID
                }
            )
            descriptor.fetchLimit = 1

            let existing = try context.fetch(descriptor).first
            let record: CheckRecord
            if let existing {
                record = existing
            } else {
                record = CheckRecord(
                    id: session.id,
                    startedAt: session.startedAt,
                    finishedAt: session.finishedAt ?? Date(),
                    trigger: session.trigger,
                    placeName: session.placeName,
                    totalCount: session.items.count,
                    checkedCount: session.checkedCount,
                    missedItemNames: session.missedItems.map(\.name),
                    finishReason: session.finishReason ?? .dismissed
                )
                context.insert(record)
            }

            record.startedAt = session.startedAt
            record.finishedAt = session.finishedAt ?? Date()
            record.triggerRawValue = session.trigger.rawValue
            record.placeName = session.placeName
            record.totalCount = session.items.count
            record.checkedCount = session.checkedCount
            record.missedItemNames = session.missedItems.map(\.name)
            record.finishReasonRawValue = (session.finishReason ?? .dismissed).rawValue
            try context.save()
            return true
        } catch {
            context.rollback()
            updateStatus("核对结果未能写入本地记录：\(error.localizedDescription)", date: Date())
            return false
        }
    }

    private func updateStatus(_ message: String, date: Date) {
        statusRevision += 1
        lastEventMessage = message
        lastEventDate = date
        stateStore.saveLastEvent(message: message, date: date)
    }
}
