import Foundation
import SwiftData

// MARK: - 建立者路線的步驟 6、7（SYNC_1.17_SPEC.md §3.2、§4.3、§4.4 I2、§4.8；SYNC_PR6A_DESIGN.md §2、§8）
//
// 這個檔案把「先寫成功再改本機」做成**型別層面**的保證，而不是靠人記得順序：
//
//   ┌ CreatorPublisher.publish ─────────────────────────────────────────────┐
//   │  while:                                                               │
//   │    CreatorServerState(record:)  ← B 一定從**這一次**的伺服器記錄重建    │
//   │    build(state)                 ← 步驟 2c–4（合併 canonical 與成員）   │
//   │    CreatorPublishPlanner.plan   ← 步驟 5＋6（純函式，可重算）          │
//   │    saveFamilyRecord             ← 整個檔案只有這一個呼叫點             │
//   │      成功  → CreatorPublishOutcome（**唯一的生產者**）                 │
//   │      衝突  → 丟掉 plan，用較新的記錄回到迴圈開頭，最多 2 次            │
//   └───────────────────────────────────────────────────────────────────────┘
//            │ 只有拿得到 outcome 才做得了步驟 7
//            ▼
//     CreatorPublishCommit.commit(outcome:…)   本機星星 → outbox → 鏡像 → 日誌 → 決定集合
//
// `CreatorPublishOutcome` 的 `init` 是 `private`，只有 `publish` 的成功分支做得出來：
// 「寫入失敗卻改了本機星星」在型別層面就寫不出來（同 `ServerBaseline`、`ParentPINProof` 的招）。

// MARK: - 發布結果

/// 條件寫入**真的成功**的一輪。拿得到它，就代表伺服器上已經有 V 與 A 了。
struct CreatorPublishOutcome: Sendable {

    /// 步驟 5／6 算出來、而且真的寫出去的那一份。
    let plan: CreatorPublishPlan
    /// 這一輪的 B（步驟 7 的 §4.8 比對要用：本機值對不起來而且本機時鐘比 canonical 新
    /// ＝同一個 Apple ID 上的別台改的，這一輪不覆蓋，F18）。
    let baselineValues: [UUID: StarsValue]
    let code: String
    let epoch: String
    /// 寫成功之後伺服器回來的那一版（下一輪的 `base`、診斷用）。
    let savedRecord: FamilyRecordDTO
    /// 總共嘗試了幾次（1＝一次就過，2 或 3＝中間遇過 serverRecordChanged）。
    let attempts: Int
    let now: Date
    /// 1.17.1 第二輪（E）：送出成功那一次條件寫入之前的本機時間——和 `savedRecord.modificationDate`（伺服器時間）一比就是
    /// 這台時鐘快了多少（`CreatorClockSkew`）。
    let writeStartedAt: Date

    /// **只有 `CreatorPublisher.publish` 的成功分支做得出來。**
    fileprivate init(plan: CreatorPublishPlan, baselineValues: [UUID: StarsValue],
                     code: String, epoch: String, savedRecord: FamilyRecordDTO,
                     attempts: Int, now: Date, writeStartedAt: Date) {
        self.writeStartedAt = writeStartedAt
        self.plan = plan
        self.baselineValues = baselineValues
        self.code = code
        self.epoch = epoch
        self.savedRecord = savedRecord
        self.attempts = attempts
        self.now = now
    }

    /// V：要寫進本機 store 的值（含同一個 `starsUpdatedAt`）。
    var values: [UUID: StarsValue] { plan.values }
    var extras: FamilyRecordExtras { plan.extras }
}

enum CreatorPublishError: Error, Equatable {
    /// 伺服器記錄沒有 dataJSON 或解不開 ⇒ **沒有基準就沒有正確答案**，這一輪一個事件都不套用、
    /// 什麼都不寫（1.16 在同一種情況是「雲端資料無法解析，已暫停同步」）。
    case noBaseline
    /// 伺服器記錄由比這台新的 App 寫出（`SnapshotVersionProbe.isFromNewerApp`）：不能讀也不能
    /// 覆寫，**整輪不發布**（`build` 不會被呼叫、`saveFamilyRecord` 不會發生），呼叫端設
    /// `syncBlockedNeedsUpgrade` 請使用者更新——語意照 1.16 `CloudKitSyncService.performSync`
    /// 的版本閘門。`version` 是記錄上的快照版本（診斷用）。
    case needsUpgrade(version: Int?)
    /// 這一輪被呼叫端喊停（代碼換了、家庭沒了、`mayStillMerge` 翻假）。
    case stopped
}

// MARK: - 發布（步驟 6）

/// `@MainActor`：唯一的呼叫點是 `CloudKitSyncService`（整個類別都是 `@MainActor`）。
/// 每一個 `await` 都是一段重入窗口（F15），所以 `build` 閉包的第一件事必須是 `mayStillMerge`。
@MainActor
struct CreatorPublisher {

    /// 和 1.16 的 `CloudKitSyncService.maxConflictRetries` 同一個值（§3.2 步驟 6：最多 2 次）。
    static let maxConflictRetries = 2

    let gateway: any FamilyCloudGateway

    init(gateway: any FamilyCloudGateway) {
        self.gateway = gateway
    }

    /// 步驟 5 ＋ 6。
    ///
    /// - Parameters:
    ///   - serverRecord: 步驟 2 讀回來的 `family-<code>`。**不是 optional**：建立者路線的前提是
    ///     記錄上有 `extSyncState`（`FamilySyncRoute.decide` 看它），所以記錄一定存在；
    ///     記錄不存在的家庭會落到 1.16 的 read-merge-write（那邊才有 `mayCreateFamilyRecord`）。
    ///   - build: 步驟 2c–4。**每一次嘗試都會被呼叫一次**——衝突重試要用較新的 canonical
    ///     重新合併、重新匯出，沿用上一次的匯出等於把別台剛寫的內容蓋掉。
    ///     回 nil ＝ 這一輪停手（`mayStillMerge` 翻假），丟 `.stopped`。
    /// - Returns: 條件寫入成功的那一輪。步驟 7 只吃這個型別。
    func publish(serverRecord: FamilyRecordDTO,
                 context: CreatorPublishContext,
                 build: (CreatorServerState) async -> CreatorRoundContent?) async throws -> CreatorPublishOutcome {
        var record = serverRecord
        var attempt = 1
        while true {
            // 步驟 2：**B 一定從這一次要寫入的那筆記錄重建**。沿用上一次的 B 再把同一批事件
            // 加一次，就是 F1 的教科書寫法（別台已經套過、A 也更新了，我們的 B 卻是舊的）。
            // 版本探測也在這裡（`.needsUpgrade`）：比這台新的記錄整輪不發布，重試拿到的也一樣。
            let state = try CreatorServerState(record: record, context: context)
            // 步驟 2c–4：合併 canonical 與成員、匯出。
            guard let content = await build(state) else { throw CreatorPublishError.stopped }
            // 步驟 5＋6：純函式，重試時整份重算。
            let plan = try CreatorPublishPlanner.planWithinBudget(state: state, content: content, context: context)
            do {
                // **整個建立者路線唯一的 `saveFamilyRecord`**：V 與 A 在同一次條件寫入裡
                // 一起寫出去（§4.4 I2）。分成兩次寫 ＝ 中間斷線就是「已套用沒記帳」。
                let writeStartedAt = Date()
                let saved = try await gateway.saveFamilyRecord(base: record,
                                                              name: context.recordName,
                                                              fields: plan.fields)
                return CreatorPublishOutcome(plan: plan,
                                             baselineValues: state.baseline.values,
                                             code: context.code,
                                             epoch: state.epoch,
                                             savedRecord: saved,
                                             attempts: attempt,
                                             now: context.now,
                                             writeStartedAt: writeStartedAt)
            } catch let error as FamilyCloudError where error.code == .serverRecordChanged {
                // 丟掉這一輪的 plan（V、fields 全部作廢），用較新的記錄從步驟 2 重做。
                // **PendingPublishJournal 不清、不重算**：它是持久檔案，只有真的寫成功
                // 才在步驟 7 移除已寫出的項目（F3）。
                guard attempt <= Self.maxConflictRetries, let fresher = error.serverRecord else { throw error }
                // 1.17.6 B1-P1-1：重判總開關。開關只在回合開頭判過一次；較新的記錄若已被另一台建立者寫成「關」
                // （那一台同時照 1.16 上傳了含鏡射星星的 dataJSON），這一輪再套一次自己的事件就是重複加星。
                // 除非這一輪本來就是要把開關寫開，否則整輪停手、什麼都不寫，下一輪照 1.16 走（§7.3「讀到關就立即停止」）。
                if FamilyRecordExtras.decode(from: fresher).extras.syncState?.on == false,
                   context.syncStateToWrite?.on != true {
                    throw CreatorPublishError.stopped
                }
                attempt += 1
                record = fresher
            }
        }
    }
}

// MARK: - 步驟 7：寫入成功之後（順序固定，每一項只有一個呼叫點）

/// 1. 本機 store 的星星（用同一個 `starsUpdatedAt`）
/// 2. 清 outbox 中已經進 A 或已決定的事件
/// 3. 更新 `AppliedMirror`
/// 4. 清 `PendingPublishJournal` 中這一輪真的寫出去的項目
/// 5. 清本機那份「家長對舊世代事件的決定」中這一輪處理掉的 id
///
/// 第 1 項和第 2 項之間 App 被殺掉：下一輪 canonical 已含這些事件，id 在 A 裡會被移除，
/// 重算結果正確（§4.5 第 4 列）。所以順序是「先改 store、再清 outbox」，**不能反過來**。
@MainActor
enum CreatorPublishCommit {

    struct Report: Sendable, Equatable {
        /// 真的被改寫的小孩數。
        var starsWritten: Int = 0
        /// §4.8 判定為「無法解釋」、這一輪不覆蓋的小孩（確認卡在 PR7）。
        var unexplained: [UUID] = []
        var outboxRemoved: Int = 0
        var mirrorSaved = false
        var journalCleared: Int = 0
        var approvalsCleared = false
        /// 本機 store 存檔失敗：這一輪的星星改動已經整批退回（伺服器上的值不受影響，
        /// 下一輪重算會再寫一次）。
        var storeSaveFailed = false
    }

    /// - Parameter discarded: 捨棄清單（§6.3）裡的小孩不碰，和成員路線 `recalculateLocalStars`
    ///   同一條規則。建立者路線目前沒有捨棄清單（它是成員記錄上的 `discardedJSON`），接線時
    ///   傳預設的空清單即可；留這個入口是讓兩條路線的規則長得一樣。
    @discardableResult
    static func commit(_ outcome: CreatorPublishOutcome,
                       children: [UserProfile],
                       context: ModelContext,
                       store: CreatorSyncStore,
                       outbox: StarEventOutbox,
                       journal: any PendingPublishSource = EmptyPendingPublishSource(),
                       discarded: DiscardList = DiscardList(),
                       defaults: UserDefaults = .standard) -> Report {
        var report = Report()

        // 1. 本機 store 的星星。發布的 await 期間才記下的自己的事件（outbox 裡已 committed、
        //    這一輪沒算進 V）所屬的小孩，§4.8 的出處自翻這一輪不套用（見 `applyStarsToLocalStore`）。
        let lateOwnChildIds = Set(outbox.committedEvents(code: outcome.code)
            .filter { !outcome.plan.ownCandidateIds.contains($0.id) }
            .map(\.child))
        report = applyStarsToLocalStore(outcome, children: children, context: context,
                                        discarded: discarded, lateOwnChildIds: lateOwnChildIds,
                                        defaults: defaults, into: report)

        // 2. outbox：看到 id 進 A 或被決定了才移除（§4.4 I5）。
        let extras = outcome.extras
        let removable = Set(outbox.allEvents(code: outcome.code).map(\.event.id).filter {
            extras.applied.contains($0) || extras.decided.decision(for: $0) != nil
        })
        if !removable.isEmpty {
            do {
                try outbox.remove(ids: removable, code: outcome.code)
                report.outboxRemoved = removable.count
            } catch {
                // 清不掉只是下一輪多讀一次（id 已在 A，ledger 會直接 skip），不是資料遺失。
                report.outboxRemoved = 0
            }
        }

        // 3. 鏡像＝剛剛真的寫出去的那一版（§4.6 還原的唯一來源；`starsWritten` 一起鏡，
        //    parked 小孩的基準暫存才不會在舊版重建時跟著 ext 一起消失，設計 §5.5）。
        //    `carriedForward`＝其中續帶、這台不認得的小孩：下一輪算「這台認得誰」時要排除。
        report.mirrorSaved = store.saveMirror(AppliedMirror(epoch: outcome.epoch,
                                                            applied: extras.applied,
                                                            decided: extras.decided,
                                                            register: extras.dailyBonus,
                                                            starsWritten: extras.starsWritten,
                                                            carriedForward: outcome.plan.carriedForward,
                                                            savedAt: outcome.now),
                                              code: outcome.code)

        // 4. 只清這一輪真的寫進 `extDeletionLogJSON` 的項目。
        let written = outcome.plan.publishedJournalEntries
        if !written.isEmpty {
            journal.clear(written, code: outcome.code)
            report.journalCleared = written.count
        }

        // 5. 只移除這一輪處理掉的 id，**絕不整份覆蓋**——同步進行中家長可能又按了一筆（F15）。
        if !outcome.plan.consumedApprovals.isEmpty {
            report.approvalsCleared = store.clearApprovals(outcome.plan.consumedApprovals,
                                                           code: outcome.code, epoch: outcome.epoch)
        }
        return report
    }

    /// 步驟 7 第 1 項。**唯一的呼叫點在 `commit`，而且只吃 `CreatorPublishOutcome`**
    /// （只有條件寫入成功才做得出來的型別）⇒「先寫成功再改本機」在型別層面成立。
    ///
    /// 和成員路線的 `recalculateLocalStars` 同一套 §4.8 規則：本機時鐘比 canonical 新、
    /// 而且值和「**B ＋ 這台自己的待套用事件**」（`plan.ownExpectedValues`）對不起來 → 很可能是
    /// 同一個 Apple ID 上的另一台（1.16，或還沒發布的 1.17）改的，**這一輪不覆蓋**，只記下差異
    /// 與發現時間（F18）。比對對象**不是** V：V 含成員的 δ，本機 store 不可能先反映它們，
    /// 拿 V 比會把「家長自己加了星＋成員也有事件」的正常一輪判成無法解釋，成員的星星就永遠
    /// 到不了建立者手機（F2）。通過比對的小孩寫回的值仍然是 V（含成員的星星）。
    ///
    /// 等家長決定刪除的小孩（`PendingChildDeletions`，隱藏、不匯出）與捨棄清單裡的小孩一律不碰，
    /// 和成員路線同一條規則。
    ///
    /// §4.8 出處（`SelfWrittenStars`）：這一輪**沒有**旗標的小孩一律記成最後的本機值（寫入點 (b)），
    /// 和成員路線同一條規則。`lateOwnChildIds`＝發布的 await 期間家長又在這台加扣過星的小孩：
    /// 他們的本機值含那幾筆新事件、V 卻不含，就算本機值＝出處也不能直接採用 V（會把剛加的星星
    /// 退回去、下一輪才又加回來），這一輪照 PR6a 的規則記旗標不覆蓋，下一輪事件算進來就自然解開。
    private static func applyStarsToLocalStore(_ outcome: CreatorPublishOutcome,
                                               children: [UserProfile],
                                               context: ModelContext,
                                               discarded: DiscardList,
                                               lateOwnChildIds: Set<UUID> = [],
                                               defaults: UserDefaults,
                                               into report: Report) -> Report {
        var report = report
        var diffs = UnexplainedStarStore.load(code: outcome.code, in: defaults)
        // PR7 §4.8 出處：這台自己最後寫進本機 store 的星星值（寫入點見 `SelfWrittenStars`）。
        let selfWritten = SelfWrittenStars.load(code: outcome.code, in: defaults)
        var selfWrittenUpdates: [UUID: StarsValue] = [:]
        var compared: Set<UUID> = []
        var changed = false
        let hidden = PendingChildDeletions.ids(in: defaults)
        let discardedChildIds = discarded.profileIds

        for child in children where child.role == .child {
            guard !hidden.contains(child.id), !discardedChildIds.contains(child.id) else { continue }
            // V 沒有這個小孩＝這一輪沒有替他算出值（只在這台、還沒進過 canonical 又沒有事件的小孩）：
            // 一格都不碰。拿 0 當基準就是把他的星星清成 0（F2）。
            guard let expected = outcome.values[child.id] else { continue }
            compared.insert(child.id)
            // B 沒有他但 V 有（canonical 還沒有這個小孩、這一輪有他的事件，V 從 0 起算）：
            // canonical 就是「伺服器上沒有」＝ 0／時鐘 distantPast，讓 §4.8 照常比。
            // 家長剛按［保留］的小孩**不在這個分支**：B 已經由 `extStarsWritten` 補上他被 park 時的
            // canonical 值（`ServerBaseline.merging(recorded:)`），這裡比的就是那一份。
            let canonical = outcome.baselineValues[child.id] ?? .zero
            let ownExpected = outcome.plan.ownExpectedValues[child.id] ?? canonical
            let local = StarsValue(currentStars: child.currentStars,
                                   totalStarsEarned: child.totalStarsEarned,
                                   starsUpdatedAt: child.starsUpdatedAt)

            // PR7 §4.8「已知殘留」：判成無法解釋之後補一步出處判定（和成員路線同一條規則）。
            // 本機值和「自己最後寫的」三元組全等 → 殘留是自己造成的 → 直接採用 V、清旗標、
            // 不出卡。**不能**用「沒有待套用事件」當條件（F18 會被靜默蓋掉，§4.8 明文否決）。
            if StarEventLedger.isUnexplained(local: local, canonical: canonical, expected: ownExpected),
               lateOwnChildIds.contains(child.id)
                || !SelfWrittenStars.isSelfWritten(local: local, recorded: selfWritten[child.id]) {
                report.unexplained.append(child.id)
                if var diff = diffs[child.id] {
                    diff.successfulReadsSince += 1
                    diff.localValue = local
                    diff.canonicalPlusPending = ownExpected
                    diffs[child.id] = diff
                } else {
                    diffs[child.id] = UnexplainedStarDiff(childId: child.id, firstSeenAt: outcome.now,
                                                          localValue: local, canonicalPlusPending: ownExpected)
                }
                continue
            }

            // 差異消失（或本來就沒有差異、或是自己寫的殘留）：清掉旗標
            // （§4.8：清除條件是「差異消失」或「出處＝自己」）。
            diffs[child.id] = nil
            guard local.currentStars != expected.currentStars
                    || local.totalStarsEarned != expected.totalStarsEarned
                    || local.starsUpdatedAt != expected.starsUpdatedAt else {
                // 本機值本來就是 V：一樣記成出處（寫入點 (b)，同成員路線）。
                selfWrittenUpdates[child.id] = local
                continue
            }
            child.currentStars = expected.currentStars
            child.totalStarsEarned = expected.totalStarsEarned
            // **和寫出去的那一份同一個時鐘**（§4.3）：本機再自己取一個 now，下一輪就會
            // 把自己判成 §4.8 的無法解釋差異。
            child.starsUpdatedAt = expected.starsUpdatedAt
            selfWrittenUpdates[child.id] = expected
            changed = true
            report.starsWritten += 1
        }
        UnexplainedStarStore.save(diffs.filter { compared.contains($0.key) }, code: outcome.code, in: defaults)

        if changed {
            do {
                try context.save()
            } catch {
                // 和 `SnapshotMergeService.apply` 同一種處理：存檔失敗就把這一輪的星星改動
                // 整批退回，不要讓半套的值留在 context 裡被畫面與下一輪匯出看見。
                // 出處也一筆都不記（store 裡實際還是舊值）。
                context.rollback()
                report.storeSaveFailed = true
                report.starsWritten = 0
                return report
            }
        }
        // 寫入點 (b)：存檔成功了（或這一輪根本不用存），這些值從此是「這台交代得出來的」。
        SelfWrittenStars.record(selfWrittenUpdates, code: outcome.code, in: defaults)
        return report
    }
}

// MARK: - 1.17.1 第二輪（E）：建立者裝置的時鐘偏差

/// 建立者裝置的時鐘比伺服器快多少：上一次成功發布時，「送出條件寫入前的本機時間 − 伺服器記下的寫入時間」（只取快的那一側；
/// 網路來回讓它偏小，方向保守）。快超過容忍（`MemberMergeGate.clockSkewAllowance`）時，前推星星時鐘改用
/// 「本機 now − 這個值」當伺服器時間（F4）。第一次發布之前沒有量測值：那一輪照舊用 now，量到之後同一次同步立刻補一輪把
/// 時鐘拉回（`CloudKitSyncService.performCreatorSync`）。
/// 存在 `UserDefaults`（`CreatorClockAheadBy.<code>`）；每一次成功發布都重量一次，時鐘修好之後下一輪就回到 0。
///
/// **星星時鐘因此不再嚴格單調**（審查 P2-3）：拉回時（`StarEventLedger.apply` 的時鐘那一段）canonical 的時鐘可能比上一版早，
/// 只抵銷量到的偏差、不早於「上一版時鐘 − 偏差」。1.13／1.16 讀端用最後寫入者勝，已經採用上一版（未來時鐘）的裝置在偏差 Δ
/// 內可能不採用新值；Δ 是建立者時鐘的實際誤差，真實時間過了 Δ 就收斂。1.17 成員有 ⑥a 與出處兜底，照常收斂。
/// 量到的偏差和這一輪用掉的差超過容忍（兩個方向：第一次量到／變快，或時鐘修回正常）都在同一次同步補一輪
/// （`needsCorrection`），用舊偏差寫出去的時鐘不會停留超過一輪。
enum CreatorClockSkew {

    static func key(code: String) -> String { "CreatorClockAheadBy.\(code)" }

    /// 伺服器沒給時間 → nil（不改存著的值）；本機比伺服器慢或一樣 → 0。
    static func aheadBy(roundStartedAt: Date, serverModifiedAt: Date?) -> TimeInterval? {
        guard let serverModifiedAt else { return nil }
        return max(0, roundStartedAt.timeIntervalSince(serverModifiedAt))
    }

    static func load(code: String, in defaults: UserDefaults = .standard) -> TimeInterval {
        guard !code.isEmpty else { return 0 }
        return max(0, defaults.double(forKey: key(code: code)))
    }

    /// 1.17.1 第二輪審查（P3-5）：離開家庭、「只清除這台」、刪除整個家庭時跟著清（`MemberDeparture.clearLocalSyncState`）——
    /// 重新加入同一個代碼後的第一次發布不該用舊的偏差。
    static func clear(code: String, in defaults: UserDefaults = .standard) {
        guard !code.isEmpty else { return }
        defaults.removeObject(forKey: key(code: code))
    }

    static func note(_ ahead: TimeInterval?, code: String, in defaults: UserDefaults = .standard) {
        guard !code.isEmpty, let ahead else { return }
        if ahead > 0 {
            defaults.set(ahead, forKey: key(code: code))
        } else if defaults.object(forKey: key(code: code)) != nil {
            defaults.removeObject(forKey: key(code: code))
        }
    }

    /// 伺服器現在時間的估計。沒量過、或快得沒超過容忍＝nil（照舊用本機 now）。
    static func serverNow(localNow: Date, code: String, in defaults: UserDefaults = .standard) -> Date? {
        let ahead = load(code: code, in: defaults)
        guard ahead > MemberMergeGate.clockSkewAllowance else { return nil }
        return localNow.addingTimeInterval(-ahead)
    }

    /// 這一輪量到的偏差和用掉的差超過容忍：時鐘剛變快、或第一次量到（這一輪寫出去的星星時鐘可能落在伺服器時間的未來），
    /// 或時鐘修回正常（這一輪用舊偏差把時鐘拉到了過去）——同一次同步補一輪，用量到的值重寫（審查 P2-3 (a)：兩個方向都補）。
    static func needsCorrection(used: TimeInterval, measured: TimeInterval?) -> Bool {
        guard let measured else { return false }
        return abs(measured - used) > MemberMergeGate.clockSkewAllowance
    }
}
