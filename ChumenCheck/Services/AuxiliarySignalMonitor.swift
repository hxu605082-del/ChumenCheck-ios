import Foundation
import Network
import UIKit
import Combine

enum AuxiliarySignal {
    case wifiDisconnected
    case wifiReconnected
    case chargerUnplugged
}

/// Current network/power state plus transition events. Wi‑Fi disconnection is
/// now a required half of the automatic departure rule; the charger is an
/// optional third condition. Neither callback is guaranteed after the app is
/// suspended or terminated, so a missed Wi‑Fi transition is a real limit.
///
/// - NWPathMonitor sees the Wi-Fi interface disappear or stop being used.
///   iOS does not expose the SSID without a restricted entitlement, so this
///   is a link-level signal, not proof of a particular dorm network.
/// - UIDevice battery monitoring reports charging -> unplugged.
@MainActor
final class AuxiliarySignalMonitor: NSObject, ObservableObject {
    static let shared = AuxiliarySignalMonitor()

    @Published private(set) var isOnWiFi = false
    @Published private(set) var hasWiFiBaseline = false
    @Published private(set) var batteryState: UIDevice.BatteryState = .unknown

    /// Invoked on the main actor.
    var onSignal: (@MainActor (AuxiliarySignal, Date) -> Void)?

    private let pathMonitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "chumen.auxiliary-network")
    private var started = false
    private var lastWiFiState: Bool?
    private var lastPluggedIn: Bool?
    private var batteryObserver: NSObjectProtocol?

    private override init() {
        super.init()
    }

    func start() {
        guard !started else { return }
        started = true

        UIDevice.current.isBatteryMonitoringEnabled = true
        batteryObserver = NotificationCenter.default.addObserver(
            forName: UIDevice.batteryStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.processBattery(UIDevice.current.batteryState)
            }
        }

        let initialBattery = UIDevice.current.batteryState
        batteryState = initialBattery
        lastPluggedIn = Self.pluggedIn(initialBattery)

        pathMonitor.pathUpdateHandler = { [weak self] path in
            let onWiFi = path.status == .satisfied && path.usesInterfaceType(.wifi)
            Task { @MainActor [weak self] in
                self?.processWiFi(onWiFi: onWiFi, at: Date())
            }
        }
        pathMonitor.start(queue: queue)
    }

    private func processWiFi(onWiFi: Bool, at date: Date) {
        let previous = lastWiFiState
        lastWiFiState = onWiFi
        isOnWiFi = onWiFi
        hasWiFiBaseline = true

        if previous == true, !onWiFi {
            onSignal?(.wifiDisconnected, date)
        } else if previous == false, onWiFi {
            onSignal?(.wifiReconnected, date)
        } else if previous == nil, !onWiFi {
            // First baseline arrives after the app was woken by a geofence
            // exit while Wi‑Fi was already off. Treat it as a current
            // "disconnected" observation so a pending exit can complete.
            onSignal?(.wifiDisconnected, date)
        }
    }

    private func processBattery(_ state: UIDevice.BatteryState) {
        batteryState = state
        let plugged = Self.pluggedIn(state)
        let previous = lastPluggedIn
        lastPluggedIn = plugged

        if previous == true, plugged == false {
            onSignal?(.chargerUnplugged, Date())
        } else if previous == nil, plugged == false {
            // Unknown -> unplugged can happen on devices that report the
            // battery state a moment after launch. Let a pending exit
            // re-evaluate; the handler ignores this without a pending exit.
            onSignal?(.chargerUnplugged, Date())
        }
    }

    private static func pluggedIn(_ state: UIDevice.BatteryState) -> Bool? {
        switch state {
        case .charging, .full: return true
        case .unplugged: return false
        case .unknown: return nil
        @unknown default: return nil
        }
    }

    // MARK: - Honest status copy for Settings

    var wifiStatusText: String {
        guard hasWiFiBaseline else { return "正在读取网络接口状态…" }
        if isOnWiFi {
            return "当前 Wi‑Fi 已连接；断开是自动提醒的必要条件。"
        }
        return "当前未通过 Wi‑Fi 连接；已满足“断开 Wi‑Fi”这一条件。"
    }

    var chargerStatusText: String {
        switch batteryState {
        case .charging:
            return "当前正在充电；开启“还需拔掉充电器”后，需拔掉才提醒。"
        case .full:
            return "当前已插电且电量已满；开启“还需拔掉充电器”后，需拔掉才提醒。"
        case .unplugged:
            return "当前未插电；若开启“还需拔掉充电器”，这一条件已满足。"
        case .unknown:
            return "当前设备无法读取充电状态（模拟器或部分设备常见）。"
        @unknown default:
            return "当前无法读取充电状态。"
        }
    }

    /// One compact baseline line for Settings; the charger part is only
    /// appended when the optional third condition is enabled, so the line
    /// never implies charging is required by default.
    var baselineSummary: String {
        baselineSummary(includingCharger: true)
    }

    func baselineSummary(includingCharger: Bool) -> String {
        let wifi: String
        if !hasWiFiBaseline {
            wifi = "Wi‑Fi 读取中"
        } else {
            wifi = isOnWiFi ? "Wi‑Fi 已连接" : "Wi‑Fi 未连接"
        }
        let power: String
        switch batteryState {
        case .charging: power = "正在充电"
        case .full: power = "已充满"
        case .unplugged: power = "未插电"
        case .unknown: power = "充电状态未知"
        @unknown default: power = "充电状态未知"
        }
        if includingCharger {
            return "当前：\(wifi) · \(power)"
        }
        return "当前：\(wifi)"
    }
}
