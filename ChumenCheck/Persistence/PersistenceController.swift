import Foundation
import SwiftData

/// Owns the single on-device SwiftData container.
/// There is no CloudKit configuration, account, or remote store.
@MainActor
final class PersistenceController {
    static let shared = PersistenceController()

    let container: ModelContainer
    /// Non-nil only when the persistent store could not be opened and this
    /// launch fell back to in-memory storage. Shown in the UI instead of
    /// silently pretending that changes will persist.
    let startupIssue: String?

    private init() {
        let schema = Schema([
            ChecklistItem.self,
            TriggerPlace.self,
            CheckRecord.self
        ])
        let namedConfiguration = ModelConfiguration(
            "ChumenCheck",
            schema: schema,
            isStoredInMemoryOnly: false,
            cloudKitDatabase: .none
        )
        let defaultConfiguration = ModelConfiguration(
            schema: schema,
            isStoredInMemoryOnly: false,
            cloudKitDatabase: .none
        )
        let memoryConfiguration = ModelConfiguration(
            schema: schema,
            isStoredInMemoryOnly: true,
            cloudKitDatabase: .none
        )

        var created: ModelContainer?
        var issue: String?

        do {
            created = try ModelContainer(
                for: schema,
                configurations: [namedConfiguration]
            )
        } catch {
            let namedError = error
            // A different default store may still work if only the named
            // store file is incompatible with this runtime.
            do {
                created = try ModelContainer(
                    for: schema,
                    configurations: [defaultConfiguration]
                )
            } catch {
                let defaultError = error
                // Never crash at launch solely because persistence failed.
                // The app remains usable for this session, and the UI states
                // clearly that data will not survive a relaunch.
                do {
                    created = try ModelContainer(
                        for: schema,
                        configurations: [memoryConfiguration]
                    )
                    issue = "本地数据库无法打开，本次已使用临时内存模式（退出后新增数据不会保留）。命名存储错误：\(namedError.localizedDescription)；默认存储错误：\(defaultError.localizedDescription)"
                } catch {
                    fatalError("SwiftData 连临时内存存储也无法创建，当前运行环境不可用。底层错误：\(error)")
                }
            }
        }

        guard let created else {
            fatalError("无法初始化本地数据容器。")
        }
        container = created
        startupIssue = issue
    }

    /// Inserts a small, useful dorm checklist exactly once on first launch.
    /// If the user later deletes every item, the app does not silently add
    /// the defaults back.
    func seedDefaultsIfNeeded() {
        let defaults = UserDefaults.standard
        let context = container.mainContext
        // In normal persistent mode seed exactly once. In the in-memory
        // fallback the store is empty on every launch, so seed it for this
        // session without touching the persistent one-time flag.
        if startupIssue == nil, defaults.bool(forKey: PreferenceKeys.didSeedDefaults) {
            return
        }

        let existing = (try? context.fetchCount(FetchDescriptor<ChecklistItem>())) ?? 0
        guard existing == 0 else {
            if startupIssue == nil {
                defaults.set(true, forKey: PreferenceKeys.didSeedDefaults)
            }
            return
        }

        let seeds: [(String, String, ItemCategory)] = [
            ("房卡", "key.fill", .access),
            ("耳机", "headphones", .electronics),
            ("充电器", "bolt.fill", .electronics),
            ("钱包", "creditcard.fill", .money),
            ("钥匙", "key.fill", .access),
            ("手机", "iphone", .electronics),
            ("雨伞", "umbrella.fill", .daily)
        ]

        for (index, seed) in seeds.enumerated() {
            context.insert(
                ChecklistItem(
                    name: seed.0,
                    symbolName: seed.1,
                    category: seed.2,
                    sortOrder: index
                )
            )
        }

        do {
            try context.save()
            if startupIssue == nil {
                defaults.set(true, forKey: PreferenceKeys.didSeedDefaults)
            }
        } catch {
            context.rollback()
            // Leave the one-time flag unset so seeding is retried next launch.
            print("预置物品写入失败：\(error)")
        }
    }
}
