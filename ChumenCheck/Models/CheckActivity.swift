import Foundation

struct CheckItemSnapshot: Codable, Identifiable, Equatable {
    let id: UUID
    let name: String
    let symbolName: String
    let categoryRawValue: String

    var category: ItemCategory {
        ItemCategory(rawValue: categoryRawValue) ?? .other
    }
}

/// The live check is a snapshot. Editing or deleting a checklist item while
/// an earlier check is still open never rewrites what was shown at departure.
struct ActiveCheck: Codable, Identifiable, Equatable {
    let id: UUID
    let placeID: UUID?
    let placeName: String?
    let trigger: CheckTrigger
    let startedAt: Date
    let items: [CheckItemSnapshot]
    var checkedIDs: Set<UUID>
    var finishedAt: Date?
    var finishReason: CheckFinishReason?
    /// Set only after the check page has actually been shown. Used to expire
    /// an in-page timeout even if the app was suspended or killed meanwhile.
    var lastInteractionAt: Date? = nil
    /// True only after UserNotifications accepted the request. A reminder
    /// that could not be delivered must not suppress a later departure.
    var notificationDelivered: Bool? = nil

    var isFinished: Bool { finishedAt != nil }

    var checkedCount: Int {
        items.reduce(0) { partial, item in
            partial + (checkedIDs.contains(item.id) ? 1 : 0)
        }
    }

    var missedItems: [CheckItemSnapshot] {
        items.filter { !checkedIDs.contains($0.id) }
    }

    var remainingCount: Int { items.count - checkedCount }
}
