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
        reconcileExpiredCheckIfNeeded()
        refreshRegions()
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
        let now = Date()

        guard let active = activeSession else {
            updateStatus("已回到\(place.name)。清单状态为未核对，为下次出门准备好了。", date: now)
            return
        }

        notifications.removeNotification(sessionID: active.id)
        activeSession = nil
        stateStore.saveActive(nil)
        if isCheckPresented {
            isCheckPresented = false
        }
        updateStatus("已回到\(place.name)，清单状态已重置为“未核对”。", date: now)
    }

    /// Called when `requestState(for:)` reports "inside". This is a state
    /// query, not necessarily a real entry, so it must never wipe a check
    /// created in this process (including a manual one being filled in).
    /// It only reconciles a session left over from a previous process:
    /// same-place automatic checks, or a previous-process manual check at home.
    func handleRegionStateDeterminedInside(placeID: UUID) {
        guard let place = fetchPlace(id: placeID), place.isEnabled else { return }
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

        guard ReminderWindow.allows(date: now) else {
            updateStatus(
                "检测到离开\(place.name)，但当前不在提醒时段，本次未发送提醒。",
                date: now
            )
            return
        }

        triggerAutomaticDeparture(trigger: .geofence, place: place, date: now)
    }

    // MARK: - Optional early signals

    private func handleAuxiliarySignal(_ signal: AuxiliarySignal, at date: Date) {
        let defaults = UserDefaults.standard
        let enabled: Bool
        let trigger: CheckTrigger
        switch signal {
        case .wifiDisconnected:
            enabled = defaults.bool(forKey: PreferenceKeys.wifiSignalEnabled)
            trigger = .wifiDisconnected
        case .chargerUnplugged:
            enabled = defaults.bool(forKey: PreferenceKeys.chargerSignalEnabled)
            trigger = .chargerUnplugged
        }
        guard enabled else { return }
        guard ReminderWindow.allows(date: date) else { return }
        guard let place = knownInsidePlace() else { return }
        triggerAutomaticDeparture(trigger: trigger, place: place, date: date)
    }

    private func knownInsidePlace() -> TriggerPlace? {
        fetchPlaces().first { place in
            guard place.isEnabled else { return false }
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
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard self.activeSession?.id == session.id else { return }

            let result = await self.notifications.deliverDeparture(
                session: session,
                soundEnabled: soundEnabled,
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
                    message = "检测到离开\(place?.name ?? "触发点")，已发送出门核对提醒。"
                case .wifiDisconnected:
                    message = "检测到 Wi‑Fi 断开，已发送提前核对提醒。"
                case .chargerUnplugged:
                    message = "检测到拔掉充电器，已发送提前核对提醒。"
                case .manual:
                    message = "已发送核对提醒。"
                }
                self.updateStatus(message, date: Date())

            case .notAuthorized:
                self.updateStatus(
                    "检测到离开\(place?.name ?? "触发点")，但通知权限未开启，无法发送系统提醒。可在设置中允许通知，或使用“我要出门了”。",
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
        default:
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
    }

    func handleForegroundNotification() {
        HapticService.arrival()
    }

    private func markAllPacked(sessionID: UUID) {
        guard var session = activeSession, session.id == sessionID else { return }
        if session.finishReason == .allChecked {
            // A late duplicate action must not rewrite an explicit all-checked
            // finish into a notification confirmation.
            notifications.removeNotification(sessionID: session.id)
            return
        }
        session.checkedIDs = Set(session.items.map(\.id))
        session.finishedAt = Date()
        session.finishReason = .markedAllFromNotification

        activeSession = session
        stateStore.saveActive(session)
        notifications.removeNotification(sessionID: session.id)
        if persistRecord(for: session) {
            updateStatus(
                "已回复“都带了”：\(session.items.count) 件全部确认带上。",
                date: Date()
            )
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
        lastEventMessage = message
        lastEventDate = date
        stateStore.saveLastEvent(message: message, date: date)
    }
}
