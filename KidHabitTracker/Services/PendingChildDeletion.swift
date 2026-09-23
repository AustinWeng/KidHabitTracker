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
    ///
    /// 1.17（建立者路線）：存檔成功後把決定記進 `DecidedDeletions`（`CreatorDeletionHooks`，
    /// 檔案不存在＝建立者路線沒跑過＝什麼都不做，行為與 1.16 相同）。
    static func confirmDelete(
        _ child: UserProfile,
        family: Family?,
        context: ModelContext,
        defaults: UserDefaults = .standard,
        deletionStore: CreatorDeletionStore = .default()
    ) throws {
        let id = child.id
        let name = child.name
        // 成員原本的標記時間（決定配對用）——下一行會以現在為準重寫一筆，所以先取。
        let tombstoneAt = Self.localTombstoneAt(of: id, in: family)
        // 1.17 §5.3：cascade 之前把這個小孩的完整資料（含延遲期間新產生的實例與兌換）重寫進 vault，
        // 按［刪除］的這台才是失去他的那台，復原入口該在它手上。檔案不存在＝建立者路線沒跑過＝不做。
        CreatorDeletionHooks.vaultChildBeforeConfirmedDelete(child, family: family, tombstoneAt: tombstoneAt,
                                                             store: deletionStore, defaults: defaults)
        family?.appendTombstone(id: id, kind: .profile)
        context.delete(child)
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
        PendingChildDeletions.remove(id, in: defaults)
        CreatorDeletionHooks.noteChildDecision(.deleted, childId: id, childName: name, tombstoneAt: tombstoneAt,
                                               store: deletionStore, defaults: defaults)
    }

    /// 保留：updatedAt 設成現在（至少晚標記一秒——發出刪除那台的時鐘可能比這台快），並移除
    /// 這台的標記——下一輪同步依規則 2「刪除之後又被編輯」讓這個小孩復活，也推回其他裝置。
    static func keep(
        _ child: UserProfile,
        family: Family?,
        context: ModelContext,
        defaults: UserDefaults = .standard,
        deletionStore: CreatorDeletionStore = .default()
    ) throws {
        let deletedAt = Self.localTombstoneAt(of: child.id, in: family)
        child.updatedAt = max(Date(), deletedAt.map { $0.addingTimeInterval(1) } ?? .distantPast)
        family?.removeTombstone(id: child.id, kind: .profile)
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
        PendingChildDeletions.remove(child.id, in: defaults)
        CreatorDeletionHooks.noteChildDecision(.kept, childId: child.id, childName: child.name, tombstoneAt: deletedAt,
                                               store: deletionStore, defaults: defaults)
    }

    /// 這台 `Family.tombstones` 裡這個小孩最新的 profile 標記時間（沒有就 nil）。
    static func localTombstoneAt(of childId: UUID, in family: Family?) -> Date? {
        family?.tombstones
            .filter { $0.id == childId && $0.kind == Tombstone.Kind.profile.rawValue }
            .map(\.deletedAt).max()
    }
}

// MARK: - 1.17 建立者路線：兩段式決定 → DecidedDeletions（SYNC_1.17_SPEC.md §5.2、§5.3；SYNC_PR6B_DESIGN.md §5.3）

/// 家長在兩段式卡片上的決定，記進 `<code>.deletions.json` 的 decisions 區段（＋一筆「決定更新」進 journal，
/// 下一輪發布時覆蓋 `extDeletionLogJSON` 上那一筆的 `decision`）。之後成員舊記錄上的同一個標記
/// （含快錶成員爬升 5 分鐘內的，P3）不會再被偵測成新刪除、不再重複提示。
///
/// **守門：`store.exists(code:)`。** 檔案只在建立者路線跑過至少一輪才會存在；開關關閉的家庭
/// （與成員裝置）這裡是一次純讀檔存在性檢查、零副作用——兩段式卡片的行為與 1.16 逐行相同。
enum CreatorDeletionHooks {

    static func noteChildDecision(_ decision: DeletionDecision,
                                  childId: UUID,
                                  childName: String,
                                  tombstoneAt: Date?,
                                  store: CreatorDeletionStore = .default(),
                                  defaults: UserDefaults = .standard,
                                  now: Date = .now) {
        guard let code = defaults.string(forKey: "familyCode"), !code.isEmpty, store.exists(code: code) else { return }
        // 沒有本機標記（卡片來自別的路徑）就以現在為準：容許窗涵蓋到現在為止的所有成員標記。
        store.decide(entityId: childId.uuidString, kind: Tombstone.Kind.profile.rawValue,
                     deletedAt: tombstoneAt ?? now, decision: decision, title: childName, code: code, now: now)
    }

    /// 家長按［刪除］（`PendingChildDeletionDecision.confirmDelete`，cascade **之前**）：
    /// * 偵測那一輪已經有這個小孩的 vault 檔 → **重寫同一個檔**（vaultRef 不變）：payload 改從 live store 切
    ///   （含延遲期間新產生的實例與兌換），`canonicalStars` ＝ 鏡像的 `starsWritten[X]`（這台最近一次帶出去的
    ///   暫存）?? 上一版的值。
    /// * 沒有 vault 檔（park 來自別台發布的 canonical 標記、這台沒偵測過）→ **新建**一份並補一筆 journal
    ///   摘要（`decision=deleted`、vaultRef 指向這台）。
    ///
    /// vault 與鏡像都跟著 `store.directory` 走（`DeletionVault.sibling(of:)`／`CreatorSyncStore(directory:)`），
    /// 正式路徑就是 `.default()`。守門同 `noteChildDecision`：檔案不存在＝零副作用。
    @MainActor
    static func vaultChildBeforeConfirmedDelete(_ child: UserProfile,
                                                family: Family?,
                                                tombstoneAt: Date?,
                                                store: CreatorDeletionStore = .default(),
                                                defaults: UserDefaults = .standard,
                                                now: Date = .now) {
        guard let code = defaults.string(forKey: "familyCode"), !code.isEmpty, store.exists(code: code),
              let family else { return }
        let vault = DeletionVault.sibling(of: store.directory)
        let live = FamilySnapshotData(from: family, profiles: family.profiles ?? [child], hiddenChildIds: [])
        let existing = vault.latestEntry(kind: Tombstone.Kind.profile.rawValue, entityId: child.id.uuidString, code: code)
        let previous = existing.flatMap { vault.load(fileName: $0.fileName, code: code) }
        let mirrored = CreatorSyncStore(directory: store.directory).loadMirror(code: code)?.starsWritten[child.id]
        let canonical = mirrored ?? previous?.canonicalStars
        guard let payload = VaultPayloadBuilder.slice(live, kind: .profile, entityId: child.id,
                                                      canonicalStars: canonical?.starsValue) else { return }
        let device = CloudKitSyncService.localDeviceIdentifier
        // 實測前必修 B：名字跟著檔案的裝置走——重寫既有的檔沿用它原本的名字（和記錄上那一筆摘要一致，
        // 舊資料的名字照常沿用）；新建的帶這台現在的「這台裝置的名稱」（沒取＝nil）。不寫真實裝置名。
        let deviceName = previous != nil ? previous?.vaultDeviceName : CreatorDeviceLabel.stored(code: code, in: defaults)
        let file = VaultFile(kind: Tombstone.Kind.profile.rawValue, entityId: child.id.uuidString,
                             deletedAt: existing?.deletedAt ?? tombstoneAt ?? now,
                             title: child.name,
                             byMemberId: previous?.byMemberId, byLabel: previous?.byLabel,
                             savedAt: now, device: previous?.device ?? device,
                             vaultDeviceName: deviceName,
                             canonicalStars: canonical, payload: payload)
        guard let name = vault.save(file, code: code) else { return }
        guard existing == nil else { return }
        // 新建的：補一筆摘要，決定由存檔成功後的 `noteChildDecision` 蓋上。
        store.record([DeletionLogEntry(kind: Tombstone.Kind.profile.rawValue, entityId: child.id.uuidString,
                                       deletedAt: file.deletedAt, title: child.name,
                                       vaultRef: DeletionVault.ref(device: device, fileName: name),
                                       vaultDeviceName: deviceName)],
                     code: code)
    }
}

// MARK: - 1.17 §5.4 延遲發布中的小孩刪除：［撤銷］（SYNC_PR6B_DESIGN.md §6.5）

/// 家長在「最近刪除」對延遲發布中的小孩按［撤銷］（需要家長 PIN，畫面在 PR7）。只動本機：
/// 1. 小孩的 `updatedAt ＝ max(now, 標記＋1 秒)` 並存檔——成員下一輪讀 canonical 時依規則 2 拿回小孩，
///    成員本機的標記也被丟掉（快錶成員的例外照 F6）。
/// 2. `decide(revoked)`：從本機延遲清單移除、寫進 DecidedDeletions、journal 帶一筆決定更新——
///    下一輪的 `extHeldTombstonesJSON` 不含他、`extDeletionLogJSON` 那筆 `decision=revoked`；
///    成員舊記錄上的同一個標記（含 5 分鐘內爬升的）從此剝除、不再偵測。
/// 呼叫端存檔成功後觸發同步。成員自己後悔 → 請建立者撤銷（規格 §5.4）。
@MainActor
enum HeldChildDeletionDecision {

    /// - Returns: false ＝ 這個小孩不在本機延遲清單（已到期、已撤銷、或這台不是建立者路線）。
    @discardableResult
    static func revoke(childId: UUID,
                       family: Family?,
                       context: ModelContext,
                       deletionStore: CreatorDeletionStore = .default(),
                       defaults: UserDefaults = .standard,
                       now: Date = .now) throws -> Bool {
        guard let code = defaults.string(forKey: "familyCode"), !code.isEmpty, deletionStore.exists(code: code),
              let held = deletionStore.held(code: code).first(where: { $0.childId == childId }) else { return false }
        let child = (family?.profiles ?? []).first { $0.id == childId }
        if let child {
            child.updatedAt = max(now, held.tombstoneAt.addingTimeInterval(1))
            do {
                try context.save()
            } catch {
                context.rollback()
                throw error
            }
        }
        return deletionStore.decide(entityId: childId.uuidString, kind: Tombstone.Kind.profile.rawValue,
                                    deletedAt: held.tombstoneAt, decision: .revoked, title: child?.name,
                                    code: code, now: now)
    }
}
