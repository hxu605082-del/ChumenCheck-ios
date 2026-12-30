import Foundation
import CoreLocation
import Combine

/// Primary departure signal.
///
/// Uses the long-standing `CLLocationManager` region-monitoring API with
/// `CLCircularRegion`. With Always authorization iOS can deliver entry/exit
/// events and launch a suspended or terminated app in the background. There
/// is no persistent location-update stream and no background-location mode.
final class RegionMonitoringManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = RegionMonitoringManager()
    static let identifierPrefix = "chumen.place."

    @Published private(set) var authorizationStatus: CLAuthorizationStatus = .notDetermined
    @Published private(set) var monitoringError: String?
    /// Last state reported by the system for each managed region.
    @Published private(set) var regionStates: [String: CLRegionState] = [:]

    private let manager = CLLocationManager()
    private var wantsMonitoring = false
    private var automaticAlwaysUpgradeRequested = false
    private var pendingStartIdentifiers: Set<String> = []
    private var failedRegionIdentifiers: Set<String> = []

    private override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        authorizationStatus = manager.authorizationStatus
    }

    static func regionIdentifier(for placeID: UUID) -> String {
        identifierPrefix + placeID.uuidString
    }

    private static func placeID(from identifier: String) -> UUID? {
        guard identifier.hasPrefix(identifierPrefix) else { return nil }
        return UUID(uuidString: String(identifier.dropFirst(identifierPrefix.count)))
    }

    /// Called only from an explicit user action such as onboarding or the
    /// location settings card. Never called at app launch.
    ///
    /// iOS 13+ first shows "While Using". After that grant, the system may
    /// show a second prompt to upgrade to Always.
    func requestAuthorizationForRegions() {
        wantsMonitoring = true
        UserDefaults.standard.set(true, forKey: PreferenceKeys.automaticProtectionWanted)
        monitoringError = nil

        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse:
            automaticAlwaysUpgradeRequested = true
            manager.requestAlwaysAuthorization()
        case .authorizedAlways:
            Task { @MainActor in DepartureCoordinator.shared.refreshRegions() }
        case .denied, .restricted:
            break
        @unknown default:
            break
        }
    }

    /// Synchronizes the system's monitored regions with the enabled saved
    /// places. Unchanged circles are left alone so their state is preserved.
    func refreshRegions(_ places: [TriggerPlace]) {
        guard manager.authorizationStatus == .authorizedAlways else {
            stopAllManagedRegions()
            return
        }

        let desired = places.filter(\.isEnabled)
        let desiredByID = Dictionary(uniqueKeysWithValues: desired.map { ($0.id, $0) })
        let desiredIdentifiers = Set(desired.map { Self.regionIdentifier(for: $0.id) })

        regionStates = regionStates.filter { desiredIdentifiers.contains($0.key) }
        pendingStartIdentifiers.formIntersection(desiredIdentifiers)
        failedRegionIdentifiers.formIntersection(desiredIdentifiers)
        var keptIdentifiers = Set<String>()

        for region in Array(manager.monitoredRegions) where region.identifier.hasPrefix(Self.identifierPrefix) {
            guard let circular = region as? CLCircularRegion,
                  let placeID = Self.placeID(from: region.identifier),
                  let place = desiredByID[placeID],
                  abs(circular.center.latitude - place.latitude) < 0.0000001,
                  abs(circular.center.longitude - place.longitude) < 0.0000001,
                  abs(circular.radius - effectiveRadius(for: place)) < 0.5
            else {
                manager.stopMonitoring(for: region)
                regionStates.removeValue(forKey: region.identifier)
                pendingStartIdentifiers.remove(region.identifier)
                failedRegionIdentifiers.remove(region.identifier)
                continue
            }
            circular.notifyOnEntry = true
            circular.notifyOnExit = true
            keptIdentifiers.insert(region.identifier)
        }

        guard CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) else {
            monitoringError = "此设备当前不支持区域监测，请使用手动核对。"
            pendingStartIdentifiers.removeAll()
            return
        }

        for place in desired {
            let identifier = Self.regionIdentifier(for: place.id)
            if keptIdentifiers.contains(identifier) { continue }

            let radius = effectiveRadius(for: place)
            let region = CLCircularRegion(
                center: place.coordinate,
                radius: radius,
                identifier: identifier
            )
            region.notifyOnEntry = true
            region.notifyOnExit = true
            pendingStartIdentifiers.insert(identifier)
            failedRegionIdentifiers.remove(identifier)
            manager.startMonitoring(for: region)
        }

        // Regions survive app launches, but didStartMonitoringFor is not
        // called again for an already-monitored region. Ask for its state so
        // home-reset and optional aux signals have a fresh baseline.
        for region in manager.monitoredRegions where desiredIdentifiers.contains(region.identifier) {
            if !pendingStartIdentifiers.contains(region.identifier) {
                manager.requestState(for: region)
            }
        }

        if desired.isEmpty {
            pendingStartIdentifiers.removeAll()
            failedRegionIdentifiers.removeAll()
            monitoringError = nil
        }
    }

    private func effectiveRadius(for place: TriggerPlace) -> Double {
        let maximum = manager.maximumRegionMonitoringDistance
        let atLeastMinimum = max(place.radius, 50)
        return maximum > 0 ? min(atLeastMinimum, maximum) : atLeastMinimum
    }

    private func stopAllManagedRegions() {
        let insidePrefix = manager.monitoredRegions.filter { $0.identifier.hasPrefix(Self.identifierPrefix) }
        for region in insidePrefix {
            manager.stopMonitoring(for: region)
        }
        regionStates.removeAll()
        pendingStartIdentifiers.removeAll()
        failedRegionIdentifiers.removeAll()
        monitoringError = nil
    }

    /// Used by optional Wi-Fi / charger signals as a cheap sanity check:
    /// they only act when Core Location last reported at least one enabled
    /// region as "inside".
    func isKnownInsideAnyManagedRegion() -> Bool {
        let monitoredIdentifiers = Set(manager.monitoredRegions.map(\.identifier))
        return regionStates.contains { identifier, state in
            monitoredIdentifiers.contains(identifier) && state == .inside
        }
    }

    // MARK: - CLLocationManagerDelegate

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        let work = { [weak self] in
            guard let self else { return }
            self.authorizationStatus = status

            if status == .notDetermined {
                self.automaticAlwaysUpgradeRequested = false
            }
            if status == .authorizedWhenInUse, self.wantsMonitoring, !self.automaticAlwaysUpgradeRequested {
                self.automaticAlwaysUpgradeRequested = true
                manager.requestAlwaysAuthorization()
            }

            if status == .authorizedAlways {
                Task { @MainActor in DepartureCoordinator.shared.refreshRegions() }
            } else if status == .denied || status == .restricted || status == .authorizedWhenInUse {
                self.stopAllManagedRegions()
            }
        }

        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    func locationManager(_ manager: CLLocationManager, didStartMonitoringFor region: CLRegion) {
        guard region.identifier.hasPrefix(Self.identifierPrefix) else { return }
        pendingStartIdentifiers.remove(region.identifier)
        failedRegionIdentifiers.remove(region.identifier)
        if pendingStartIdentifiers.isEmpty, failedRegionIdentifiers.isEmpty {
            monitoringError = nil
        }
        manager.requestState(for: region)
    }

    func locationManager(_ manager: CLLocationManager, didDetermineState state: CLRegionState, for region: CLRegion) {
        guard let placeID = Self.placeID(from: region.identifier) else { return }
        updateCachedState(state, for: region.identifier)
        if state == .inside {
            Task { @MainActor in
                DepartureCoordinator.shared.handleRegionStateDeterminedInside(placeID: placeID)
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        guard let placeID = Self.placeID(from: region.identifier) else { return }
        updateCachedState(.inside, for: region.identifier)
        Task { @MainActor in
            DepartureCoordinator.shared.handleRegionEnter(placeID: placeID)
        }
    }

    func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        guard let placeID = Self.placeID(from: region.identifier) else { return }
        updateCachedState(.outside, for: region.identifier)
        Task { @MainActor in
            DepartureCoordinator.shared.handleRegionExit(placeID: placeID)
        }
    }

    private func updateCachedState(_ state: CLRegionState, for identifier: String) {
        let work = { [weak self] in
            guard let self else { return }
            self.regionStates[identifier] = state
        }

        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard let clError = error as? CLError else {
            report("位置服务出错：\(error.localizedDescription)")
            return
        }

        switch clError.code {
        case .locationUnknown, .regionMonitoringResponseDelayed:
            // A delayed response is not a terminal failure.
            break
        case .denied:
            report("定位权限不可用，请到系统设置中检查位置权限。")
        case .regionMonitoringDenied:
            report("系统拒绝了区域监测，请到定位设置中检查权限。")
        case .regionMonitoringFailure:
            report("区域监测暂不可用；可能达到系统上限、位置不可用或正在设置中。")
        default:
            report("区域监测出错：\(clError.localizedDescription)")
        }
    }

    /// Core Location reports per-region problems here (quota exceeded,
    /// invalid region, denied monitoring). Without this callback a failed
    /// start could leave the UI falsely saying "自动守护中".
    func locationManager(
        _ manager: CLLocationManager,
        monitoringDidFailFor region: CLRegion?,
        withError error: Error
    ) {
        if let region, region.identifier.hasPrefix(Self.identifierPrefix) {
            pendingStartIdentifiers.remove(region.identifier)
            failedRegionIdentifiers.insert(region.identifier)
            regionStates.removeValue(forKey: region.identifier)
        }

        if let clError = error as? CLError {
            switch clError.code {
            case .denied:
                report("无法开始区域监测：定位权限不可用。")
            case .regionMonitoringDenied:
                report("系统拒绝了该区域的监测，请检查定位权限。")
            case .regionMonitoringFailure:
                report("无法注册触发点：可能达到系统围栏上限、位置不可用或半径不受支持。其他已注册地点不受影响，也可使用手动核对。")
            case .regionMonitoringResponseDelayed:
                break
            default:
                report("触发点未能开始监测：\(clError.localizedDescription)")
            }
        } else {
            report("触发点未能开始监测：\(error.localizedDescription)")
        }
    }

    private func report(_ message: String) {
        if Thread.isMainThread {
            monitoringError = message
        } else {
            DispatchQueue.main.async { [weak self] in self?.monitoringError = message }
        }
    }
}
