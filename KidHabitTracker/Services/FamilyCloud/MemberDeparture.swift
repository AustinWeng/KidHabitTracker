import Foundation
import SwiftData

// MARK: - §3.5 成員離開、清除與記錄清理
//
// 規格 SYNC_1.17_SPEC.md §3.5、§3.6，設計 SYNC_PR5_DESIGN.md §7。
//
// 順序（每一步都有理由）：
//   ① 先做一次同步，把 outbox 裡的星星事件送進自己的成員記錄；
//   ② 送不出去時列出「還有 N 筆星星變動沒有傳回」，**要家長確認才繼續**；
//   ③ 把記錄改成 `state = left` 並**同時清空 dataJSON**（不是等刪除成功——刪不掉時，
//      200–300 KB 的家庭資料會以明文留在公開庫，F14）；
//   ④ 刪記錄；⑤ 刪不掉就進 `PendingMemberRecordCleanup`（跨家庭保留，下次開 App 重試）；
//   ⑥ 呼叫端才做 `DeviceLocalWipe.armClearingLocalState()`。
//
// 1.17.3（審查 P2-1）：記錄是同一個 Apple ID 所有成員裝置共用的。記錄上的 activation 還有別台的代號時，③④ 改成
// 「只摘掉這台的代號、清空 dataJSON」（事件、捨棄清單、state 不動，記錄不刪），⑤ 記成「摘代號」；這台是最後一台才照
// 上面的 ③④⑤（`MemberRecordPlanner.departure`）。
//
// ③④⑤ 是 `MemberRecordStore.retireMine`，和「被建立者移除」（`.removed`）「整個家庭被刪除」（`.leaving`）共用同一段——
// 三個入口只有 `reason` 不同；自己離開／只清除這台是 `.detaching`。

@MainActor
struct MemberDeparture {

    /// 離開前的盤點。
    struct Readiness: Sendable, Equatable {
        /// 還沒傳回去的星星變動筆數（outbox 的 committed 扣掉建立者已套用／已決定的）。
        var unsentStarEvents: Int
        /// 大於 0 就要家長確認（§3.5）。
        var needsConfirmation: Bool { unsentStarEvents > 0 }
    }

    let code: String
    let gateway: FamilyCloudGateway
    let outbox: StarEventOutbox
    /// `nonisolated(unsafe)`：`UserDefaults` 不是 `Sendable`，而這個型別是 `@MainActor`——
    /// 不標的話，把它傳進 `MemberRecordStore`（nonisolated）就會被 Swift 6 判成
    /// 「sending main actor-isolated value」。`UserDefaults` 本身是執行緒安全的，
    /// 測試也要能換成自己的 suite，所以這裡明確標掉。
    nonisolated(unsafe) let defaults: UserDefaults
    /// 1.17.3（P2-1 D4）：這台在成員記錄 `activation.reviewedByDevice` 裡的代號（`CloudKitSyncService.memberDeviceTag`）。
    /// 離開／只清除這台只摘掉它；同一個 Apple ID 還有別台的代號時，記錄留給那幾台。
    let deviceTag: String

    init(code: String, gateway: FamilyCloudGateway,
         outbox: StarEventOutbox = .default(), deviceTag: String, defaults: UserDefaults = .standard) {
        self.code = code
        self.gateway = gateway
        self.outbox = outbox
        self.deviceTag = deviceTag
        self.defaults = defaults
    }

    /// 這台在這個代碼上走過成員路線嗎。
    ///
    /// `MemberSyncState.<code>` 只有 `StarEventRecorder.activate`／`deactivate` 會寫，
    /// 而它們的唯一呼叫點是成員／建立者路線——**開關從沒開過時這個 key 從來沒被寫過**，
    /// 所以 1.16 行為下這個判定只有一次 UserDefaults 讀取，一個網路呼叫都不多打。
    /// 1.17.2 更正：開過再關時 key 還在（`deactivate` 只把 `activated` 翻成 false、role 留著），這裡照樣是 true，
    /// 而且**刻意不看 `activated`**（和 `isCreatorRoute` 不同）：關閉期間成員的事件確實送不出去、成員記錄也還在
    /// 公開庫，離開／「只清除這台」仍要盤點、確認、把記錄清成 left 並刪除（見 SettingsView `armDeferredDeviceWipe`）。
    static func isMemberRoute(code: String, defaults: UserDefaults = .standard) -> Bool {
        guard !code.isEmpty, let state = MemberSyncState.load(code: code, in: defaults) else { return false }
        return state.role == FamilySyncRoute.member.diagnosticName
    }

    /// 1.17.1 第二輪（H3）：這台**現在**在這個代碼上走建立者雙向路線嗎（「只清除這台」先送、再盤點用）。
    ///
    /// 1.17.2（P3-7）：除了 role＝creator，還要 `activated`。開關從沒開過時沒有這個 key → false；
    /// 開過再關（或 halted，行為同 1.16）時 `StarEventRecorder.deactivate` 只把 `activated` 翻成 false、
    /// role 留著——以前照樣是 true，「只清除這台」把效果已經照 1.16 上傳過的 outbox 事件算成「沒發布」多問一次。
    /// 現在這兩種都是 false，呼叫端走和 1.16 逐字相同的路。
    static func isCreatorRoute(code: String, defaults: UserDefaults = .standard) -> Bool {
        guard !code.isEmpty, let state = MemberSyncState.load(code: code, in: defaults) else { return false }
        return state.role == FamilySyncRoute.creator.diagnosticName && state.activated
    }

    /// 1.17.3（審查 P3-7）：這台在這個代碼上走過建立者雙向路線嗎（**不看** `activated`）。「只清除這台」用它決定要不要
    /// 盤點 `PendingPublishJournal`。
    ///
    /// 和 `isCreatorRoute` 分開的理由：關閉期間（或開過再關之後重新打開、第一次發布成功之前）`activated` 是 false，
    /// outbox 事件的效果已經照 1.16 上傳、不該再問（1.17.2 P3-7）；可是 journal 裡開著時偵測到、還沒寫進
    /// `extDeletionLogJSON` 的刪除紀錄不一樣——state-only 發布只帶記錄上既有的刪除紀錄，關閉期間沒有任何一條路會發布
    /// journal，清掉就永遠送不出去。所以 journal 的盤點只看這個（role＝creator），outbox 的盤點才看 `isCreatorRoute`。
    /// 開關從沒開過時沒有這個 key → false，呼叫端走和 1.16 逐字相同的路。
    static func hasCreatorRole(code: String, defaults: UserDefaults = .standard) -> Bool {
        guard !code.isEmpty, let state = MemberSyncState.load(code: code, in: defaults) else { return false }
        return state.role == FamilySyncRoute.creator.diagnosticName
    }

    /// 1.17.1 第二輪（H3）：建立者裝置「只清除這台」之前的盤點。以前建立者分支直接清掉 outbox／vault／journal，
    /// 上次加星後離線的話，那幾筆星星變動與刪除紀錄就跟著裝置一起消失、沒有任何警告。
    struct CreatorReadiness: Sendable, Equatable {
        /// outbox 裡還沒進 A（沒發布出去）的星星變動。建立者發布成功後才移除，所以「還在」＝沒發布。
        var unpublishedStarEvents: Int
        /// `PendingPublishJournal` 裡還沒寫進 `extDeletionLogJSON` 的刪除紀錄（含家長的決定）。
        var unpublishedDeletionEntries: Int
        /// 任一筆大於 0 就要家長確認。
        var needsConfirmation: Bool { unpublishedStarEvents > 0 || unpublishedDeletionEntries > 0 }
    }

    /// 純函式：呼叫端先 `syncAndWait` 送一次，再拿 outbox（committed）與 journal 盤點。
    static func creatorReadiness(outboxEvents: [StarEvent], journal: [DeletionLogEntry]) -> CreatorReadiness {
        CreatorReadiness(unpublishedStarEvents: outboxEvents.count, unpublishedDeletionEntries: journal.count)
    }

    /// 正式路徑：讀這台的 outbox 與 `<code>.deletions.json`。
    /// 1.17.3（審查 P3-7）：`countsOutbox` 為 false（雙向沒有在這台啟用：關閉期間、或重新打開後第一次發布成功之前）時
    /// 只盤點 journal——outbox 事件的效果已經照 1.16 上傳；journal 的刪除紀錄沒有，仍要問。
    static func creatorReadiness(code: String,
                                 outbox: StarEventOutbox = .default(),
                                 deletionStore: CreatorDeletionStore = .default(),
                                 countsOutbox: Bool = true) -> CreatorReadiness {
        creatorReadiness(outboxEvents: countsOutbox ? outbox.committedEvents(code: code) : [],
                         journal: deletionStore.entries(code: code))
    }

    /// ①＋②：先送一次，再盤點還剩幾筆。
    ///
    /// `sync` 是呼叫端傳進來的「跑一輪同步」（正式路徑是 `CloudKitSyncService.syncAndWait`）——
    /// 這個型別刻意不認識 `CloudKitSyncService`，才能在測試裡用 Fake gateway 跑完整條路。
    func prepare(sync: @MainActor () async -> Void) async -> Readiness {
        await sync()
        return await readiness()
    }

    /// 還沒傳回去的星星變動筆數。
    ///
    /// 讀不到 `family-<code>`（離線）時**不減任何一筆**：寧可多問一次家長，
    /// 也不要在離線時說「都傳回去了」然後把事件跟著裝置一起清掉。
    func readiness() async -> Readiness {
        let committed = outbox.committedEvents(code: code)
        guard !committed.isEmpty else { return Readiness(unsentStarEvents: 0) }
        guard let record = try? await gateway.fetchFamilyRecord(name: "family-\(code)") else {
            return Readiness(unsentStarEvents: committed.count)
        }
        let (extras, _) = FamilyRecordExtras.decode(from: record)
        let unsent = committed.filter { event in
            !extras.applied.contains(event.id) && extras.decided.decision(for: event.id) == nil
        }
        return Readiness(unsentStarEvents: unsent.count)
    }

    /// ③④⑤：記錄清成 `left` ＋ 刪除；刪不掉就排進重試佇列。
    /// 1.17.3（P2-1）：預設 `.detaching`——同一個 Apple ID 還有別台時只摘這台的代號、清 dataJSON，記錄留著；
    /// 被移出（`RemovedFromFamilyView`）照舊傳 `.removed`。
    /// 回傳 true ＝ 這台在伺服器上的部分已經收乾淨（記錄刪掉了，或只摘掉了這台的代號）。
    ///
    /// 呼叫端在這之後才做 `DeviceLocalWipe.armClearingLocalState()`（§3.5 的 ⑥）。
    @discardableResult
    func retire(reason: MemberRecordStore.RetireReason = .detaching, now: Date = .now) async -> Bool {
        guard let me = await gateway.currentUserRecordName(), !me.isEmpty else {
            // 登出 iCloud 時連自己是誰都問不到——記錄名字含 userRecordName，猜不出來。
            // **刻意不進佇列**：放一個猜的名字進去，下一輪刪除會得到 unknownItem、
            // 被當成「清乾淨了」而移除，真正那一筆就再也沒有人去刪（F14）。
            return false
        }
        let removed = await MemberRecordStore(gateway: gateway)
            .retireMine(code: code, me: me, reason: reason, now: now, defaults: defaults, deviceTag: deviceTag)
        // 記錄收掉之後這台就不再是成員：停止記錄事件，並清掉這個代碼的 outbox 與建立者檔——
        // 事件已經沒有任何管道送得出去，留著只會在重新加入同一個代碼時被誤送（§4.4 I4
        // 的 epoch 會擋掉大部分，但沒有理由留下來）。
        Self.clearLocalSyncState(code: code, outbox: outbox,
                                 creatorStore: CreatorSyncStore(directory: outbox.directory),
                                 deletionStore: CreatorDeletionStore(directory: outbox.directory),
                                 defaults: defaults)
        return removed
    }

    /// §3.5／§3.6：「只清除這台」、離開、刪除整個家庭三條路共用的本機同步狀態清除。
    ///
    /// 清的是這台在這個代碼上留下、**不在 store 裡**（所以 `DeviceLocalWipe` 刪 store 檔清不到）
    /// 的東西：recorder 的 session、outbox（`<code>.outbox.json`）、建立者的
    /// `<code>.creator.json`（AppliedMirror／舊世代決定）、`<code>.deletions.json`
    /// （PendingPublishJournal／DecidedDeletions／延遲清單本機副本）、`DeletionVault/<code>/`
    /// （被刪實體的完整資料，6b）、`MemberSyncState.<code>`、§6 啟用前的備份與它的已還原 id（P3-8）。
    /// 少清 `<code>.creator.json` 的後果：家長在建立者手機「只清除這台」後用同一個代碼重建家庭，
    /// 舊的 AppliedMirror 還在；§4.6「舊版重建 ext」一觸發就把上一個世代的 A 聯集回去，
    /// 那批 id 從此被當成已套用 ⇒ 對應的星星永遠不會再套用（F2）。
    ///
    /// 三個呼叫點（`MemberDepartureTests` 用原始碼比對釘住）：
    /// * `retire()`——成員路線的離開／只清這台；
    /// * `DeviceLocalWipe.armClearingLocalState()`——建立者與 1.16 路線的只清這台／離開，
    ///   含「這個家庭已被刪除」頁的清除；
    /// * `SettingsView.deleteLocalData()`——刪除整個家庭。
    ///
    /// 開關從沒開過的家庭：沒有檔案、沒有 session、沒有 key，這裡除了一次 UserDefaults
    /// `removeObject` 之外什麼都不會發生（和 `DeviceLocalWipe.arm` 清其他 key 同一個等級）。
    static func clearLocalSyncState(code: String,
                                    outbox: StarEventOutbox = .default(),
                                    creatorStore: CreatorSyncStore = .default(),
                                    deletionStore: CreatorDeletionStore = .default(),
                                    vault: DeletionVault? = nil,
                                    backupDirectory: URL? = nil,
                                    mergeJournalDirectory: URL? = nil,
                                    defaults: UserDefaults = .standard) {
        guard !code.isEmpty else { return }
        StarEventRecorder.shared.deactivate(code: code)
        try? outbox.clear(code: code)
        creatorStore.clear(code: code)
        deletionStore.clear(code: code)
        // vault 永遠在 outbox 目錄底下（`DeletionVault.sibling(of:)`），不另傳也清得到。
        (vault ?? DeletionVault.sibling(of: outbox.directory)).clear(code: code)
        MemberSyncState.clear(code: code, in: defaults)
        // PR7：舊版覆寫的偵測紀錄與「已被移出」頁的已讀旗標也是這個代碼的本機同步狀態。
        LegacyOverwriteStore.clear(code: code, in: defaults)
        RemovedNoticeAcknowledged.clear(code: code, in: defaults)
        // PR7 §4.8：星星出處、［加進家庭］的安全閘與 §4.6 重建卡的已讀旗標——同一批本機同步狀態。
        SelfWrittenStars.clear(code: code, in: defaults)
        StarSiblingWriters.clear(code: code, in: defaults)
        SeenExtrasRebuilt.clear(code: code, in: defaults)
        // PR7 驗收必修 6：成員狀態卡的兩個一次性提示（被略過、過期）也是這個代碼的本機狀態。
        SkippedStarEventsNotice.clear(code: code, in: defaults)
        SeenExpiredStarEvents.clear(code: code, in: defaults)
        // F30：開關關閉期間擋住「拒絕」的持久清單（建立者路線寫的）。
        RedemptionDenyHold.clear(code: code, in: defaults)
        // 1.17.1 第二輪審查（P3-5）：建立者量到的時鐘偏差（E）。
        CreatorClockSkew.clear(code: code, in: defaults)
        // 1.17.1 第二輪（M13）：§6 啟用前的備份（明文完整家庭資料）。`backupDirectory` nil＝正式位置。
        PreActivationBackup.clear(code: code, in: backupDirectory)
        // 1.17.2（P3-8）：「還原這份備份的星星」記下的已還原 id（全域 key；備份已經跟著上一行刪掉）。
        PreActivationStarRestore.clearRestored(in: defaults)
        // 1.17.4 審查 P3-2：學到的 ≤1.7 識別碼（以代碼為鍵）、同 Apple ID 加入的等待、重複資料的合併日誌。
        LegacyAlertMimic.clear(code: code, in: defaults)
        clearDuplicateGuardState(mergeJournalDirectory: mergeJournalDirectory, defaults: defaults)
    }

    /// 1.17.4 審查 P3-2：不以代碼為鍵的兩份本機狀態——同 Apple ID 加入的等待（`PendingSameAppleIDJoin`；停在 notRelated
    /// 時這台根本沒有代碼）與重複資料的合併日誌（`DuplicateMerge/journal.json`，以 store 的 PersistentIdentifier 定位，
    /// 換家庭後不該再拿來比對）。`clearLocalSyncState` 會呼叫；「只清除這台」沒有代碼時也直接呼叫（`DeviceLocalWipe`）。
    static func clearDuplicateGuardState(mergeJournalDirectory: URL? = nil, defaults: UserDefaults = .standard) {
        PendingSameAppleIDJoin.clear(in: defaults)
        DuplicateMergeJournal.clear(directory: mergeJournalDirectory)
    }
}

// MARK: - PR7 §3.5：「你已被移出這個家庭」頁的已讀旗標

/// 家長在全螢幕「已被移出」頁選了［保留離線副本，繼續使用］之後記下來，那一頁就不再擋
/// （設定頁留一列「已被移出（保留離線副本）」可重新進入）。**key 是家庭代碼**：換家庭
/// 不會把上一個家庭的已讀帶過來。開關關閉時 `memberRemovedFromFamily` 永遠是 false，
/// 這個 key 也永遠不會被寫。
enum RemovedNoticeAcknowledged {

    static func key(code: String) -> String { "RemovedNoticeAcknowledged.\(code)" }

    static func isAcknowledged(code: String, in defaults: UserDefaults = .standard) -> Bool {
        guard !code.isEmpty else { return false }
        return defaults.bool(forKey: key(code: code))
    }

    static func acknowledge(code: String, in defaults: UserDefaults = .standard) {
        guard !code.isEmpty else { return }
        defaults.set(true, forKey: key(code: code))
    }

    static func clear(code: String, in defaults: UserDefaults = .standard) {
        guard !code.isEmpty else { return }
        defaults.removeObject(forKey: key(code: code))
    }
}
