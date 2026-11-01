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
        // 1.17.4 審查補修（P3-4）：備份同 id 多筆時用 `ChildSnapCollapse` 同一條規則，不是「先出現的勝」。
        for snap in ChildSnapCollapse.collapse(backup.children) {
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

    // MARK: 1.17.1 第二輪（F6）：同一份備份對同一個小孩只補一次
    //
    // 已知限制（1.17.2 P3-8 記錄，本輪不處理）：F6 只擋得住「**同一台**、同一份備份按兩次」。熱修前 iPad 用
    // 「匯入家庭資料」把星星補回來時記的是 `import:` 事件（隨機 id），那幾筆還沒發布到家庭資料之前，手機又按
    // ［還原這份備份的星星］，兩台的事件 id 不同，建立者會兩筆都套用（星星加兩次）。這裡沒有辦法跨裝置認出同一筆
    // 補星，只靠確認視窗多的那一行「家庭資料目前 N 顆」（`TwoWaySyncSettingsViews`、
    // `CloudKitSyncService` 讀一次 family-<code>）提醒家長先看家庭資料是不是已經補回去了。

    /// 還原事件的 src：`adj:<UUIDv5("restore:<備份檔名>:<childId>")>`（和 §6 保留事件同一個寫法：
    /// 雜湊之後記錄上看不到家庭代碼）。同一份備份對同一個小孩永遠是同一個 id——
    /// 建立者端的 applied 集合（A）會擋掉第二筆；本機另外記一份（`restoredEventIds`）擋在記事件之前。
    static func restoreSource(backupName: String, childId: UUID) -> String {
        let token = StarEventLedger.uuidV5(namespace: StarEventLedger.namespace,
                                           name: "restore:\(backupName):\(childId.uuidString)")
        return StarEventSource.adjustment(token)
    }

    static func restoreEventId(backupName: String, childId: UUID) -> UUID {
        StarEventLedger.eventId(src: restoreSource(backupName: backupName, childId: childId))
    }

    /// 這台已經還原過的（備份、小孩）事件 id。存檔＋commit 成功之後才記。
    ///
    /// 全域 key（不分家庭代碼；存的是雜湊過的 id，分不出屬於哪個代碼）。1.17.2（P3-8）：離開家庭、「只清除這台」、
    /// 刪除整個家庭時由 `MemberDeparture.clearLocalSyncState` 一併清掉（`clearRestored`）——那幾條路同時刪掉這個
    /// 代碼的啟用前備份（`PreActivationBackup.clear`），留著的 id 已經沒有備份對得上，只會永遠累積。
    static let restoredKey = "PreActivationStarRestore.restoredEventIds"

    static func restoredEventIds(in defaults: UserDefaults = .standard) -> Set<UUID> {
        Set((defaults.stringArray(forKey: restoredKey) ?? []).compactMap(UUID.init(uuidString:)))
    }

    static func noteRestored(_ ids: Set<UUID>, in defaults: UserDefaults = .standard) {
        guard !ids.isEmpty else { return }
        let all = restoredEventIds(in: defaults).union(ids)
        defaults.set(all.map(\.uuidString).sorted(), forKey: restoredKey)
    }

    /// 1.17.2（P3-8）：離開家庭／只清除這台／刪除整個家庭時清掉（`MemberDeparture.clearLocalSyncState`）。
    static func clearRestored(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: restoredKey)
    }

    /// 這份備份裡已經還原過的小孩（這台記過，或 outbox 裡還有同一個 id 的事件）。
    /// 例：還原 37 → 42 之後小孩花掉 10 顆，備份看起來又「比現在多 10」——不能再補一次。
    static func alreadyRestored(_ items: [Item], backupName: String, recorded: Set<UUID>) -> Set<UUID> {
        Set(items.map(\.childId).filter {
            recorded.contains(restoreEventId(backupName: backupName, childId: $0))
        })
    }

    /// 擋重複用的已知 id：這台記過的 ∪ outbox 裡已確認的事件。
    @MainActor
    static func knownRestoreIds(defaults: UserDefaults = .standard) -> Set<UUID> {
        restoredEventIds(in: defaults).union(StarEventRecorder.shared.pendingEvents().map(\.id))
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
    /// - Parameter backupName: 備份檔名（1.17.1 第二輪 F6）。有給時事件 id 由（檔名、小孩）推導，
    ///   這台還原過或 outbox 裡已有同一個 id 的小孩**跳過**（同一份備份對同一個小孩只補一次）；
    ///   nil＝舊行為（每次一個新的 `adj:`）。
    /// - Returns: 實際補了星的清單（現在值與差額都是套用當下的數字），結果提示照它寫；空陣列＝什麼都沒改。
    @MainActor
    @discardableResult
    static func apply(_ items: [Item], backupName: String? = nil, children: [UserProfile],
                      context: ModelContext, defaults: UserDefaults = .standard) throws -> [Item] {
        var restored: [Item] = []
        var restoredIds: Set<UUID> = []
        let known = backupName == nil ? [] : knownRestoreIds(defaults: defaults)
        for item in items {
            guard let child = children.first(where: { $0.id == item.childId && $0.role == .child }) else { continue }
            let src = backupName.map { restoreSource(backupName: $0, childId: item.childId) }
            if let src, known.contains(StarEventLedger.eventId(src: src)) { continue }
            let dCur = max(0, item.backupStars - child.currentStars)
            let dTot = max(0, item.backupTotal - child.totalStarsEarned)
            guard dCur > 0 || dTot > 0 else { continue }
            let applied = Item(childId: item.childId, name: item.name,
                               currentStars: child.currentStars, backupStars: item.backupStars,
                               currentTotal: child.totalStarsEarned, backupTotal: item.backupTotal,
                               dCur: dCur, dTot: dTot)
            guard PointsService.adjustStars(child: child, dCur: dCur, dTot: dTot,
                                            src: src ?? StarEventSource.adjustment()) else {
                StarEventRecorder.shared.discard()
                context.rollback()
                throw RestoreError.saveFailed
            }
            restored.append(applied)
            if let src { restoredIds.insert(StarEventLedger.eventId(src: src)) }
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
        noteRestored(restoredIds, in: defaults)
        return restored
    }
}
