import Foundation
import SwiftData

enum CheckTrigger: String, Codable {
    case geofence
    case wifiDisconnected
    case chargerUnplugged
    case manual

    var title: String {
        switch self {
        case .geofence: return "离开触发点"
        case .wifiDisconnected: return "Wi‑Fi 断开"
        case .chargerUnplugged: return "拔掉充电器"
        case .manual: return "手动核对"
        }
    }

    var symbolName: String {
        switch self {
        case .geofence: return "mappin.and.ellipse"
        case .wifiDisconnected: return "wifi.slash"
        case .chargerUnplugged: return "bolt.slash.fill"
        case .manual: return "hand.tap"
        }
    }
}

enum CheckFinishReason: String, Codable {
    case allChecked
    case markedAllFromNotification
    case markedAllInApp
    case timedOut
    case dismissed
    case replaced

    var title: String {
        switch self {
        case .allChecked: return "逐项勾完"
        case .markedAllFromNotification: return "回复“都带了”"
        case .markedAllInApp: return "全部带上"
        case .timedOut: return "15 秒超时自动收起"
        case .dismissed: return "主动收起"
        case .replaced: return "被下一次核对替换"
        }
    }
}

@Model
final class CheckRecord {
    @Attribute(.unique) var id: UUID
    var startedAt: Date
    var finishedAt: Date
    var triggerRawValue: String
    var placeName: String?
    var totalCount: Int
    var checkedCount: Int
    var missedItemNames: [String]
    var finishReasonRawValue: String

    init(
        id: UUID,
        startedAt: Date,
        finishedAt: Date,
        trigger: CheckTrigger,
        placeName: String?,
        totalCount: Int,
        checkedCount: Int,
        missedItemNames: [String],
        finishReason: CheckFinishReason
    ) {
        self.id = id
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.triggerRawValue = trigger.rawValue
        self.placeName = placeName
        self.totalCount = totalCount
        self.checkedCount = checkedCount
        self.missedItemNames = missedItemNames
        self.finishReasonRawValue = finishReason.rawValue
    }
}

extension CheckRecord {
    var trigger: CheckTrigger {
        CheckTrigger(rawValue: triggerRawValue) ?? .manual
    }

    var finishReason: CheckFinishReason {
        CheckFinishReason(rawValue: finishReasonRawValue) ?? .dismissed
    }
}

enum StatsCalculator {
    /// Counts every time an item was left unchecked when a check ended.
    /// A later "都带了" replaces that record and clears its missed items.
    static func missedCounts(from records: [CheckRecord]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for record in records {
            for name in record.missedItemNames where !name.isEmpty {
                counts[name, default: 0] += 1
            }
        }
        return counts
    }

    static func ranking(from records: [CheckRecord]) -> [(name: String, count: Int)] {
        missedCounts(from: records)
            .map { (name: $0.key, count: $0.value) }
            .sorted {
                if $0.count != $1.count { return $0.count > $1.count }
                return $0.name.localizedCompare($1.name) == .orderedAscending
            }
    }
}
