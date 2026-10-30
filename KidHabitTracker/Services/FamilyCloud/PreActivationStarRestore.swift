import Foundation
import SwiftData

// MARK: - 1.17.1「雙向同步前的備份」一鍵還原星星
//
// 給已經在 1.17.0 按了「我知道了，開始雙向同步」、星星被對齊成家庭資料舊值的家長用。
// 啟用前的備份（`PreActivationBackup/<code>-<時間>.json`，完整 `FamilySnapshotData`）裡有每個小孩當時的
// 星星；「匯入家庭資料」救不回來——canonicalWins 已經把這台的星星時鐘改成家庭資料的舊時鐘，之後又加扣過星，
// 這台的時鐘比備份新，合併時備份的星星會輸（`SnapshotMergeService` 的 starsUpdatedAt 仲裁）。
//
// 這裡**只動星星**：依小孩 id 配對，備份比現在多的差額逐位走 `PointsService.adjustStars`（`adj:` 事件，
// 成員裝置是待套用事件、建立者是自己的事件、1.16 路線直接改值）。範本、獎勵、兌換等其他內容一律不碰。
// **絕不減星**：備份比現在少的小孩不列入，累積星星同樣只加不減。

enum PreActivationStarRestore {

    /// 清單上的一列：「小明 37 → 42（+5）」。
    struct Item: Identifiable, Equatable, Sendable {
        let childId: UUID
        let name: String
        let currentStars: Int
        let backupStars: Int
        let currentTotal: Int
        let backupTotal: Int
        /// 要補的目前星星（≥ 0）。
        let dCur: Int
        /// 要補的累積星星（≥ 0）。
        let dTot: Int

        var id: UUID { childId }
    }

    /// 現在本機的一個小孩（純值，讓 `plan` 不必碰 SwiftData）。
    struct ChildStars: Equatable, Sendable {
        let id: UUID
        let name: String
        let currentStars: Int
        let totalStarsEarned: Int
    }

    enum RestoreError: Error, Equatable, LocalizedError {
        /// 讀不到檔案、或解不開（壞掉、不是家庭資料）。
        case unreadable
        /// 較新版本 App 建立的檔案。
        case fromNewerApp
        /// 星星紀錄寫入或存檔失敗——**星星一顆都沒有改**。
        case saveFailed

        var errorDescription: String? {
            switch self {
            case .unreadable:
                return String(localized: "無法讀取這份備份，檔案可能已損壞。")
            case .fromNewerApp:
                return String(localized: "這個匯出檔由較新版本的點點任務建立，請先更新 App 再匯入。")
            case .saveFailed:
                return String(localized: "星星沒有還原成功，星星沒有變動，請再試一次。")
            }
        }
    }

    // MARK: 純函式

    /// 依小孩 id 配對備份與現在：dCur ＝ max(0, 備份 − 現在)、dTot ＝ max(0, 備份總 − 現在總)，
    /// **只收 dCur > 0 或 dTot > 0 的小孩**（絕不減星）。備份裡沒有 id、或現在已經沒有這個小孩的都忽略。
    /// 順序照現在的小孩順序。
    static func plan(backup: FamilySnapshotData, current: [ChildStars]) -> [Item] {
        var backupById: [UUID: FamilySnapshotData.ChildSnap] = [:]
        for snap in backup.children {
            guard let id = snap.id, backupById[id] == nil else { continue }
            backupById[id] = snap
        }
        return current.compactMap { child in
            guard let snap = backupById[child.id] else { return nil }
            let dCur = max(0, snap.currentStars - child.currentStars)
            let dTot = max(0, snap.totalStarsEarned - child.totalStarsEarned)
            guard dCur > 0 || dTot > 0 else { return nil }
            return Item(childId: child.id, name: child.name,
                        currentStars: child.currentStars, backupStars: snap.currentStars,
                        currentTotal: child.totalStarsEarned, backupTotal: snap.totalStarsEarned,
                        dCur: dCur, dTot: dTot)
        }
    }

    /// 本機小孩的版本（只看 `role == .child`）。
    @MainActor
    static func plan(backup: FamilySnapshotData, children: [UserProfile]) -> [Item] {
        plan(backup: backup, current: children.filter { $0.role == .child }.map {
            ChildStars(id: $0.id, name: $0.name, currentStars: $0.currentStars,
                       totalStarsEarned: $0.totalStarsEarned)
        })
    }

    // MARK: 讀檔

    /// 備份檔 → `FamilySnapshotData`，和「匯入家庭資料」同一個版本閘門與 decoder
    /// （`SnapshotVersionProbe`、`SettingsView.familyImportDecoder()`；備份是 `familyExportData` 寫的）。
    static func decodeBackup(_ data: Data) throws -> FamilySnapshotData {
        if SnapshotVersionProbe.isFromNewerApp(data) { throw RestoreError.fromNewerApp }
        do {
            return try SettingsView.familyImportDecoder().decode(FamilySnapshotData.self, from: data)
        } catch {
            throw RestoreError.unreadable
        }
    }

    static func loadBackup(at url: URL) throws -> FamilySnapshotData {
        guard let data = try? Data(contentsOf: url) else { throw RestoreError.unreadable }
        return try decodeBackup(data)
    }

    // MARK: 套用

    /// 逐位 `PointsService.adjustStars` → 存檔 → commit。任何一位記錄失敗或存檔失敗：整批丟掉、回捲，
    /// **一顆星都不改**，丟 `.saveFailed`。呼叫端成功後自己同步。
    ///
    /// **差額以套用當下的星數重算**（Codex 審查修正）：清單在確認視窗打開時就算好了，確認之前同步、回前景、
    /// 私有庫鏡射都可能已經改了小孩的星星（例：預覽 37 → 42 補 +5，按［還原］前已經同步成 42，照舊補 +5
    /// 就變 47）。所以每位小孩用 `item` 的備份值和現在的值重算 dCur ＝ max(0, 備份目前 − 現在目前)、
    /// dTot ＝ max(0, 備份累積 − 現在累積)，兩個都是 0 就跳過。
    ///
    /// - Returns: 實際補了星的清單（現在值與差額都是套用當下的數字），結果提示照它寫；空陣列＝什麼都沒改。
    @MainActor
    @discardableResult
    static func apply(_ items: [Item], children: [UserProfile], context: ModelContext) throws -> [Item] {
        var restored: [Item] = []
        for item in items {
            guard let child = children.first(where: { $0.id == item.childId && $0.role == .child }) else { continue }
            let dCur = max(0, item.backupStars - child.currentStars)
            let dTot = max(0, item.backupTotal - child.totalStarsEarned)
            guard dCur > 0 || dTot > 0 else { continue }
            let applied = Item(childId: item.childId, name: item.name,
                               currentStars: child.currentStars, backupStars: item.backupStars,
                               currentTotal: child.totalStarsEarned, backupTotal: item.backupTotal,
                               dCur: dCur, dTot: dTot)
            guard PointsService.adjustStars(child: child, dCur: dCur, dTot: dTot) else {
                StarEventRecorder.shared.discard()
                context.rollback()
                throw RestoreError.saveFailed
            }
            restored.append(applied)
        }
        guard !restored.isEmpty else { return [] }
        do {
            try context.save()
            StarEventRecorder.shared.commit()
        } catch {
            StarEventRecorder.shared.discard()
            context.rollback()
            throw RestoreError.saveFailed
        }
        return restored
    }
}
