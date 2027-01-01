import Foundation

/// All user preferences live in the local UserDefaults store.
/// Nothing in this file is synchronized or sent to a server.
enum PreferenceKeys {
    static let didCompleteOnboarding = "chumen.preferences.didCompleteOnboarding"
    static let didSeedDefaults = "chumen.persistence.didSeedDefaultsV1"

    static let notificationSoundEnabled = "chumen.preferences.notificationSoundEnabled"
    static let hapticStrength = "chumen.preferences.hapticStrength"

    static let reminderWindowEnabled = "chumen.preferences.reminderWindowEnabled"
    static let reminderWindowStart = "chumen.preferences.reminderWindowStart"
    static let reminderWindowEnd = "chumen.preferences.reminderWindowEnd"

    /// Kept only so existing installs keep their stored value harmlessly.
    /// Wi‑Fi disconnection is now a required trigger condition, not an
    /// optional signal, so this key no longer gates anything.
    static let wifiSignalEnabled = "chumen.preferences.wifiSignalEnabled"
    static let chargerSignalEnabled = "chumen.preferences.chargerSignalEnabled"
    static let welcomeBackEnabled = "chumen.preferences.welcomeBackEnabled"
    static let strongAlertEnabled = "chumen.preferences.strongAlertEnabled"

    static let automaticProtectionWanted = "chumen.preferences.automaticProtectionWanted"

    static let lastEventMessage = "chumen.state.lastEventMessage"
    static let lastEventDate = "chumen.state.lastEventDate"

    /// Defaults for fresh installs and for existing installs where the user
    /// never changed the old silent-by-default sound switch.
    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            notificationSoundEnabled: true,
            welcomeBackEnabled: true,
            chargerSignalEnabled: false,
            strongAlertEnabled: true,
        ])
    }
}

enum ReminderWindow {
    /// Whether `date` falls inside [startMinutes, endMinutes) in the device's
    /// current time zone. A window that crosses midnight is supported.
    /// Equal start and end values mean "all day".
    static func allows(date: Date, startMinutes: Int, endMinutes: Int) -> Bool {
        let components = Calendar.current.dateComponents([.hour, .minute], from: date)
        let minuteOfDay = (components.hour ?? 0) * 60 + (components.minute ?? 0)
        let start = min(max(startMinutes, 0), 23 * 60 + 59)
        let end = min(max(endMinutes, 0), 23 * 60 + 59)

        if start == end { return true }
        if start < end { return minuteOfDay >= start && minuteOfDay < end }
        return minuteOfDay >= start || minuteOfDay < end
    }

    static func allows(date: Date, defaults: UserDefaults = .standard) -> Bool {
        guard defaults.bool(forKey: PreferenceKeys.reminderWindowEnabled) else { return true }
        let start = defaults.object(forKey: PreferenceKeys.reminderWindowStart) as? Int ?? 7 * 60
        let end = defaults.object(forKey: PreferenceKeys.reminderWindowEnd) as? Int ?? 22 * 60
        return allows(date: date, startMinutes: start, endMinutes: end)
    }

    static func format(minutes: Int) -> String {
        let normalized = ((minutes % (24 * 60)) + (24 * 60)) % (24 * 60)
        return String(format: "%02d:%02d", normalized / 60, normalized % 60)
    }
}
