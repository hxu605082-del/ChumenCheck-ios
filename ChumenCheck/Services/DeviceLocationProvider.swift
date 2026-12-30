import Foundation
import CoreLocation
import Combine

/// One-shot location helper for the "use my current location" button in the
/// place editor. It never starts continuous updates.
final class DeviceLocationProvider: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var authorizationStatus: CLAuthorizationStatus = .notDetermined
    @Published private(set) var lastLocation: CLLocation?
    @Published private(set) var errorMessage: String?

    private let manager = CLLocationManager()
    private var wantsOneShot = false

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        authorizationStatus = manager.authorizationStatus
    }

    func requestCurrentLocation() {
        errorMessage = nil
        let status = manager.authorizationStatus
        authorizationStatus = status

        switch status {
        case .notDetermined:
            wantsOneShot = true
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            wantsOneShot = false
            manager.requestLocation()
        case .denied, .restricted:
            errorMessage = "定位权限不可用。请直接在地图上点选，或到系统设置中开启位置权限。"
        @unknown default:
            errorMessage = "当前无法读取定位权限。"
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        DispatchQueue.main.async { [weak self] in
            self?.authorizationStatus = status
        }

        guard wantsOneShot else { return }
        if status == .authorizedWhenInUse || status == .authorizedAlways {
            wantsOneShot = false
            manager.requestLocation()
        } else if status == .denied || status == .restricted {
            wantsOneShot = false
            DispatchQueue.main.async { [weak self] in
                self?.errorMessage = "未获得定位权限。请直接在地图上点选，或到系统设置中开启位置权限。"
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        DispatchQueue.main.async { [weak self] in
            self?.lastLocation = location
            self?.errorMessage = nil
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            self?.errorMessage = "暂时无法取得当前位置。请到开阔处重试，或直接在地图上选点。"
        }
    }
}
