import Foundation
import SwiftData

/// A local, versioned JSON backup. It contains the checklist, places,
/// history and reminder preferences, and is only ever written to a file the
/// user picks in Files. Nothing here touches the network.
struct ChumenBackup: Codable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let exportedAt: Date
    let items: [BackupItem]
    let places: [BackupPlace]
    let records: [BackupRecord]
    let preferences: BackupPreferences
}

struct BackupItem: Codable {
    let name: String
    let symbolName: String
    let categoryRawValue: String
    let sortOrder: Int
    let createdAt: Date
}

struct BackupPlace: Codable {
    let name: String
    let latitude: Double
    let longitude: Double
    let radius: Double
    let isEnabled: Bool
    let sortOrder: Int
    let createdAt: Date
}

struct BackupRecord: Codable {
    let startedAt: Date
    let finishedAt: Date
    let triggerRawValue: String
    let placeName: String?
    let totalCount: Int
    let checkedCount: Int
    let missedItemNames: [String]
    let finishReasonRawValue: String
}

struct BackupPreferences: Codable {
    let soundEnabled: Bool
    let welcomeBackEnabled: Bool
    /// Optional so backups created before the strong-alert preference existed
    /// still decode; missing means the default (on).
    let strongAlertEnabled: Bool?
    let hapticStrength: Int
    let windowEnabled: Bool
    let windowStart: Int
    let windowEnd: Int
    let chargerSignalEnabled: Bool
}

enum BackupError: LocalizedError {
    case tooLarge
    case tooManyEntries
    case localDataTooLarge
    case unsupportedVersion(Int)
    case invalidFormat

    var errorDescription: String? {
        switch self {
        case .tooLarge:
            return "备份文件超过 50 MB，无法导入。"
        case .tooManyEntries:
            return "备份条目数量超出可导入上限（物品 10,000、地点 100、历史 50,000）。"
        case .localDataTooLarge:
            return "本地数据过多，无法生成备份（上限：物品 10,000、地点 100、历史 50,000，文件 50 MB）。"
        case .unsupportedVersion(let version):
            return "不支持的备份版本（\(version)）。"
        case .invalidFormat:
            return "备份文件格式不正确或已损坏。"
        }
    }
}

@MainActor
enum BackupService {
    static let maxFileBytes = 50 * 1024 * 1024
    static let maxItems = 10_000
    static let maxPlaces = 100
    static let maxRecords = 50_000

    /// Reads the current local store and returns pretty-printed JSON.
    static func exportData() throws -> Data {
        let context = PersistenceController.shared.container.mainContext
        let items = try context.fetch(
            FetchDescriptor<ChecklistItem>(
                sortBy: [SortDescriptor(\ChecklistItem.sortOrder), SortDescriptor(\ChecklistItem.createdAt)]
            )
        )
        let places = try context.fetch(
            FetchDescriptor<TriggerPlace>(
                sortBy: [SortDescriptor(\TriggerPlace.sortOrder), SortDescriptor(\TriggerPlace.createdAt)]
            )
        )
        let records = try context.fetch(
            FetchDescriptor<CheckRecord>(
                sortBy: [SortDescriptor(\CheckRecord.finishedAt, order: .reverse)]
            )
        )
        // Keep the export contract identical to the import limits so a file
        // this app produces can always be read back by this app.
        guard items.count <= maxItems, places.count <= maxPlaces, records.count <= maxRecords else {
            throw BackupError.localDataTooLarge
        }

        let defaults = UserDefaults.standard
        let preferences = BackupPreferences(
            soundEnabled: defaults.object(forKey: PreferenceKeys.notificationSoundEnabled) as? Bool ?? true,
            welcomeBackEnabled: defaults.object(forKey: PreferenceKeys.welcomeBackEnabled) as? Bool ?? true,
            strongAlertEnabled: defaults.object(forKey: PreferenceKeys.strongAlertEnabled) as? Bool ?? true,
            hapticStrength: defaults.object(forKey: PreferenceKeys.hapticStrength) as? Int ?? HapticStrength.medium.rawValue,
            windowEnabled: defaults.bool(forKey: PreferenceKeys.reminderWindowEnabled),
            windowStart: defaults.object(forKey: PreferenceKeys.reminderWindowStart) as? Int ?? 7 * 60,
            windowEnd: defaults.object(forKey: PreferenceKeys.reminderWindowEnd) as? Int ?? 22 * 60,
            chargerSignalEnabled: defaults.bool(forKey: PreferenceKeys.chargerSignalEnabled)
        )

        let backup = ChumenBackup(
            schemaVersion: ChumenBackup.currentSchemaVersion,
            exportedAt: Date(),
            items: items.map {
                BackupItem(
                    name: $0.name,
                    symbolName: $0.symbolName,
                    categoryRawValue: $0.categoryRawValue,
                    sortOrder: $0.sortOrder,
                    createdAt: $0.createdAt
                )
            },
            places: places.map {
                BackupPlace(
                    name: $0.name,
                    latitude: $0.latitude,
                    longitude: $0.longitude,
                    radius: $0.radius,
                    isEnabled: $0.isEnabled,
                    sortOrder: $0.sortOrder,
                    createdAt: $0.createdAt
                )
            },
            records: records.map {
                BackupRecord(
                    startedAt: $0.startedAt,
                    finishedAt: $0.finishedAt,
                    triggerRawValue: $0.triggerRawValue,
                    placeName: $0.placeName,
                    totalCount: $0.totalCount,
                    checkedCount: $0.checkedCount,
                    missedItemNames: $0.missedItemNames,
                    finishReasonRawValue: $0.finishReasonRawValue
                )
            },
            preferences: preferences
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(backup)
        guard data.count <= maxFileBytes else { throw BackupError.localDataTooLarge }
        return data
    }

    /// Decodes and validates the envelope before the user confirms an import.
    static func decode(_ data: Data) throws -> ChumenBackup {
        guard data.count <= maxFileBytes else { throw BackupError.tooLarge }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup: ChumenBackup
        do {
            backup = try decoder.decode(ChumenBackup.self, from: data)
        } catch {
            throw BackupError.invalidFormat
        }
        guard backup.schemaVersion == ChumenBackup.currentSchemaVersion else {
            throw BackupError.unsupportedVersion(backup.schemaVersion)
        }
        guard backup.items.count <= maxItems,
              backup.places.count <= maxPlaces,
              backup.records.count <= maxRecords
        else {
            throw BackupError.tooManyEntries
        }
        return backup
    }

    /// Replaces the current local store with the backup. New UUIDs are
    /// generated so a restore can never collide with objects being deleted in
    /// the same save. Returns the number of sanitised entries actually stored.
    @discardableResult
    static func restore(_ backup: ChumenBackup) throws -> (items: Int, places: Int, records: Int) {
        let context = PersistenceController.shared.container.mainContext
        do {
            for record in try context.fetch(FetchDescriptor<CheckRecord>()) {
                context.delete(record)
            }
            for place in try context.fetch(FetchDescriptor<TriggerPlace>()) {
                context.delete(place)
            }
            for item in try context.fetch(FetchDescriptor<ChecklistItem>()) {
                context.delete(item)
            }

            var itemCount = 0
            for entry in backup.items {
                let name = sanitizedName(entry.name, fallback: "")
                guard !name.isEmpty else { continue }
                let category = ItemCategory(rawValue: entry.categoryRawValue) ?? .other
                let symbol = entry.symbolName.isEmpty ? category.defaultSymbol : entry.symbolName
                context.insert(
                    ChecklistItem(
                        name: name,
                        symbolName: symbol,
                        category: category,
                        sortOrder: itemCount,
                        createdAt: entry.createdAt
                    )
                )
                itemCount += 1
            }

            var placeCount = 0
            for entry in backup.places {
                guard entry.latitude.isFinite, entry.longitude.isFinite,
                      (-90.0...90.0).contains(entry.latitude),
                      (-180.0...180.0).contains(entry.longitude)
                else { continue }
                let radius = min(max(entry.radius.isFinite ? entry.radius : 100, 50), 300)
                context.insert(
                    TriggerPlace(
                        name: sanitizedName(entry.name, fallback: "触发点"),
                        latitude: entry.latitude,
                        longitude: entry.longitude,
                        radius: radius,
                        isEnabled: entry.isEnabled,
                        sortOrder: placeCount,
                        createdAt: entry.createdAt
                    )
                )
                placeCount += 1
            }

            var recordCount = 0
            for entry in backup.records {
                let total = max(0, min(entry.totalCount, 9_999))
                let checked = max(0, min(entry.checkedCount, total))
                let started = entry.startedAt
                let finished = entry.finishedAt >= started ? entry.finishedAt : started
                let placeName = sanitizedName(entry.placeName ?? "", fallback: "")
                let missed = entry.missedItemNames
                    .map { sanitizedName($0, fallback: "") }
                    .filter { !$0.isEmpty }
                    .prefix(200)
                context.insert(
                    CheckRecord(
                        id: UUID(),
                        startedAt: started,
                        finishedAt: finished,
                        trigger: CheckTrigger(rawValue: entry.triggerRawValue) ?? .manual,
                        placeName: placeName.isEmpty ? nil : placeName,
                        totalCount: total,
                        checkedCount: checked,
                        missedItemNames: Array(missed),
                        finishReason: CheckFinishReason(rawValue: entry.finishReasonRawValue) ?? .dismissed
                    )
                )
                recordCount += 1
            }

            try context.save()

            let defaults = UserDefaults.standard
            let prefs = backup.preferences
            defaults.set(prefs.soundEnabled, forKey: PreferenceKeys.notificationSoundEnabled)
            defaults.set(prefs.welcomeBackEnabled, forKey: PreferenceKeys.welcomeBackEnabled)
            defaults.set(prefs.strongAlertEnabled ?? true, forKey: PreferenceKeys.strongAlertEnabled)
            defaults.set(min(max(prefs.hapticStrength, 0), 3), forKey: PreferenceKeys.hapticStrength)
            defaults.set(prefs.windowEnabled, forKey: PreferenceKeys.reminderWindowEnabled)
            defaults.set(min(max(prefs.windowStart, 0), 1_439), forKey: PreferenceKeys.reminderWindowStart)
            defaults.set(min(max(prefs.windowEnd, 0), 1_439), forKey: PreferenceKeys.reminderWindowEnd)
            defaults.set(prefs.chargerSignalEnabled, forKey: PreferenceKeys.chargerSignalEnabled)
            // An intentional empty checklist in a backup must not be re-seeded
            // with defaults on the next launch.
            defaults.set(true, forKey: PreferenceKeys.didSeedDefaults)
            return (itemCount, placeCount, recordCount)
        } catch {
            context.rollback()
            throw error
        }
    }

    private static func sanitizedName(_ raw: String, fallback: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return fallback }
        return String(trimmed.prefix(80))
    }
}
