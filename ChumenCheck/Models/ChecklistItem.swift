import Foundation
import SwiftData

enum ItemCategory: String, CaseIterable, Identifiable, Codable {
    case access
    case electronics
    case money
    case study
    case daily
    case health
    case other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .access: return "门禁与钥匙"
        case .electronics: return "电子设备"
        case .money: return "支付与证件"
        case .study: return "学习用品"
        case .daily: return "日常随身"
        case .health: return "健康护理"
        case .other: return "其他"
        }
    }

    var defaultSymbol: String {
        switch self {
        case .access: return "key.fill"
        case .electronics: return "headphones"
        case .money: return "creditcard.fill"
        case .study: return "book.fill"
        case .daily: return "umbrella.fill"
        case .health: return "pills.fill"
        case .other: return "paperclip"
        }
    }

    /// Curated, system-provided SF Symbols. No custom image assets are needed.
    static let pickerSymbols: [String] = [
        "key.fill", "creditcard.fill", "headphones", "iphone",
        "bolt.fill", "umbrella.fill", "bag.fill", "book.fill",
        "graduationcap.fill", "pills.fill", "cross.case.fill", "drop.fill",
        "fork.knife", "cup.and.saucer.fill", "house.fill", "car.fill",
        "ticket.fill", "gift.fill", "paperclip", "doc.text.fill",
        "pencil", "eyeglasses", "person.fill", "star.fill"
    ]
}

@Model
final class ChecklistItem {
    @Attribute(.unique) var id: UUID
    var name: String
    var symbolName: String
    var categoryRawValue: String
    var sortOrder: Int
    var createdAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        symbolName: String,
        category: ItemCategory,
        sortOrder: Int,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.symbolName = symbolName
        self.categoryRawValue = category.rawValue
        self.sortOrder = sortOrder
        self.createdAt = createdAt
    }
}

extension ChecklistItem {
    /// Computed helpers are kept in an extension so SwiftData only persists
    /// the stored properties declared above.
    var category: ItemCategory {
        get { ItemCategory(rawValue: categoryRawValue) ?? .other }
        set { categoryRawValue = newValue.rawValue }
    }
}
