import Foundation
import SwiftData

// MARK: - WP2：另一台裝置傳來的小孩刪除改成兩段式（稽核 snapshot A3／destructive A5／mirror A6）
//
// 以前：家庭快照 merge 判定某個小孩被另一台刪了（profile 刪除標記晚於這個小孩的時鐘），
// apply 當場 context.delete(child)——cascade 連這台上那個小孩的**日記錄音與照片**、成長紀錄、
// 任務紀錄一起刪掉，再經私有庫鏡射刪到同 Apple ID 的其他裝置。日記從不進家庭快照，
// 刪除端的警語也只提醒刪除端自己的日記，這台的家長完全不知道。公開庫 `_icloud`＝Write 之後，
// 不同 Apple ID 的家長積了幾個月上傳不上去的刪除，會在第一次上傳成功時一次湧進來。
//
//   merge（SnapshotMergeService）
//     │ 標記晚於小孩的「活動時鐘」（profile／星星／成長／約定／兌換／交任務與審核／這台的日記）
//     ▼
//   PendingChildDeletions（UserDefaults，只在這台）
//     ├ 這台：畫面、快照上傳、「匯出家庭資料」都先隱藏這個小孩（日記備份照樣列出）
//     ├ 家長總覽：「另一台裝置刪除了『X』」卡
//     │    ├ 先匯出日記備份
//     │    ├ 刪除 ───────► 跟設定頁刪小孩同一條路（寫標記、刪列、cascade），移出清單
//     │    └ 保留 ───────► updatedAt＝現在（晚於標記）→ 下一輪同步依規則 2 復活、推回其他裝置
//     └ 自動收掉：小孩已經不在 store（別台刪了、經鏡射同步過來）／合併結果又出現這個小孩
//       （別台按了保留，或這個小孩在刪除之後又有活動）
//
// 本機家長自己在設定頁刪小孩的流程不變（確認、寫標記、直接刪）。

/// 等這台家長決定的小孩 id（UserDefaults，值是排序過、逗號分隔的 UUID 字串——SwiftUI 用
/// `@AppStorage(PendingChildDeletions.key)` 觀察，merge 寫入時畫面會跟著隱藏）。
enum PendingChildDeletions {
    static let key = "pendingRemoteChildDeletions"

    static func ids(in defaults: UserDefaults = .standard) -> Set<UUID> {
        parse(defaults.string(forKey: key) ?? "")
    }

    static func parse(_ raw: String) -> Set<UUID> {
        Set(raw.split(separator: ",").compactMap { UUID(uuidString: String($0)) })
    }

    static func encode(_ ids: Set<UUID>) -> String {
        ids.map(\.uuidString).sorted().joined(separator: ",")
    }

    /// 整組換掉（值沒變就不寫，避免無謂地觸發 @AppStorage 重繪）。
    static func replace(with ids: Set<UUID>, in defaults: UserDefaults = .standard) {
        guard ids != self.ids(in: defaults) else { return }
        if ids.isEmpty {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(encode(ids), forKey: key)
        }
    }

    static func remove(_ id: UUID, in defaults: UserDefaults = .standard) {
        var current = ids(in: defaults)
        guard current.remove(id) != nil else { return }
        replace(with: current, in: defaults)
    }

    /// 小孩已經不在 store 了（別台刪掉、經鏡射同步過來；或離開家庭後重新開始）就收掉。
    static func prune(keeping existing: Set<UUID>, in defaults: UserDefaults = .standard) {
        replace(with: ids(in: defaults).intersection(existing), in: defaults)
    }
}

extension Sequence where Element == UserProfile {
    /// 畫面用：排除「另一台裝置刪除、等這台家長決定」的小孩。`raw` 傳
    /// `@AppStorage(PendingChildDeletions.key)` 的值，清單才會跟著 merge 即時更新。
    func excludingPendingDeletion(_ raw: String) -> [UserProfile] {
        let hidden = PendingChildDeletions.parse(raw)
        guard !hidden.isEmpty else { return Array(self) }
        return filter { !hidden.contains($0.id) }
    }
}

/// 家長在總覽卡上做的決定。只動本機 store 與清單；呼叫端存檔成功後再觸發同步。
@MainActor
enum PendingChildDeletionDecision {

    /// 刪除：跟設定頁「刪除小孩」同一條路——先寫（以現在為準的）刪除標記再刪列，cascade 帶走
    /// 這台上這個小孩的任務紀錄、成長紀錄與日記。
    static func confirmDelete(
        _ child: UserProfile,
        family: Family?,
        context: ModelContext,
        defaults: UserDefaults = .standard
    ) throws {
        let id = child.id
        family?.appendTombstone(id: id, kind: .profile)
        context.delete(child)
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
        PendingChildDeletions.remove(id, in: defaults)
    }

    /// 保留：updatedAt 設成現在（至少晚標記一秒——發出刪除那台的時鐘可能比這台快），並移除
    /// 這台的標記——下一輪同步依規則 2「刪除之後又被編輯」讓這個小孩復活，也推回其他裝置。
    static func keep(
        _ child: UserProfile,
        family: Family?,
        context: ModelContext,
        defaults: UserDefaults = .standard
    ) throws {
        let deletedAt = family?.tombstones
            .filter { $0.id == child.id && $0.kind == Tombstone.Kind.profile.rawValue }
            .map(\.deletedAt).max()
        child.updatedAt = max(Date(), deletedAt.map { $0.addingTimeInterval(1) } ?? .distantPast)
        family?.removeTombstone(id: child.id, kind: .profile)
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
        PendingChildDeletions.remove(child.id, in: defaults)
    }
}
