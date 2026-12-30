import Foundation

/// Small local store for the single live check and the latest status line.
/// Checklist items, places and history are stored with SwiftData instead.
final class CheckStateStore {
    static let shared = CheckStateStore()

    private let defaults = UserDefaults.standard
    private let activeCheckKey = "chumen.state.activeCheck.v1"

    private init() {}

    func loadActive() -> ActiveCheck? {
        guard let data = defaults.data(forKey: activeCheckKey) else { return nil }
        do {
            return try JSONDecoder().decode(ActiveCheck.self, from: data)
        } catch {
            // A corrupt cache must not block launching or receiving new checks.
            defaults.removeObject(forKey: activeCheckKey)
            return nil
        }
    }

    func saveActive(_ active: ActiveCheck?) {
        guard let active else {
            defaults.removeObject(forKey: activeCheckKey)
            return
        }
        do {
            let data = try JSONEncoder().encode(active)
            defaults.set(data, forKey: activeCheckKey)
        } catch {
            // Encoding a plain value tree should not fail; keep old data if it does.
            assertionFailure("Unable to encode the local check state: \(error)")
        }
    }

    func loadLastEventMessage() -> String? {
        defaults.string(forKey: PreferenceKeys.lastEventMessage)
    }

    func loadLastEventDate() -> Date? {
        defaults.object(forKey: PreferenceKeys.lastEventDate) as? Date
    }

    func saveLastEvent(message: String, date: Date) {
        defaults.set(message, forKey: PreferenceKeys.lastEventMessage)
        defaults.set(date, forKey: PreferenceKeys.lastEventDate)
    }
}
