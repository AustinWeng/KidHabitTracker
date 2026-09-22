# 1.17 同步第 6b 個 PR：建立者路線（刪除與偵測）設計

> 依據：SYNC_1.17_SPEC.md §3.2 步驟 4(h)、§5 全章（5.1–5.5）、§4.6、§4.7、§9（F3／F4／F16／F23／F24）、§12 第 6b 列；SYNC_PR6A_DESIGN.md §5.4（journal 介面）、§5.5（parked 基準暫存與 vault 復原共用）。
> 前提：PR3–PR6a 都已合併，HEAD＝26c49fe（含 a557d0e 的續帶規則與 Austin 2026-09-22 對 F23／F24 的決定）。測試基準 1,143 支。
> 行號一律以本 worktree 的 HEAD 為準。

---

## 0. 這個 PR 的一句話與五條鐵則

**一句話：** 成員發起的每一筆刪除，在建立者裝置合併之前先留下持久的日誌與本機 vault，小孩的刪除多等 24 小時才發布；家長事後可以在「最近刪除」復原或撤銷，而復原造成的星星差額只走事件。刪除本身照舊生效——這是事後保險，不是審批（Austin 決定 2）。

| 鐵則 | 機器可驗證的對應物 |
|---|---|
| 開關關閉時行為與 1.16 逐行相同 | 新程式碼只有三個入口：`performCreatorSync` 的 `build` 閉包、`PendingChildDeletionDecision`／`SettingsView.deleteChild` 裡「`CreatorDeletionStore.exists(code:)` 才做」的掛鉤、設定頁只在建立者路線顯示的列。`CloudKitSyncServiceBehaviourTests.testSwitchOffNeverTouchesAnyOfTheNewRecordTypes` 續綠；新增斷言：開關關閉跑完一輪後 `Application Support/SyncOutbox/<code>.deletions.json` 與 `DeletionVault/<code>/` **不存在** |
| 刪除不擋（決定 2） | 偵測器是純函式，回傳值只影響日誌、vault、延遲與剝除；合併判死的結果由 `SnapshotMergeService` 決定，偵測器不改 `MergeResolution`。原始碼比對：`CreatorDeletionDetector` 檔內沒有 `MergeResolution`、沒有 `ModelContext` |
| 延遲期間的小孩標記不可進 `Family.tombstones` | `HeldTombstoneFilter.strip(chain)` 的呼叫點在 `mergeRemoteChain(` 之前；路線測試斷言延遲期間 `family.tombstones` 沒有那筆 profile 標記、寫出去的 dataJSON 也沒有、只有 `extHeldTombstonesJSON` 有 |
| 每筆刪除先寫日誌再動本機；衝突重試不漏記（F3） | 原始碼比對：`performCreatorSync` 內 `deletionStore.record(` 的位置在 `mergeRemoteChain(` 之前；`record` 失敗這一輪 `build` 回 nil（不合併）。`testJournalSurvivesTheConflictAndIsClearedOnceAfterSuccess` 續綠；新增「衝突兩次、刪除紀錄剛好一筆、journal 只清一次」的路線級測試 |
| 復原影響星星時只走 `restore:` 事件，不直接寫值 | `RecentDeletionsModel.restore` 的原始碼比對：沒有 `currentStars +=`／`-=`／`= vault`，星星只能經 `StarEventRecorder.shared.record { StarEvent(src: StarEventSource.vaultRestore(…)) }` 或以 **鏡像的 starsWritten（＝canonical 暫存）** 當種子交給 `mergeRemoteChain`；種子值必須等於暫存，測試斷言復原後本機值＝暫存值、下一輪 `unexplained=0` |

---

## 1. 現況邊界（HEAD 讀過的程式碼，設計以此為準）

- **(h) 的掛點已經在。** `CandidateTombstone`（MemberMergeGate.swift:38，`deletedAt` 已過 (e) 夾限、帶 `memberId`）、`CreatorDeletionDetecting` 協定與 `NoOpDeletionDetector`（:50-64）、`Context.canonicalTombstones`（:163）與 `evaluate` 裡「成員標記 − canonical 標記」（:430-433）、`MergePlan.candidateTombstones`（:530）。`CloudKitSyncService` 用 `deletionDetector`／`publishJournal` 兩個注入點（:113-123、:166）。
- **掛點的位置要搬。** 現在 `deletionDetector.newDeletions` 在 `mergeRemoteChain` **之後**才呼叫、回傳值直接丟掉（CloudKitSyncService.swift:944 → :953）。6a 是 no-op 所以無害；6b 必須把偵測、寫日誌、剝除三件事都搬到 `mergeRemoteChain` 之前（§3）。
- **`preRound` 已經在正確的位置。** `build` 閉包之外、任何合併之前取一次，衝突重試不重取（:880），而且 `hiddenChildIds: PendingChildDeletions.ids()`——已經 parked 的小孩不在裡面（他的刪除在被 park 那一輪就記過了）。
- **journal 的發布端已經接好。** `CreatorRoundContent.journal` → `plan` 併進 `extDeletionLog`（CreatorPublishPlanner.swift `plan` 的刪除紀錄段）→ `publishedJournalEntries` 以 `"\(kind)|\(entityId)|\(deletedAt.timeIntervalSince1970)"` 為鍵挑出真的留在記錄上的 → `CreatorPublishCommit.commit` 第 4 項 `journal.clear(written)`。`testJournalSurvivesTheConflictAndIsClearedOnceAfterSuccess` 已經釘住「重試不寫兩份、成功前不清、成功後清一次」。
- **延遲清單的型別與搬運已經在。** `HeldTombstone`（FamilyRecordExtras.swift:626-648，`isDue`、`heldUntil(tombstoneAt:hours:)`）、`extHeldTombstonesJSON` 編解碼（:113-118、:160-162）、`CreatorRoundContent.heldTombstones`（nil＝沿用記錄上的值）。**解碼失敗時 `extras.heldTombstones` 是空陣列**（:113-118 只記 issue），而 `encodedFields` 對集合類欄位「空也寫出」（:139-165）——這一點 §6 要接住。
- **合併引擎不改。** `killingTombstone` 的整秒比較（SnapshotMergeService.swift:157-170）、`childActivityClock`（:1166）、`mergeRemoteChain` 的 `PendingChildDeletions` 收尾（:1370-1391：merged 裡又出現的小孩自動離開清單；不在 store 的 id 自動清掉）、`apply` 會為 remote-only 的小孩、指派、成長、實例、兌換、約定建本機列（:1717、:1816、:1768、:1862、:1918、:1983）。復原就靠這條路，不另寫一份重建程式碼。**注意 :1706-1712 的同名回退配對**：id 對不上時會認領同名、未被認領的本機小孩並改寫它的 id——復原前要先擋同名（§7）。
- **兩段式決定是 1.16 的既有程式碼。** `PendingChildDeletionDecision.keep`（updatedAt＝max(now, 本機標記＋1 秒)、移除本機標記）與 `confirmDelete`（**以現在為準**重寫一筆標記再 cascade 刪除）（PendingChildDeletion.swift:77-119）；卡片在 DashboardView.swift:94。建立者自己刪小孩走 `SettingsView.deleteChild`（:2104-2112）。
- **星星側的零件都有。** `StarEventSource.vaultRestore(childId:vaultRef:)`（StarEventLedger.swift:197-199，`vaultRef` 穩定就冪等）、`ServerBaseline.merging(recorded:)`（:283-311）、parked 暫存與續帶（CreatorPublishPlanner.swift:416-458；a557d0e）、`StarEventRecorder.record`（StarEventRecorder.swift:195-215，未啟用時第一行就回 `.notRecording`）。
- **AppConfig 的 `heldChildDeletionHours` 已經讀進來，但預設值是 0。** `AppConfigDTO.heldChildDeletionHours: Int64 = 0`（FamilyCloudTypes.swift:167）、gateway `?? 0`（FamilyCloudGateway.swift:482）。欄位缺席與明確設 0 在型別上分不開（§6 與 §2 P5）。
- **清除路徑只清 outbox 與 `<code>.creator.json`。** `MemberDeparture.clearLocalSyncState`（MemberDeparture.swift:123-132），三個呼叫點（retire／DeviceLocalWipe／SettingsView.deleteLocalData）已由 `MemberDepartureTests` 原始碼比對釘住；6b 在同一個函式裡多清兩樣，不加呼叫點。
- **原始碼比對釘點。** `CreatorRouteTests.testCreatorSyncBodyKeepsTheStructuralGuarantees`（:1028-1058）要求 `performCreatorSync` 內含 `mergeRemoteChain(`、`loadMirror(code:` 等字串、不含 `saveFamilyRecord`／`ServerBaseline(`／`currentStars =`，且 `Self.mayStillMerge(family: family, code: code)` 至少 4 次。6b 的重排必須維持這些，並加新釘點（§10）。

---

## 2. 前置修正：a557d0e（PR6a 收尾）複驗

### 2.1 結論：PASS

續帶規則改用「AppliedMirror 認得集合」（`recognizedChildIds`＝鏡像 `starsWritten` 的 key − `carriedForward`）而不是複驗員建議的「不在快照也不在 `localStars.keys` 就續帶」，理由成立：在 planner 的輸入層面，「B 台從沒有 X」與「A 台按了［刪除］」完全同形（都是不在 store、不 parked、不在 dataJSON、在 ext），只有跨輪的「上一輪認不認得」分得開。三個情境逐行推演（`CreatorPublishPlanner.starsWritten(of:carrying:recorded:recognized:from:)`，:416-458）：

| 情境 | 推演 | 結論 |
|---|---|---|
| (1) B 台從沒有 X | B 台鏡像沒有 X（或根本沒鏡像）→ X ∉ recognized；X ∉ 快照、∉ parked；`recorded`（記錄上 A 台留的暫存）∋ X 且 `baseline.values[X]`＝20（`merging(recorded:)` 補的）→ 續帶、`carriedForward={X}` → 步驟 7 寫進鏡像 → 下一輪 recognized 仍排除 X → 再續帶。A 台按［保留］：X 回快照，B[X] 從 B 台續帶的暫存補回 20，held 的 e1 套用 → 25／35 | 續帶成立；`testAnotherCreatorDeviceThatNeverHadTheChildCarriesHisStashForward` 綠 |
| (2) A 台按［刪除］ | A 台鏡像在 park 那一輪就把 X 經 `parked` 分支寫進 `starsWritten`、不在 `carriedForward` → recognized ∋ X；`confirmDelete` 後 `PendingChildDeletions.remove(X)` → X ∉ parked、∉ 快照 → 三個條件裡 `!recognized.contains(id)` 為假 → 不續帶 → 暫存從這一次寫入消失。B 台再跑一輪：`recorded` ∌ X → 迴圈沒有東西可續帶、`carriedForward=[]` | 丟掉成立；`testTheDeletingDeviceDropsAStashAnotherDeviceCarriedForward` 綠 |
| (3) 沒有鏡像（第一次跑） | `context.mirror?.recognizedChildIds ?? []` → 空集合 → 記錄上既有、不在快照也不 parked 的項目一律續帶；沒有任何一筆會被丟。舊格式鏡像檔（沒有 `starsWritten`／`carriedForward` 兩個 key）解出來也是空集合，同一個結果 | 什麼都不丟成立；`testMirrorFileWithoutStarsWrittenOrCarriedForwardStillLoads` 真的從 JSON 檔拿掉兩個 key 再讀回，綠 |

- **§4.7 護欄測試存在**：`CreatorPublishTests.testLegacyWriteBackDoesNotReportAParkedStashAsAnOverwrite`（1.16 寫回時 ext 帶著 parked 暫存 → `legacyOverwrite.children` 不含他、暫存照補進 B）。產品碼對應 `CreatorServerState.legacyOverwrite`：`guard let value = current[childId] else { continue }` 只看 dataJSON 有的小孩。
- **舊格式鏡像檔可解**：`StoredMirror.starsWritten`／`carriedForward` 都是 optional（CreatorSyncStore.swift），缺 key ＝ 空。
- **測試實跑**（共用快取 `dd-pr6a-shared`，增量 build-for-testing 後 `test-without-building -only-testing`，iPhone 17 Pro 3E3A14AF）：`CreatorPublishTests` 44 支、`CreatorRouteTests` 24 支，合計 68 支 **0 失敗**（3.3 秒）；a557d0e 新增的六支全部 passed。

### 2.2 觀察到、但不在 6a 修的事（6b 要接住的列在右欄）

| # | 觀察 | 嚴重度 | 6b 怎麼接 |
|---|---|---|---|
| P1 | **孤兒暫存沒有壽命上限。** 續帶只看「這台認不認得」，沒有時間戳；當所有認得 X 的裝置都不再發布（例如按［刪除］的那台重裝 App、鏡像遺失），X 的暫存會被其他建立者裝置**永遠**續帶（每筆 80 B，只有數字，F23 已接受）。同一類：state-only 發布（§7.1 C）續帶但不寫鏡像，若開關關閉期間這台先拿到 X 又在設定頁刪掉他，回到建立者路線時 recognized 仍不含 X → 續帶而不是丟 | 低（只長 ext，不影響星星） | §5.4：續帶項目若在 `extDeletionLogJSON` 有 `kind=profile` 的同 id 紀錄、且 `deletedAt` 已超過 30 天（vault 壽命）→ 丟。不必新增本機狀態 |
| P2 | **`parkedChildIds` 只來自 `PendingChildDeletions`。** `confirmDelete` 之後小孩立刻離開清單（:1389 只保留 store 裡還在的 id），暫存下一輪就丟——但 §5.3 的 vault 復原需要這份基準 | 中（6a 設計 §5.5 已預告） | §5.3：`parkedChildIds ＝ PendingChildDeletions ∪ vault 內 30 天的小孩`。**既有兩支測試的期望會翻轉**（§9.4） |
| P3 | **(e) 夾限相對於 `modificationDate`，時鐘快超過 5 分鐘的成員會讓同一筆標記的 `deletedAt` 隨每次重寫記錄往上爬**，直到爬到原始值為止。後果：家長按［保留］（updatedAt＝標記＋1 秒）之後，成員一改內容重寫記錄，爬升後的標記又比 updatedAt 新 → 合併再次判死、再次 park、再出卡片；成員裝置自己的原始標記更晚，X 在那台會一直隱藏到有人編輯 X（F6「快錶贏」的已知限制）。6a 的合併語意如此，不是 6b 造成的 | 中（重複提示） | §3.2：DecidedDeletions 以 (id, kind) 配對，`deletedAt` 容許 ≤ 決定時的標記＋5 分鐘；已決定過的成員標記從合併鏈剝掉，建立者這台不再被重複 park。成員那台的 F6 限制照實寫進設定頁說明 |
| P4 | **`apply` 的同名回退配對**（SnapshotMergeService.swift:1706-1712）：id 對不上就認領同名、未認領的本機小孩並改寫它的 id | 中（只在復原時會踩） | §7：復原前先查同名小孩，有就中止並提示改名 |
| P5 | **`AppConfigDTO.heldChildDeletionHours` 缺席＝0**，而規格 §2.5／§5.4 的預設是 24。`appconfig-v1` 記錄上沒有這個欄位的家庭會變成「立即發布」，和 Austin 的決定相反 | 高（等於延遲功能預設關閉） | §6.1：DTO 改成 `Int64?`（gateway 缺欄位回 nil）；有效時數 ＝ 驗證通過的設定值 ?? 24；明確 0 才是立即 |
| P6 | **`extHeldTombstonesJSON` 解碼失敗那一輪會被寫成空陣列**（decode 只記 issue、`encodedFields` 集合類一律寫出）→ 其他建立者裝置看不到延遲中的小孩、以為沒有延遲 | 低（本機清單是安全網） | §6.3：decode issue 含 `heldTombstones` 時，這一輪的 `content.heldTombstones` 以本機清單重建，不以記錄為準 |
| P7 | **偵測掛點在 `mergeRemoteChain` 之後、回傳值丟掉**（:944 → :953） | —（6a 是 no-op） | §3.3 搬到合併之前 |
| P8 | **`DeletionLogEntry.pruned` 不去重**；planner 以 `extras.deletionLog + content.journal` 相加。commit 在「寫入成功、`journal.clear` 之前」被殺掉，下一輪同一筆會再進紀錄一次 | 中（重複提示） | §4.3：planner 以鍵去重，記錄上已有的以記錄為準 |

---

## 3. §3.2 步驟 4(h)：刪除偵測

### 3.1 資料流（`build` 閉包內的新順序）

```
 prepare → fold ──► plan.candidateTombstones（成員標記 − canonical 標記，已夾限）
                        │
                        ▼
   CreatorDeletionDetector.newDeletions(candidates, preRound, known, localActivity, now)   ← 純函式
                        │  DetectedDeletion[]（真的會殺掉本輪前本機實體、而且沒被知道過）
                        ▼
   HeldDeletionPolicy.split(detected, hours)  → 小孩且 hours>0 → held；其餘 → immediate
                        │
                        ▼
   deletionStore.record(entries, held)        ← 持久（fsync）。失敗 ⇒ build 回 nil，這一輪不合併
   vault.save(detected, from: preRound)       ← 失敗只記診斷，不擋
                        │
                        ▼
   chain' = HeldTombstoneFilter.strip(plan.chain, held: 全部延遲中, decided: 已決定)
          + [FamilySnapshotData.tombstonesOnly(到期的延遲標記)]     ← §6.4
                        │
                        ▼
   SnapshotMergeService.mergeRemoteChain(chain', …)   ← 從這裡起才動本機
```

### 3.2 「新刪除」的定義（`CreatorDeletionDetector`，純函式）

```
候選 c ∈ plan.candidateTombstones（同一 (id, kind) 多位成員都帶時，取 deletedAt 最新的一筆，byMemberId 取那一筆）
新刪除 ⇔ (A) 真的會殺掉 preRound 裡的實體  ∧  (B) 沒有被知道過

(A) 依 kind 在 preRound 找實體並取它的時鐘：
    template  → preRound.taskTemplates[id].updatedAt
    reward    → preRound.rewards[id].updatedAt
    level     → preRound.levelDefinitions[id].updatedAt
    penalty   → preRound.penalties[id].updatedAt
    assignment→ preRound.children[*].assignments[id].updatedAt
    growth    → preRound.children[*].growthRecords[id].updatedAt
    profile   → childActivityClock(child, in: preRound, extra: localActivity[id])   ← 同合併規則 2
    找不到實體 → 不是新刪除（已經不在／已退休的模板與獎勵本來就不匯出；沒有東西可失去）
    殺得掉 ⇔ wholeSeconds(c.deletedAt) ≥ wholeSeconds(clock ?? distantPast)（沿用 SnapshotMergeService.wholeSeconds:1157，已是 internal）

(B) 沒被知道過 ⇔ key(c) ∉ known.journal ∪ known.logged ∪ known.held ∪ known.decided
    key ＝ (id, kind, wholeSeconds(deletedAt))
    known.journal ＝ deletionStore.entries(code)                 ← 本機、還沒發布（衝突重試的第二次嘗試靠這一條不重複）
    known.logged  ＝ state.extras.deletionLog                    ← 這一次伺服器記錄上的紀錄（別台記過的）
    known.held    ＝ 本機延遲清單 ∪ state.extras.heldTombstones   ← 延遲中每輪都會再當候選
    known.decided ＝ DecidedDeletions（本機）∪ logged 裡 decision ≠ nil 的
                    配對規則放寬成 (id, kind) 且 c.deletedAt ≤ 決定時的標記 ＋ 5 分鐘（P3）
```

- `localActivity` 就是 `mergeRemoteChain` 用的 `localDiaryActivity(of:)`（SnapshotMergeService.swift:1481，已是 internal），(A) 對小孩才會和合併判死結果一致——漏傳的話「只有日記有活動」的小孩會被合併留下、卻被偵測器記成刪除（假橫幅）。
- (A) 的實體時鐘從 `preRound` 取而不是 store，因為衝突重試時 store 已經被第一次合併改過（設計 6a 步驟 6）。
- 回傳 `DetectedDeletion { candidate, title（實體標題／小孩名字）, byMemberId, byLabel（名單暱稱）, entityClock, vaultPayload: FamilySnapshotData }`——`vaultPayload` 在同一個純函式裡從 `preRound` 切片（§5.2），這樣「記了什麼」和「存了什麼」不會漂移。

### 3.3 呼叫點（`CloudKitSyncService.performCreatorSync` 的 `build`）

```swift
let plan = MemberMergeGate.fold(evaluations, canonical: state.decoded.snapshot) { … }
guard !plan.stoppedEarly else { return nil }

// (h) 先算 → 先寫日誌 → 再剝 → 再合併（F3：日誌先於任何本機改動）
let known = KnownDeletions(journal: deletionStore.entries(code: code),
                           logged: state.extras.deletionLog,
                           held: deletionStore.held(code: code, mergingRecord: state.extras.heldTombstones),
                           decided: deletionStore.decided(code: code))
let detected = deletionDetector.newDeletions(from: plan.candidateTombstones, preRound: preRound,
                                             known: known, localActivity: localDiary, now: now)
let split = HeldDeletionPolicy.split(detected, hours: heldHours, now: now)
guard deletionStore.record(split.entries, held: split.held, code: code) else {
    creatorRoundDiagnostic = "deletion-journal-write-failed"; return nil        // 不合併
}
vault.save(detected, code: code, device: deviceIdentifier, now: now)            // 失敗只記診斷
let due = deletionStore.takeDue(code: code, now: now)                            // §6.4
let chain = HeldTombstoneFilter.strip(plan.chain, held: known.held ∪ split.held, decided: known.decided)
          + (due.isEmpty ? [] : [FamilySnapshotData.tombstonesOnly(due.map(\.restamped))])
try SnapshotMergeService.mergeRemoteChain(chain, into: family, context: context)
```

- `deletionDetector` 的協定簽名改成 `newDeletions(from:preRound:known:localActivity:now:) -> [DetectedDeletion]`；`NoOpDeletionDetector` 留著給測試，正式 init 換成 `CreatorDeletionDetector()`。`MemberMergeGateTests.testNoOpDetectorReportsNoNewDeletionsIn` 跟著改簽名。
- `heldHours` 在回合開頭算一次（§6.1），整輪固定。
- 衝突重試：`build` 每次都跑這一段；第二次嘗試的候選以較新的 canonical 重算（可能變少），`known.journal` 已含第一次寫的項目 ⇒ 不重複；`preRound` 不重取 ⇒ 不漏記（設計 6a 步驟 6 的兩條都成立）。
- `mayStillMerge` 的次數不減：搬動不刪任何一次 guard，釘點 `≥ 4` 續綠。

---

## 4. `PendingPublishJournal`（本體；新檔 `Services/FamilyCloud/PendingPublishJournal.swift`）

### 4.1 檔案

`Application Support/SyncOutbox/<code>.deletions.json`（和 outbox、鏡像同一個目錄，寫入共用 `StarEventOutbox.writeAtomicallyWithFsync`）：

```json
{ "v": 1,
  "journal": [ DeletionLogEntry… ],                         // 還沒成功寫進 extDeletionLogJSON 的
  "decisions": [ { "id", "kind", "deletedAt", "decision": "kept|restored|revoked|deleted", "decidedAt" } ],
  "held": [ HeldTombstone… ],                               // 本機快取（權威在記錄上 ∪ 未發布的 journal）
  "seenBanners": [ "<key>" ] }
```

型別 `CreatorDeletionStore: Sendable`（目錄可注入，同 `CreatorSyncStore` 的模式），實作 `PendingPublishSource`（`entries(code:)`／`clear(_:code:)` 兩個方法已經被 `CreatorRoundContent.journal` 與 `commit` 用了，不改簽名）。**規格 §2.6 的三個名字** `PendingPublishJournal.<code>`、`DecidedDeletions.<code>`、延遲清單本機副本，就是這個檔案的三個區段——三個小檔各自 fsync 沒有好處，一次原子寫入反而讓「日誌寫了、決定沒寫」這種半套狀態寫不出來。

### 4.2 寫入時機（每一項只有一個呼叫點）

| 動作 | 時機 | 內容 |
|---|---|---|
| `record(entries, held)` | §3.3，`mergeRemoteChain` 之前 | journal 追加（以鍵去重）、held 追加；同一次寫入 |
| `clear(written)` | `CreatorPublishCommit.commit` 第 4 項（已接） | 只移除 `plan.publishedJournalEntries` 那幾筆 |
| `decide(id, kind, deletedAt, decision)` | 家長按［保留］／［刪除］／［復原］／［撤銷］ | decisions 追加；**同時**把一筆「決定更新」放進 journal（同鍵、`decision` 填值），下一輪 planner 以鍵覆蓋記錄上那一筆的 `decision` |
| `takeDue(now)` | §3.3，合併之前 | 從 held 移除到期的並回傳 |
| `markBannerSeen(keys)` | 橫幅關閉 | seenBanners |
| `clear(code)` | `MemberDeparture.clearLocalSyncState` | 整檔刪除（§3.5／§3.6；journal 非空時 UI 先警告） |

### 4.3 鍵的穩定性與去重（P8）

- **`deletedAt` 一律先 `wholeSeconds` 再建 `DeletionLogEntry`。** 快照編碼器是 ISO8601（截到秒）：候選的 `deletedAt` 來自解碼過的成員快照所以已經是整秒，但 `starsClamped` 用 `context.now`（有毫秒）——經記錄一來一回鍵就對不上，`publishedJournalEntries` 永遠挑不到它、`clear` 永遠清不掉、每輪再寫一份。6b 把 `plan` 裡的 `clampEntries.deletedAt` 也取整秒，並補測試「journal 項目經 encode/decode 後鍵不變」。
- **planner 去重**：`extras.deletionLog ＝ pruned(dedupe(記錄既有 ＋ journal ＋ clamp))`，同鍵時**記錄既有的為底、journal 的 `decision`／`vaultRef` 非 nil 才覆蓋**。這樣 commit 在第 4 項之前被殺掉（P8）、或兩台建立者裝置同一輪各記了同一筆（第二台的條件寫入衝突 → 重試時記錄上已經有 → 去重），最後都只有一筆。
- `publishedAt`：planner 在寫出時把 nil 的 `publishedAt` 填成 `context.now`（現在 clamp 項目有填、journal 項目沒填）。

### 4.4 衝突重試與中斷視窗（每一格都要有測試）

| 視窗 | 下一輪會怎樣 | 為什麼不重複、不漏 |
|---|---|---|
| journal 寫成功 → 合併前 App 被殺 | 候選還在（canonical 沒有那筆標記）→ `known.journal` 有 → 不是新刪除；合併照常；journal 隨下一輪發布 | 鍵去重 |
| 合併成功 → 條件寫入失敗（離線／衝突用盡） | 同上；本機已經被改過但 `preRound` 不重取的規則只在同一輪內，下一輪的 preRound 已沒有那個實體 → (A) 為假 → 不重記；journal 仍會發布 | 日誌先於本機改動 |
| 條件寫入成功 → commit 第 4 項之前被殺 | 記錄上已有、journal 也有 → planner 以鍵去重 → 只有一筆；`known.logged` 擋住重新偵測 | P8 的去重 |
| 衝突重試 2 次 | 第二、三次 `build` 重算候選；journal 已含 → 不重記；`plan` 每次從「這一次的記錄」＋ journal 重建 | 既有測試 `testJournalSurvivesTheConflict…` |

---

## 5. `DeletionVault`（新檔 `Services/FamilyCloud/DeletionVault.swift`）

### 5.1 檔案與壽命

- 路徑：`Application Support/DeletionVault/<code>/<yyyyMMdd'T'HHmmss'Z'>-<kind>-<entityId>.json`；`vaultRef ＝ "<deviceIdentifier>|<檔名>"`（規格 §5.3：記錄存放完整資料的裝置名稱與檔名）。`deviceIdentifier` 就是 `extWriter` 用的那一個，別台拿它顯示「完整資料存在『Austin 的 iPhone』」。
- 只在這台：不上傳、不鏡射（不在 SwiftData store 裡）。目錄和 outbox 一樣設 `completeUntilFirstUserAuthentication`。
- 30 天：`prune(code:now:)` 在建立者路線回合開頭（和 `expireStaleOutboxEvents` 同一處）與「最近刪除」開啟時各跑一次。過期 ⇒ 檔案刪掉，紀錄上的摘要仍在（最多 30 天，由 `DeletionLogEntry.pruned` 收）。
- 內容：

```json
{ "v": 1, "kind": "profile", "entityId": "…", "deletedAt": "…", "byMemberId": "…", "byLabel": "媽媽的 iPhone",
  "savedAt": "…", "device": "<deviceIdentifier>",
  "canonicalStars": [cur, tot, "starsUpdatedAt"] | null,     // 小孩：偵測那一輪 B[X]（伺服器值），不是本機值
  "payload": { …FamilySnapshotData（只含這個實體與它的相依資料）… } }
```

### 5.2 切片規則（`VaultPayloadBuilder.slice(preRound, deletion)`，純函式）

| kind | payload 裡放什麼 | 復原時的殼 |
|---|---|---|
| profile | `children: [完整 ChildSnap（含 assignments、growthRecords）]`、`instances`（childId 或 assignmentId 屬於他的，preRound 本來就只有 30 天）、`redemptions`（childId＝他，90 天）、`penalties`、`achievements`；**`ChildSnap` 的星星三欄改寫成 `canonicalStars`**（拿不到就保留本機值並把 `starsUpdatedAt` 設 `.distantPast`） | 直接就是快照 |
| template／reward／level／penalty | 那一筆 `TemplateSnap`／`RewardSnap`／`LevelSnap`／`PenaltySnap` | 頂層陣列只放它 |
| assignment／growth | 放在**殼層小孩**裡：`ChildSnap` 只填 id／name／avatar，`updatedAt=nil`、`starsUpdatedAt=.distantPast`、`streakUpdatedAt=nil`、星星 0、`assignments`／`growthRecords` 只含那一筆 | 殼層的其他欄位在合併時全部輸給本機（nil＝distantPast、ties keep local），只有那一筆相依資料是 remote-only 而被建回來——和 (g) 中和用同一個原理 |

- 模板被刪時 1.16 會連帶對它的每一筆指派各寫一筆標記（TaskManagementView.swift:404-413）→ 每一筆都是自己的候選、自己的 vault 檔；復原模板不會自動復原指派（要各按各的），清單上把它們排在一起。
- 兌換沒有 `Tombstone.Kind`，不會成為候選；它只作為小孩的相依資料進 vault。
- 日記不在快照裡，vault 沒有；卡片與清單都寫明「日記救不回來」。

### 5.3 小孩的 vault 什麼時候寫、什麼時候更新

```
 偵測那一輪（成員標記進來，小孩還活著、要延遲 24 小時）
   └ 寫第一版：payload 從 preRound 切、canonicalStars ＝ state.baseline.values[X]
 到期 → 合併 → park（PendingChildDeletions，小孩隱藏、不匯出）
   └ 不改 vault（store 還在；PR5.2 的卡片決定）
 家長按［刪除］（PendingChildDeletionDecision.confirmDelete，cascade 之前）
   └ **重寫**同一個檔（vaultRef 不變）：payload 改從 live store 切（含延遲期間新產生的實例與兌換）、
     canonicalStars ＝ 鏡像 starsWritten[X]（＝這台最近一次帶出去的暫存）?? 上一版的值
   └ 沒有 vault 檔（park 來自別台發布的 canonical 標記、這台沒偵測過）也**新建**一份並補一筆
     journal 摘要（decision=deleted、vaultRef 指向這台）——按刪除的那台才是失去日記的那台，
     復原入口該在它手上
 家長按［保留］
   └ vault 留著到 30 天（沒壞處：實體活著時復原是 no-op）；decide(kept)
```

- `confirmDelete`／`keep` 的掛鉤：兩個函式各加一行 `CreatorDeletionHooks.noteDecision(...)`，內部 `guard CreatorDeletionStore.exists(code:) else { return }`——檔案只在建立者路線跑過才會存在，開關關閉的家庭這一行是純讀檔存在性檢查、零副作用。成員裝置（有 `<code>.deletions.json`？沒有——成員路線不寫它）同樣 no-op。
- `parkedChildIds`（P2）：`PendingChildDeletions.ids() ∪ vault.childIds(code:, within: 30 天)`，兩處呼叫點（CloudKitSyncService.swift:972 與 state-only 的 :1077）同時改，`preRound`／匯出的 `hiddenChildIds` **不變**（vault 裡的小孩本來就不在 store）。暫存因此在按［刪除］後繼續留 30 天（§5.5 的 F23 決定範圍內：只有數字）。

### 5.4 `extDeletionLogJSON` 摘要與續帶的壽命（P1）

- 每一筆偵測到的刪除一筆摘要：`kind`、`entityId`、`deletedAt`（整秒）、`title`、`byMemberId`、`byLabel`（名單暱稱；沒有就 nil，UI 退回「另一位家長」）、`vaultRef`、`decision`（nil／kept／restored／revoked／deleted）。30 天、200 筆、鍵去重（§4.3）。
- 續帶的壽命上限：`starsWritten(of:carrying:recorded:recognized:from:)` 多收一個 `expiredChildIds`（呼叫端算：`extras.deletionLog` 裡 `kind == profile`、`deletedAt` 早於 30 天前的 entityId）——在 `recorded` 迴圈裡 `!expiredChildIds.contains(id)` 才續帶。認得的照舊由 recognized 決定，parked／vault 內的照舊由 `parked` 決定。負向對照測試：拿掉這一條，孤兒暫存被續帶 31 天後仍在。

---

## 6. §5.4 刪小孩的發布延遲

### 6.1 時數的來源（P5）

```
 heldHours(now) ＝
   AppConfigCache.load()?.verifiedConfig?.heldChildDeletionHours     // 驗證通過才算，過期也可用（它不是開關）
   ?? AppConfigCache.load()?.lastKnownHeldHours                       // 新增：最後一次驗證通過的值
   ?? 24
```

- `AppConfigDTO.heldChildDeletionHours` 改成 `Int64?`（gateway 缺欄位回 nil），`AppConfigCache` 多存 `lastKnownHeldHours`（比照 `lastKnownMinBuild`）。明確設 0 才是立即發布（規格 §5.4 最後一段）；負值當 0。
- 同一輪固定；延遲的到期時間寫在 `HeldTombstone.heldUntil`，之後 Austin 改時數不影響已經在延遲中的那幾筆（要提早就按［撤銷］或等它到期）。
- 測試把時數設成 5 分鐘（§11.3 第 7 步）走 `AppConfigCache` 注入，不另開測試旗標。

### 6.2 進入延遲

`HeldDeletionPolicy.split`：`kind == profile` 且 `heldHours > 0` 的新刪除 → `HeldTombstone(childId:, tombstoneAt: candidate.deletedAt, heldUntil: tombstoneAt ＋ hours, byMemberId:, byLabel:)`；其餘（含 hours == 0 的小孩）→ 立即合併。兩種都寫 journal 摘要（小孩那筆 `decision=nil`，清單上顯示「延遲發布中」）。

- **`heldUntil` 從標記時間起算**，不是從偵測時間：成員離線三天才上傳的刪除，建立者收到時已經過期，直接走立即路徑（沒有人會在三天後才想撤銷一個三天前的刪除）。
- 延遲期間標記存在兩處：`extHeldTombstonesJSON`（`content.heldTombstones ＝ 本機清單`，每一輪都寫，別台建立者裝置讀得到、也能撤銷）與本機檔（§4.1 的 `held` 區段）。**不進 `Family.tombstones`**——它在主 store 裡、會經私有庫鏡射到建立者 Apple ID 的 1.13 裝置（Family.swift:43-47），那台會硬刪（§5.5）。
- 剝除：`HeldTombstoneFilter.strip(chain, held:, decided:)` 對鏈裡每一份成員快照移除 `TombstoneSnap(id ∈ held.childIds, kind == profile)`，以及 (id, kind) 在 `decided` 裡且 `deletedAt ≤ 決定時標記＋5 分鐘 的標記（P3）。canonical 那一折不會有它們。純函式、單獨測。
- 延遲期間建立者裝置的小孩照常顯示、照常加星、照常匯出（dataJSON 有他）；他的事件照常套用（他在 `knownChildIds` 裡）。成員那台已經硬刪、看不到他，這是規格接受的 24 小時不一致。

### 6.3 兩台建立者裝置之間的一致性

每輪開頭（`build` 內、偵測之前）本機延遲清單重建為：

```
 held ＝ (state.extras.heldTombstones ∪ 本機 journal 裡還沒發布的 held)
        − { (id) ∈ 本機 decisions 且 decision ∈ {revoked, kept, restored} }
```

- 記錄上有、本機沒有 → 別台偵測到的，加進本機（這台也會剝除、也能撤銷）。
- 本機有、記錄上沒有、journal 也沒有 → 別台已經撤銷或到期處理了 → 丟掉本機那一筆；若 `extras.deletionLog` 對應紀錄 `decision == revoked` 就同時補進本機 decisions（否則成員的標記在這台會再被偵測成新刪除——它不在 held、也不在 decided）。
- 記錄的 `extHeldTombstonesJSON` 解碼失敗（P6）：`state.decodeIssues` 含該 key ⇒ 這一輪把 `state.extras.heldTombstones` 視為「未知」，held ＝ 本機清單，`content.heldTombstones ＝ 本機清單`（重建，不寫空）。
- 撤銷發生在 B 台、A 台還沒讀到：A 台的 held 仍有 X → 候選被 held 擋住、不重記；A 台發布時把 X 又寫回 ext held；B 台下一輪讀到 X 在 ext、但本機 decisions 有 revoked → 忽略並在自己的發布裡拿掉 → A 台再下一輪清單沒有 X、log 有 revoked → 丟掉本機那筆並補 decided。兩輪內收斂，中間不會有人被硬刪（標記始終沒進 Family.tombstones）。

### 6.4 到期

- `deletionStore.takeDue(code:now:)` 回傳 `heldUntil ≤ now` 的項目並從本機清單移除；`content.heldTombstones` 那一輪就不含它們（發布成功後記錄也沒有）。
- 合併方式：把到期項目做成一份**只有標記的快照** `FamilySnapshotData.tombstonesOnly([TombstoneSnap(id: childId, kind: "profile", deletedAt: restamped)])` 接在鏈的最後一折。`merge` 對缺席的實體不做任何事（一邊有就保留，只有標記會殺），所以這份快照只會讓那個小孩依規則 2 判死 → `deleteProfileIds` → `mergeRemoteChain` 把他 park 進 `PendingChildDeletions` → 兩段式卡片（§5.2 的既有流程）→ 家長按［保留］或［刪除］。
- **`restamped`：到期時把 `deletedAt` 改成 `max(tombstoneAt, now)`。** 延遲是「晚 24 小時發布」，不是試用期：期限內小孩照常用 App（交任務、加星都會前推 `childActivityClock`），若沿用原始 `deletedAt`，規則 2 會在到期那一刻把這筆刪除靜默作廢，成員以為刪掉的小孩又回來、而且沒有任何提示。重蓋時間戳之後標記照樣判死，家長在卡片上決定；聯集時新 `deletedAt` 贏（`Tombstone.normalized` 取最新），發布後成員與 1.13 都照這筆走。（要 Austin 拍板，§11 第 2 件。）
- 到期＋park 之後，成員記錄上的原始標記每輪仍是候選：`known.logged` 有同鍵紀錄（decision=nil）⇒ 不是新刪除；卡片的決定寫進 decisions 後也擋得住（P3 的容許）。
- 別台建立者裝置在同一時刻也會判定到期（同一個 `heldUntil`）：兩台各自 park、各自出卡片，和 1.16 兩台同時收到標記時一樣；先按的那台發布後，另一台依 `mergeRemoteChain` 的收尾自動收掉卡片（保留）或看到小孩已不在 store（刪除）。

### 6.5 撤銷（需要家長 PIN）

`RecentDeletionsModel.revoke(entry, proof: ParentPINProof)`：
1. `deletionStore.decide(id, profile, tombstoneAt, .revoked)`（journal 同時放一筆決定更新）；從本機 held 移除。
2. `child.updatedAt ＝ max(now, tombstoneAt ＋ 1 秒)`，`context.save()`——成員下一輪讀 canonical 時依規則 2 拿回小孩，成員本機的標記也被丟掉（P3 的快錶例外照 F6）。
3. 觸發同步：下一輪的 `content.heldTombstones` 不含他，`extDeletionLogJSON` 那筆 `decision=revoked`。
4. 成員自己後悔 → 請建立者撤銷（規格 §5.4）。發起端沒有本機副本，1.17 不做成員端撤回。

---

## 7. 復原（`RecentDeletionsModel.restore(entry, proof:)`，需要家長 PIN）

```
 1. vault.load(vaultRef)        ← 不在這台／已過期 → 按鈕本來就反灰，這裡再防一次
 2. 前置檢查
    · 實體已經活著（store 裡有且沒被標記判死）→ 只記 decision=restored，結束
    · kind == profile 且 store 有同名、id 不同的小孩 → 中止：「已有另一位叫『沛沛』的小孩，請先改名再復原」（P4）
 3. 組復原快照 ＝ vault.payload，再改三件事：
    · 實體的 updatedAt ＝ max(now, 本機與 canonical 已知的同 (id, kind) 標記中最新的 deletedAt ＋ 1 秒)
      （小孩：ChildSnap.updatedAt；殼層裡的 assignment／growth 同理）
    · 小孩的星星三欄 ＝ 種子（見下）；starsUpdatedAt ＝ 種子的時鐘，**不是 now**
    · tombstones ＝ nil
 4. SnapshotMergeService.mergeRemoteChain([restoreSnapshot], into: family, context:)
      → apply 建回小孩／指派／成長／實例／兌換／約定；規則 2 讓實體活、標記從 Family.tombstones 消失；
        PendingChildDeletions 若還有他也自動離開
 5. deletionStore.decide(id, kind, deletedAt, .restored)；vault 檔留到 30 天（重按是 no-op）
 6. 觸發同步 → 發布：小孩回到快照，V ＝ B[X]（暫存）＋ held 的事件；成員與 1.13 依規則 2 拿回他
```

**星星的種子（6b 驗收 B1 之後：只走種子，不記事件）：**

```
 種子 ＝ mirror.starsWritten[X]            // 這台每一輪帶出去的暫存（parked ∪ vault 30 天），＝記錄上的 B[X]
 有種子 → 本機以種子重建；不記事件。下一輪 V ＝ B[X] ＋ Σheld；本機＝canonical ⇒ §4.8 不會判成無法解釋
 沒有種子 → 整個復原不做，丟 `.needsSyncFirst`（「請先完成一次同步再復原」）
      同步一輪會把記錄上的暫存（parked ∪ vault 30 天內）續帶回鏡像，種子就有了；
      真的沒有任何暫存（F24 雙重事故）則持續提示——失效方向安全：多按一次同步、
      極端下復原不了，但絕不雙算
```

- **為什麼拿掉「無種子以 `restore:` 事件補差額」的分支（B1）**：「這台鏡像沒有」≠「記錄上沒有」
  ——另一台建立者裝置可能已把 X 的暫存發布上去（這台從 park 起條件寫入一直失敗時鏡像就是舊的），
  差額事件下一輪會和 B[X]（別台的暫存）相加，同一批星星算兩次（F1）。要保留事件分支就得證明
  「記錄上此刻確實沒有暫存」，本機做不到（讀取後別台仍可能發布）；needsSyncFirst 的失效方向安全。
  `StarEventSource.vaultRestore` 的格式保留（套用端當一般事件），目前沒有寫入端。
- 為什麼不用「一律 `restore:` 事件、δ＝vault − B」：vault 的本機值含當時還沒發布的自己 outbox 事件，
  那些事件現在仍在 outbox（held），事件 δ 再算一次就重複（F1）。
- 非小孩實體：沒有星星，步驟 3 只改 updatedAt。1.13 已硬刪的等級、成長、約定從 canonical 拿回來，不用特別處理。
- 「已刪除」的小孩若已被別台在 30 天內重新建立同 id（不可能，id 是 UUID）——略。同名檢查已涵蓋人為重建。

---

## 8. 畫面（模型與規則在 6b；三語文案、VoiceOver 與版面打磨在 PR7）

### 8.1 位置與資料來源

- 設定頁 `parentSection`（SettingsView.swift:893-905）在 `syncStatusCard` 之後加 `recentDeletionsRow`：只在 `CloudKitSyncService.shared.creatorDeletionLog` 非空或延遲清單非空、而且這台是建立者路線（`FamilyCreatorPin` 釘住自己且記錄上有 `extEpoch`）時顯示；文字「最近刪除（30 天）」＋右側數字。
- `CloudKitSyncService` 新增三個 `@Observable` 欄位（比照 :78-99 的命名，不含代碼與 Apple ID）：`creatorDeletionLog: [DeletionLogEntry]`（最近一次成功讀到的記錄上的紀錄 ∪ 本機 journal）、`creatorHeldDeletions: [HeldTombstone]`、`creatorNewDeletionBanner: DeletionBanner?`。都在 `noteCreatorRound` 設、換代碼時重設。
- `RecentDeletionsModel`（`@MainActor @Observable`，新檔 `Services/FamilyCloud/RecentDeletions.swift`）把紀錄轉成列：

```
 列的狀態（依序判定）
   held           延遲發布中（剩 N 小時）                      [撤銷]（PIN）
   awaiting       這台 PendingChildDeletions 有他                「等你決定」→ 跳到總覽卡片
   restorable     vault 在這台、未過期、decision ∈ {nil, deleted}  [復原]（PIN）
   decided        decision ∈ kept/restored/revoked               反灰＋決定文字＋時間
                  （實作取捨：［刪除］不算已決定——家長確認刪除之後 30 天內仍可從 vault 復原，
                    §5.3「按刪除的那台才是失去他的那台，復原入口該在它手上」；列上仍寫「已確認刪除 <日期>」）
   unavailable    vault 不在這台（vaultRef 的 device ≠ 這台）    反灰＋「完整資料存在『<device>』」
   expired        超過 30 天                                     反灰＋「已超過 30 天」
```

### 8.2 清單（`Views/Parent/RecentDeletionsView.swift`，6b 出最小可用版）

```
 最近刪除（30 天）
 ┌──────────────────────────────────────────────────────────────┐
 │ 任務「刷牙」        媽媽的 iPhone · 10/02 08:12          [復原] │
 │ 小孩「沛沛」        媽媽的 iPhone · 延遲發布中（剩 18 小時）[撤銷] │
 │ 小孩「小倢」        媽媽的 iPhone · 等你決定 →                    │
 │ 成長紀錄 2 筆       媽媽的 iPhone · 09/30                 [復原] │
 │ 約定「晚睡」        媽媽的 iPhone · 09/12   完整資料存在「Austin 的 iPhone」（反灰） │
 │ 獎勵「看卡通」      媽媽的 iPhone · 09/20   已復原 09/21（反灰）  │
 └──────────────────────────────────────────────────────────────┘
 完整資料只存在偵測到刪除的那台裝置，30 天後自動清除。日記不在同步範圍內，復原小孩救不回日記。
 家裡若有還沒更新到 1.16 以上的裝置，發布後那台會立刻永久刪除小孩的紀錄（§5.5 第 4 項：偵測到舊版寫入者才顯示）。
```

- 同一實體多筆紀錄（例如刪了又復原又被刪）以 `deletedAt` 倒序各自一列；「成長紀錄 2 筆」是同一位成員同一分鐘內多筆 growth 的視覺合併，動作各自執行。
- `starsClamped` 紀錄不在這個清單（它是 PR7 的「星星不足」卡片）。
- 復原／撤銷按下：先 `ParentPINProof.verify`（既有 PIN 輸入元件），拿到憑證才呼叫模型；按鈕立刻 disable，失敗顯示 `errorMessage`，不自動重試。

### 8.3 橫幅

- 總覽頁 `DashboardView`（:89-104 那一組）在 `PendingChildDeletionCard` 之前放 `memberDeletionBanner`：「媽媽的 iPhone 刪除了 2 項，可在「最近刪除」復原」，點擊進清單，右上關閉。
- 來源：`creatorNewDeletionBanner` 在 `noteCreatorRound` 由「這一輪 `detected` 中 decision == nil、鍵不在 `seenBanners`」算出，依 `byLabel` 分組；關閉時 `markBannerSeen(keys)`。已決定過的（含別台決定、由 log 的 decision 得知）不再顯示；同一筆只顯示一次，不隨每輪重算重現（§5.3「已決定過的不再顯示」加上「看過的不再顯示」）。
- 延遲中的小孩另有一行：「『沛沛』將在 18 小時後從全家刪除（媽媽的 iPhone 發起），可在「最近刪除」撤銷」，倒數每次進前景更新。

---

## 9. 風險與怎麼用測試釘住

### 9.1 最容易「誤刪」（F4／F16）的三個地方

| # | 風險 | 怎麼發生 | 怎麼釘住 |
|---|---|---|---|
| 1 | **延遲中的標記漏進 `Family.tombstones`** | 剝除只做在第一次嘗試、衝突重試沒做；或到期的合成快照沒被 `normalized` 去重而帶了舊 `deletedAt`；或別台讀到 ext held 沒剝 | `HeldChildDeletionTests.testHeldTombstoneNeverReachesFamilyTombstonesOrCanonical`：注入 2 次衝突，三次 `build` 之後 `family.tombstones` 沒有那筆、`savedFields.dataJSON` 沒有、`extHeldTombstonesJSON` 有；第二台建立者裝置讀同一筆記錄後同樣沒有。原始碼比對：`mergeRemoteChain(` 的引數是 `chain`（剝過的），`performCreatorSync` 內沒有 `plan.chain` 直接傳入 |
| 2 | **到期重蓋時間戳把家長剛撤銷的小孩又殺掉** | A 台按［撤銷］並發布（X.updatedAt＝撤銷時間、log 的 decision=revoked、ext held 已無 X）；B 台若照**本機**清單合成 `restamped = max(tombstoneAt, now)`，會比撤銷時間新 → 再次判死、park，撤銷等於沒發生 | 規則：合成只對「§6.3 以記錄重建之後本機 held 仍有」的項目做（記錄 held 沒有 X、log 有 revoked → 丟掉並補 decided），§3.3 的順序（讀記錄 → 重建 held → 偵測 → takeDue）用原始碼比對釘死。`testRevokeOnOneDeviceBeforeExpiryOnTheOtherEndsWithTheChildAlive`：A 台撤銷發布 → B 台到期那一輪不 park、`decisions` 補了 revoked、X 活著。**已知競態**：B 台在 A 台的撤銷落地前就讀了記錄並到期，會 park 並把標記發布到 canonical，A 台重試時也被 park——不會靜默遺失（兩台都出卡片、按［保留］即回來），但家中的 1.13 裝置會在這個窗口硬刪 X（§5.5 的一般限制）。寫進設定頁說明，不另做鎖 |
| 3 | **復原時認領到同名小孩** | `apply` 的同名回退（P4）：本機有新建的「沛沛」→ 復原快照的「沛沛」認領它、改寫 id、把 vault 的指派與實例灌進去 | `RecentDeletionsModelTests.testRestoreRefusesWhenAChildWithTheSameNameExists`：先建同名小孩，復原回錯誤、store 一列都沒變；正向對照：改名後復原成功、`profiles.count` 多 1 且 id ＝ vault 的 id |
| 4 | **決定的容許窗太寬，擋掉真正的新刪除** | (id, kind) 配對＋5 分鐘：成員在［保留］之後超過 5 分鐘再刪一次 → `deletedAt` 超出容許 → 新刪除（正確）；5 分鐘內再刪 → 被當成同一筆而忽略 | `CreatorDeletionDetectorTests.testASecondDeletionAfterTheToleranceWindowIsNew` 與 `…WithinTheWindowIsNot`；P3 快錶情境：`deletedAt` 每輪爬升 3 分鐘、共 5 輪 → 只記 1 筆、只 park 1 次 |

### 9.2 最容易「漏記」（F3）的三個地方

| # | 風險 | 怎麼發生 | 怎麼釘住 |
|---|---|---|---|
| 1 | **日誌寫在合併之後、或重試時重算** | 掛點沒搬（P7）；或 `record` 失敗仍然合併 | 原始碼比對：`deletionStore.record(` 的 index < `mergeRemoteChain(` 的 index；`testJournalWriteFailureSkipsTheMerge`：注入寫檔失敗（目錄設成檔案），斷言本機實體沒被刪、`savedFields.isEmpty`、診斷含 `deletion-journal-write-failed`；`testConflictRetryRecordsEachDeletionExactlyOnce`（路線級，兩次衝突、成員刪 3 項 → 記錄 3 筆、journal 清空、vault 3 個檔） |
| 2 | **鍵不穩定** | `deletedAt` 帶毫秒經 ISO8601 一來一回不相等 → 永遠清不掉、每輪再寫一份；或 planner 去重用不同的鍵 | `PendingPublishJournalTests.testKeySurvivesTheWireRoundTrip`（encode → decode → 鍵相等，含 `starsClamped`）；`CreatorPublishTests.testDeletionLogIsDeduplicatedByKeyAndTheRecordWins`（記錄與 journal 同鍵 → 一筆、`decision` 以 journal 非 nil 者覆蓋） |
| 3 | **偵測器看不到會被合併殺掉的實體** | `preRound` 在合併之後取；或小孩的時鐘漏傳 `localActivity`（只有日記有活動的小孩：合併留下、偵測記成刪除＝假橫幅；反過來漏傳到合併就是誤刪） | `testDetectorAndMergeAgreeOnEveryKind`：對七種 kind 各造「殺得掉」「殺不掉（實體較新）」兩組，斷言 `detector.newDeletions` 非空 ⇔ `merge` 的對應 delete*／deactivate* 集合非空；小孩另加「只有日記有活動」對照組。負向對照：把 `localActivity` 傳 `[:]` 這一組就紅 |

### 9.3 最容易「重複提示」的三個地方

| # | 風險 | 怎麼發生 | 怎麼釘住 |
|---|---|---|---|
| 1 | **成員記錄每輪都帶同一筆標記** | canonical 沒有那筆標記（延遲中、或已保留）→ 每輪都是候選；只靠 DecidedDeletions 擋，別台做的決定這台不知道 | `testKeptDeletionDoesNotBannerAgain`（§11.1 表：保留後下一輪不跳橫幅）；`testDecisionMadeOnAnotherCreatorDeviceIsHonoured`（A 台保留並發布 → B 台下一輪不記、不出橫幅：靠 `known.logged` 的 decision） |
| 2 | **commit 中斷讓紀錄重複** | P8 | §9.2 第 2 列的去重測試＋`testCommitKilledBeforeJournalClearDoesNotDuplicateTheLogNextRound`（用 `RecordingJournal` 模擬 clear 沒發生，再跑一輪，記錄仍是 1 筆） |
| 3 | **橫幅隨每輪重算重現** | `creatorNewDeletionBanner` 從 `creatorDeletionLog` 全量推、沒有 seen 集合 | `RecentDeletionsModelTests.testBannerShowsOnceUntilDismissedAndNeverForDecidedEntries`；快錶情境（P3）合併後只出 1 次橫幅 |

### 9.4 既有測試的影響

| 測試 | 影響 | 處理 |
|---|---|---|
| `CreatorRouteTests.testConfirmingTheDeletionDropsTheParkedBaselineButKeepsHeldEventsForExpiry`、`testTheDeletingDeviceDropsAStashAnotherDeviceCarriedForward`（a557d0e） | **期望翻轉**：按［刪除］後暫存不再立刻消失，而是留到 vault 過期（P2） | 改成「刪除後仍帶 30 天；把時鐘撥到 31 天後（或刪掉 vault 檔）再跑一輪才丟」。planner 級的 `testStashOfAChildThisDeviceRecognizedLastRoundIsDroppedOnceHeIsGone` 不受影響（`parkedChildIds` 是輸入） |
| `MemberMergeGateTests.testNoOpDetectorReportsNoNewDeletionsIn`、`testCandidateTombstonesAreMemberMinusCanonical`、`testTombstoneAlreadyOnCanonicalIsNotACandidate` | 協定簽名多兩個參數 | 只改呼叫；語意不變 |
| `CreatorRouteTests.testCreatorSyncBodyKeepsTheStructuralGuarantees` | `performCreatorSync` 重排 | 既有釘點全部保留；新增 `deletionStore.record(` 在 `mergeRemoteChain(` 之前、`HeldTombstoneFilter.strip(`、`vault.prune(` 三個釘點 |
| `CreatorPublishTests.testJournalSurvivesTheConflictAndIsClearedOnceAfterSuccess`、`testClampedStarsAreRecordedInTheDeletionLog` | 去重與 `publishedAt` 填值 | 前者不變；後者多斷言 `deletedAt` 是整秒、`publishedAt` 非 nil |
| `FamilyRecordExtrasTests.testDeletionLogPruning`、`testHeldTombstoneDueDate` | 不變 | — |
| `CloudKitSyncServiceBehaviourTests.testSwitchOffNeverTouchesAnyOfTheNewRecordTypes` | 加兩條檔案不存在的斷言 | — |
| `MemberDepartureTests`（原始碼比對 `clearLocalSyncState` 三個呼叫點） | 函式內多清 `<code>.deletions.json` 與 `DeletionVault/<code>/`，呼叫點不變 | 加一條「清完兩樣都不存在」 |
| `MergeSemanticsTests`、`SnapshotMergeTests`、`CanonicalWinsTests` | 合併引擎一字不改（`wholeSeconds`／`localDiaryActivity` 本來就是 internal，直接用） | 續綠 |
| `StarSimulatorTests`（2,000 序列） | 模擬器目前 `actDeleteChild` 是立即刪；延遲與 vault 對星星記帳正交 | 模擬器以 `heldHours=0` 跑，維持既有 2,000 序列；另加 `actRestoreFromVault`（＝現有 `actRestoreChild` 的語意：B 從暫存補回）與 `actDeleteChildHeld`（24 小時後才進 `deletedChildIds`，期間事件照常套用）各一個動作，種子固定跑 200 序列 |

---

## 10. 新增檔案與測試清單

**新檔（產品碼 4 個）**

| 檔案 | 內容 |
|---|---|
| `Services/FamilyCloud/CreatorDeletionDetector.swift` | `KnownDeletions`、`DetectedDeletion`、`CreatorDeletionDetector`（純）、`HeldDeletionPolicy`（純）、`HeldTombstoneFilter`（純）、`FamilySnapshotData.tombstonesOnly(_:)` |
| `Services/FamilyCloud/PendingPublishJournal.swift` | `CreatorDeletionStore`（journal／decisions／held／seenBanners，一個檔、fsync）、`DeletionKey` |
| `Services/FamilyCloud/DeletionVault.swift` | `DeletionVault`（目錄、save／load／prune／childIds(within:)）、`VaultPayloadBuilder.slice`（純）、`VaultFile` |
| `Services/FamilyCloud/RecentDeletions.swift` | `RecentDeletionsModel`（列狀態、`restore(_:proof:)`、`revoke(_:proof:)`）、`CreatorDeletionHooks.noteDecision` |

**改動的既有檔案**

| 檔案 | 改動 |
|---|---|
| `Services/CloudKitSyncService.swift` | `build` 重排（§3.3）；`parkedChildIds` 兩處改成 ∪ vault；回合開頭 `vault.prune`；三個 `@Observable` 欄位；正式 init 換 `CreatorDeletionDetector()`／`CreatorDeletionStore.default()` |
| `Services/FamilyCloud/MemberMergeGate.swift` | `CreatorDeletionDetecting` 簽名；`NoOpDeletionDetector` 留給測試 |
| `Services/FamilyCloud/CreatorPublishPlanner.swift` | 刪除紀錄鍵去重＋`publishedAt`＋整秒；`starsWritten(…)` 多 `expiredChildIds`；`CreatorRoundContent.heldTombstones` 由呼叫端一律填值 |
| `Services/FamilyCloud/FamilyCloudTypes.swift`、`FamilyCloudGateway.swift`、`AppConfigSwitch.swift` | `heldChildDeletionHours: Int64?`；`AppConfigCache.lastKnownHeldHours` |
| `Services/PendingChildDeletion.swift`、`Views/Parent/SettingsView.swift` | `keep`／`confirmDelete` 加 `CreatorDeletionHooks.noteDecision`（存在性檢查守門）；設定頁加列 |
| `Services/FamilyCloud/MemberDeparture.swift` | `clearLocalSyncState` 多清兩樣 |
| `Views/Parent/DashboardView.swift`、新增 `Views/Parent/RecentDeletionsView.swift` | 橫幅與最小可用清單（§8） |

**測試（新檔 5 個、既有擴充見 §9.4）**

- `CreatorDeletionDetectorTests`：七種 kind 的 (A)；(B) 的四個集合各一；容許窗；快錶爬升；與 `merge` 的一致性對照。
- `PendingPublishJournalTests`：原子寫入、鍵穩定、`clear` 只清指定、decisions 與 held 區段、`clear(code)`。
- `DeletionVaultTests`：切片（每種 kind）、30 天修剪、`childIds(within:)`、小孩檔重寫保持 `vaultRef`、`canonicalStars` 來源。
- `HeldChildDeletionTests`（路線級）：不進 `Family.tombstones`／canonical；到期 park＋卡片；撤銷；兩台一致性；時數 0 立即；缺欄位＝24。
- `RecentDeletionsModelTests`：列狀態六種；復原每種 kind；星星種子＝暫存、無種子走 `restore:` 事件且冪等；同名拒絕；PIN 憑證型別；橫幅一次性。
- 三機腳本（PR9 的 TWO_PHONE_TEST_1.17.md）第 6、7、18 步就是這個 PR 的驗收步驟。

---

## 11. 要 Austin 拍板的四件事

> **已拍板（2026-09-23）：四件都照建議採用。** 已同步 SYNC_1.17_SPEC.md §5.3 與 §9 F23。


1. **按［刪除］後暫存留 30 天**（§5.3、P2）：小孩的星星三個數字在 `_world` 可讀的記錄上多留 30 天（F23 的延伸），換來 vault 復原時基準不從 0 起算。不接受的話，復原一律走 `restore:` 事件（§7 的 F24 分支），代價是這台 outbox 裡指到他的事件要扣掉、算法多一層。
2. **到期時重蓋標記時間戳**（§6.4）：延遲期間的活動不會撤銷刪除，只有家長按［撤銷］才算。另一個選項是沿用原始時間戳（活動即撤銷，靜默）。
3. **`heldChildDeletionHours` 缺席＝24**（§6.1、P5）：需要把 PR3 的 DTO 欄位改成 optional；Console 上的 `appconfig-v1` 也建議明確填 24。
4. **6b 出最小可用的清單與橫幅**（§8）：沒有入口就沒辦法在三機實測按到復原與撤銷；三語文案、VoiceOver 與版面打磨留 PR7。若要嚴格照 §12 分工（畫面全在 PR7），6b 只出 `RecentDeletionsModel` 與一個 Debug 用的清單。
