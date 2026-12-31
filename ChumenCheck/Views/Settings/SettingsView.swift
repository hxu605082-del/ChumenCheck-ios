import SwiftUI
import UserNotifications
import CoreLocation

@MainActor
struct SettingsView: View {
    @EnvironmentObject private var coordinator: DepartureCoordinator
    @StateObject private var notifications = NotificationService.shared
    @StateObject private var regions = RegionMonitoringManager.shared
    @StateObject private var auxiliary = AuxiliarySignalMonitor.shared

    @AppStorage(PreferenceKeys.notificationSoundEnabled) private var soundEnabled = true
    @AppStorage(PreferenceKeys.welcomeBackEnabled) private var welcomeBackEnabled = true
    @AppStorage(PreferenceKeys.hapticStrength) private var hapticStrength = HapticStrength.medium.rawValue
    @AppStorage(PreferenceKeys.reminderWindowEnabled) private var windowEnabled = false
    @AppStorage(PreferenceKeys.reminderWindowStart) private var windowStart = 7 * 60
    @AppStorage(PreferenceKeys.reminderWindowEnd) private var windowEnd = 22 * 60
    @AppStorage(PreferenceKeys.chargerSignalEnabled) private var chargerSignalEnabled = false

    var body: some View {
        NavigationStack {
            Form {
                permissionSection
                reminderSection
                triggerSection
            }
            .scrollContentBackground(.hidden)
            .background(Theme.pageBackground.ignoresSafeArea())
            .listSectionSpacing(14)
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        SettingsGuideView()
                    } label: {
                        Image(systemName: "info.circle")
                    }
                    .accessibilityLabel("规则与系统限制")
                }
            }
            .task {
                await notifications.refreshAuthorizationStatus()
                coordinator.refreshRegions()
            }
        }
    }

    // MARK: - Permissions

    private var notificationStatusTitle: String {
        switch notifications.authorizationStatus {
        case .authorized: return "已允许"
        case .denied: return "已拒绝"
        case .notDetermined: return "尚未请求"
        case .provisional: return "临时允许"
        case .ephemeral: return "临时允许"
        @unknown default: return "状态未知"
        }
    }

    private var locationStatusTitle: String {
        switch regions.authorizationStatus {
        case .authorizedAlways: return "始终允许"
        case .authorizedWhenInUse: return "仅使用期间"
        case .denied: return "已拒绝"
        case .restricted: return "受系统限制"
        case .notDetermined: return "尚未请求"
        @unknown default: return "状态未知"
        }
    }

    private var notificationActionHint: String {
        notifications.authorizationStatus == .notDetermined ? "轻点请求通知权限" : "轻点前往系统设置"
    }

    private var locationActionHint: String {
        switch regions.authorizationStatus {
        case .notDetermined, .authorizedWhenInUse:
            return "轻点请求定位“始终允许”"
        case .authorizedAlways, .denied, .restricted:
            return "轻点前往系统设置"
        @unknown default:
            return "轻点前往系统设置"
        }
    }

    private func statusColor(_ allowed: Bool, _ denied: Bool) -> Color {
        if allowed { return Theme.accent }
        if denied { return Theme.warningDot }
        return Theme.inkSecondary
    }

    private func permissionRow(
        title: String,
        systemImage: String,
        status: String,
        color: Color
    ) -> some View {
        HStack(spacing: 12) {
            Label(title, systemImage: systemImage)
            Spacer(minLength: 8)
            Text(status)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(color)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.inkTertiary)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }

    private func handleNotificationTap() {
        if notifications.authorizationStatus == .notDetermined {
            Task { await coordinator.requestNotificationPermission() }
        } else {
            coordinator.openSystemSettings()
        }
    }

    private func handleLocationTap() {
        switch regions.authorizationStatus {
        case .notDetermined, .authorizedWhenInUse:
            coordinator.requestLocationProtection()
        case .authorizedAlways, .denied, .restricted:
            coordinator.openSystemSettings()
        @unknown default:
            coordinator.openSystemSettings()
        }
    }

    private var permissionSection: some View {
        Section {
            Button {
                handleNotificationTap()
            } label: {
                permissionRow(
                    title: "通知",
                    systemImage: "bell",
                    status: notificationStatusTitle,
                    color: statusColor(
                        notifications.authorizationStatus == .authorized,
                        notifications.authorizationStatus == .denied
                    )
                )
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("通知，\(notificationStatusTitle)")
            .accessibilityHint(notificationActionHint)

            Button {
                handleLocationTap()
            } label: {
                permissionRow(
                    title: "定位",
                    systemImage: "location",
                    status: locationStatusTitle,
                    color: statusColor(
                        regions.authorizationStatus == .authorizedAlways,
                        regions.authorizationStatus == .denied || regions.authorizationStatus == .restricted
                    )
                )
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("定位，\(locationStatusTitle)")
            .accessibilityHint(locationActionHint)

            // Only the "While Using" state needs a second way out: tapping the
            // row above asks for Always, this compact row opens system Settings.
            if regions.authorizationStatus == .authorizedWhenInUse {
                Button {
                    coordinator.openSystemSettings()
                } label: {
                    Label("打开系统设置", systemImage: "gearshape")
                }
            }

            if let error = regions.monitoringError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(Theme.warningDot)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("权限")
        }
    }

    // MARK: - Reminder style

    private var windowSummary: String {
        guard windowEnabled else { return "已关闭" }
        if windowStart == windowEnd { return "全天" }
        if windowStart > windowEnd {
            return "\(ReminderWindow.format(minutes: windowStart))–次日 \(ReminderWindow.format(minutes: windowEnd))"
        }
        return "\(ReminderWindow.format(minutes: windowStart))–\(ReminderWindow.format(minutes: windowEnd))"
    }

    private var reminderSection: some View {
        Section {
            Toggle(isOn: $soundEnabled) {
                Label("通知提示音", systemImage: "bell")
            }
            .tint(Theme.controlTint)

            Toggle(isOn: $welcomeBackEnabled) {
                Label("欢迎回来提示", systemImage: "house")
            }
            .tint(Theme.controlTint)

            Picker(selection: $hapticStrength) {
                ForEach(HapticStrength.allCases) { strength in
                    Text(strength.title).tag(strength.rawValue)
                }
            } label: {
                Label("触感强度", systemImage: "hand.tap")
            }
            .pickerStyle(.menu)
            .onChange(of: hapticStrength) { _, newValue in
                if newValue != HapticStrength.off.rawValue {
                    HapticService.tap()
                }
            }

            NavigationLink {
                ReminderWindowSettingsView()
            } label: {
                HStack(spacing: 12) {
                    Label("出门时段", systemImage: "clock")
                    Spacer(minLength: 8)
                    Text(windowSummary)
                        .font(.subheadline)
                        .foregroundStyle(Theme.inkSecondary)
                }
            }
        } header: {
            Text("提醒")
        }
    }

    // MARK: - Automatic trigger conditions

    private var wifiStatusShort: String {
        guard auxiliary.hasWiFiBaseline else { return "读取中" }
        return auxiliary.isOnWiFi ? "Wi‑Fi 已连接" : "Wi‑Fi 未连接"
    }

    private var chargerStatusShort: String {
        switch auxiliary.batteryState {
        case .charging: return "正在充电"
        case .full: return "已充满"
        case .unplugged: return "未插电"
        case .unknown: return "状态未知"
        @unknown default: return "状态未知"
        }
    }

    private var triggerSection: some View {
        Section {
            HStack(spacing: 12) {
                Label("离开 + 断 Wi‑Fi", systemImage: "checkmark.shield")
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                Spacer(minLength: 8)
                Text(wifiStatusShort)
                    .font(.footnote)
                    .foregroundStyle(Theme.inkSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }

            Toggle(isOn: $chargerSignalEnabled) {
                HStack(spacing: 12) {
                    Label("还需拔掉充电器", systemImage: "bolt.slash")
                    Spacer(minLength: 8)
                    if chargerSignalEnabled {
                        Text(chargerStatusShort)
                            .font(.footnote)
                            .foregroundStyle(Theme.inkSecondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }
            }
            .tint(Theme.controlTint)
        } header: {
            Text("触发条件")
        }
    }
}

// MARK: - Time window subpage

private struct ReminderWindowSettingsView: View {
    @AppStorage(PreferenceKeys.reminderWindowEnabled) private var windowEnabled = false
    @AppStorage(PreferenceKeys.reminderWindowStart) private var windowStart = 7 * 60
    @AppStorage(PreferenceKeys.reminderWindowEnd) private var windowEnd = 22 * 60

    private var windowNote: String {
        if windowStart == windowEnd {
            return "开始与结束相同，视为全天允许提醒。"
        }
        if windowStart > windowEnd {
            return "跨午夜：从 \(ReminderWindow.format(minutes: windowStart)) 到次日 \(ReminderWindow.format(minutes: windowEnd)) 允许提醒。"
        }
        return ""
    }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $windowEnabled) {
                    Label("只在出门时段提醒", systemImage: "clock")
                }
                .tint(Theme.controlTint)

                if windowEnabled {
                    TimeOfDayPicker(title: "开始", minutes: $windowStart)
                    TimeOfDayPicker(title: "结束", minutes: $windowEnd)
                    if !windowNote.isEmpty {
                        Text(windowNote)
                            .font(.footnote)
                            .foregroundStyle(Theme.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } footer: {
                Text("时段外自动离开不提醒、不计统计；手动核对不受限。离开后等待 Wi‑Fi 断开期间如果跨出时段，本次也不会提醒。")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.pageBackground.ignoresSafeArea())
        .navigationTitle("出门时段")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Rules and system limits

private struct SettingsGuideView: View {
    @EnvironmentObject private var coordinator: DepartureCoordinator
    @State private var showingOnboarding = false

    private struct GuideTopic: Identifiable {
        let icon: String
        let title: String
        let points: [String]
        var id: String { title }
    }

    private static let topics: [GuideTopic] = [
        GuideTopic(
            icon: "checkmark.shield",
            title: "自动提醒条件",
            points: [
                "必须同时满足：离开已启用的触发点 + Wi‑Fi 断开。只断 Wi‑Fi、人还在范围内，不提醒。",
                "离开时 Wi‑Fi 仍连接，会等待 2 分钟；期间断开 Wi‑Fi 可补提醒。App 被挂起或强退后，系统不保证还能收到 Wi‑Fi 断开事件，可能错过，建议先断 Wi‑Fi 再出门。",
                "Wi‑Fi 只按系统网络路径判断：不再通过 Wi‑Fi 联网即视为断开，不识别具体网络；蜂窝可以保持连接。"
            ]
        ),
        GuideTopic(
            icon: "bolt.slash",
            title: "拔掉充电器与出门时段",
            points: [
                "开启“还需拔掉充电器”后，还要同时处于未插电状态，三者缺一才不提醒；只拔充电器不会单独触发。设备无法读取充电状态时，这一条件不会满足。",
                "开启“只在出门时段提醒”后，时段外自动离开不提醒、不计统计；手动核对不受限。离开后等待 Wi‑Fi 断开期间如果跨出时段，本次也不会提醒。"
            ]
        ),
        GuideTopic(
            icon: "bell",
            title: "提示音、耳机与触感",
            points: [
                "提示音默认开启：离开用上行双音，欢迎回来用下行双音。",
                "声音从当前音频输出播放，连接耳机时从耳机响；静音开关、专注模式、系统音量与通知设置可能压制声音。",
                "触感强度只作用于 App 内；锁屏或后台通知的振动由系统决定。"
            ]
        ),
        GuideTopic(
            icon: "house",
            title: "欢迎回来",
            points: [
                "回到触发点，或满足条件的 Wi‑Fi 重连，会按地点名提示：家 → 欢迎回家、宿舍 → 欢迎回宿舍、公司 → 欢迎回公司，其他名称 → 欢迎回{地点名}。",
                "欢迎后清单重置为“未核对”。同一趟 120 秒内只提示一次；关闭“欢迎回来提示”后仍会重置清单，只是不发欢迎通知。"
            ]
        ),
        GuideTopic(
            icon: "timer",
            title: "Apple Watch 与后台",
            points: [
                "在 iPhone 的 Watch App → 通知 → 出门核对，打开“镜像我的 iPhone”。只有 iPhone 锁屏、手表戴在腕上且已解锁、未开专注或睡眠模式时，系统才会把通知镜像到手表；App 无法绕过这些开关。",
                "App 在后台或锁屏时不能自动抢前台，只能点通知进入核对页；用户主动上滑强退后，iOS 不会自动唤起。"
            ]
        ),
        GuideTopic(
            icon: "lock.shield",
            title: "权限与数据",
            points: [
                "自动提醒需要通知权限与定位“始终允许”。拒绝后仍可手动核对。",
                "清单、地点、历史与统计只保存在本机，无账号、无云同步、无第三方 SDK。"
            ]
        )
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("这里说明自动提醒如何判断，以及 iOS 会怎样影响提示音和手表通知。")
                    .font(.subheadline)
                    .foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
                    .padding(.bottom, 2)

                ForEach(Self.topics) { topic in
                    guideCard(topic)
                }

                Button {
                    showingOnboarding = true
                } label: {
                    HStack(spacing: 12) {
                        Label("重新查看三步引导", systemImage: "book")
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Theme.inkTertiary)
                            .accessibilityHidden(true)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                            .strokeBorder(Theme.hairline.opacity(0.35), lineWidth: 0.5)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("重新查看三步引导")
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 32)
            .frame(maxWidth: 600)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.pageBackground.ignoresSafeArea())
        .navigationTitle("规则与系统限制")
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $showingOnboarding) {
            OnboardingView(isReview: true)
                .environmentObject(coordinator)
        }
    }

    private func guideCard(_ topic: GuideTopic) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: topic.icon)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 22)
                    .accessibilityHidden(true)
                Text(topic.title)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(Theme.ink)
            }

            VStack(alignment: .leading, spacing: 7) {
                ForEach(topic.points, id: \.self) { point in
                    HStack(alignment: .top, spacing: 8) {
                        Circle()
                            .fill(Theme.inkTertiary)
                            .frame(width: 3, height: 3)
                            .padding(.top, 7)
                            .accessibilityHidden(true)
                        Text(point)
                            .font(.subheadline)
                            .foregroundStyle(Theme.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .strokeBorder(Theme.hairline.opacity(0.35), lineWidth: 0.5)
        }
    }
}

private struct TimeOfDayPicker: View {
    let title: String
    @Binding var minutes: Int

    private var dateBinding: Binding<Date> {
        Binding(
            get: {
                let hour = min(max(minutes / 60, 0), 23)
                let minute = min(max(minutes % 60, 0), 59)
                return Calendar.current.date(
                    bySettingHour: hour,
                    minute: minute,
                    second: 0,
                    of: Date()
                ) ?? Date()
            },
            set: { newDate in
                let components = Calendar.current.dateComponents([.hour, .minute], from: newDate)
                minutes = (components.hour ?? 0) * 60 + (components.minute ?? 0)
            }
        )
    }

    var body: some View {
        DatePicker(
            title,
            selection: dateBinding,
            displayedComponents: .hourAndMinute
        )
    }
}
