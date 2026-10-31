import Foundation

// MARK: - 指向已永久刪除小孩的成員事件：建立者以略過結案（1.17.3 3a；DESIGN_sync_followups_2.md 第 3 節 (c)）
//
// 問題（審查 P3-4、H4-4）：成員記的事件，小孩不在建立者這一輪的匯出快照裡 → ledger 判 `heldForMissingChild`，
// 不進 A、不記決定（I5）。小孩只是 park 中、延遲刪除中、vault 30 天內時，這是對的（家長按［保留］或 vault 復原就套用）；
// 可是小孩**永久刪除**之後，這些事件永遠不會有結局：成員端不過期（1.17.1 第二輪 D）、記錄每 30 天重寫一次，
// 記錄上已有的事件在上傳視窗裡一律全帶——累積到一窗那麼大時，同一個 Apple ID 的新星星就再也送不上去。
//
//   成員記錄：held(X 已刪) ≈ 一窗 ──► 新事件排不進視窗 ──► noChange ──► 新星星永遠送不出去
//   建立者：held 每輪照舊 held、沒有結局 ──► 成員永遠不會把它們拿掉
//
// 修法：建立者判定小孩「永久刪除」之後，把這些事件以 `skipped` 寫進 `extDecidedStarEvents`（和 A 同一次條件寫入）。
// 這是 1.17.0 起每一版成員都懂的結局通道：看到已決定就從 outbox 與記錄移除（X1 C2 的前提「記錄上消失＝有結局」完好）。
//
// **不可逆**：判定條件少一個，就可能略過一個之後還會復活的小孩的星星（F2）。所以七個條件**全部**成立才算永久，
// 而且只用建立者手上看得到的（設計假設 3）——成員裝置上還沒按的兩段式刪除卡建立者看不到，由「墓碑滿 90 天」兜住：
// vault 與刪除紀錄 30 天，再留 60 天給還沒按的卡片與晚到的鏡射。
enum HeldEventResolution {

    /// profile 墓碑要滿幾天才算永久（vault／刪除紀錄 30 天＋60 天緩衝）。
    static let permanentAfterDays = 90

    /// 這一輪 held 的成員事件裡，小孩已經「永久刪除」的那些事件 id。
    ///
    /// 小孩 X「永久刪除」＝下列**全部**成立：
    /// 1. X 不在 `snapshot.children`（合併之後的匯出；本機 store 沒有他）；
    /// 2. X 不在 `parked`（`PendingChildDeletions` ∪ vault 30 天內）、也不在延遲清單（`heldTombstoneChildIds`）；
    /// 3. `deletionLog`（這一次要寫出去、已合併已修剪的 `extDeletionLogJSON`）沒有 X 的 profile 紀錄——紀錄 30 天後才被
    ///    修剪，有紀錄就代表「最近刪除」還能復原；
    /// 4. X 不在這一輪寫入**之前**記錄上的 `extStarsWritten`（另一台建立者裝置 park 中、或 vault 續帶中的小孩在那裡）；
    /// 5. 這一輪合併鏈上的成員快照都沒有 X（`memberSnapshotChildIds`：成員按過［保留］或還在用他）；
    /// 6. `snapshot.tombstones` 有 X 的 profile 墓碑，而且最新的一筆 `deletedAt ≤ now − 90 天`；
    /// 7.（1.17.3 審查 P3-2）這一輪 held 的事件（不分作者）沒有任何一筆指向 X、`at` 晚於 X 最新的 profile 墓碑——有的話就是
    ///    刪除之後還有裝置在替他記星星（成員按了［保留］、或另一台還在用他），不結案。
    ///
    /// 第 7 條補的是條件 5 看不到的兩種情況：(a) 成員按了［保留］，但他的內容這一輪沒進合併鏈——記錄被事件塞滿而內容延後
    /// （［保留］把小孩放回匯出、內容變大，更容易延後）、或記錄超過 60 天沒更新（只收事件、不合併內容）；(b) 另一台建立者裝置
    /// 把小孩 park 著，`extStarsWritten` 的續帶只撐到刪除紀錄的 30 天。兩種情況只要那段期間有人替他記了星星、而且事件送得上
    /// 記錄（3b 的保留預算讓新事件送得上），就擋得住；沒有任何新事件的（按了［保留］之後一顆星都沒記、或 park 的那台一直閒置）
    /// 仍擋不住——殘留（規格 §4.5 最後一列、§9 F2）。比的是事件記錄時的 `at`（記錄端已夾到 now＋1 天），刪除前一刻在時鐘偏快的
    /// 裝置上記的事件也可能晚於墓碑——方向是「不結案」，留給 3b 的保留預算，安全。
    ///
    /// 只收成員寫的事件（`isMemberAuthored`）：建立者自己的事件照舊走 outbox 90 天過期（`expireStaleOutboxEvents`）。
    /// 沒有墓碑（被 180 天修剪掉、或從來沒存在過）的**不**結案——「內容還沒合併的新小孩」也長這樣，留給成員端的保留預算（3b）。
    ///
    /// 呼叫端的已知假設（審查 P3-3，不改行為）：`memberSnapshotChildIds` 由建立者路線以 `plan.chain.dropFirst()` 的小孩填
    /// （`CloudKitSyncService.performCreatorSync` 組 `CreatorRoundContent` 那一段；刪除偵測的 `memberSnapshots` 也是同一個寫法）——
    /// 假設合併鏈的第一折一定是 canonical。`MemberMergeGate.fold` 只在傳進去的 canonical 不是 nil 時才把它放進第一折；
    /// 傳 nil 的話 `dropFirst()` 丟掉的會是第一位成員的快照，這一輪少算一位成員的小孩，條件 5 少一層保護（3a 不可逆）。
    /// 現在建立者路線傳的是 `state.decoded.snapshot`，型別上不是 optional：dataJSON 缺或解不開時 `CreatorServerState` 先以
    /// `noBaseline` 停下、這一輪不發布，所以目前不會發生。之後若有呼叫端改傳 optional 的 canonical，要改成明確排除 canonical
    /// （例如 fold 另外回傳成員快照），不能沿用 `dropFirst()`。
    static func permanentlyGone(held: [StarEvent],
                                snapshot: FamilySnapshotData,
                                parked: Set<UUID>,
                                heldTombstoneChildIds: Set<UUID>,
                                deletionLog: [DeletionLogEntry],
                                starsWrittenBefore: Set<UUID>,
                                memberSnapshotChildIds: Set<UUID>,
                                now: Date) -> Set<UUID> {
        let memberHeld = held.filter(\.isMemberAuthored)
        guard !memberHeld.isEmpty else { return [] }
        let inSnapshot = Set(snapshot.children.compactMap(\.id))
        let logged = Set(deletionLog.filter { $0.kind == Tombstone.Kind.profile.rawValue }
            .compactMap { UUID(uuidString: $0.entityId) })
        var newestTombstone: [UUID: Date] = [:]
        for mark in snapshot.tombstones ?? [] where mark.kind == Tombstone.Kind.profile.rawValue {
            newestTombstone[mark.id] = max(newestTombstone[mark.id] ?? .distantPast, mark.deletedAt)
        }
        // 條件 7：這一輪 held 的事件（建立者自己的也算——多擋只是不結案）裡，每個小孩最晚的一筆 `at`。
        var latestHeldAt: [UUID: Date] = [:]
        for event in held {
            latestHeldAt[event.child] = max(latestHeldAt[event.child] ?? .distantPast, event.at)
        }
        let cutoff = now.addingTimeInterval(-Double(permanentAfterDays) * 86_400)

        var verdicts: [UUID: Bool] = [:]
        func isGone(_ child: UUID) -> Bool {
            if let cached = verdicts[child] { return cached }
            let gone = !inSnapshot.contains(child)
                && !parked.contains(child)
                && !heldTombstoneChildIds.contains(child)
                && !logged.contains(child)
                && !starsWrittenBefore.contains(child)
                && !memberSnapshotChildIds.contains(child)
                && (newestTombstone[child].map { tombstone in
                    tombstone <= cutoff && (latestHeldAt[child].map { $0 <= tombstone } ?? true)
                } ?? false)
            verdicts[child] = gone
            return gone
        }
        return Set(memberHeld.filter { isGone($0.child) }.map(\.id))
    }
}
