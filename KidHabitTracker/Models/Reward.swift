import Foundation
import SwiftData

@Model
final class Reward {
    var id: UUID = UUID()
    var family: Family?
    var title: String = ""
    /// Stable English identity key for built-in rewards (e.g. "small_toy").
    /// nil = parent-created. See TaskTemplate.builtinKey — same contract:
    /// optional + default keeps the CloudKit schema mirror happy.
    var builtinKey: String? = nil
    var rewardDescription: String?
    var iconName: String = "gift.fill"
    var cost: Int = 10
    var tier: RewardTier = RewardTier.small
    var isActive: Bool = true
    /// Manual display order set by the parent (drag to reorder). Existing
    /// records default to 0, so consumers sort by (sortOrder, cost) to stay
    /// stable before the user ever reorders anything.
    var sortOrder: Int = 0
    var createdAt: Date = Date()
    /// Last local mutation time — merge arbiter (newer wins). See
    /// SnapshotMergeService. Every write path must bump this.
    var updatedAt: Date = Date()

    @Relationship(deleteRule: .cascade, inverse: \RewardRedemption.reward)
    var redemptions: [RewardRedemption]? = nil

    init(
        family: Family,
        title: String,
        rewardDescription: String? = nil,
        iconName: String,
        cost: Int,
        tier: RewardTier,
        sortOrder: Int = 0,
        builtinKey: String? = nil
    ) {
        self.id = UUID()
        self.family = family
        self.title = title
        self.builtinKey = builtinKey
        self.rewardDescription = rewardDescription
        self.iconName = iconName
        self.cost = cost
        self.tier = tier
        self.isActive = true
        self.sortOrder = sortOrder
        self.createdAt = Date()
    }
}

extension Sequence where Element == Reward {
    /// 1.17：列出獎勵的共同順序——家長拖曳排的 `sortOrder`、星數，同星數再比建立時間，
    /// 建立時間也相同再比 id（比照小孩的 `sortedInFamilyOrder`）。
    ///
    /// `@Query` 只排 (sortOrder, cost) 時，同星數的幾筆（預設的「選晚餐菜色」「晚睡 15 分鐘」
    /// 都是 15 星、sortOrder 0）照資料庫列順序出來，同一次存檔插入的列順序不固定：1.17 商店
    /// 截圖 iPad 的中文、日文版和其他四組順序相反。小孩的獎勵商店、家長的獎勵目錄與封存頁都用
    /// 這一個排序，家長拖曳排序（`moveRewards`）的索引也照它算。
    ///
    /// 已知限制（同 `sortedInFamilyOrder`）：家庭快照的 RewardSnap 沒有 createdAt，加入家庭的
    /// 裝置上建立時間是匯入當下；同一台裝置上小孩端與家長端一定一致。
    func sortedInCatalogOrder() -> [Reward] {
        sorted {
            ($0.sortOrder, $0.cost, $0.createdAt, $0.id.uuidString)
                < ($1.sortOrder, $1.cost, $1.createdAt, $1.id.uuidString)
        }
    }
}
