# 1.17 同步第 6a 個 PR：建立者路線（合併與星星）設計

> 依據：SYNC_1.17_SPEC.md §3.2、§3.4、§4.3、§4.4、§4.5、§4.6、§4.7、§4.8、§7.3、§8、§9（F1／F2／F5／F15／F17／F18）、§11.1、§12 第 6a 列。
> 前提：PR3（gateway／開關／ext 欄位）、PR4（StarEventLedger／Outbox／Recorder＋StarSimulator）、PR5＋5b（MemberRecordStore／LegacyChangeScanner／canonicalWins／成員路線）都已合併，HEAD＝ebc0189。
> 行號一律以本 worktree 的 HEAD 為準。

---

## 0. 這個 PR 的一句話與四條鐵則

**一句話：** 讓「釘住的建立者＝自己、而且記錄的建立者也＝自己」的那台裝置，把各成員記錄的內容合併進本機、把星星事件以伺服器值為基準套用一次，然後把兩者**在同一次條件寫入**發布回 `family-<code>`。

**鐵則（每一條都要有一個機器可驗證的對應物）：**

| 鐵則 | 機器可驗證的對應物 |
|---|---|
| 開關關閉時行為與 1.16 逐行相同 | `noteFamilySyncGate` 仍然是同步函式；新增的建立者分支只在 `gate.effectiveOn \|\| creatorStateWrite != nil` 時才拿得到 `me`；`testSwitchOffNeverTouchesAnyOfTheNewRecordTypes` continue 綠燈（含新增的 `fetchMemberRecords`／`queryMemberRecords` 零呼叫斷言） |
| 星星基準一律伺服器值 | 型別層面已經由 `ServerBaseline`／`ServerDecodedSnapshot` 擋住（StarEventLedger.swift:243-306）。PR6a 只准用 `ServerBaseline(serverSnapshot:)`，而且**衝突重試時要用新的伺服器記錄重新建一次** |
| 先寫成功再改本機 | `performCreatorSync` 裡「寫本機 store 的星星」只有一個呼叫點，而且在 `saveFamilyRecord` 成功之後；原始碼比對測試釘住「`applyStarsToLocalStore` 的呼叫點在 `saveFamilyRecord` 之後、而且只有一個」 |
| 每一份成員記錄合併前都呼叫 `mayStillMerge` | 疊合迴圈第一行就是 `guard Self.mayStillMerge(...) else { break }`；原始碼比對測試釘住這一行 |

---

## 1. 現況邊界（讀過的程式碼，設計以此為準）

- `CloudKitSyncService.performSync`（CloudKitSyncService.swift:296-457）目前的分流在 :350-358，`case .creator: break` 之後就落回 1.16 的 read-merge-write 迴圈（:359-441）。**本 PR 只動這個 `break`**，1.16 那一段一個字都不改。
- `performMemberSync`（:556-733）是成員路線的完整樣板：閘門 → 版本探測 → `mergeRemote` → 名單 → 記錄 → 啟用 → 重算 → 匯出 → 條件寫入。建立者路線的骨架照抄它的形狀（早退、`mayStillMerge`、race guard、診斷欄位），差別在「寫的是 family-`<code>`、而且回 true」。
- `recalculateLocalStars`（:734-818）已經是 §4.3 第二段（顯示值）的正式實作，建立者路線**不重寫一份**：步驟 7 的本機寫回共用同一個函式，只是輸入從 `displayValues` 換成「這一輪真的寫出去的 V」。
- `StarEventLedger.apply`（StarEventLedger.swift:515-595）已經把 §4.3／§4.4 的全部規則做完（過濾七道、加法、全勤暫存器、夾到 0、星星時鐘前推），而且每一筆候選事件一定落在 `StarApplyResult` 的某一個桶子裡。**PR6a 不准在 ledger 外面自己加減星星。**
- `FamilyRecordExtras`（FamilyRecordExtras.swift:18-247）已經有全部 ext 欄位的編解碼、`hash(ofDataJSON:)`、`wasLastWrittenByLegacyApp`、`decideEpoch`、`prune`。`encodedFields()` 的規則是「只產生 `Key.all` 裡的 key，不在字典裡的欄位不會被寫」——發布時把它的輸出和 1.16 的四個 key 合併成同一份 `fields` 就是 §4.4 I2 要的「同一次條件寫入」。
- `FamilyRosterPayload`（FamilyRecordExtras.swift:519-554）只有 DTO，沒有狀態機（註解寫明「狀態機在 PR6a 的 `FamilyRoster`」）。
- `MemberSnapshotCodec.rebuilt`（MemberRecordStore.swift:413-538）已經是「約 20 個 `let` Date 欄位整份重建」的那份 with 函式，對外入口是 `clampingTimestamps(_:to:)`。**(e) 時鐘夾限不必再寫一份**，只要換一個上限值。
- `SnapshotMergeService.merge(local:remote:localActivity:mode:)`（SnapshotMergeService.swift:115-127）是純函式；`mergeRemote`（:1341-1361）＝匯出本機 → merge → apply → 維護 `PendingChildDeletions`。
- `AppConfigReader`（AppConfigSwitch.swift:209-274）**到現在還沒有任何呼叫點**，`noteFamilySyncGate` 傳 `debugOverride: nil`。開關的接線落在本 PR（§7 說明為什麼一定要在這裡）。
- `StarEventRecorder.activate/deactivate`（StarEventRecorder.swift:289-315）的建立者呼叫點也還沒接。
- 測試側：`FakeFamilyCloudGateway` 已經支援 `setDelay`（重入測試）、`setConflicts`、`setErrorOnce`、`fetchMemberRecords`／`queryMemberRecords`、`setMemberRecord`。`StarSimulator.syncCreator`（StarSimulator.swift:1115-1242）已經是建立者路線的**行為模型**：PR6a 的實作要和它逐項對得上，對不上的一方就是錯的。

---

## 2. §3.2 的八個步驟逐條對照

```
 performSync（開關開、pinned == 自己、記錄建立者 == 自己）
 ┌──────────────────────────────────────────────────────────────────────────┐
 │ 1 閘門        既有 :302-322（tombstone／FamilySyncGate）      ← 不動      │
 │ 2 讀 + 基準   既有 fetch :325-334 ＋ 新的 ServerBaseline／preRound 快照   │
 │ 3 讀成員      新：FamilyRoster 挑名單 → 批次讀 5 筆 → 背景解碼           │
 │ 4 合併關卡    新：MemberMergeGate (a)–(i)，疊好後只 apply 一次           │
 │ 5 套用事件    新：StarEventLedger.apply（base＝步驟 2 的 B）             │
 │ 6 發布        新：CreatorPublishPlanner → 一次 saveFamilyRecord          │
 │ 7 成功之後    新：寫本機星星、清 outbox、更新 AppliedMirror、清 journal   │
 │ 8 return true 既有語意（TravelShareEngine.swift:76 靠它選 owner）        │
 └──────────────────────────────────────────────────────────────────────────┘
```

### 步驟 1：閘門

**不動。** `performSync` :302-322 的 `FamilySyncGate.allows`、`remoteDeletionStatus`、`cleanUpMemberRecordAfterFamilyDeletion`、`drainMemberRecordCleanupQueue` 全部在分流之前，建立者路線共用。
唯一補充：建立者**自己**沒有成員記錄，`cleanUpMemberRecordAfterFamilyDeletion` 對它是 no-op（`MemberSyncState` 的 `role` 是 `creator`，但 `retireMine` 會先 `locateMine`，找不到就進不了刪除）——為了不多打一個網路呼叫，`cleanUpMemberRecordAfterFamilyDeletion` 加一行 `guard state.role != FamilySyncRoute.creator.diagnosticName`。

### 步驟 2：讀 family-`<code>`、版本探測、基準、本輪快照

沿用 :325-334 讀回來的 `serverRecord`，接著**新增四件事**（順序固定）：

```swift
// 2a 版本探測與解碼：語意逐字照 1.16（和 performMemberSync :568-578 同一段）
guard let data = record.dataJSON else { throw SyncError.invalidData }
if SnapshotVersionProbe.isFromNewerApp(data) { syncBlockedNeedsUpgrade = true; return false }
guard let decoded = ServerDecodedSnapshot(serverRecord: record) else { /* 無法解析：不動、不寫 */ }

// 2b 基準 B：這一輪不再改變（§4.3）。dataJSON 沒有、但 extStarsWritten 還記著的小孩
//    （等家長決定刪除的 parked 小孩）從那裡補回（§5.5；在 2d 的 §4.6 還原之後做）
let baseline = ServerBaseline(serverSnapshot: decoded).merging(recorded: extras.starsWritten)

// 2c 本輪開始前的本機快照（(h) 的比對基準；**衝突重試之間不可以重取**）
let preRound = FamilySnapshotData(from: family, profiles: visible, hiddenChildIds: pending)

// 2d ext 檢查：epoch 決策（§4.6）、extSyncState（§7.3）、extDataHash（§4.7 偵測留 6b）
let epochDecision = FamilyRecordExtras.decideEpoch(
    current: extras.epoch, recordHasDataJSON: record.dataJSON != nil,
    extSyncState: extras.syncState, configGeneration: verifiedConfig?.generation)
```

然後照 1.16 做 `mayStillMerge` → `mergeRemote(canonical)`。

- **`decoded` 一份到底：** `mergeRemote` 吃的 `remote` 就用 `decoded.snapshot`，不要再 `JSONDecoder` 解一次（§3.2「效能」那段明寫；`ServerDecodedSnapshot.snapshot` 是可讀的，PR4 就是為此開的）。
- **`preRound` 為什麼要在 `mergeRemote` 之前取：** (h) 的判定是「這個標記真的會殺掉本輪開始前的本機實體」。`mergeRemote` 會把 canonical 的標記先套用一輪，之後再取快照就看不到被 canonical 殺掉的實體，成員發起的刪除會被誤判成「沒有新刪除」而漏記。
- **§4.6 的還原：** `epochDecision == .create(_, .extrasLostToLegacyRebuild)` 時，先把本機 `AppliedMirror` 的 A、已決定集合、**以及全勤暫存器**聯集回 `extras`（暫存器是模擬器對規格的補充，StarSimulator.swift:1483-1486：不還原暫存器的話，同一天後續的 bonusset 會拿 0 當基準再加一次），名單全部退回 pending，並設 `creatorExtrasRebuilt = true` 讓 PR7 出卡片。

### 步驟 3：讀成員記錄

```
 名單（extRosterJSON）
   ├─ status == removed              → 不讀
   ├─ status ∈ {active, pending}     → 收進待讀清單（上限 20 筆，依 lastSeenAt 由舊到新）
   └─ 需要時跑發現查詢（§3.4，10 分鐘節流）
 待讀清單 → 每批 5 筆 fetchMemberRecords（強一致）
   ├─ .missing  → 名單標記「記錄已不在」（不刪名單，交給 PR7 的 UI）
   ├─ .failed   → 這一位這一輪略過，記 diagnostic，下一輪再讀
   └─ .found    → 進 step 3a 的跳過判定
```

**3a 跳過判定（這是效能的主力，也是一個容易造成星星遺失的坑）：**

| 條件 | 規格寫法 | 本設計採用的寫法 | 理由 |
|---|---|---|---|
| `recordChangeTag == absorbedTag` | 「整筆跳過，不解碼」 | **只跳過 dataJSON 的解碼與內容合併，`starEventsJSON` 照常解** | 上一輪可能因為 `refusedAtCapacity`／`heldForMissingChild`（小孩還在等家長決定刪除）把事件留下來沒套用；整筆跳過的話，這些事件要等成員 30 天後的強制重寫（§3.1 步驟 7 例外）才會再被看到＝最長 30 天的星星延遲。事件 JSON 每筆約 150 B、通常少於 100 筆，解它的成本可以忽略 |
| `state == idle` | 同上 | 整筆跳過（含事件） | `idle` 的成立條件本來就含「沒有未決事件」（§3.1 步驟 6d），所以不會漏 |

**3b 發現查詢（§3.4）：** 見 §3.3。
**3c 背景解碼：** 見 §6.1。

### 步驟 4：`MemberMergeGate` 九道關卡 → 疊好 → 只 apply 一次

見 §4。這一步結束時，本機 store 已經含了所有成員的內容，**但星星群組沒有被任何成員的值改動過**（(g) 中和）。

### 步驟 5：套用星星事件

```swift
let candidates =
      creatorOutbox.map { DatedStarEvent(event: $0, serverSeenAt: now) }          // 建立者自己的
    + prepared.flatMap { m in m.events.map { DatedStarEvent(event: $0, serverSeenAt: m.modificationDate) } }
let result = StarEventLedger.apply(StarApplyInput(
    base: baseline,                       // ← 步驟 2 的 B，永遠不是合併後的本機值
    candidates: candidates,
    applied: extras.applied, decided: extras.decided, register: extras.dailyBonus,
    epoch: epoch,
    approvedOldGenerationIds: approvals.ids(forEpoch: epoch),
    retentionDays: budget.retentionDays,  // §2.3 的容量階梯
    now: now,
    knownChildIds: knownChildIds,         // 合併之後、匯出快照裡的小孩（＝ V 的落點；不含 PendingChildDeletions）
    clockPolicy: .advanceWhenChanged,     // ← 建立者上傳用
    calendar: .current))
```

- `serverSeenAt` 一律取**成員記錄的 `modificationDate`**，不取事件的 `at`（§4.4 I3）。建立者自己 outbox 的事件用 `now`（和 `StarSimulator.computeCreatorApply` 一致）。
- `knownChildIds` **不含** `PendingChildDeletions`，從**合併之後的匯出快照**推（`CreatorRoundContent.knownChildIds`），不是 (g) 的 `localStars.keys`：等家長決定刪除的小孩不在匯出快照裡，V 沒有他的落點（`overwritingStars` 只覆寫快照裡有的、步驟 7 跳過 PendingChildDeletions），所以他的事件要留成 `heldForMissingChild`（I5）、不進 A，家長按［保留］後下一輪再套用。含進去的後果（驗收發現）：事件套進 V、id 進 A、值沒地方落，成員端看到 id 在 A 就清掉 outbox，那幾顆星永遠遺失。
- 這一步**只算值，不碰本機 store**（§3.2 步驟 5 最後一句）。

### 步驟 6：匯出、覆寫星星、更新 ext、一次條件寫入

```swift
var snapshot = FamilySnapshotData(from: family, profiles: family.profiles ?? profiles)  // 1.16 原樣
snapshot = CreatorPublishPlanner.overwritingStars(snapshot, with: result.values)
let jsonData = try JSONEncoder.snapshotEncoder.encode(snapshot)
var next = extras
next.applied.insert(result.newlyApplied)              // A（I1 單調）
next.decided.record(approvedAndApplied, .applied, day: today)
next.dailyBonus = result.register
next.roster = roster.absorbing(mergedTags, at: now)   // 只有真的合併過的 active 成員才更新 absorbedTag
next.deletionLog = DeletionLogEntry.pruned(next.deletionLog + journal.entries + clampEntries)
next.heldTombstones = heldAfterThisRound                // 6b 填；6a 原樣搬運
next.dataHash = FamilyRecordExtras.hash(ofDataJSON: jsonData)
let written = starsWritten(of: snapshot,                      // §4.7：快照裡的小孩照快照
                           carrying: parkedChildIds,          // §5.5：這台 park 的小孩帶 B 裡的值
                           recorded: extras.starsWritten,     // §5.5 續帶：記錄上既有、這台不認得的原樣帶
                           recognized: mirror?.recognizedChildIds ?? [],   // 認得卻沒了的＝這台刪掉的 → 丟
                           from: baseline)                    // 來源限定 ServerBaseline
next.starsWritten = written.entries
next.epoch = epoch
next.syncState = stateToWrite ?? extras.syncState
next.writer = "\(appVersion)(\(build))|\(deviceIdentifier)"
next.prune(now: now, retentionDays: budget.retentionDays)

var fields = next.encodedFields()                      // 只含 Key.all
fields["familyCode"] = .string(code)                   // 1.16 的四個 key，同一份 fields
fields["dataJSON"]   = .data(jsonData)
fields["updatedAt"]  = .date(now)
fields["deviceName"] = .string(deviceIdentifier)
_ = try await gateway.saveFamilyRecord(base: serverRecord, name: recordName, fields: fields)
```

**覆寫星星的規則（寫成 `overwritingStars`，純函式，單獨測）：**

```
 for child in snapshot.children:
     if let v = result.values[child.id] → currentStars/totalStarsEarned/starsUpdatedAt 全部換成 v
     else                                → **保留匯出值，不要寫 0**
```

`else` 這一條是強制的：`StarApplyResult.values` 是從 `base.values` 長出來的，**canonical 還沒有的小孩（建立者剛建、還沒上傳過一輪）不會出現在裡面**；照「缺就是 0」寫的話，新建小孩上傳的第一輪就把他既有的星星洗成 0（F2）。

**衝突重試（`serverRecordChanged`）：**

```
 收到 serverRecordChanged（error.serverRecord 帶較新的那一版）
   丟掉：步驟 5 的 result、步驟 6 的 fields
   保留：步驟 3 讀回來的成員 DTO（不重讀）、preRound 快照、PendingPublishJournal、approvals
   重做：步驟 2 的 baseline/extras（**用新的 serverRecord**）→ 步驟 4 的疊合與 apply
        → 步驟 5 → 步驟 6，最多 Self.maxConflictRetries（2）次
```

- **一定要用新的 `serverRecord` 重建 `ServerBaseline`。** 沿用第一次的 B 再把事件加一次 ＝ F1 的教科書寫法。這一條有專門的測試（§8.1 風險 1）。
- **`preRound` 不可以重取**：重試時本機已經被第一次的 apply 改過，重取會讓 (h) 算出「沒有新刪除」而漏記刪除紀錄（F3）。
- **`PendingPublishJournal` 不可以清**：它是持久檔案，只有在「這一輪的 `saveFamilyRecord` 真的成功」之後，才把「已經寫進 `extDeletionLogJSON` 的那些項目」移除（步驟 7）。

### 步驟 7：寫入成功之後（順序固定，每一項都只有一個呼叫點）

```
 1. applyStarsToLocalStore(result.values)        ← 本機 store 的星星，用同一個 starsUpdatedAt
 2. creatorOutbox.remove(ids: result.appliedOrder ∪ 這一輪被 decided 收掉的)
 3. AppliedMirror.save(epoch:applied:decided:register:starsWritten:carriedForward:)
                                                 ← starsWritten 一起鏡；carriedForward＝其中續帶的（§5.5）
 4. journal.clear(written)                       ← 只清這一輪真的寫出去的
 5. approvals.clear(appliedIds, epoch:)
 6. lastSyncTime = now；memberUploadNotAllowed = false
```

- 第 1 項共用既有的 `recalculateLocalStars` 的寫回段（把它拆成 `applyStarsToLocalStore(values:children:)`），**包含 §4.8 的保護**：被判定為「無法解釋」的小孩這一輪照樣不覆蓋（F18）。
- 第 1 項和第 2 項之間 App 被殺掉：下一輪 canonical 已含這些事件，`mergeEvents` 看到 id 在 A 就移除，重算結果正確（§4.5 第 4 列）。所以順序是「先改 store、再清 outbox」，不能反過來。

### 步驟 8：`return true`

只有 `saveFamilyRecord` 成功才 true，語意和 1.16 的 :218-235 相同；TravelShareEngine.swift:76 的 owner 選舉照舊。

---

## 3. `FamilyRoster`（新檔 `Services/FamilyCloud/FamilyRoster.swift`）

### 3.1 狀態機

```
                   發現查詢／批次讀看到新的 memberId
                                │
                                ▼
   （不在名單）──────────────► pending ──[家長按「允許」＋PIN]──► active
                                │                                   │
                                │[家長按「不允許」]                  │[家長按「移除」]
                                ▼                                   ▼
                             removed ◄──────────────────────────────┘
                                │
                                └─ 成員下一輪看到自己是 removed → 刪自己的記錄（PR5 已做）
```

- **狀態只有三個**，和 `MemberRosterStatus`（MemberRecordStore.swift:241-245）共用字串常數，不另外定義 enum 的 rawValue。
- **`removed` 是終點**：同一個 memberId 再出現也不會自動回到 pending（避免被移除的人靠重寫記錄刷回名單）。要讓他回來，PR7 的 UI 提供「重新允許」，等於把狀態直接設成 pending 並清掉 `decidedAt`。
- **pending 不合併內容、不套用事件**，但要記 `lastSeenAt`（§3.2 步驟 4a）。
- 狀態轉移只由三個入口發生：發現（→pending）、家長決定（→active／removed）、建立者「移除成員」（→removed）。**合併流程本身永遠不改狀態**，只改 `absorbedTag`／`lastMergedAt`／`lastSeenAt`／`label`。

### 3.2 `absorbedTag`

```
 absorbedTag ＝「這台建立者上一次真的把這一位的 dataJSON 合併進本機時，那一版記錄的 recordChangeTag」
```

- **只有這一輪真的通過九道關卡、而且真的被疊進 merge 的 active 成員才更新**（§3.2 步驟 6 明寫）。被 (b) schemaV 擋下、(d) 時效擋下、或只解了事件沒合併內容的，一律不動 `absorbedTag`——否則那一位的內容會被永久跳過。
- 寫入時機是**步驟 6 的同一次條件寫入**。寫入失敗就不更新，下一輪重來（多做一次合併是冪等的，少做一次會漏資料）。

### 3.3 發現查詢的節流與上限（§3.4）

| 項目 | 值 | 存放位置 |
|---|---|---|
| 週期 | 10 分鐘 | `MemberDiscovery.<code>`（UserDefaults：`lastQueryAt`、`lastUnknownCount`、`lastOverflowAt`） |
| 強制跑一次 | 建立者打開設定頁「家庭成員」、手動同步（`sync(mode:)` 的 `force`） | 同上 |
| `resultsLimit` | 20 | `MemberRecordStore.queryLimit` 已經是 20，共用 |
| 一輪最多新增 pending | 5 | 常數 `FamilyRoster.maxNewPendingPerRound` |
| 名單總量上限 | 40 | 超過就不再新增，設 `rosterFull` 旗標 |
| 「代碼可能外流」 | 不在名單上的結果 ≥ 20（＝ 查詢被 limit 截斷） | 設 `discoveryOverflow` 旗標，**這一輪一個 pending 都不加**（避免名單被灌爆、記錄被撐大） |

- 節流的 key 是**家庭代碼**，不是裝置：換家庭要重新計時。
- 查詢失敗（`serverRejectedRequest`＝F9 索引沒部署／離線）**不更新 `lastQueryAt`**，但要進 `memberRecordDiagnostic`，不然索引壞掉時會變成每 10 分鐘安靜地失敗一次。
- 查回來的每一筆都先過 `MemberRecordPlanner.verifyIdentity`（三者一致），不過的整筆忽略（F10）。

### 3.4 `FamilyRosterPayload.Member` 要加一個欄位

```swift
var lastSeenAt: Date?   // 這一輪批次讀／發現查詢看到這筆記錄的時間（§3.2 步驟 4a、§3.5「久未同步」）
```

- **optional**：舊 payload 解出來是 nil，`Codable` 不會炸（`FamilyRosterPayload` 走 `JSONDecoder.snapshotDecoder` 的合成 init）。
- 「久未同步」的判定＝`lastSeenAt` 或記錄 `modificationDate` 距今 > 30 天（§3.5），顯示在 PR7。
- 加欄位會讓 `FamilyRecordExtrasTests` 的 roster 編解碼斷言多一個欄位，PR 說明要列出來。

### 3.5 API 形狀（純函式，不碰 gateway、不碰 UI）

```swift
struct FamilyRoster: Sendable, Equatable {
    private(set) var payload: FamilyRosterPayload

    init(_ payload: FamilyRosterPayload?)                    // nil → 空名單（第一次啟用）
    var mergeTargets: [FamilyRosterPayload.Member]           // status == active，依 lastSeenAt 由舊到新
    var fetchTargets: [String]                               // active ∪ pending 的 recordName，上限 20

    // 發現：回傳「真的新增了幾筆」與是否 overflow
    mutating func discovered(_ records: [MemberRecordDTO], now: Date) -> DiscoveryOutcome
    mutating func sawRecord(memberId: String, label: String?, at: Date)
    mutating func absorbed(memberId: String, tag: String?, at: Date)
    mutating func decide(memberId: String, status: String, at: Date)   // 家長的允許／不允許／移除
    mutating func resetAllToPending(at: Date)                          // §4.6 舊版重建 ext 之後
}
```

---

## 4. `MemberMergeGate`（新檔 `Services/FamilyCloud/MemberMergeGate.swift`）

### 4.1 形狀

```swift
/// 九道關卡中 (a)–(h) 的純函式部分。(i) 在呼叫端的迴圈裡（要碰 @MainActor 狀態）。
enum MemberMergeGate {
    struct Context: Sendable {           // 這一輪固定不變的東西
        var code: String
        var epoch: String
        var now: Date
        var thisSchemaV: Int64
        var localStars: [UUID: StarsValue]     // (g)：建立者本機的星星（含 PendingChildDeletions）
        // ledger 的 knownChildIds 不在這裡：從合併之後的匯出快照推（CreatorRoundContent.knownChildIds）
    }
    enum Verdict: Sendable, Equatable {
        case merge(PreparedMember)            // 內容合併＋事件套用
        case eventsOnly(PreparedMember, reason: SkipReason)   // (c) 舊世代、(d) 超過 60 天
        case skip(reason: SkipReason)         // (a)(b) 與身分不符
    }
    static func evaluate(_ prepared: PreparedMember, roster: FamilyRoster, in ctx: Context) -> Verdict
}
```

`PreparedMember` 是**背景解碼的產物**（§6.1）：`memberId`／`recordName`／`recordChangeTag`／`modificationDate`／`schemaV`／`epoch`／已經剝過旅行四欄與夾過時鐘的 `snapshot`／`events`。

### 4.2 九道關卡逐條

| # | 關卡 | 實作 | 失效方向 |
|---|---|---|---|
| (a) | 身分三者一致＋名單 status | `MemberRecordPlanner.verifyIdentity(record:code:me:)`（現成，MemberRecordStore.swift:631）。`me` 傳**建立者自己**的 userRecordName——`AppleIDRelation.resolvedName` 只有在值是 `__defaultOwner__` 時才會換成 `me`，而成員記錄不是這台建的，伺服器一定回實名，所以不會誤判。status 不是 active → `pending` 只 `sawRecord`，`removed` 直接 skip | 不一致 ＝ 整筆忽略（F10） |
| (b) | `schemaV` / `isFromNewerApp` | `prepared.schemaV > MemberRecordPlanner.schemaVersion` 或 `SnapshotVersionProbe.isFromNewerApp(dataJSON)` → `skip(.needsUpgrade)`，設 `creatorNeedsUpgradeForMember` 讓 PR7 提示 | 只略過這一位，不擋別人 |
| (c) | `epoch != extEpoch` | **內容照常合併**（`.merge`），但這一位的事件 `ep` 本來就 ≠ epoch，`StarEventLedger.apply` 會自動丟進 `needsConfirmation`。**gate 不做任何事件過濾**——只要在 `candidates` 裡照常放進去，ledger 就會處理（I4） | 事件預設略過，不重複加星（F17） |
| (d) | `modificationDate` 超過 60 天 | `eventsOnly(.stale)`：`snapshot` 不進疊合，`events` 照常進 `candidates`。**時效只擋 dataJSON**（規格明寫「`starEventsJSON` 不受這條時效影響」） | 老記錄不會讓已刪資料復活（F7），星星照樣不遺失（F2） |
| (e) | 時鐘夾限 | `MemberSnapshotCodec.clampingTimestamps(snapshot, to: modificationDate + 300)`。**不必新寫 with 函式**：MemberRecordStore.swift:413-538 的 `rebuilt` 已經逐欄重建了那約 20 個 `let` Date 欄位，而且刻意不夾「語意日期」（實例 `date`、成長紀錄 `date`、生日、`lastCompletedDate`、`lastDailyBonusDate`）。在背景執行緒做（§6.1） | 快錶的成員贏不了最後寫入者勝（F6） |
| (f) | 再剝一次旅行四欄 | `snapshot.strippingTravelShare()`（SnapshotSchema.swift:331）。成員端寫入時已經剝過一次，這裡是第二道（F12） | 成員搶不走旅行 owner |
| (g) | 星星群組中和 | 見 §4.3 | 星星只走事件（F1） |
| (h) | 刪除偵測 | **6a 只做骨架**：`MemberMergeGate` 回傳 `candidateTombstones = 成員標記 − canonical 標記`，交給 `CreatorDeletionDetector`（6b 實作）算「新刪除」並寫 `PendingPublishJournal`。6a 提供 protocol＋no-op 實作，讓衝突重試的語意在 6a 就能測 | 6a 不改變 1.16 的刪除行為 |
| (i) | 再一次 `mayStillMerge` | 在呼叫端的疊合迴圈第一行：`guard Self.mayStillMerge(family: family, code: code) else { break }` | 代碼換了／家庭沒了就停手（F15） |

### 4.3 (g) 星星群組中和——這是整個 PR 最容易把星星洗掉的一行

```
 對成員快照裡的每一個小孩：
   建立者本機有他（含 PendingChildDeletions）→ currentStars/totalStarsEarned ＝ 建立者本機的值
   建立者本機沒有（成員新建的小孩）          → 0 / 0
   兩種情況都：starsUpdatedAt ＝ Date.distantPast
```

**`starsUpdatedAt` 一定要寫 `.distantPast`，不可以寫 `nil`。**
`SnapshotMergeService` 的星星時鐘是 `l.starsUpdatedAt ?? l.updatedAt ?? distantPast`（SnapshotMergeService.swift:942-944）。成員快照的 `updatedAt` 通常就是幾分鐘前，寫 nil 等於把成員那一側的星星時鐘設成「幾分鐘前」，比建立者本機的舊時鐘新 → `starsWinner` 取成員 → 中和後的 0 或舊值整組贏 → **全家星星歸零或倒退**。寫 `.distantPast` 才會落進「ties keep local」與「local 一定較新」的分支。

**不要用 `MemberSnapshotCodec.rebuilt(neutralizeStars: true)`**：那條路是給 `comparableHash` 用的，它寫的正是 `starsUpdatedAt: nil`。PR6a 另外寫一個 `MemberSnapshotCodec.neutralizingStars(_:to:)`（同一個檔案、同一份重建程式碼、參數是 `[UUID: StarsValue]`），並在 `comparableHash` 那條路上加註解說明兩者不可互換。

### 4.4 疊合與單次 apply

```swift
// 全部 await 都在這一行之前結束；迴圈本身是同步的，中間沒有任何重入窗口。
var chain: [FamilySnapshotData] = [canonicalSnapshot]           // 步驟 2 的 canonical 也進同一條鏈
for prepared in ordered {                                       // 依 modificationDate 由舊到新
    guard Self.mayStillMerge(family: family, code: code) else { break }   // (i)
    switch MemberMergeGate.evaluate(prepared, roster: roster, in: ctx) {
    case .merge(let m):      chain.append(m.snapshot); events += m.events; mergedTags[m.memberId] = m.tag
    case .eventsOnly(let m, _): events += m.events
    case .skip:              break
    }
}
try SnapshotMergeService.mergeRemoteChain(chain, into: family, context: context)
```

**新增 `SnapshotMergeService.mergeRemoteChain(_:into:context:pendingDefaults:)`（5b 之後的第三個入口）：**

```
 mergeRemoteChain([r1, r2, …, rn]):
     local  = 匯出（扣掉 PendingChildDeletions）
     res    = merge(local: local, remote: r1, localActivity: 日記時間)
     for ri in r2…rn:
         res = merge(local: res.merged, remote: ri, localActivity: 日記時間)   // ← 上一輪的 merged 當新的 local
         res.delete*/deactivate* 各集合取聯集
     apply(res, …) 一次
     PendingChildDeletions 的收尾和 mergeRemote 完全一樣
```

- **`mergeRemote` 改寫成 `mergeRemoteChain([remote])`**，行為必須逐位元等價。這件事用一個 property test 釘住：同一組輸入下 `mergeRemote(r)` 與 `mergeRemoteChain([r])` 的 store 狀態相同（既有的 `MergeSemanticsTests` 全部照舊）。
- **`localActivity`（本機日記時間）每一折都要傳**：只有小孩標記的仲裁讀它，漏傳會讓「只有日記有活動」的小孩被成員的舊標記殺掉。
- **疊合順序＝`modificationDate` 由舊到新**（規格步驟 4）。加法可交換，但內容仲裁是最後寫入者勝，順序會影響結果，所以要有決定性：同一個 `modificationDate` 時再比 `memberId` 字串。

---

## 5. 事件套用與發布的本機狀態

### 5.1 `AppliedMirror.<code>`（新檔 `Services/FamilyCloud/CreatorSyncStore.swift`）

```json
{ "v": 1, "epoch": "…", "applied": "<base64 20B/筆>", "decided": "<base64 21B/筆>",
  "register": { … }, "starsWritten": { "<childId>": [cur, tot, "starsUpdatedAt"] },
  "carriedForward": ["<childId>"], "savedAt": "…" }
```

- 位置：`Application Support/SyncOutbox/`（和 outbox 同一個目錄，共用 `StarEventOutbox.writeAtomicallyWithFsync`，MemberRecordStore 之外唯一的檔案寫入點）。
- **只在步驟 7 寫**（寫入成功之後），內容＝剛剛真的寫出去的那一版。
- **讀的時機有兩個**：步驟 2 偵測到 `extrasLostToLegacyRebuild`（§4.6 第 1 條）時還原；步驟 6 算「這台上一輪認得誰」（`recognizedChildIds`＝`starsWritten` 的 key − `carriedForward`）決定記錄上既有的基準暫存該丟還是續帶（§5.5）。步驟 2 讀一次、整輪共用（`CreatorPublishContext.mirror`）。
- `epoch` 欄位是安全閥：鏡像的 epoch 和伺服器現在的 epoch 不同時（例如中間換過世代），只還原 `applied`／`decided`，**不還原 register**（跨世代的全勤目標值沒有意義）。
- `starsWritten`（§5.5 補的）：這一次寫出去的 `extStarsWritten`。還原時**只補記錄上沒有的小孩、不看 epoch**——它是 canonical 的星星值，不是事件記帳；dataJSON 還有的小孩在步驟 6 會被重算覆蓋，真正靠它的是 dataJSON 已經沒有的 parked 小孩。
- `carriedForward`（§5.5 續帶補的）：`starsWritten` 裡續帶的小孩（記錄上既有、這台既不認得也沒 park 的）。分開記的理由：下一輪算「認得誰」要把他們排除，否則續帶一輪之後就會被當成「這台認得、現在沒了＝這台按了［刪除］」而丟掉。兩個欄位都是 optional，舊檔（沒有它們）照樣解得開＝空。

### 5.2 `extDecidedStarEvents` 在 6a 要做的兩件事

1. **家長按［套用］的舊世代事件**：`approvals`（見 5.3）→ 進 `StarApplyInput.approvedOldGenerationIds` → 真的套用成功的那些 id，在**同一次條件寫入**裡以 `.applied` 寫進 `extDecidedStarEvents`（StarSimulator.swift:1205-1211 就是這樣做的）。不寫的話，下一輪還會再問一次，而且 A 已經有 id、卡片卻還在 → 使用者會重複按。
2. **家長按［略過］**：`decided.record(id, .skipped, day:)`。6a 提供寫入路徑與持久化（`approvals` 同一個檔案，另一個 bucket），卡片 UI 在 PR7。

### 5.3 `ApprovedOldGeneration.<code>`

```swift
struct OldGenerationDecisions: Codable {   // 存在 CreatorSyncStore 的同一個檔案
    var epoch: String                      // ← 綁 epoch
    var applied: Set<UUID>
    var skipped: Set<UUID>
}
```

- **一定要綁 epoch**（StarSimulator.swift:1514 的註解就是在講這件事）：家長是對「上一個世代的那一批」按的［套用］，世代再換一次，同意就作廢，否則會變成永久白名單 → 事件在新世代又被套用一次（F17／F1）。
- 讀進來之後 `epoch != 現在的 epoch` → 整份丟掉。

### 5.4 `PendingPublishJournal` 的 6a 介面（本體在 6b）

```swift
protocol PendingPublishSource: Sendable {
    func entries(code: String) -> [DeletionLogEntry]       // 還沒成功寫進 extDeletionLogJSON 的
    func clear(_ written: [DeletionLogEntry], code: String)
}
struct EmptyPendingPublishSource: PendingPublishSource { … }   // 6a 的預設實作：永遠空
```

- 步驟 6 一律 `next.deletionLog = pruned(既有 + journal.entries + 這一輪夾到 0 的 starsClamped 項)`。
- 步驟 7 才 `journal.clear(written)`。
- **衝突重試不清、不重算**：6a 的測試用一個假的 source 塞兩筆、注入兩次 `serverRecordChanged`，斷言最後寫出去的 `extDeletionLogJSON` 剛好兩筆、而且 `clear` 只被呼叫一次（F3）。
- 夾到 0（`result.clamped`）在 6a 就要寫成 `kind = "starsClamped"` 的紀錄（§4.3 明寫），卡片在 PR7。

### 5.5 等家長決定刪除的小孩的基準暫存（`extStarsWritten` 的第二個用途；和 §5.3 vault 復原共用）

**問題（驗收複驗發現的 F2 第二層）。** 成員的標記把小孩 X 判死，建立者把他 park 進 `PendingChildDeletions`：不刪、隱藏、**不匯出**。park 那一輪 X 的事件留成 held（`knownChildIds` 從匯出快照推，0d533a7），這是對的；但那一輪寫出去的 dataJSON 已經沒有 X，之後每一輪 B 都沒有他。家長按［保留］那一輪 X 回到匯出快照，`StarEventLedger.apply` 對 B 沒有的小孩從 `.zero` 起算，held 的事件套上去變成「0 ＋ δ」上傳；本機的舊值（20）對不上「B（0）＋自己的事件」又被判成 §4.8 無法解釋、不覆寫——伺服器 5、本機 20、假卡片一張，X 原本的 20 顆整組遺失。初值 0 的測試剛好 0 ＋ 5 ＝ 5 看不出來。

```
 park 那一輪                                  ［保留］那一輪
 dataJSON: X=20 ──匯出排除 X──► dataJSON: 沒有 X          dataJSON: 沒有 X ──► B[X]=nil → .zero → V=0+5 ✗
 extStarsWritten: X=20 ────────► extStarsWritten: X=20 ─► B[X]=20（merging(recorded:)）→ V=25 ✓
      ▲ 來源是 B（ServerBaseline），不是本機
```

**解法：暫存放在記錄上，不放本機。** 每一次寫入 `extStarsWritten` 時，快照裡的小孩照 §4.7 寫，再帶上 **`parkedChildIds`（匯出時被 `PendingChildDeletions` 排除的小孩）在 B 裡的星星群組**（`CreatorPublishPlanner.starsWritten(of:carrying:from:)`）；讀記錄時 B ＝ dataJSON 的值 ∪ `extStarsWritten` 裡 dataJSON 沒有的小孩（`ServerBaseline.merging(recorded:)`，在 `CreatorServerState.init` 的 §4.6 還原之後做）。

- **為什麼不是本機 stash（`CreatorSyncStore.parkedBaselines`）**：建立者 Apple ID 有兩台 1.17（規格 §11.2 的模型）。A 台 park 了 X 並發布（伺服器從此沒有 X），B 台下一輪合併到 canonical 的標記也把 X park 起來，但 B 台的 B 裡已經沒有 X、本機 stash 什麼都存不到；家長在 B 台按［保留］→ 同一個洞。放在記錄上，任何一台建立者裝置讀到就有。本機值不能當來源（含自己的 outbox 事件，F1）；`extStarsWritten` 的值是上一輪從 B 寫出去的，仍然是伺服器值，`ServerBaseline` 的型別保護不變（沒有「從本機數值建構」的入口；`starsWritten(of:carrying:from:)` 的來源參數就是 `ServerBaseline`）。
- **壽命**：跟「有沒有任何一台建立者裝置還在等家長決定」走。［保留］→ 他回到快照，`starsWritten(of:)` 那一半接手（值變成 V）；［刪除］（`PendingChildDeletionDecision.confirmDelete`）→ 下一輪他不在 `parkedChildIds`，**而且這台上一輪認得他**（鏡像），這一次寫入就丟掉。不需要任何清除動作。held 的事件（自己 outbox 的、成員記錄上的）在小孩永久刪除後仍然每輪是候選、每輪 held（I5），直到 90 天過期——`StarEventOutbox.expire(now:code:)` 現在在兩條路線的回合開頭各呼叫一次（`CloudKitSyncService.expireStaleOutboxEvents`），以前全產品碼沒有呼叫點。
- **續帶：另一台建立者裝置 park 的小孩（複驗發現的邊角）**。暫存的存活不能只綁「這台的 `PendingChildDeletions`」：建立者 Apple ID 的另一台 1.17（B 台）若在 X 建立到被成員刪除的整段期間都沒同步過，本機從來沒有 X——它的下一輪 merge 沒有 X 可 park（`mergeRemoteChain` 只 park 本機有的）、`parkedChildIds` 是空的，`extStarsWritten` 就不再帶 X；家長之後在 A 台按［保留］→ B[X]＝nil → 同一個洞。所以步驟 6 多一條：**記錄上既有、這一輪不在快照也沒 parked 的暫存項目，看這台上一輪認不認得**——「認得」＝上一次寫出去時在快照裡或這台 park 的（`AppliedMirror.recognizedChildIds`＝鏡像 `starsWritten` 的 key − `carriedForward`）。認得而現在沒有了＝這台按了［刪除］（設定頁刪除、同 Apple ID 另一台的刪除經鏡射過來也一樣）→ 丟；不認得＝別台 park 的 → 原樣續帶（值取 B，來源仍限定 `ServerBaseline`），並記進鏡像的 `carriedForward`，下一輪才不會被當成「認得、現在沒了」。

  ```
   記錄上既有 X 的暫存、X 不在快照、X 不 parked
        │
        ├─ 這台上一輪認得 X（鏡像 starsWritten 有、且不在 carriedForward）──► 丟（＝這台刪掉的）
        └─ 不認得 ───────────────────────────────────────────────► 續帶，carriedForward ∪= {X}
  ```

  為什麼不用複驗員建議的「不在 `localStars.keys` 就續帶」：在 planner 的輸入層面，「B 台從沒有 X」和「A 台按了［刪除］」長得一模一樣（都是不在 store、不 parked、不在 dataJSON、在 ext），只靠這一輪的輸入區分不了，得靠「上一輪認不認得」這個跨輪訊號；鏡像本來就是「這台上一次寫出去的那一版」，不必再開第二個本機檔。也不用本機刪除標記和 canonical 標記比時間：那依賴日期精度，而且「B 台比 A 台先同步」的變體（dataJSON 還有 X、標記從成員記錄合併進本機）會誤丟。續帶的項目只影響 B、不進 dataJSON（`overwritingStars` 只碰快照裡的小孩）、事件對他照樣 held，沒有 F1 風險；沒有鏡像的裝置（從沒發布過）什麼都不算認得＝什麼都不會丟，失效方向和「鏡像沒存到最多是還原不到」同一邊。state-only 發布（§7.1 C）也續帶，但那條路不寫鏡像，續帶的集合不記，下一輪建立者路線照舊用上一份鏡像判斷。
- **舊版重建（§4.6 第 1 條）**：ext 洗掉時 `extStarsWritten` 一起沒了，所以 `AppliedMirror` 多鏡一份 `starsWritten`，還原時只補 dataJSON 沒有的小孩（§5.1）。同一個 Apple ID 的另一台如果沒有鏡像，parked 小孩的基準在這種雙重事故下會遺失（F5 級的罕見情況，和「無法還原的事件改為等確認」同一等級）。
- **開關暫時關閉的那幾輪**：state-only 發布（§7.1 C）也帶 `parkedChildIds`，不會把暫存洗掉。
- **和 §5.3（PR6b 的 vault 復原）共用**：vault 復原的小孩同樣是「回到快照、dataJSON 沒有他」；規格 §5.3 說星星差額以 `restore:` 事件套用、不直接寫值，那筆事件需要的基準就是這一份。6b 只要在小孩從 `PendingChildDeletions` 移到 vault 時讓他繼續留在 `parkedChildIds`（例如改成「parked ∪ vault 裡 30 天內的小孩」），暫存就自然帶到復原那一輪；不必再開第二種暫存。
- **§4.7 不受影響**：`legacyOverwrite` 逐一比對時只看 dataJSON 有的小孩（沒有的交給刪除那條線），暫存的項目被跳過。這是兩個用途共用同一欄之後唯一的護欄，`CreatorPublishTests.testLegacyWriteBackDoesNotReportAParkedStashAsAnOverwrite` 釘住它（1.16 寫回時 ext 帶著 parked 小孩的暫存 → `children` 不含他）。

**性質測試的模型跟著改**：`StarSimulator.snapshot(from:)` 以前把所有小孩（含 `deletedChildIds`）寫進 canonical，模擬器的伺服器從不丟掉被刪小孩的星星群組，2,000 序列對這條路是盲的。現在伺服器多一個 `absentFromDataJSON`：每一次寫 dataJSON（建立者發布、1.16 寫回、舊版重建）都重設成「當時被刪／park 的小孩」，讀取端的 canonical 快照沒有他們；復原（`actRestoreChild`）之後到下一次建立者發布之間他仍不在 dataJSON——這正是產品碼「B 沒有他、只剩 `extStarsWritten` 記得他」的那一輪。他的值留在 `server.stars`（＝`extStarsWritten` 的暫存），`serverBaseline()` 走產品碼的 `merging(recorded:)` 補回；1.16 寫回不動它（只寫 dataJSON）、舊版重建連它一起洗掉、鏡像一起還原；被刪小孩隱藏的那一列在 `recomputeLocal` 跳過（產品碼兩條路線都跳過 hidden）。負向對照（把 `merging(recorded:)` 改成回 `self`）：種子 6 在第 113 步抓到「復原後 canonical 0、預期 57」。

---

## 6. 效能：`@MainActor` 之下怎麼不卡頓

`CloudKitSyncService` 整個類別是 `@MainActor`（:47），`mergeRemote` 每次都重新 `FamilySnapshotData(from:)`（SnapshotMergeService.swift:1341-1361）。三位成員各 200–300 KB 的 JSON 解碼＋SHA-256 如果都在主執行緒，回前景一定掉影格。

### 6.1 背景解碼與夾限

```swift
extension MemberMergeGate {
    /// nonisolated async：SE-0338 之後，nonisolated 的 async 函式**不繼承呼叫端的 actor**，
    /// 所以這一段在 generic executor 上跑，不占主執行緒。
    nonisolated static func prepare(_ dtos: [MemberRecordDTO], code: String, me: String,
                                    decodeSnapshots: Bool) async -> [PreparedMember]
}
```

- 做四件事：解 `dataJSON`（`decodeSnapshots == false` 時跳過，＝ absorbedTag 相同的那些）、解 `starEventsJSON`、`strippingTravelShare()`、`clampingTimestamps(to: modificationDate + 300)`。
- `FamilySnapshotData` 是 internal 的純值型別，Swift 6 會自動推得 `Sendable`（`ServerDecodedSnapshot: Sendable` 已經證明這件事），所以跨 actor 回傳不需要 `@unchecked`。
- **每多一個 `await` 就多一段重入窗口**：`prepare` 回來之後、疊合之前，一定要再 `mayStillMerge` 一次。

### 6.2 成本上限（一輪同步）

| 項目 | 1.16 | 1.17 建立者路線 |
|---|---|---|
| 網路讀 | 2（tombstone、family） | 2 ＋ ⌈成員數/5⌉ 批次讀 ＋ 每 10 分鐘最多 1 次查詢 |
| 網路寫 | 1 | 1（ext 和 dataJSON 同一次） |
| 主執行緒 JSON 解碼 | 1 份 canonical | 1 份 canonical（`ServerDecodedSnapshot` 只解一次，合併與基準共用） |
| 背景 JSON 解碼 | 0 | 有變動的成員數（未變的整筆跳過） |
| `SnapshotMergeService.apply` | 1 | **1**（疊合在純函式裡做完） |
| 本機匯出 | 2（merge 前、上傳前） | 3（preRound、疊合前、上傳前）；`mergeRemoteChain` 讓「canonical 一次、成員 N 次」共用同一次匯出 |

### 6.3 記錄大小（§2.3 的階梯）

`FamilySnapshotSizeCheck` 目前只算 `jsonData`。6a 改成算**整筆**：`jsonData.count + Σ ext 欄位 byte 數`，並依階梯調整 `budget`：

| 整筆大小 | 行為 |
|---|---|
| < 700 KB | 正常（`retentionDays = 120`、接受窗口 90） |
| ≥ 700 KB | `familyDataSizeWarning = true`（既有旗標） |
| ≥ 900 KB | ① 刪除紀錄縮 14 天 → ② `retentionDays = 90`（接受窗口自動變 60，`AppliedStarEventSet.acceptanceWindowDays` 已經是「保留期 − 30」）→ ③ 仍超過：`creatorStoppedAbsorbing = true`，這一輪不套用任何成員記錄，只寫診斷 |
| A ≥ 8,000 筆 | 不修剪窗口內的 id，改為停止接受新事件（ledger 的 `refusedAtCapacity` 已經做完），設旗標 |

---

## 7. 開關接線（沒有這一段，這條鏈永遠打不開）

**雞生蛋問題：** `effectiveOn` 要看 `extSyncState.on`（AppConfigSwitch.swift:136-151），而 `extSyncState` 只有建立者寫；建立者要走建立者路線才寫得到，但走建立者路線的前提又是 `effectiveOn`。目前 `AppConfigReader` 沒有任何呼叫點、`debugOverride` 恆傳 nil，所以**現況下開關永遠打不開**。

### 7.1 解法

```
 A. AppConfig 的讀取放在同步路徑之外
    KidHabitTrackerApp.init（冷啟動，和 StarEventRecorder.prime 同一處）與
    KidHabitTrackerApp.swift:402 的 scenePhase → .active（快取超過 1 小時）
      → AppConfigReader.refreshIfStale()
    performSync **完全不碰 AppConfig**（testSwitchOffNeverTouchesAnyOfTheNewRecordTypes 照樣綠燈）

 B. performSync 的分流條件多一項（同步函式，不多 await）
    let stateWrite = AppConfigSwitch.creatorStateWrite(
        verified: cache?.verifiedConfig, isFresh: cache?.isFresh() ?? false,
        current: extras.syncState, thisBuild: currentBuild)      // 回 nil ＝ 不必改
    if gate.effectiveOn || stateWrite != nil { gate = await resolveMemberRoute(...) }

 C. 路線決定後
    .creator ＋ effectiveOn        → 完整的建立者路線（步驟 2–8）
    .creator ＋ !effectiveOn ＋ stateWrite != nil
                                   → **state-only 發布**：走 1.16 的 read-merge-write，
                                     只多寫 extSyncState/extEpoch/extDataHash/extStarsWritten，
                                     不讀成員、不套事件、不改名單
    其他路線 ＋ !effectiveOn        → 1.16 原路（成員不因自己看到 AppConfig=1 就開啟）
```

- `creatorStateWrite` 的回傳條件：快取新鮮且驗證通過，而且（`config.memberSyncEnabled != state.on` 或 `config.generation != state.generation`）。**關閉方向也要寫**：Austin 把開關關掉時，建立者要把 `extSyncState.on` 寫成 false，成員才會照 `extSyncState` 停下來（§7.3「建立者下一次同步會把 extSyncState 寫成 off」）。沒有 state-only 這條路，`effectiveOn` 已經變 false 的建立者就再也寫不出 off。
- `debugOverride` 同時接上 `DebugSwitchOverride.stored()`（Austin 的 TestFlight 試跑；閘門 PR3 已經做好）。
- 成本：AppConfig=1 但建立者還沒寫 `extSyncState` 的那段期間，成員裝置每輪會多一次 `currentUserRecordName()`（gateway 內部快取，整個 App 生命週期只打一次網路）。

### 7.2 `StarEventRecorder` 的建立者接線

```
 route == .creator ＋ effectiveOn ＋ 記錄上有 extEpoch
   → activate(Session(code:, epoch: **伺服器上的 epoch**, by: StarEvent.creatorAuthor),
              generation:, role: "creator", clearingOutbox: false)
 其他情況（含 state-only、route 變回 legacy／halted）
   → deactivate(code:)
```

- **`epoch` 永遠取「上一次成功讀到或成功寫出的伺服器 epoch」**。第一次啟用（`decideEpoch == .create`）時，新 epoch 要等這一輪 `saveFamilyRecord` 成功才算數；在那之前不要 activate，否則發布失敗會留下一批 `ep` 不存在於伺服器的事件，下一輪全部變成「等家長確認」——建立者自己剛加的星星要家長確認，荒謬且會嚇到人。
- **建立者的 `clearingOutbox` 永遠是 false**：換世代時舊事件不清，讓它們走「等確認、預設略過」（§7.3），或 90 天後過期。
- `deactivate` 在 `.legacy` 分支也要呼叫（開關從開變關），但**只在 `MemberSyncState.load(code:) != nil` 時才做**（既有寫法，MemberDeparture.swift:50 同一條）——開關從來沒開過的家庭連一次 UserDefaults 寫入都不會發生。

---

## 8. 風險清單

### 8.1 最容易造成「星星重複加」（F1）的三個地方

| # | 風險 | 怎麼發生 | 怎麼釘住 |
|---|---|---|---|
| 1 | **衝突重試沿用舊的 `ServerBaseline`** | 步驟 6 收到 `serverRecordChanged` 時，只重新算 `fields`、沒重建 B。別台已經把同一批事件套進去了，A 也更新了，但我們的 B 還是舊值＋同一批 δ → 星星加兩次 | `testConflictRetryRebuildsTheBaselineFromTheFresherRecord`：Fake 注入一次衝突，衝突後的伺服器記錄星星已經是 B+5 且 A 含該 id；斷言最終寫出去的值是 B+5（不是 B+10），而且 `savedFields` 的 `extAppliedStarEvents` 沒有重複 id。另加原始碼比對：`performCreatorSync` 裡 `ServerBaseline(` 只能出現在「用 `serverRecord` 重新解碼」的那一段 |
| 2 | **A 和 dataJSON 不在同一次寫入** | 有人為了「先把星星發出去」而分兩次 save，或把 ext 的更新放到 `saveFamilyRecord` 成功之後再補一次寫入 → 中間斷線 ＝ 已套用沒記帳 ＝ 下一輪再套一次（違反 I2） | `testStarsAndAppliedSetAreWrittenInOneSave`：斷言整輪 `savedFields.count == 1`，而且那一筆同時含 `dataJSON` 與 `extAppliedStarEvents`；原始碼比對：`performCreatorSync` 裡 `saveFamilyRecord` 只出現一次 |
| 3 | **舊世代［套用］變成永久白名單** | `approvedOldGenerationIds` 沒綁 epoch、或套用成功後沒有同時寫進 `extDecidedStarEvents` → 換世代後同一批 id 再套一次 | `testApprovedOldGenerationIsConsumedAndEpochScoped`：批准 → 套用 → 斷言 `extDecidedStarEvents` 含該 id 且本機 approvals 已清；再換一次 epoch，斷言同一批事件回到 `needsConfirmation` 而不是被套用。StarSimulator 已有對應動作（`actFlipSwitch` ＋ `markInFlightEventsAsOldGeneration`），2,000 序列繼續跑 |

### 8.2 最容易造成「星星遺失」（F2）的三個地方

| # | 風險 | 怎麼發生 | 怎麼釘住 |
|---|---|---|---|
| 1 | **(g) 中和寫 `nil` 而不是 `.distantPast`** | 用了 `rebuilt(neutralizeStars: true)`（那條路寫 nil）→ 成員側星星時鐘 fallback 到 `updatedAt`（幾分鐘前）→ 中和後的 0 贏過本機 → 全家星星歸零 | `testNeutralisedMemberSnapshotNeverWinsTheStarsGroup`：三種情境（本機有／本機沒有／在 PendingChildDeletions）各一，斷言合併後本機星星不變、而且 `merged` 的 `starsUpdatedAt` 是本機那一側的值。再加一個 `neutralizingStars` 的直接單元測試斷言 `starsUpdatedAt == .distantPast` |
| 2 | **V 覆寫時對「B 沒有的小孩」寫 0** | `overwritingStars` 寫成「查不到就 `.zero`」→ 建立者新建的小孩第一次上傳就被清成 0；vault 復原的小孩同理 | `testChildMissingFromBaselineKeepsItsExportedStars`（和 PR5 的 `testAChildMissingFromCanonicalKeepsHisStars` 對稱） |
| 3 | **`absorbedTag` 相同就整筆跳過、連事件一起跳** | 上一輪因為容量上限或「小孩等家長決定刪除」而沒套用的事件，被永久跳過（最長要等成員 30 天後的強制重寫） | `CreatorRouteTests.testEventsForAChildParkedByAMemberTombstoneAreHeldUntilTheParentKeepsHim`：第一輪讓事件落進 `heldForMissingChild`（小孩被成員的標記判死、park 進 PendingChildDeletions），第二輪家長按［保留］、成員記錄沒變（tag 相同），斷言事件這一輪被套用 |
| 4 | **［保留］那一輪 B 沒有 parked 小孩，ledger 拿 0 當基準**（驗收複驗發現的第二層） | park 那一輪匯出排除了他，之後 dataJSON 就沒有他；家長按［保留］他回到快照，B[X]＝nil → `.zero`，held 的事件套上去變成「0 ＋ δ」上傳，本機的舊值對不上又被判成 §4.8 無法解釋——20 顆星整組遺失，只有初值 0 的測試看不出來 | §5.5 的基準暫存：`extStarsWritten` 帶著 parked 小孩在 B 裡的值，`ServerBaseline.merging(recorded:)` 補回。同一條測試改成初值 20／30、斷言 25／35 且 unexplained=0；`testCreatorsOwnHeldEventIsAppliedTogetherWithTheMembersAfterKeep`（建立者自己的 outbox 也有 X 的事件：20＋3＋5，擋掉「先上傳本機值」的錯誤修法）；`CreatorPublishTests.testParkedChildKeepsHisBaselineInExtStarsWrittenAndItSeedsTheNextRoundsB`；StarSimulator 改成被刪小孩從 canonical 快照消失（見 §5.5） |
| 5 | **暫存的存活只綁這台的 `PendingChildDeletions`**（複驗提出的邊角） | 建立者 Apple ID 的另一台 1.17 本機從沒有 X（整段期間沒同步過），它的下一輪 merge 沒有 X 可 park、`parkedChildIds` 空 → `extStarsWritten` 不再帶 X，家長之後在原來那台按［保留］仍然從 0 起算 | §5.5 的續帶：記錄上既有、不在快照也不 parked 的項目，這台上一輪不認得（鏡像）就原樣續帶、認得就丟。`CreatorRouteTests.testAnotherCreatorDeviceThatNeverHadTheChildCarriesHisStashForward`（兩台建立者裝置：B 台續帶兩輪、A 台按［保留］得 25／35）、`testTheDeletingDeviceDropsAStashAnotherDeviceCarriedForward`（A 台按［刪除］後照樣丟）；`CreatorPublishTests.testStashOfAChildThisDeviceNeverKnewIsCarriedForwardAndTheMirrorRemembersThat`、`testStashOfAChildThisDeviceRecognizedLastRoundIsDroppedOnceHeIsGone` |

### 8.3 最容易出重入問題（F15）的三個地方

| # | 風險 | 怎麼發生 | 怎麼釘住 |
|---|---|---|---|
| 1 | **批次讀／背景解碼的 await 回來後家庭已經不在** | 讀 5 筆成員記錄至少 1 個 await，背景解碼再 1 個；期間家長按了「離開家庭」／「清除這台」／「刪除整個家庭」，`family` 已從 store 刪掉或代碼已換 → `apply` 到一個 `modelContext == nil` 的 Family | `testFamilyGoneMidBatchNeverApplies`：`FakeFamilyCloudGateway.setDelay`，在延遲中清掉 `familyCode`／刪掉 Family，斷言 `savedFields.isEmpty` 且沒有 crash。原始碼比對：疊合迴圈第一行必須是 `guard Self.mayStillMerge` |
| 2 | **兩輪同步交錯地寫同一批本機檔案** | `syncInFlight` 串行只保護 `performSync`，但 `AppliedMirror`／`approvals`／outbox 是檔案；若之後有人從 UI 直接呼叫套用，就會有第二個寫者 | 全部檔案寫入共用 `StarEventOutbox.writeAtomicallyWithFsync`（臨時檔＋fsync＋rename）；`CreatorSyncStore` 的寫入只暴露一個 `@MainActor` 方法，測試斷言兩個並行 Task 寫入後檔案仍可解碼且是其中一個完整版本 |
| 3 | **await 期間家長改了決策集合** | 家長在同步進行中按了確認卡的［略過］或「最近刪除」的［復原］→ `approvals`／`DecidedDeletions` 變了，但我們用的是這一輪開頭讀進來的副本 → 寫入時把家長剛做的決定蓋掉 | 規則：決策集合**這一輪開頭讀一次**，步驟 7 只「移除這一輪真的處理掉的 id」，絕不整份覆蓋（`clear(appliedIds)` 而不是 `save(mySnapshot)`）。`testParentDecisionDuringSyncIsNotClobbered` 用 `setDelay` 在同步中途寫入一筆新決定，斷言它在同步結束後還在 |

### 8.4 其他要記在 PR 說明裡的取捨

- **(h) 在 6a 是 no-op**：`PendingPublishJournal` 的正式來源在 6b。6a 期間建立者會把成員的刪除標記照 1.16 規則合併並發布，**但沒有 vault、沒有紀錄、沒有橫幅**。所以 6a 合併之後不可以在真實家庭打開開關（開關本來就預設 0，上線順序見 §12「上線順序」）。這一點要在 PR 說明用粗體寫。
- **`extDataHash`／`extStarsWritten` 的 legacy 分支維護**（§7.3 最後一列：不論 `effectiveOn`，只要記錄上有 extEpoch 就維護）：6a 只在建立者發布與 state-only 發布時寫；「開關暫時關閉、但記錄上已經有 extEpoch」的 1.16 路徑維護留在 6b 和 §4.7 偵測一起做。守門條件是 `extras.epoch != nil`，而 epoch 只可能由 1.17 建立者寫出，所以開關從沒開過的家庭 1.16 路徑一個位元都不會多寫。
- **跨時區同一指派各套用一次（F19）**：不在 6a 解，維持已知限制。
- **`mergeRemoteChain` 是 5b 之後第三個動到合併引擎的入口**：必須附「單一 remote 等價於 `mergeRemote`」的等價測試，否則 1.16 行為的保證就斷了。

---

## 9. 新增檔案與測試清單

**新檔（4 個）**

| 檔案 | 內容 |
|---|---|
| `Services/FamilyCloud/FamilyRoster.swift` | 名單狀態機、發現節流常數、`DiscoveryOutcome` |
| `Services/FamilyCloud/MemberMergeGate.swift` | `PreparedMember`、`prepare`（nonisolated async）、`evaluate`（(a)–(h) 純函式）、`Verdict` |
| `Services/FamilyCloud/CreatorSyncStore.swift` | `AppliedMirror`、`OldGenerationDecisions`、`PendingPublishSource` protocol 與 6a 的空實作 |
| `Services/FamilyCloud/CreatorPublishPlanner.swift` | `overwritingStars`、`starsWritten(of:)`、`fields(extras:dataJSON:code:device:)`、`FamilyRecordBudget`（大小階梯） |

**改動的既有檔案**

| 檔案 | 改動 |
|---|---|
| `Services/CloudKitSyncService.swift` | `case .creator:` 改成呼叫 `performCreatorSync`；新增 `performCreatorSync`／`applyStarsToLocalStore`（從 `recalculateLocalStars` 拆出）；分流條件加 `creatorStateWrite`；新增建立者診斷用的 `@Observable` 欄位 |
| `Services/SnapshotMergeService.swift` | 新增 `mergeRemoteChain`，`mergeRemote` 改成它的單元素包裝 |
| `Services/FamilyCloud/MemberRecordStore.swift` | `MemberSnapshotCodec.neutralizingStars(_:to:)`；`MemberRecordStore` 加 `fetchBatch(names:)`／`discover(code:limit:)` 兩個薄殼（gateway 仍然只在這一層） |
| `Services/FamilyCloud/FamilyRecordExtras.swift` | `FamilyRosterPayload.Member.lastSeenAt`（optional）；`AppliedStarEventSet.insert(_ entries:)` 批次版 |
| `Services/FamilyCloud/AppConfigSwitch.swift` | `creatorStateWrite(...)`；`AppConfigReader` 的呼叫點（App／ContentView） |
| `App/KidHabitTrackerApp.swift` | 冷啟動（`init`，`StarEventRecorder.prime` 旁邊）與回前景（:402 的 `scenePhase` 分支）呼叫 `refreshIfStale()` |

**測試（新檔 3 個）**

- `KidHabitTrackerTests/FamilyCloud/CreatorRouteTests.swift`：§8 的 9 條風險測試＋「建立者路線會寫 family-`<code>` 且回 true」＋「成員 0 人時的呼叫序列和 1.16 只差一次身分查詢」。
- `KidHabitTrackerTests/FamilyCloud/MemberMergeGateTests.swift`：九道關卡逐條（身分三者一致含 `__defaultOwner__`、schemaV、epoch、60 天時效但事件不受影響、每一種時間戳的夾限、旅行四欄、星星中和三情境、候選標記集合）。
- `KidHabitTrackerTests/FamilyCloud/FamilyRosterTests.swift`：狀態機三態、`absorbedTag` 只給真的合併過的 active、20 筆上限與 overflow、10 分鐘節流、`lastSeenAt`。

**既有測試要擴充**

- `StarSimulatorTests`：2,000 序列照跑；`syncCreator` 的行為模型和 `performCreatorSync` 的差異要在 PR 說明逐條列出（理想是 6a 之後把模擬器的建立者段改成呼叫同一個純函式 `CreatorPublishPlanner`，不再各寫一份）。
- `MergeSemanticsTests`：新增 `mergeRemote` 與 `mergeRemoteChain([r])` 的等價測試。

---

## 10. 要 Austin 拍板的三件事

1. **6a 合併後不可以在真實家庭打開開關**（刪除紀錄與 vault 在 6b）。確認接受這個順序，或要求把 (h) 的最小版（只寫 journal 與紀錄、不做 vault）併進 6a。
2. **`FamilyRosterPayload.Member` 加 `lastSeenAt`**：這是 ext 欄位的 schema 變動（向後相容：舊 payload 解出 nil）。確認不需要為此換 `extEpoch`。
3. **開關接線放在 6a**（§7）。規格的 PR 表把它隱含在 6a，但它會動到 App 啟動與回前景的程式碼。確認不要拆成獨立的小 PR。
