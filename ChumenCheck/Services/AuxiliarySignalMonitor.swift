import Foundation
import Network
import UIKit
import Combine

enum AuxiliarySignal {
    case wifiDisconnected
    case chargerUnplugged
}

/// Optional early cues. These are deliberately NOT responsible for the
/// background guarantee:
/// - NWPathMonitor sees the Wi-Fi interface disappear or stop being used.
///   iOS does not expose the SSID without a restricted entitlement, so this
///   is a link-level signal, not proof of a particular dorm network.
/// - UIDevice battery monitoring reports charging -> unplugged.
///
/// Neither callback is guaranteed after the app is suspended or terminated.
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
        }
    }

    private func processBattery(_ state: UIDevice.BatteryState) {
        batteryState = state
        let plugged = Self.pluggedIn(state)
        let previous = lastPluggedIn
        lastPluggedIn = plugged

        if previous == true, plugged == false {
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
            return "当前 Wi‑Fi 已连接，作为断开检测的基准。"
        }
        return "当前未通过 Wi‑Fi 连接；连上后会以该连接为基准。"
    }

    var chargerStatusText: String {
        switch batteryState {
        case .charging:
            return "当前正在充电；拔掉后会发出辅助信号。"
        case .full:
            return "当前已插电且电量已满；拔掉后会发出辅助信号。"
        case .unplugged:
            return "当前未插电；先插上充电器再拔下才会触发。"
        case .unknown:
            return "当前设备无法读取充电状态（模拟器或部分设备常见）。"
        @unknown default:
            return "当前无法读取充电状态。"
        }
    }
}
