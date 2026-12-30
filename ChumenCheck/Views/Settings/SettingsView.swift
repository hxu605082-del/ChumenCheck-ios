import SwiftUI
import UserNotifications
import CoreLocation

@MainActor
struct SettingsView: View {
    @EnvironmentObject private var coordinator: DepartureCoordinator
    @StateObject private var notifications = NotificationService.shared
    @StateObject private var regions = RegionMonitoringManager.shared
    @StateObject private var auxiliary = AuxiliarySignalMonitor.shared

    @AppStorage(PreferenceKeys.notificationSoundEnabled) private var soundEnabled = false
    @AppStorage(PreferenceKeys.hapticStrength) private var hapticStrength = HapticStrength.medium.rawValue
    @AppStorage(PreferenceKeys.reminderWindowEnabled) private var windowEnabled = false
    @AppStorage(PreferenceKeys.reminderWindowStart) private var windowStart = 7 * 60
    @AppStorage(PreferenceKeys.reminderWindowEnd) private var windowEnd = 22 * 60
    @AppStorage(PreferenceKeys.wifiSignalEnabled) private var wifiSignalEnabled = false
    @AppStorage(PreferenceKeys.chargerSignalEnabled) private var chargerSignalEnabled = false

    @State private var showingOnboarding = false

    var body: some View {
        NavigationStack {
            Form {
                permissionSection
                reminderStyleSection
                windowSection
                auxiliarySection
                privacySection
            }
            .scrollContentBackground(.hidden)
            .background(Theme.pageBackground.ignoresSafeArea())
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.large)
            .fullScreenCover(isPresented: $showingOnboarding) {
                OnboardingView(isReview: true)
                    .environmentObject(coordinator)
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

    private func statusColor(_ allowed: Bool, _ denied: Bool) -> Color {
        if allowed { return Theme.accent }
        if denied { return Theme.warningDot }
        return Theme.inkSecondary
    }

    private var permissionSection: some View {
        Section {
            HStack(spacing: 12) {
                Label("通知", systemImage: "bell")
                Spacer()
                Text(notificationStatusTitle)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(
                        statusColor(
                            notifications.authorizationStatus == .authorized,
                            notifications.authorizationStatus == .denied
                        )
                    )
            }

            switch notifications.authorizationStatus {
            case .notDetermined:
                Button {
                    Task { await coordinator.requestNotificationPermission() }
                } label: {
                    Label("允许通知", systemImage: "bell.fill")
                }
            case .denied:
                Button {
                    coordinator.openSystemSettings()
                } label: {
                    Label("去系统设置开启通知", systemImage: "gearshape")
                }
            default:
                EmptyView()
            }

            HStack(spacing: 12) {
                Label("定位与区域监测", systemImage: "location")
                Spacer()
                Text(locationStatusTitle)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(
                        statusColor(
                            regions.authorizationStatus == .authorizedAlways,
                            regions.authorizationStatus == .denied || regions.authorizationStatus == .restricted
                        )
                    )
            }

            switch regions.authorizationStatus {
            case .notDetermined:
                Button {
                    coordinator.requestLocationProtection()
                } label: {
                    Label("开启区域监测", systemImage: "location.fill")
                }
            case .authorizedWhenInUse:
                Button {
                    coordinator.requestLocationProtection()
                } label: {
                    Label("请求“始终允许”", systemImage: "location.fill")
                }
                Button("打开系统设置") {
                    coordinator.openSystemSettings()
                }
            case .denied, .restricted:
                Button("打开系统设置") {
                    coordinator.openSystemSettings()
                }
            default:
                EmptyView()
            }

            if let error = regions.monitoringError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(Theme.warningDot)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("自动提醒的权限")
        } footer: {
            Text("自动提醒需要通知与定位“始终允许”。拒绝后仍可用清单、地点和手动核对；用户主动上滑强退后，iOS 不会自动唤起。")
        }
    }

    // MARK: - Reminder style

    private var reminderStyleSection: some View {
        Section {
            Toggle("允许通知提示音", isOn: $soundEnabled)
                .tint(Theme.controlTint)

            Picker("触感强度", selection: $hapticStrength) {
                ForEach(HapticStrength.allCases) { strength in
                    Text(strength.title).tag(strength.rawValue)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: hapticStrength) { _, newValue in
                if newValue != HapticStrength.off.rawValue {
                    HapticService.tap()
                }
            }
        } header: {
            Text("提醒方式")
        } footer: {
            Text("默认不附声音。提示音、锁屏亮屏与振动受系统与专注模式影响；触感强度只作用于 App 内反馈。")
        }
    }

    // MARK: - Time window

    private var windowSummary: String {
        if windowStart == windowEnd {
            return "开始与结束相同，视为全天允许提醒。"
        }
        if windowStart < windowEnd {
            return "每天 \(ReminderWindow.format(minutes: windowStart))–\(ReminderWindow.format(minutes: windowEnd)) 之间允许提醒。"
        }
        return "跨午夜：从 \(ReminderWindow.format(minutes: windowStart)) 到次日 \(ReminderWindow.format(minutes: windowEnd)) 允许提醒。"
    }

    private var windowSection: some View {
        Section {
            Toggle("只在出门时段提醒", isOn: $windowEnabled)
                .tint(Theme.controlTint)

            if windowEnabled {
                TimeOfDayPicker(title: "开始", minutes: $windowStart)
                TimeOfDayPicker(title: "结束", minutes: $windowEnd)
                Text(windowSummary)
                    .font(.footnote)
                    .foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("时间窗口")
        } footer: {
            Text("窗口外自动离开不提醒、不计统计，仍会重置；手动核对不受限。")
        }
    }

    // MARK: - Optional auxiliary signals

    private var auxiliarySection: some View {
        Section {
            Toggle("断开 Wi‑Fi 时提醒", isOn: $wifiSignalEnabled)
                .tint(Theme.controlTint)
            Text("状态：\(auxiliary.wifiStatusText)")
                .font(.footnote)
                .foregroundStyle(Theme.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Toggle("拔掉充电器时提醒", isOn: $chargerSignalEnabled)
                .tint(Theme.controlTint)
            Text("状态：\(auxiliary.chargerStatusText)")
                .font(.footnote)
                .foregroundStyle(Theme.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text("辅助信号 · 可选")
        } footer: {
            Text("仅在 App 仍存活且系统确认你在触发点内时提前提示，挂起或强退后不保证。Wi‑Fi 只检测断开或切换，无法识别具体网络；重启路由器、切网或拔线都可能误报。")
        }
    }

    // MARK: - Local-only privacy

    private var privacySection: some View {
        Section {
            InfoNote(
                systemImage: "lock.shield",
                text: "清单、地点、历史与统计只保存在本机。无账号、无云同步、无第三方 SDK。"
            )

            Button {
                showingOnboarding = true
            } label: {
                Label("重新查看三步引导", systemImage: "book")
            }
        } header: {
            Text("本机数据")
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
