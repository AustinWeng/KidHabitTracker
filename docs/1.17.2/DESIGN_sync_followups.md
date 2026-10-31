<!-- 1.17.2 同步另案（設計：X1 閒置重複套用、H4＋P3-2 成長上限、6b 鏡射刪除、L4 後半（Opus 唯讀分析，指揮官審定採用））。由 agent 在 2026-10-31 寫成，原檔在該 session 的暫存區，此為入 repo 的副本；文中的 scratchpad 路徑不在 repo 內。行號以各文件標示的 commit 為準。 -->

# 點點任務同步後續四案設計：X1 閒置重複套用、H4＋P3-2 成長上限、6b 鏡射刪除、L4 後半

> 唯讀分析的產物，給之後的實作 agent 照做。基準 commit **5ca1dea**（PR #9 最終版），行號都以它為準。
> 路徑縮寫：`FC/`＝`KidHabitTracker/Services/FamilyCloud/`；`SVC`＝`KidHabitTracker/Services/CloudKitSyncService.swift`；
> `KTT/`＝`KidHabitTrackerTests/FamilyCloud/`；「規格」＝`SYNC_1.17_SPEC.md`。
> 寫作時沒有改任何檔、沒有跑 xcodebuild 或測試；所有「現況會紅」的判斷是讀程式推出來的，實作者要先寫測試確認真的紅。

## 0. 結論

| # | 建議方案 | 主要風險 |
|---|---|---|
| X1 | 建立者修剪 A／已決定時，**保留這一輪 active 成員記錄上還帶著的 id**（有成員讀取失敗就整輪不修剪）。成員 outbox 每筆事件記下第一次上傳到伺服器的時間 `upAt`；上傳超過 90 天、記錄上已經沒有、又不在 A／已決定的事件，視為兄弟裝置已經處理過，不再送出。另外可選：用本機鏡像把被舊版建立者剪掉的已保留 id 補回來。 | 這一條改的是「每筆事件只套用一次」的核心不變式。保留範圍算錯只會讓 A 變大（安全的方向）；成員端規則算錯會掉星星（F2）。舊版（1.17.0／1.17.1）建立者裝置照舊會修剪，舊版成員兄弟裝置不記 `upAt`，這兩種情況仍會重複加星，列為殘留。 |
| H4＋P3-2 | 成員記錄改用**上傳視窗**：記錄上已有的事件一筆都不丟，從 outbox 補最舊的一批，總量不超過預算，記錄因此一定小於 1 MB。outbox 拆成兩個檔：熱檔（每次加星只寫它）和封存檔（每輪同步搬一次）。硬上限改成可注入，預設 50,000，加星不再因為 5,000 筆而失敗。建立者批次讀整批太大時改成逐筆讀。所有線上格式都不改。 | outbox 是 F2 的核心，兩檔搬移的順序或去重寫錯就會掉星星。建立者很久沒開時，積壓要分好幾輪才送得完，而且 A 的 8,000 筆上限會限制消化速度。 |
| 6b | 這台認得、現在沒有、也沒有 park 的小孩，如果記錄上的刪除紀錄 `vaultRef` 指向**別台**（或沒有 vaultRef），就當成從另一台鏡射來的刪除，照「不認得」那條規則續帶暫存，期限是紀錄的 30 天。只改兩處呼叫的 `recognized:` 參數。 | 星星數字在公開庫多留最多 30 天（隱私 F23，已接受的範圍）。舊版建立者裝置照舊會把暫存丟掉。測試骨架目前所有裝置共用同一個 deviceIdentifier，要先補能力才測得出來。 |
| L4 後半 | 刪除偵測器多拿兩個東西：這一次讀到、還沒合併的 canonical 快照，以及合併鏈上的成員快照。實體在「本輪開始前的本機快照 ∪ canonical」裡找，時鐘取三者最大值。vault 切片在本機快照找不到時改從 canonical 切。 | vault 切片沒有跟著改的話，`vaultRefs.count != detected.count` 會讓那一輪中止，而且每一輪都中止。這次也會補上偵測漏掉的真刪除，所以刪除紀錄會比以前多。衝突重試第一次記下的假紀錄仍可能殘留（可選補強）。 |

**建議分組**：實作者 A 負責 X1 再做 H4，範圍是成員事件的整個生命週期（outbox、成員記錄、A 的修剪）；實作者 B 先補測試骨架，再做 6b 和 L4，範圍是建立者的刪除路徑。兩人可能碰到同一個檔案的地方，都在第 6 節逐段劃好歸屬。

### 假設（讀程式推不出確定答案的部分）

1. CloudKit 單筆記錄上限照規格 §2.3 的 1 MB 計，預算用 1,000,000 B，比較保守。批次讀單次 2 MB 的上限沿用規格 §3.2 的假設（fake gateway 也照這樣模擬，`KTT/FakeFamilyCloudGateway.swift:318-334`）。
2. 每筆一般事件的 JSON 約 **260–300 B**。這是照 `MemberRecordCoder.encoder`（ISO8601 加 sortedKeys，`FC/MemberRecordStore.swift:93-101`）的格式推估的：三個 UUID 字串、`src`、`at`、`ep`、`by`。我沒有實際量，規格 §2.4 寫的「150 B」偏低。實作者用一個測試把實際 bytes 印出來，再回頭調整預算常數。
3. 1.13／1.16 **不讀 FamilyMember 記錄**（規格 §2.7 第 6 點：只用兩個固定 recordID 讀 `family-<code>` 和 tombstone）。所以「成員記錄 JSON 改格式，1.13／1.16 讀到時」這個情況不存在，真正要相容的讀者是 1.17.0／1.17.1 的建立者。`family-<code>` 的 ext* 欄位 1.13／1.16 也不讀；它們寫回時只設四個 key，其他欄位原樣保留（規格 §2.7 第 1、2、4 點）。
4. 不能調高 minBuild（不能改 Production appconfig），所以舊版 1.17.0／1.17.1 的建立者和成員裝置會和新版並存。每一項都要寫清楚混版本時會怎樣。
5. 測試行程裡 `CloudKitSyncService.localDeviceIdentifier`（`SVC:433-445`，存在 Keychain 的 `syncDeviceId`）是**整個行程共用一個值**，同一支測試裡的所有「裝置」都一樣。6b 和 L4 的雙建立者情境要靠骨架補上每台各自的識別碼（第 5 節 G6）。
6. 成員刪除範本的產品碼資料面（UI 走哪一條路）我沒有追到 View 層。L4 測試要用的 `deleteTemplateOnMember` 由實作者照實際 UI 程式碼逐行抄（G8）。

---
## 1. X1：成員閒置超過 120 天，已套用的事件被再套用一次

### (a) 問題重述與位置

規格 I3 主張「A 裡記的是建立者自己的時間，所以 id 被修剪時，同一筆事件的年齡一定已經超過 90 天」（規格 `:591`）。這句話的前提是：事件的年齡由「建立者看到它時、成員記錄的伺服器時間」決定。可是成員記錄只要被重寫，伺服器時間就變新了；而成員只在**親眼看到** id 出現在 A／已決定時，才會把事件拿掉。所以只要有一台成員裝置在 A 修剪之前一直沒開 App，它回來時就會用新的修改時間把同一筆事件送回去。

相關程式（5ca1dea）：

| 環節 | 位置 | 行為 |
|---|---|---|
| 成員 ① outbox 清理 | `SVC:1322` → `SVC:2111-2125`（`pruneResolvedMemberOutbox`）→ `FC/MemberOutboxNotices.swift:14-52` | 只有 id 在 A／已決定時才移除 |
| 成員 ⑥b 事件聯集 | `SVC:1446-1452` → `FC/MemberRecordStore.swift:730-746`（`mergeEvents`） | 記錄上的 ∪ outbox，**只用 A／已決定過濾** |
| 成員 ⑥a 顯示值 | `SVC:1457-1459`（`recalculateLocalStars`，`ignoresAcceptanceWindow`） | 把同一份 events 算進顯示值 |
| 成員 ⑦ 寫入 | `FC/MemberRecordStore.swift:748-812`；`:795-806` | 內容沒變也會在 30 天後原樣重寫（P2-4），所以只要打開 App，記錄的修改時間一定會更新 |
| 建立者 ③④ 解碼 | `FC/MemberMergeGate.swift:347-352`（`decodePolicy`） | 記錄已經吸收過（tag 相同）也照樣解事件 |
| 建立者計齡 | `FC/MemberMergeGate.swift:279`（註解）、`:421-422`（`seenAt = prepared.modificationDate`） | 年齡＝**這一輪**讀到的記錄修改時間 |
| 接受窗口 | `FC/StarEventLedger.swift:632-640`、`:697-701` | 90 天 |
| A 修剪 | `FC/CreatorPublishPlanner.swift:712` → `FC/FamilyRecordExtras.swift:239-245` → `AppliedStarEventSet.prune :499-504`、`DecidedStarEventSet.prune :573-578` | 第一次看到的日子超過 120 天就剪，**完全不看還有誰帶著這個 id** |

兩種變體：

```
X1-a　單機閒置（T2：建立者手機天天開，成員 iPad 久久開一次）
 成員 iPad                              family-<code>                 建立者手機
 D0   核准任務 → outbox{e}
      ⑦ 寫成員記錄 v1{e}，修改時間 D0 ──────────────────────────────► D1  讀 v1：e∉A，年齡 1 天 → 套用
                                        A={e:D1}，canonical＋δ ◄──────    （V 與 A 同一次寫入）
 （iPad 一直沒開）                                                       D2–D120 每輪仍讀 v1（只解事件）：
                                                                          e∈A → skippedAlreadyApplied
                                        D121 修剪：A 剪掉 e ◄─────────  planner :712
 D125 打開：
   ① e∉A → outbox 留著 e
   ⑥b v1{e} ∪ outbox{e} − A → {e}
   ⑥a 顯示值＝canonical(已含 δ)＋δ   ← 成員畫面多 δ
   ⑦ 30 天強制重寫 → v2{e}，修改時間 D125 ──────────────────────────► D125 讀 v2：e∉A，年齡 0 天
                                        canonical 再＋δ（第二次）◄────    → 再套用一次

X1-b　同一個 Apple ID 的兄弟成員裝置（媽媽的 iPad 閒置，媽媽的 iPhone 天天用）
 iPad(B1)                    iPhone(B2)                    建立者
 D0  outbox{e}，寫 v1{e} ──────────────────────────────────►  D1 套用 e，A 記下 e
                             D2 讀到 e∈A → mergeEvents 濾掉 e
                                寫 v2{}（記錄上已經沒有 e）
                                                              D121 A 剪掉 e（只看天數）
 D125 打開：outbox 還有 e；e∉A；記錄 v_n 沒有 e
     ⑥b ∪ → {e} → 寫 v_{n+1}{e} ────────────────────────────► 再套用一次
```

X1-a 那一段也說明了審查的第二句：成員自己的 ⑥a 也會把 e 再算進顯示值。

### (b) 候選修法

| 候選 | 做法 | 取捨 |
|---|---|---|
| A　成員端依 absorbedTag／lastMergedAt 剪事件（審查建議之二） | 名單上自己的 `absorbedTag == 記錄目前的 tag` 時，把記錄上早於 `lastMergedAt` 的事件全部剪掉 | **吸收不等於有結局**。被建立者讀過的事件可能落在 held（小孩刪除中）、needsConfirmation（舊世代卡）、waitingForPairedDebit、refusedAtCapacity、expired 這幾個桶子（`FC/StarEventLedger.swift` 的 `StarApplyResult`），它們都還要留在記錄上，照剪就是 F2。要剪得安全，建立者還得另外寫「這一版裡還沒有結局的 id 清單」，等於多一份 A。而且 X1-b 的兄弟裝置 outbox 還是蓋不到。**不採用。** |
| B　每位成員一個「已套用水位」（審查建議之一） | 名單 JSON 的每位成員加一個欄位，例如已套用 id 的 4 位元組指紋集合，或比 120 天更長壽的 `at` 上限 | A 不記事件屬於哪一位成員；`at` 是成員時鐘，不可信；指紋集合放進 `extRosterJSON` 會讓記錄變大。名單是 synthesized Codable（`FC/FamilyRecordExtras.swift:678-725`），舊版 1.17 建立者重寫名單時會把不認得的 key 丟掉，混版本時會**靜默失效**。可行，但又複雜又脆弱。**不採用。** |
| C　**修剪時保留還在記錄上的 id ＋ 成員端 upAt 規則**（建議） | 見 (c) | 不改任何線上格式。保留的範圍是「真的還有記錄帶著」，所以很精確。兄弟裝置 outbox 那個洞由成員端用本機欄位補上。 |
| D　事件帶伺服器時間 `srv`，建立者以 min(srv, 修改時間) 計齡 | 每筆事件多一個「第一次上傳的伺服器時間」的附加 key | 和第二輪 D 衝突：D 讓成員事件在建立者久未開時仍然要被收下（F2）。改用 srv 計齡後，建立者超過 90 天沒開，事件就全部過期、遺失。**不採用。** |

### (c) 建議方案（候選 C）

**C1　建立者修剪時保留（必做）**

1. 新的純函式，建議放在新檔 `FC/CreatorEventPins.swift`，避免和別人的修改衝突：
   ```swift
   enum EventPinning: Sendable, Equatable {
       case keep(Set<UUID>)   // 修剪 A／已決定時，這些 id 一律保留
       case suspend           // 這一輪 A／已決定都不修剪
   }
   static func make(roster: FamilyRoster, batch: MemberRecordStore.BatchFetch,
                    plan: MemberMergeGate.MergePlan) -> EventPinning
   ```
   - 只在三個條件**同時成立**時回 `.keep(...)`：名單上的 active 成員都在這一輪的 `fetchTargets` 裡（active 人數 ≤ `FamilyRoster.maxFetchTargets`）；每一位 active 成員的讀取結果都是 found 或 missing；`batch.skipped` 裡沒有 active 成員。其他情況一律回 `.suspend`。
   - `keep` 的集合＝`Set(plan.candidates.map(\.event.id))`。`plan.candidates` 只收 active 成員、判決是 merge 或 eventsOnly 的事件（`FC/MemberMergeGate.swift:575-601`）。已經吸收過、或超過 60 天的記錄也照常解事件（`:347-352`、`:430-439`），所以「還在記錄上的」一筆都不會漏。
   - **只收 active**：pending 的記錄任何知道家庭代碼的人都建得出來。如果把它們也算進來，攻擊者可以從 `_world` 可讀的 dataJSON 推算出 `asg:` 事件的 id，把 A 釘到 8,000 筆上限，讓所有人的事件都進不來。removed 的記錄本來就不再套用，不用保留。
2. `FC/FamilyRecordExtras.swift:239-245`：`prune(now:retentionDays:pinning: EventPinning = .keep([]))`。`.suspend` 時 applied 和 decided 都不修剪，dailyBonus 和 deletionLog 照舊修剪。`AppliedStarEventSet.prune` 與 `DecidedStarEventSet.prune` 加一個 `keeping: Set<UUID> = []` 參數。預設值維持現在的行為，舊的單元測試不用改。
3. `FC/CreatorPublishPlanner.swift`：`CreatorRoundContent`（`:292-330`）加 `var eventPinning: EventPinning = .keep([])`；`:712` 改成 `extras.prune(now:retentionDays:pinning: content.eventPinning)`。
4. `SVC` 建立者路線：`:1808-1817` 組 `CreatorRoundContent` 時帶上 `CreatorEventPins.make(roster:batch:plan:)`，`roster`、`batch`、`plan` 在 `build` 閉包裡都拿得到。
5. 診斷：`.suspend` 的那一輪在 `creatorRoundDiagnostic` 多記一個 `pins=suspend`，不加畫面文字。

**C2　成員端 upAt 規則（必做，補 X1-b）**

1. `FC/StarEventOutbox.swift` 的 `StoredStarEvent`（`:24-54`）加 `var upAt: Date?`，線上 key 是 `"up"`，ISO8601，用 decodeIfPresent，只在有值時寫出。它只存在本機 outbox 檔，**不會進成員記錄**，因為 `StarEvent.encode` 不知道這個欄位。
2. 新 API `markUploaded(ids: Set<UUID>, at: Date, code:)`：只填還沒有 upAt 的那幾筆，寫一次檔。
3. `SVC:1520-1531`：成員記錄寫入成功後（`saved != nil`），取 `saved.starEventsJSON` 的 id 集合呼叫 `markUploaded(..., at: saved.modificationDate ?? writeStartedAt)`。失敗就吞掉，不影響這一輪，只是下一輪少了保護。**一定要在寫入成功的同一輪做**：X1-b 的 B1 上傳完就閒置了，沒有「下一輪」可以補。
4. `FC/MemberOutboxNotices.swift` 加純函式：
   ```swift
   static func resolvedBySibling(stored: [StoredStarEvent], recordedIds: Set<UUID>,
                                 applied: AppliedStarEventSet, decided: DecidedStarEventSet,
                                 now: Date, minDays: Int = 90) -> Set<UUID>
   ```
   回傳同時符合下列條件的 id：`st == .committed`；`upAt != nil`；`now − upAt > minDays 天`；不在 `recordedIds`；不在 A，也不在已決定。`ExtDay.isBeforeEpoch(now)` 時回空集合（比照 F13）。
5. `SVC` 成員路線：放在 §6 啟用閘門通過之後、`mergeEvents`（`:1446`）之前。用 `existing` 記錄的事件 id 算出結果，`starOutbox.remove(ids:)`，筆數只記診斷。走到這裡表示：記錄就是自己的（`.mine`），這台的 deviceTag 在目前世代的 `activation.reviewedByDevice` 裡，兩者是同一條記錄血緣。
6. 為什麼是 90 天：在正常路徑上，事件從記錄上消失只有一個原因，就是某一台看到它已經有結局（`mergeEvents` 永遠帶著記錄上的事件；第二輪 P2-4 的強制重寫用的是記錄上那一份；idle 的前提是沒有事件）。上傳後 120 天內，A／已決定一定還記得它（A 修剪的起算點是建立者第一次看到的日子，不早於 upAt）。所以 90 天之前根本不需要這條規則；放在 90 天，是給時鐘偏差留 30 天緩衝，同時把「不正常路徑的誤丟」限縮在上傳 90 天以後。§6.4／§6.5 檢視捨棄掉的事件也會從記錄上消失，那是家長同意的結果，跟著丟和家長的決定一致。

**C3　鏡像補回（可選，降低混版本的殘留）**

`FC/CreatorPublishPlanner.swift:596-599` 組 `StarApplyInput` 之前：如果 `context.mirror?.epoch == state.epoch`，而且 `content.eventPinning` 是 `.keep(pins)`，就把 `mirror.applied` 和 `mirror.decided` 裡落在 `pins` 中、但 `state.extras` 已經沒有的 id 補回去（沿用鏡像裡的天數），之後 `:636` 的 insert 照舊。鏡像只記這台**成功寫出去過**的 A，所以補回來的一定真的套用過，方向安全。效果：舊版建立者裝置把仍在記錄上的 id 剪掉之後，新版裝置的下一輪會補回來。限制：如果在那之前是舊版裝置先處理了閒置成員回來的那一輪，還是會重複。

**規格改寫**：§4.4 I3 第二點改成：

> 修剪的例外靠「保留還在記錄上的 id」：建立者只在這一輪讀到全部 active 成員記錄時才修剪 A／已決定，而且不修剪任何仍出現在那些記錄上的 id。事件要再次被送到建立者面前只有兩條路：(i) 某一筆成員記錄帶著它——那它就還在 A 裡；(ii) 某台成員裝置的 outbox 帶著它，但記錄上已經沒有——那台裝置用 upAt 規則判定為已有結局，不再送出。建立者自己的 outbox 90 天過期，短於 120 天。殘留：舊版建立者會修剪，舊版成員兄弟不記 upAt。

接受窗口仍然是 90／120 天。

### (d) 相容性

- CloudKit schema、AppConfig、`FamilySnapshotData` 都不動。
- `extAppliedStarEvents`／`extDecidedStarEvents` 的二進位格式不變（`FC/FamilyRecordExtras.swift:435-578`），只是有些 id 留得比較久。1.13／1.16 不讀 ext，寫回時原樣保留。1.17.0／1.17.1 照常解碼；它們自己發布時會照舊修剪，這是殘留風險，可以由 C3 部分補回。
- A 的容量：被保留的 id 只會是閒置成員記錄上已經套用過的那幾筆，受限於成員記錄的大小（加上 H4 的視窗之後，每位成員最多約 1,700 筆）。8,000 筆上限仍是最後的防線，到上限時新事件暫停收下、不會遺失（`:2.3`）。
- 成員記錄不加任何欄位。outbox 檔多一個附加 key `up`：`StoredStarEvent` 的自訂 init 用 keyed container 解碼，舊 build 不認得的 key 會被忽略，舊 build 重寫時把它丟掉（只有降版才會遇到）。
- 混版本成員：舊版成員裝置不記 upAt，所以 X1-b 在舊版兄弟裝置上仍然存在。X1-a（單機）由建立者端修好，不管成員是哪一版。

### (e) 情境測試

**單元測試（現況應紅、修後應綠；新增的函式寫在新簽名上）**

1. `FamilyRecordExtrasTests`：applied／decided 各三筆，都是 121 天前第一次看到；`pinning: .keep([id1])` → 只剩 id1；`.suspend` → 三筆都在；預設 → 全剪（和現況一樣）。
2. `CreatorEventPinsTests`（新檔）：active 成員有一位讀取被略過 → `.suspend`；active 超過 20 位 → `.suspend`；pending 的記錄帶著 id → 不算進保留集合；全部讀到 → 保留集合等於 candidates 的 id。
3. `MemberRouteTests`：成員寫入成功後，outbox 裡上傳過的那幾筆都有 `upAt`，而且等於 saved 的修改時間。
4. `MemberOutboxNoticesTests`（或掛在既有類別底下）：`resolvedBySibling` 的五個條件逐一做反例（沒有 upAt、89 天、還在記錄上、在 A、pending）。

**TimeTravel 情境：X1-a**（`testX1_T2_memberIdle125Days_eventAppliedOnce`）
1. `bringUp(kidStars: 10)`。
2. 第 0 天：`completeTask(instance1, on: member)` 拿到 δ 和 e；`memberRound`。斷言 `memberRecordEvents()` 含 e。
3. 第 1 天：`creatorRound`。斷言 canonical 是 10＋δ，`serverApplied()` 含 e。
4. 第 30、60、90、121 天：只有建立者開（`creatorRound(p, at:)`）。
5. 第 121 天那一輪之後，斷言 `serverApplied()` **仍然含 e**。現況這裡就紅：e 已經被剪掉。
6. 第 125 天：`memberRound`。斷言成員本機是 10＋δ（現況紅：10＋2δ）；斷言 `memberRecordEvents()` 不含 e。
7. 第 125 天：`creatorRound`。斷言 canonical 是 10＋δ（現況紅：10＋2δ），建立者本機也是 10＋δ。
8. 第 126 天：`creatorRound`。斷言 `serverApplied()` 已經不含 e：記錄上沒有了，就照常修剪。

**TimeTravel 情境：X1-b**（`testX1_siblingIdle125Days_outboxEventNotResent`）
1. `bringUp`；`b2 = joinSiblingOfMember(mirrorOf: member)`；`memberActivation(on: b2, expecting: .secondDevice, keep: true, deviceTag: "b2-tag")`；`round(b2)`。`expecting` 的實際列舉值照 `MemberActivationMode` 取，`testF10` 有現成寫法可抄。
2. 第 0 天：`completeTask` 在 B1（`p.member`）；`memberRound`。修後斷言 B1 的 outbox 裡 e 有 upAt。
3. 第 1 天：`creatorRound`，e 進 A。
4. 第 2 天：`round(b2)`。斷言 `memberRecordEvents()` 不含 e。
5. 第 31、61、91 天：`round(b2)` 讓記錄保持新鮮；第 30、60、90、121 天：`creatorRound`。斷言第 121 天之後 A 不含 e（記錄上沒有，照常修剪）。
6. 第 125 天：`round(p.member)`。修後斷言 B1 的 outbox 不含 e，記錄也不含 e；現況是 e 被送回記錄上。
7. 第 125 天：`creatorRound`。斷言 canonical 是 10＋δ（現況紅：10＋2δ）。

**骨架要補的能力**（細節見第 5 節）：
- **G1**：`TimeTravelAdapter.ageServer`（`KTT/TimeTravelHarness.swift:818-834`）目前只推記錄的修改時間和成員記錄的時間，**沒有推 family-<code> ext 欄位裡的天數**。A 的 firstSeenDay 永遠是今天，永遠不會被剪，X1-a 第 5 步會**假綠**。這是前提，建議先寫一支骨架自測：`advance(days: 121)` 之後，A 裡那筆的天數要往前移 121 天。
- **G2**：建立者本機的 `AppliedMirror` 裡的天數也要推（C3 補回時才不會補出「今天」的天數）。`ageOutbox`（`:807-816`）重建 `StoredStarEvent` 時要**保留並往前推 `upAt`**，否則 X1-b 修好之後第 6 步仍然紅（upAt 永遠是今天，到不了 90 天）。

### (f) 要改的既有測試

- 預期**不必改斷言**：`FamilyRecordExtrasTests.testAppliedSetPruneAndAcceptanceWindow`、`testDecidedSetPrune`、`testPruneAppliesEveryRetentionRule`，因為預設 `.keep([])` 和現況等價。
- `StarEventLedgerTests.testPrunedAppliedIdCannotComeBackBecauseTheEventIsAlreadyExpired`（`:1292-1307`）：斷言仍然成立，它測的是 ledger 的窗口；但說明文字的前提「修剪時年齡一定超過 90 天」要改寫成新 I3 的說法。**只改註解。**
- 骨架 `TimeTravelAdapter.aged`／`ageOutbox`／`ageServer`：補 G1、G2。這是補骨架能力，不是放寬斷言。
- 我沒有找到「成員記錄上仍帶著已套用 id、超過 120 天後斷言 A 已修剪」的測試。萬一有，那正是 X1 的錯誤行為，要照新規則反轉，並在報告裡逐支說明。

### (g) 工作量與風險

- 工作量：C1 約半天，C2 約半天到一天，C3 約 2 小時，骨架 G1／G2 約半天，測試約半天，規格改寫 1 小時。合計 **2–2.5 天**。
- 風險：
  - C1 保留集合算少了（例如漏掉某種判決），X1 就沒修好；算多了只是 A 變大。`.suspend` 長期成立（某位成員的記錄一直讀不到）時，A 每天多約 20 筆，大約一年碰到 8,000 筆上限。要有診斷可以查。
  - C2 的誤丟：只會在上傳 90 天以後、記錄上不見、又沒有結局的情況下發生。已知會走到的不正常路徑只有一條：同一個 Apple ID 的另一台離開又重新加入、重建了記錄。這條路徑同時會讓這台的 deviceTag 不在新的 activation 裡，走不到這一段，所以實際上走不到。

---
## 2. H4＋P3-2：成員記錄與 outbox 只增不減

### (a) 問題重述與位置

| 環節 | 位置 | 行為 |
|---|---|---|
| 記錄上的事件 | `FC/MemberRecordStore.swift:730-746`（`mergeEvents`）、`:748-812`（`plan`，`:770` 把全部事件編進 `starEventsJSON`） | 記錄上的 ∪ outbox，**沒有大小上限** |
| 成員端不過期 | `SVC:1323-1326`（第二輪 D 的註解）、`SVC:1446-1452` | 事件會一直留到建立者合併為止 |
| 永遠不會有結局的事件 | 指向已永久刪除小孩的 held、malformed、建立者端判 expired 的 | 一直留在記錄和 outbox 上 |
| 寫入過大 | `FC/MemberRecordStore.swift:1021-1033`（`limitExceeded` 轉成 `"too-large"`）、`SVC:1514-1519` | 只記診斷，下一輪照樣寫、照樣失敗 |
| outbox 上限 | `FC/StarEventOutbox.swift:94`（`capacity = 5_000`）、`:161-176`（`appendPending`，`:166` 的 guard） | 到上限丟 `atCapacity`，`StarEventRecorder.swift:328-341` 回 `.failed`，**加扣星直接失敗** |
| outbox 寫入成本 | `FC/StarEventOutbox.swift:161-207` | 每次加星 `appendPending` 加上 `commit`，**整檔讀寫兩次再 fsync**。5,000 筆約 1.5 MB × 2 |
| 建立者批次讀 | `FC/MemberRecordStore.swift:1132-1212`（每批 5 筆，整批丟錯就整批略過） | 記錄長大之後，5 筆一批可能超過單次 2 MB（假設 1） |

**估算**（假設 2）：每筆約 290 B。成員的 dataJSON 200–300 KB，所以事件大約到 **2,400 筆**（每天 10 筆，約 240 天）整筆記錄就碰到 1 MB；outbox 的 5,000 筆大約要 500 天。

**比審查寫的更糟的一點**：碰到 1 MB 之後，不只是「新事件只剩本機」。30 天強制重寫的內容一樣大、一樣失敗，所以記錄的修改時間就停在最後一次成功寫入。90 天後，建立者把那筆記錄上的事件全部判成 expired（`FC/StarEventLedger.swift:697-701`）。那些事件永遠沒有結局，成員永遠不會把它們剪掉，記錄也永遠縮不回來，**整條管線永久卡死**，連建立者回來也解不開。

```
 現況（T1：建立者 iPad 幾個月沒開）
 成員手機每天：outbox +10 ──► mergeEvents（記錄∪outbox）──► 記錄 starEventsJSON +3 KB/天
   約 240 天：dataJSON 300 KB ＋ 事件 700 KB ≥ 1 MB ──► saveMemberRecord 丟 limitExceeded（too-large）
   之後：記錄停在舊版 ──► 90 天後建立者把舊版上的事件全判 expired ──► 永遠不進 A ──► 永遠不剪（卡死）
   約 500 天：outbox 5,000 ──► appendPending 丟 atCapacity ──► 「星星紀錄寫入失敗」，加扣星做不了
```

### (b) 候選修法

| 候選 | 做法 | 取捨 |
|---|---|---|
| A　壓縮或合併同小孩、同類型的事件，變成一筆淨額事件 | 成員端把舊事件合成一筆（新 id） | 新 id 會打破 §4.2「跨裝置做同一個動作得到同一個 id」的冪等性：另一台記了同一個 src，就會加兩次。要安全，淨額事件得列出每一筆成分的 id 和 δ；可是 1.17.0／1.17.1 建立者看不懂這種元素，`LossyEvent` 會把它丟掉，那幾筆就卡著不套用。bonusset 的暫存器語意、§4.9 的配對也全部要重寫。**不採用。** |
| B　已經在記錄上的事件，outbox 只留 id（P3-2 建議） | outbox 那一份去掉 δ | outbox 的 δ 有很多地方在用：§6.5 保留差額（`FC/MemberActivationFlow.swift:606`、`:709-710`）、F6 還原（`FC/PreActivationStarRestore.swift:132`）、離開前盤點（`FC/MemberDeparture.swift:83,100`）、L5（`FamilyDeletedView.swift:248`）。記錄被刪或換世代時，δ 就沒了。省下的只是本機空間，1 MB 的問題沒解。**不採用為主解。** |
| C　**記錄端上傳視窗＋outbox 兩層儲存**（建議） | 見 (c) | 不改任何線上格式。記錄大小一定有上限；加星的成本只和熱檔大小有關。代價是建立者久未開之後，積壓要分好幾輪送完。 |
| D　只調高 outbox 上限、加警告 | `capacity` 改大 | 每次加星整檔讀寫隨筆數線性變慢（20,000 筆約 6 MB × 2，主執行緒上可能要好幾百毫秒），1 MB 的問題也沒解。只作為 C 的一部分。 |

### (c) 建議方案（候選 C）

**H4-1　成員記錄的上傳視窗（純函式，放在 `MemberRecordPlanner.plan` 裡）**

1. 新純函式 `MemberRecordPlanner.uploadWindow(events:recordedIds:dataBytes:otherBytes:) -> (events: [StarEvent], deferContent: Bool)`，放在 `FC/MemberRecordStore.swift` 的 `plan` 旁邊。規則：
   - 「已在記錄上」＝`events` 中 id 屬於 `recordedIds`（`existing.starEventsJSON` 的 id）的那幾筆，**一律帶上，永遠不丟**。這條是 X1 C2 規則成立的前提：記錄上的事件只會因為有了結局而消失。
   - 其餘的（新的）依 `at` 由舊到新排序，同時間再比 id，逐筆加入；加入一筆時，`StarEventSource.pairedDebit(of:)`／`pairedCredits(of:)` 對得上、而且也在 events 裡的配對那一筆一起加（§4.9 的兩筆同進同出）。
   - 停止條件：事件 JSON 的累計大小超過 `eventBytesCap`（建議 512 KB），**或**整筆記錄的大小（dataJSON＋事件＋`otherBytes`＋8 KB 欄位與額外開銷）超過 `recordBytesTarget`（建議 900 KB，和規格 §2.3 的 900 KB 縮減門檻一致）。
   - 如果光是 dataJSON 加上已在記錄上的事件就超過 `recordBytesTarget`，回 `deferContent = true`。
2. `plan`（`:748-812`）的改法：
   - idle 判定（`:757-760`）仍然看**完整的** `inputs.events.isEmpty`，不是看視窗之後的。
   - `dto.starEventsJSON` 改用視窗之後的事件（`:770`）。
   - `deferContent` 為真時走 `snapshot == nil` 那一條（`:783-785`，清掉 dataJSON 和 contentHash），內容留在本機，等記錄縮小再送；這一輪的診斷記 `content-deferred`。
   - `unchanged`（`:814-822`）比的是視窗之後的 id 集合。視窗滿了、又沒有新的結局時，會得到 `noChange`，不會每一輪都重寫。
   - 30 天強制重寫（`:795-806`）沿用記錄上那一份，不受影響。
3. ⑥a 顯示值、`noteCreatorQuiet`、`lateBonus` 都繼續用 `SVC:1446` 算出的**完整** events。視窗只影響寫上去的那一份。
4. 衝突重試的 `replan`（`SVC:1500-1512`）會重新呼叫 `plan`，視窗也會跟著重算，不用另外處理。
5. 吞吐量：建立者每一輪套用一個視窗（約 1,700 筆）；成員下一輪剪掉這一批、送出下一批。積壓 N 筆大約需要 N/1,700 次「建立者一輪＋成員一輪」。

**H4-2　outbox 拆成兩層（`FC/StarEventOutbox.swift` 整檔改寫，公開 API 不變）**

1. 檔案：`<code>.json` 是**熱檔**，格式和現在一樣，另加一個附加的 optional key `archivedCount`；`<code>.archive.json` 是**封存檔**，用同一種 `StarEventOutboxFile` 格式，裡面的事件都是 `st: c`。
2. 只碰熱檔的操作：`appendPending`、`commit`、`discard`、`dropPending`。這幾個是每次加星都會走的路，成本只看熱檔大小。
3. `consolidate(code:)` 是新增的：把熱檔裡 committed 的事件搬進封存檔。順序固定：**先寫封存檔（fsync）→ 再把熱檔裡那幾筆刪掉並更新 `archivedCount`（fsync）**。兩次寫入之間被殺掉，同一筆會同時在兩個檔裡；讀取時合併去重，所以不會遺失，也不會多出一筆。
   - 呼叫點：成員路線在 `pruneResolvedMemberOutbox` 之後（`SVC:1322` 之後）；建立者路線在 `expireStaleOutboxEvents` 之後（`SVC:1567` 之後）。
4. 讀取：`load`、`committedEvents`、`allEvents`、`count`、`expiredEvents` 回傳**合併後的結果**。同一個 id 時，committed 優先於 pending；兩邊都是 committed 時取熱檔那份。呼叫端一行都不用改。
5. 跨兩個檔的操作：`remove(ids:)`、`expire(now:)`、`markUploaded`（X1）、`clear(code:)`。`clear` 要連封存檔一起刪；`MemberDeparture.clearLocalSyncState`（`FC/MemberDeparture.swift:155-175`）走的就是 `clear`，所以離開與清除也會一併涵蓋。
6. 上限：`init(directory:capacity: Int = 50_000)` 改成可注入。判斷式改成 `熱檔筆數＋archivedCount ≥ capacity` 才丟 `atCapacity`。50,000 筆以每天 10 筆算大約 13 年，實際上碰不到。「拒絕新事件、不丟舊事件」的原則（設計 §4.3）不變。
7. 升級後的第一輪：舊版留下的單檔就是熱檔，可能已經有幾千筆。第一次 `consolidate` 之前，加星還是慢的，但不會因為 5,000 筆而失敗，因為上限已經換成 50,000。

**H4-3　建立者批次讀遇到整批太大時改成逐筆讀**（`FC/MemberRecordStore.swift:1174-1212`）

整批丟 `limitExceeded`、而且這一批不只一筆時，同一批改成一筆一筆讀。逐筆讀的結果照現有的三個桶子歸類（found／missing／skipped），其他錯誤照舊停掉剩下的批次。

**H4-4（不建議這一輪做）**：成員端把「小孩在 canonical 已經永久刪除超過 30 天（vault 也過期）」的事件移出上傳。這一條要另外定「永久」的判斷，留到下一案。這一輪靠 H4-1 的視窗把它們的大小框住就夠了。

**畫面**：不新增文字。既有的「建立家庭的裝置已超過 N 天沒同步，這台的 M 顆星星要等它打開 App」（`memberCreatorQuiet`，`SVC:2426-2447`）已經涵蓋積壓的情況。視窗滿了、內容延後送出時只記診斷代號。這樣 `Localizable.xcstrings` 不必動，也就不會和另一位實作者衝突。

```
 修後
 加星 ──► 熱檔 appendPending／commit（檔小，O(熱檔)）
 每輪 ──► consolidate：熱檔的 committed ──► 封存檔
 ⑥b：events＝記錄∪(熱檔＋封存檔) − A − 已決定　（完整的，餵 ⑥a）
 ⑦ ：uploadWindow(events)＝記錄上已有的（全帶）＋最舊的新事件（≤ 512 KB，整筆 ≤ 900 KB）──► 一定寫得進去
 建立者：套用這個視窗 ──► 成員下一輪剪掉、送下一窗
```

### (d) 相容性

- **成員記錄格式完全不變**：`starEventsJSON` 仍然是由完整事件組成的陣列，只是一次帶的筆數比較少。1.17.0／1.17.1 建立者照常讀，不受影響。1.13／1.16 根本不讀成員記錄（假設 3）。
- 如果某個候選方案改了陣列的形狀，影響會是這樣（用來說明為什麼不改）：
  - 在事件物件上加附加 key：`StarEvent` 的 keyed 解碼會忽略不認得的 key，舊 1.17 讀得過去。
  - 在陣列裡放「不是事件」的元素，例如壓縮摘要：`LossyEvent`（`FC/StarEventLedger.swift:170-173`）會把那一筆丟掉並記一筆 issue，舊建立者就**不會套用**它（卡住，但不會雙算）。
  - 把頂層改成物件：舊建立者整包解碼失敗、得到 0 筆事件（`:149-153`），那位成員的星星全部卡住。
- 混版本成員：舊版 1.17.x 兄弟裝置照舊把全部事件寫上記錄，可能寫出接近 1 MB 的記錄。新版裝置照「記錄上已有的一律帶上」處理，再不行就延後送內容。舊版裝置寫不進去的那一輪，是它原本就有的問題。
- outbox 封存檔是新的本機檔。降版（只有 TestFlight 才降得了）時，舊 build 只讀熱檔，看不到封存的事件，顯示值會少那幾筆，但記錄上的那一份還在。寫進已知限制。
- CloudKit schema、AppConfig、`FamilySnapshotData` 都不動。

### (e) 情境測試

**單元測試**
1. `MemberRecordStoreTests`：
   - 4,000 筆新事件、`existing == nil`：寫出去的事件 ≤ 512 KB、是最舊的那一批、配對一起出現，`idle == false`。
   - `existing` 帶 3,000 筆、outbox 再加 2,000 筆：3,000 筆一筆都不少，新的照預算加。
   - dataJSON 850 KB 加上記錄上 100 KB 的事件：`deferContent`，dataJSON 和 contentHash 被清掉。
   - 視窗滿、沒有變化：`.skip(.noChange)`。
2. `StarEventOutbox` 兩層：
   - consolidate 之後熱檔只剩 pending、封存檔有 committed，合併讀取的結果和搬移前完全相同。
   - 模擬「封存檔寫完、熱檔還沒寫」被殺掉：不多不少。
   - `remove`、`expire` 跨兩個檔。
   - `clear` 兩個檔都刪。
   - 注入 `capacity: 10`：第 11 筆被拒，舊的 10 筆都還在。
   - 封存檔有 5,000 筆、熱檔是空的：`appendPending` 成功。
3. `MemberRecordStoreTests.fetchMembers`：fake 第一次整批丟 `limitExceeded` → 改成逐筆讀，最後三個桶子加起來等於傳進去的名單。

**TimeTravel：記錄上限**（`testH4_T1_creatorAway_backlogDrainsWithoutLimitExceeded`）
1. `bringUp(kidStars: 10)`。
2. 用 G3 的 bulk 工具在成員 outbox 塞 3,000 筆 committed 的 `adj:` +1 事件（`at` 由 200 天前到現在均勻分布），本機小孩星星同步設成 3,010，`SelfWrittenStars` 的出處一起更新。
3. `memberRound`。斷言 `memberRecordDiagnostic == nil`，記錄整筆 ≤ 900 KB。現況紅：G4 生效之後是 `too-large`。
4. 迴圈「`creatorRound`；`memberRound`」，直到 `memberRecordEvents()` 為空，最多 5 次。每次之後斷言 canonical 只增不減，而且不超過 3,010。
5. 最後斷言：canonical＝3,010，A 剛好有 3,000 筆；成員本機＝建立者本機＝3,010；`UnexplainedStarStore` 是空的。

**TimeTravel：outbox 上限**（`testP3_2_memberOutboxPastFiveThousand_stillRecordsStars`）
1. `bringUp`；用 G3 在成員 outbox 塞 5,000 筆 committed 事件。
2. `adjust(+1, kid:, on: member)`。現況紅：harness 的 `adjust` 會 XCTFail「adjustStars 寫 outbox 失敗」。修後：成功，新事件在 outbox 裡。
3. `memberRound`，然後斷言熱檔已經 consolidate（只剩 0 筆 committed）。

**骨架要補的能力**：G3（bulk 塞 outbox）、G4（fake gateway 在 `saveMemberRecord` 擋超過 1 MB 的寫入）、`ageOutbox` 改成兩個檔分別往前推（不然封存檔裡的事件不會變老）。細節見第 5 節。

### (f) 要改的既有測試

- `KTT/StarEventRecorderTests.swift:165-179 testCapacityRefusesNewEventsInsteadOfDroppingOld`：現在用 `StarEventOutbox.capacity`（5,000）把檔塞滿。改成注入小上限，例如 `StarEventOutbox(directory:capacity: 10)`；斷言的語意（拒絕新的、一筆舊的都不丟）完全不變。不改的話，要塞 50,000 筆，大約 15 MB，測試會很慢。
- `KTT/StarEventRecorderTests.swift:144`（斷言熱檔存在）、`:184`（壞檔改名留證）：只要熱檔仍是 `fileURL(code:)`，就不用改。壞檔的處理要擴到封存檔（另外加一支測試）。
- `MemberRouteTests.testMemberRecordWriteErrorsBecomeTheSection31Notices`（`:1520-1540`）：它是用錯誤注入造出 `limitExceeded`，和視窗無關，**不用改**。
- `KTT/TimeTravelHarness.swift:807-816 ageOutbox`：要改成兩個檔分別推（骨架改動）。
- 其他用 `committedEvents`、`allEvents` 斷言內容的測試：讀取回傳合併後的結果，預期不必改。如果有測試直接讀 `<code>.json` 的位元組來斷言事件，consolidate 之後內容會被搬走——我 grep 只找到上面那三處 `fileURL(code:)`。

### (g) 工作量與風險

- 工作量：H4-1 約半天到一天（含配對與預算）；H4-2 約 1.5 天（所有 API、fsync 順序、合併去重、測試）；H4-3 約 2 小時；骨架 G3／G4 約半天；TimeTravel 約半天。合計 **3.5–4 天**。
- 風險：
  - H4-2 是 F2 的核心。兩次寫入的順序、合併時誰優先、`discard` 只碰熱檔的 pending——任何一個寫錯都會掉星星或幽靈加星，必須逐條做單元測試。
  - 視窗讓積壓要分好幾輪送完。A 的 8,000 筆上限加上 120 天保留期，會限制大量積壓消化的速度：超過約 7,000 筆時，要等舊的 A 項目到期才收得下。這是既有限制（規格 §2.3），寫進已知待辦。
  - 延後送內容（`deferContent`）在實務上應該碰不到（dataJSON 要超過約 400 KB 才會發生）。真的發生時，內容修改會晚到。

---
## 3. 6b：刪除經私有庫鏡射過來時，暫存被丟掉

### (a) 問題重述與位置

規格 §4.7 最後一條（`:646`）的規則：記錄上既有、但這一輪不在快照也不在 parked 集合的暫存，要看「這台上一輪認不認得」。認得而現在沒有了，就當成「這台按了［刪除］（或刪除已鏡射過來）」，這一次寫入就丟掉；不認得就續帶。6b 後來補了一條：持有 vault 的那台，vault 內的小孩算 parked（`SVC:1817`：`parkedChildIds: parked ∪ vault.childIds`），所以按［刪除］的那台會多留 30 天。

缺口在於：同一個 Apple ID 的**另一台**建立者（C2）沒有 vault，它認得這個小孩，刪除又是經私有庫鏡射過來的，所以 C2 一發布就把暫存丟掉。之後成員按［保留］、在 C2 合併時，B 沒有這個小孩；(g) 中和時 C2 的本機、B、vault 都沒有他，結果是 0（`FC/MemberMergeGate.swift:190-205`），canonical 也變成 0。

| 環節 | 位置 |
|---|---|
| 續帶規則本體 | `FC/CreatorPublishPlanner.swift:455-475`（`starsWritten(of:carrying:recorded:recognized:carryable:from:)`），條件 `!recognized.contains(id) && carryable.contains(id)` |
| 呼叫點：建立者路線 | `FC/CreatorPublishPlanner.swift:705-709`（`recognized: context.mirror?.recognizedChildIds`、`carryable: carryableChildIds(in: extras.deletionLog)`） |
| 呼叫點：state-only 發布 | `FC/CreatorPublishPlanner.swift:786-792` |
| 「認得」的定義 | `FC/CreatorSyncStore.swift:59`（`recognizedChildIds = starsWritten.keys − carriedForward`） |
| 續帶期限 | `FC/CreatorPublishPlanner.swift:477-479`（`carryableChildIds`：記錄上有 profile 刪除紀錄）；紀錄 30 天後修剪（`FC/FamilyRecordExtras.swift:774-781`，以 `deletedAt` 計） |
| vaultRef 格式 | `FC/DeletionVault.swift:152-162`（`"<device>|<fileName>"`）；`DeletionLogEntry.vaultRef`（`FC/FamilyRecordExtras.swift:745`） |
| 建立者自刪小孩 | `SettingsView.deleteChild` 經 `PendingChildDeletionDecision.confirmDelete` 寫 vault 和 journal（`KidHabitTracker/Services/PendingChildDeletion.swift:89-110`、`:180-200`，device＝`CloudKitSyncService.localDeviceIdentifier`） |

```
 C1（建立者 iPhone）            私有庫鏡射          C2（建立者 iPad，同 Apple ID）       成員
 deleteChild X（42 顆）
  → vault(C1)＋journal(vaultRef=C1)
 發布：dataJSON 沒有 X，
       starsWritten[X]=42（vault 內＝parked），
       deletionLog[X].vaultRef=C1
                         ── 刪列＋標記 ──►  本機 X 消失（沒有 vault、沒有 park）
                                            發布：recognized ∋ X、X 不在快照、不 parked
                                                  → 丟掉 starsWritten[X]  ← 缺口
                                                                                 看到刪除卡 → ［保留］
                                                                                 寫回 X（updatedAt 新）
                                            合併：X 復活；B 沒有 X；(g) 本機／B／vault 都沒有 → 0
                                                  canonical X＝0（應該是 42）
```

### (b) 候選修法

| 候選 | 做法 | 取捨 |
|---|---|---|
| A　30 天內有 profile 刪除標記、但沒有 vault 的小孩也續帶（S2 試過、撤回） | 以 tombstone 判斷 | 這樣連「這台自己持有 vault、vault 過期了」的情況也續帶，四支釘住 6b 的測試因此變紅（S2 報告末節）。**不採用。** |
| B　**依 vaultRef 判斷是誰持有 vault**（建議） | 認得、不在快照、不 parked 的小孩：記錄上有一筆 profile 刪除紀錄，它的 vaultRef 指向**別台**（或沒有 vaultRef），就當成從別台鏡射來的刪除，改走「不認得」那條續帶；指向這台就照舊丟 | 四支既有測試在現有骨架下保持綠（理由見 (f)）。改動極小：只換兩處 `recognized:` 參數。 |
| C　以這台本機的 DecidedDeletions 判斷（這台有沒有按過［刪除］） | 有決定紀錄才丟 | `CreatorRouteTests` 的 `confirmDelete` 用的是預設的 `.default()` deletionStore，不是測試目錄，所以讀不到這台的決定，既有測試會紅。另外，成員發起、這台偵測到的刪除也沒有「決定」紀錄。**不採用。** |
| D　一律續帶到紀錄的 30 天期限（不分誰持有 vault） | 只看 `carryable` | 最簡單，實務上 vault 和紀錄同時到期（都以 `deletedAt` 起算 30 天），差別只出現在測試的模擬裡。但四支測試要改成新語意。**當退路。** |

### (c) 建議方案（候選 B）

1. `FC/CreatorPublishPlanner.swift`，在 `carryableChildIds`（`:477-479`）下面新增：
   ```swift
   /// 記錄上的 profile 刪除紀錄裡，vault 不在這台（vaultRef 指向別台，或沒有 vaultRef）的小孩。
   /// 這台「認得、現在沒有」的小孩如果在這裡，代表刪除是另一台做的、經私有庫鏡射過來的——
   /// 這台沒有按［刪除］，也沒有 vault 可以撐 30 天，照「不認得」那條續帶（期限仍是紀錄的 30 天）。
   static func foreignVaultChildIds(in log: [DeletionLogEntry], device: String) -> Set<UUID> {
       Set(log.filter { entry in
           guard entry.kind == Tombstone.Kind.profile.rawValue else { return false }
           guard let ref = entry.vaultRef, let parsed = DeletionVault.parse(ref: ref) else { return true }
           return parsed.device != device
       }.compactMap { UUID(uuidString: $0.entityId) })
   }
   ```
2. 兩個呼叫點只換 `recognized:` 這個參數：
   - `:707`：`recognized: (context.mirror?.recognizedChildIds ?? []).subtracting(foreignVaultChildIds(in: extras.deletionLog, device: context.deviceIdentifier))`
   - `:789`：同上，log 用 `DeletionLogEntry.pruned(state.extras.deletionLog, now: context.now)`，和同一個呼叫裡算 `carryable` 用的是同一份。
   - `starsWritten` 的函式本體和簽名都不動。因為「vault 在別台」的集合一定包含在 `carryable` 裡（兩者都從同一份 profile 紀錄來），從「認得」拿掉之後就會走原本的續帶分支，而且會被記成 `carriedForward`。下一輪鏡像就把它當成「不認得」，同樣受紀錄 30 天的期限約束。
3. `context.deviceIdentifier` 已經在 `CreatorPublishContext` 裡（`:210`），值和寫 vaultRef 時用的是同一個 `localDeviceIdentifier`（`SVC:429-445`、`PendingChildDeletion.swift:192`）。
4. 規格 §4.7 最後一條（`:646`）改寫：
   > 認得而現在沒有了：記錄上這個小孩的刪除紀錄指向這台的 vault（＝這台按了［刪除］，或這台偵測到的刪除，而 vault 已經過期），這一次寫入就丟掉；指向另一台、或沒有 vault 參照（＝刪除是另一台做、經私有庫鏡射過來的），和不認得的一樣在紀錄的 30 天內續帶。
5. （可選）混版本補救：舊版 C2 已經把暫存丟掉、新版 C1 的鏡像裡還有時，可以從 `mirror.starsWritten` 補回記錄上沒有、而且在 `foreignVaultChildIds ∪ vault.childIds` 裡的小孩。小孩刪除後 canonical 星星不會再變，所以鏡像的值仍然正確。建議等真的遇到再做。

### (d) 相容性

- `extStarsWritten` 的格式不變（`[String: StarsWrittenEntry]`），只是有幾個小孩的暫存多留最多 30 天。規格 F23 已經接受「星星三個數字留在 extStarsWritten 直到決定為止」，6b P2 也接受「按［刪除］後再留 30 天」（規格 §5.3），這次是把同一個期限延伸到沒有 vault 的那一台。隱私範圍不變，仍然只有數字。
- 1.13／1.16 不讀 ext，寫回時原樣保留。1.17.0／1.17.1 建立者仍用舊規則，會把暫存丟掉，這是殘留（可選第 5 點可以部分補救）。成員記錄、CloudKit schema、AppConfig、`FamilySnapshotData` 都不動。

### (e) 情境測試

**單元測試**（`KTT/CreatorPublishTests.swift`）：鏡像認得 childB、childB 不在快照也不 parked，記錄上有 childB 的暫存，另外三種刪除紀錄：
- vaultRef＝`"other-device|f.json"` → 續帶，`carriedForward == [childB]`。現況紅：會被丟。
- vaultRef＝`"\(context.deviceIdentifier)|f.json"` → 丟（和現況一樣）。
- vaultRef＝nil → 續帶。

**TimeTravel**（`testSixB_creatorSiblingMirroredDeletion_memberKeeps_canonicalKeeps42`）：
1. `bringUp(kidStars: 42)`，把 `p.creator` 的 deviceId 設成 `"dev-C1"`（G6）。
2. `c2 = joinSiblingOfCreator(seed:, deviceId: "dev-C2")`（G5）；`round(c2)`。斷言 c2 走建立者路線，c2 的鏡像認得這個小孩。
3. `deleteChildOnCreator(kid, on: p.creator)`；`creatorRound`。斷言 `serverStarsWritten()[kid]?.currentStars == 42`，`serverDeletionLog()` 裡 kid 那一筆的 vaultRef 以 `"dev-C1|"` 開頭。
4. `mirrorChildDeletion(kid, from: p.creator, to: c2)`（G7）；`round(c2)`。斷言 `serverStarsWritten()[kid]?.currentStars == 42`。**現況紅：nil。**
5. `memberRound`；確認成員出現刪除卡；`keepRemotelyDeletedChild(kid, on: member)`；`memberRound`。
6. `round(c2)`，在 C2 合併。斷言 canonical 的 kid 是 42／42（現況紅：0），C2 本機是 42，`UnexplainedStarStore` 是空的。
7. `memberRound`。斷言成員本機是 42。
8. 對照組（同一個劇本、在 C1 合併）：現況就應該是綠的（C1 有 vault，H2 中和用 vault）。用來證明紅燈只出在沒有 vault 的那台。

骨架需要 G5、G6、G7、G9（見第 5 節）。

### (f) 要改的既有測試：預期**四支都不必改斷言**

這四支測試的骨架都用同一個行程內共用的 deviceIdentifier（假設 5），所以「vault 在這台」那一支永遠成立，會照舊丟：

- `CreatorRouteTests.testTheDeletingDeviceDropsAStashAnotherDeviceCarriedForward`（`KTT/CreatorRouteTests.swift:623-674`）：A 台 vault 過期那一輪，刪除紀錄的 vaultRef 是偵測時寫的同一個 id，算「這台的」，照舊丟。B 台從頭到尾都不認得 X，走原本的續帶分支，不變。
- `CreatorRouteTests.testAnotherCreatorDeviceThatNeverHadTheChildCarriesHisStashForward`（`:572-621`）：B 不認得 X，不受影響。
- `CreatorRouteTests.testConfirmingTheDeletionDropsTheParkedBaselineButKeepsHeldEventsForExpiry`（`:497-563`）：單機，vaultRef 是自己，vault 過期後照舊丟。
- `HeldChildDeletionTests.testExpiredHoldParksTheChildAndConfirmDeleteRewritesTheVault`（`KTT/HeldChildDeletionTests.swift:229-335`）：同上，`round5` 照舊丟。
- `CreatorPublishTests.testStashOfAChildThisDeviceRecognizedLastRoundIsDroppedOnceHeIsGone`（`:1628-1663`）：前半那份記錄沒有刪除紀錄，`carryable` 和「vault 在別台」都是空的，照舊丟；後半是 parked，不受影響。

**要改的只有說明文字**：四支測試和 `CreatorRouteTests.swift:25` 表格裡的「這台認得 → 丟」，改成「這台持有 vault（刪除紀錄指向這台）→ vault 過期後丟」。

S2 當時讓這四支轉紅的是候選 A（以 tombstone 判斷）。候選 B 以 vault 的主人判斷，正好保住這四支釘住的語意。實作者要實跑確認，如果有任何一支轉紅，就停下來回報，不要改斷言。

### (g) 工作量與風險

- 工作量：程式約 2 小時；骨架 G5、G6、G7、G9 約 1 天（和 L4 共用）；測試約半天。合計約 **1.5 天**（不含 L4 共用的骨架就是半天）。
- 風險：低到中。
  - 錯誤的方向只有「多續帶」（最多 30 天，只有數字）。
  - 真正要小心的是 deviceIdentifier 的覆寫只能在測試裡生效（`#if DEBUG` 或只有 internal 存取），不能影響正式版的 Keychain 值。

---
## 4. L4 後半：偵測器只看本輪開始前的本機快照

### (a) 問題重述與位置

`(h)` 新刪除的判定是：成員的標記真的會殺掉 **preRound**（本輪開始前的本機快照）裡的實體，條件是 `wholeSeconds(deletedAt) ≥ wholeSeconds(實體時鐘)`，而實體時鐘只從 preRound 取（`FC/CreatorDeletionDetector.swift:119-133`，其中 `:127-129` 是 (A) 的兩道 guard；實體查找在 `:189-232`）。可是真正的合併鏈是 `[canonical] + 成員快照`（`FC/MemberMergeGate.swift:575-578`），而合併規則 2 是「實體比標記新就復活、並丟掉標記」（`KidHabitTracker/Services/SnapshotMergeService.swift:150-163`）。只要 canonical 被**第三方**更新過，偵測結果就會和合併結果不一致。第三方是同一個 Apple ID 的另一台建立者 C2：它的修改還沒經私有庫鏡射到這台（C1）。

- **假刪除（L4 原本講的）**：成員在 10:00 刪掉範本 T；C2 在 10:05 改了 T 並發布。C2 合併時 T 比標記新，T 復活、標記丟掉，canonical 的 T 是 10:05、沒有標記。C1 這一輪：候選＝成員標記 − canonical 標記，T 是候選；preRound 的 T 是 9:00 的舊版，所以「殺得掉」，偵測到一筆新刪除，寫 vault 和 journal，出現橫幅「媽媽的 iPhone 刪除了 T」。可是同一輪的合併裡 canonical 的 T 贏，T 根本沒被刪。
- **漏掉的真刪除（同一個根因的反方向，這次一起修）**：C2 新建範本 T2 並發布；成員合併 canonical 拿到 T2，然後刪掉。C1 的 preRound 沒有 T2（還沒鏡射過來），`entity(for:)` 回 nil，**不算新刪除**，不寫 vault、不寫 journal。合併鏈裡 canonical 先把 T2 帶進來、成員的標記再把它殺掉，T2 就被刪了，沒有紀錄也沒辦法復原（F3）。M14 只擋住「本機 store 全空」的那一種情況（`:138-151`）。

```
 時間軸（C1＝這台、C2＝同 Apple ID 另一台、M＝成員）
 M  10:00 刪 T（標記 10:00）──► 成員記錄
 C2 10:05 改 T ──► 合併（T 10:05 > 標記 → 復活、丟標記）──► canonical：T@10:05，沒有標記
 C1 10:10 這一輪：
     preRound：T@09:00（C2 的修改還沒鏡射過來）
     候選＝{T}（成員有、canonical 沒有）
     偵測：10:00 ≥ 09:00 → 新刪除 ✗　→ vault、journal、橫幅（假的）
     合併鏈：[canonical T@10:05] + [成員標記 10:00] → T 存活 ✓
```

呼叫點：`SVC:1727-1729`（`deletionDetector.newDeletions(from:preRound:known:localActivity:now:)`）、`SVC:1736-1738`（`vault.save(detected, from: preRound, ...)`）。協定定義在 `FC/MemberMergeGate.swift:50-74`。

### (b) 候選修法

| 候選 | 做法 | 取捨 |
|---|---|---|
| A　**偵測器也拿 canonical 和合併鏈**（建議） | 實體在 preRound ∪ canonical 裡找；時鐘取「preRound＋這台的日記」、canonical、鏈上每一份成員快照三者的最大值 | 仍然是合併之前的預測，維持「journal 先於任何本機改動」（F3）的順序。這種預測和合併規則 2 用的是同一套比較，結果一致。vault 切片要能改從 canonical 切。 |
| B　合併之後再驗證，發布前撤回假的 | 合併完檢查偵測到的實體是不是真的不見了，還在就把那一筆從 journal 撤回 | 要新增撤回 journal 的 API；vault 已經寫了；合併完、撤回之前被殺掉的話，下一輪照樣會發布假紀錄。**只當作補強**，見 (c) 第 6 點。 |
| C　只用 canonical，不用 preRound | — | 會漏掉「這台本機有、canonical 沒有」的實體（建立者剛建、還沒發布），偵測不到真正的刪除，就是 F3。**不採用。** |

### (c) 建議方案（候選 A）

1. **協定**（`FC/MemberMergeGate.swift:50-74`）：方法名稱維持 `newDeletions`。`HeldChildDeletionTests.swift:593-612` 和 `CreatorRouteTests.swift:1172` 用原始碼比對字串 `deletionDetector.newDeletions(` 和呼叫順序，所以名字不能改。只多加兩個參數：
   ```swift
   func newDeletions(from candidates: [CandidateTombstone],
                     preRound: FamilySnapshotData,
                     canonical: FamilySnapshotData?,          // 新：這一次嘗試讀到、合併前的 state.decoded.snapshot
                     memberSnapshots: [FamilySnapshotData],   // 新：plan.chain.dropFirst()（已夾時鐘、已中和）
                     known: KnownDeletions,
                     localActivity: [UUID: Date],
                     now: Date) -> [DetectedDeletion]
   ```
   再加一個 `extension CreatorDeletionDetecting`，提供舊簽名的轉呼叫版本（`canonical: nil, memberSnapshots: []`），讓 `KTT/CreatorDeletionDetectorTests.swift:102` 和 `KTT/MemberMergeGateTests.swift:658` 的舊呼叫照常編譯。`NoOpDeletionDetector` 要跟著實作新簽名。
2. **實體查找**（`FC/CreatorDeletionDetector.swift:189-232`）：拆成兩步。
   - `entityClock(kind:id:in:extra:) -> (title, clock)?`：同一份 switch，可以對任何一份快照呼叫。小孩照樣用 `childActivityClock`，只有 preRound 那一份帶 `localActivity[id]`。
   - `newDeletions` 裡：`local = entityClock(preRound)`、`remote = entityClock(canonical)`、`others = memberSnapshots.compactMap { entityClock($0) }`。local 和 remote 都是 nil 就 `continue`（沒有東西可以失去）。標題優先取 local，其次 remote。時鐘取 `max(local, remote, others...)`。殺得掉的條件仍然是 `wholeSeconds(deletedAt) ≥ wholeSeconds(maxClock)`。
   - 刪除者自己的快照裡沒有這個實體，自然不會計入；其他成員的版本若比較新，會讓實體復活，這和合併規則 2 一致。
3. **vault 切片**（`FC/DeletionVault.swift:254-283`）：`save(_:from:fallback:canonicalStars:...)` 多一個 `fallback: FamilySnapshotData?`。`VaultPayloadBuilder.slice(preRound, ...)` 回 nil 時改切 `fallback`。**這一步一定要和第 2 點一起做**：否則「只在 canonical 有」的實體一被偵測到，就沒有 ref，`SVC:1742-1746` 的 `vaultRefs.count == detected.count` 不成立，那一輪中止。下一輪偵測到同一筆，又中止，形成**每一輪都中止**的死結。
4. **呼叫點**（`SVC:1727-1738`）：傳 `canonical: state.decoded.snapshot`、`memberSnapshots: Array(plan.chain.dropFirst())`、`fallback: state.decoded.snapshot`。順序不變（`vault.prune` → 偵測 → vault → journal → 合併），所以原始碼比對的測試照樣通過。
5. 規格 §3.2 (h)（`:394-399`）改寫成：「這個標記真的會殺掉這一輪合併後的實體：實體在本輪開始前的本機快照或 canonical 裡；deletedAt 取整秒後 ≥ 本機（含日記）、canonical、合併鏈上成員快照三者時鐘的最大值」。
6. （可選補強，處理衝突重試的殘留）：第一次嘗試偵測到、寫進 journal 之後收到 `serverRecordChanged`，第二次用比較新的 canonical 重做，這時已經不算新刪除了，但 journal 那一筆還在，照樣會發布。補法：`build` 閉包裡，把**這一輪**加進去的 journal 鍵（`lastDetected`，`SVC:1756-1758`）在重試時重新判定，不再成立而且實體在新 canonical 裡活著的，從 journal 撤回並刪掉 vault 檔。窗口很小（同一輪內兩台同時寫），建議列為已知待辦，不在這一案做。

### (d) 相容性

不改任何資料格式：`extDeletionLogJSON` 的條目、vault 檔、journal 都維持原樣。偵測器只影響這台的 journal、vault 和橫幅。1.13／1.16 不受影響。1.17.0／1.17.1 建立者照舊用 preRound 偵測（殘留：它們仍可能記下假紀錄，也仍可能漏掉真刪除）。CloudKit schema、AppConfig、`FamilySnapshotData` 都不動。

### (e) 情境測試

**單元測試**（`KTT/CreatorDeletionDetectorTests.swift`，用新簽名）
1. preRound 的 T@09:00、canonical 的 T@10:05、標記 10:00 → 不偵測。（用舊行為寫同一個輸入會偵測到，用來說明假刪除。）
2. preRound 沒有 T2、canonical 的 T2@09:00、標記 10:00 → 偵測到，標題取自 canonical。
3. preRound 的 T@09:00、canonical 的 T@09:00、另一位成員快照的 T@10:05、標記 10:00 → 不偵測。
4. 小孩：preRound 有日記活動 10:05、canonical 09:00、標記 10:00 → 不偵測（日記只在 preRound 計入）。

**單元測試**（`KTT/DeletionVaultTests.swift`）：preRound 沒有實體、fallback 有 → 存得出檔，ref 也有。

**TimeTravel**（新檔，和 6b 共用 G5、G6、G8、G9）
- `testL4_creatorSiblingEditedTheTemplate_noPhantomDeletion`：
  1. `bringUp`，C1＝`dev-C1`；`c2 = joinSiblingOfCreator(deviceId: "dev-C2")`；`round(c2)`。
  2. `deleteTemplateOnMember(seed.template1, on: member)`；`memberRound`。
  3. `editTemplate(seed.template1, title: "刷牙（改）", on: c2)`；`round(c2)`。斷言 canonical 有 T，標題是新的；`serverDeletionLog()` 沒有 T。
  4. `creatorRound`（C1）。斷言 `serverDeletionLog()` 沒有 T，**現況紅：多一筆，而且 C1 的 vault 有 T 的檔**；斷言 C1 的 `creatorDeletionBanner`（或同一個用途的狀態）沒有 T；canonical 仍然有 T（新標題）。
  - **全部在同一天做**，避開骨架「(e) 夾限」的已知限制（`KTT/TimeTravelHarness.swift:23-26`）。
- `testL4_templateOnlyOnCanonical_memberDeletes_isLoggedAndVaulted`：
  1. 同上的建置。
  2. `createTemplate("新範本", on: c2)`，拿到 T2；`round(c2)`。
  3. `memberRound`（成員拿到 T2）；`deleteTemplateOnMember(T2, on: member)`；`memberRound`。
  4. `creatorRound`（C1）。斷言 canonical 沒有 T2、有 T2 的標記；`serverDeletionLog()` 有 T2，vaultRef 以 `"dev-C1|"` 開頭；C1 的 vault 有 T2 的檔，而且是從 canonical 切出來的。**現況紅：沒有紀錄、沒有 vault。**

### (f) 要改的既有測試

- `KTT/CreatorDeletionDetectorTests.swift:102`、`KTT/MemberMergeGateTests.swift:658`：有舊簽名的轉呼叫版本就不用改。
- 原始碼比對：`KTT/HeldChildDeletionTests.swift:593-612`、`KTT/CreatorRouteTests.swift:1172`。名稱和順序都不變，預期不用改；實作後要實跑確認。
- `CreatorDeletionRouteTests` 和 `HeldChildDeletionTests` 裡斷言「偵測到 N 筆」的情境：這些測試的 canonical 和 preRound 通常一致，所以預期不變。**唯一可能變的**是 M14 的 `testEmptyStoreCreatorFirstRoundReadsOnlyThenDetectsTheMembersDeletion`（只讀那一輪不偵測，不受影響），以及任何「preRound 沒有、canonical 有」的情境——那種情境現在會多偵測到一筆，屬於修正而不是放寬。如果有測試斷言「沒偵測到」，要逐支看是不是在釘那個漏洞。

### (g) 工作量與風險

- 工作量：偵測器和協定約半天；vault fallback 約 2 小時；單元測試約半天；TimeTravel（骨架另計）約半天。合計約 **1.5 天**。
- 風險：低到中。
  - 第 3 點漏做就是**每一輪都中止**的死結，是最大的風險；要有一支 TimeTravel 情境直接覆蓋（上面第二支）。
  - 新增的「只在 canonical 有」的偵測會讓刪除紀錄和橫幅變多。這些都是真的刪除，但家長看到的會比以前多。

---
## 5. TimeTravelHarness 要補的能力（彙總）

骨架的設計是「時間往前走＝把已存的時間往回推」（`KTT/TimeTravelHarness.swift:9-20`）。下表每一項都寫明負責人，以及要放在哪裡，避免兩位實作者改到同一段。

| # | 能力 | 誰需要 | 負責 | 放在哪裡 |
|---|---|---|---|---|
| G1 | `ageServer` 連 family-<code> 的 **ext 天數**一起推：`extAppliedStarEvents` 每筆的 firstSeenDay、`extDecidedStarEvents` 的決定日（**最少要有這兩項**）；最好也推刪除紀錄的 `deletedAt`／`publishedAt`、延遲清單的 `tombstoneAt`／`heldUntil`、名單的各個時間、全勤暫存器 slot 的 `at`、`extSyncState.decidedAt`。天數是整數，所以骨架要累計小數天，跨過整天才推一天 | X1 | A | `TimeTravelAdapter.ageServer`（`:818-834`）。用 `FamilyRecordExtras.decode` 解開、平移、`encodedFields()` 寫回 |
| G2 | 建立者本機 `AppliedMirror` 的 applied／decided 天數和 `savedAt` 一起推；`ageOutbox` 保留並推 `upAt`；H4 之後**兩個 outbox 檔**分別推 | X1、H4 | A | `TimeTravelAdapter.ageOutbox`（`:807-816`），再新增 `ageMirror` |
| G3 | 大量塞 outbox：N 筆 committed 事件直接寫進檔案，本機星星與 `SelfWrittenStars` 出處同步更新，不經 `PointsService` 一筆一筆寫（5,000 次整檔重寫太慢） | H4 | A | 新檔 `KTT/TimeTravelHarness+Bulk.swift`（`extension TimeTravelSyncHarness`） |
| G4 | `FakeFamilyCloudGateway.saveMemberRecord` 擋超過 1,000,000 B 的寫入（各欄位 bytes 加總），丟 `limitExceeded` | H4 | A | `KTT/FakeFamilyCloudGateway.swift:363` 開頭。先 grep 確認沒有既有測試會寫出超過 1 MB 的成員記錄 |
| G5 | 同一個 Apple ID 的第二台建立者：`joinSiblingOfCreator(seed:deviceId:)`。`me = creatorId`，有自己的 store、outbox、`CreatorSyncStore`、刪除目錄；先把 canonical 合併進本機（不然 M14 會只讀不發布）；第一輪斷言走建立者路線 | 6b、L4 | B | 新檔 `KTT/TimeTravelHarness+CreatorSibling.swift` |
| G6 | **每台各自的 deviceIdentifier**：產品碼加一個只在測試用的靜態覆寫 `CloudKitSyncService.deviceIdentifierOverride: String?`（`localDeviceIdentifier` 先看它），讓 `SVC` 和 `PendingChildDeletion.swift:192` 都吃得到；`TimeTravelDevice` 加 `deviceId: String?`，預設 nil，`switchTo` 時設定或清空。**預設 nil，是為了不改變既有情境的行為**：同一個 Apple ID 的成員兄弟裝置目前靠共用的 tag 才算檢視過 | 6b、L4 | B | `SVC:433` 一行；骨架 `switchTo`（`:351-369`）、`makeDevice`（`:571-602`） |
| G7 | 私有庫鏡射的刪除：`mirrorChildDeletion(_:from:to:)`，把來源 `Family.tombstones` 裡這個小孩的標記複製到目標，再刪掉目標 store 裡的那一列。**不跑合併**（模擬 SwiftData 鏡射） | 6b | B | `+CreatorSibling.swift` |
| G8 | 範本資料面：`TimeTravelSeed` 加 `template1`／`template2`（`seedCreatorWorld` 本來就有建 t1、t2）；`editTemplate(_:title:on:)`、`createTemplate(_:on:) -> UUID`、`deleteTemplateOnMember(_:on:)`。最後一支要照產品碼範本刪除的路逐行抄（假設 6） | L4 | B | `+CreatorSibling.swift`；`TimeTravelSeed` 那兩欄由 B 加 |
| G9 | 讀伺服器：`serverStarsWritten()`、`serverDeletionLog()`、`serverApplied()`、`serverDecided()`（`CreatorRouteTests` 已有同名的私有工具可以照抄） | X1、6b、L4 | B 先加；A 需要 `serverApplied` 時等 B 合併，或在自己的 `+Bulk.swift` 用不同名字另寫一份 | `+CreatorSibling.swift` |
| G10 | 骨架自測：`testHarness_advanceAgesExtDays`（A 天數有推）、`testHarness_creatorSiblingSharesTheRecord`（G5、G6 生效） | 全部 | A、B 各寫自己的 | 新的測試檔 |

---

## 6. 建議實作順序與分組

### 分組

- **實作者 A：成員事件的生命週期**。順序：G1、G2 → **X1**（C1 → C2 → 可選 C3）→ G3、G4 → **H4**（H4-1 → H4-2 → H4-3）。X1 先做，因為 C2 在 `StoredStarEvent` 加了 `upAt`，H4-2 的兩層 outbox 要原樣帶著這個欄位走。
- **實作者 B：建立者的刪除路徑**。順序：G5、G6、G7、G8、G9 → **6b** → **L4**。6b 先做：程式只改兩處參數，可以先把雙建立者骨架驗穩；L4 再共用同一套骨架。

兩組可以平行。合併順序建議 **B 先、A 後**：B 的範圍小，A 合併時重跑相關類別就好。

### 會碰到同一個檔案的地方，逐段劃分

| 檔案 | A 只動 | B 只動 | 注意 |
|---|---|---|---|
| `FC/CreatorPublishPlanner.swift` | `CreatorRoundContent`（`:292-330`）加欄位；`:596-599` 和 `:617-620` 的 `applied:`（C3）；`:712` 的 prune 呼叫 | `:477-479` 之後新增 `foreignVaultChildIds`；`:707` 與 `:789` 的 `recognized:` 參數 | `:707` 和 `:712` 之間隔著 `:710-711` 兩行，git 合併時不會互相干擾。B **不要**改 `:710-712`，A **不要**改 `:705-709` |
| `SVC` | 成員路線 `:1316-1330`（consolidate、upAt 規則的前置）、`:1440-1455`（upAt 規則）、`:1520-1531`（`markUploaded`）、`:2107-2125`；建立者路線 `:1564-1570`（consolidate）、`:1808-1817`（`eventPinning`） | `:429-445`（G6 覆寫）、`:1727-1745`（偵測器與 vault 的參數） | 兩邊的段落都不相鄰 |
| `FC/MemberMergeGate.swift` | 不動（保留集合在 `SVC` 從 `plan.candidates` 算） | `:50-74`（協定） | — |
| `FC/StarEventOutbox.swift`、`FC/MemberRecordStore.swift`、`FC/FamilyRecordExtras.swift`、`FC/MemberOutboxNotices.swift` | 全歸 A | 不動 | — |
| `FC/CreatorDeletionDetector.swift`、`FC/DeletionVault.swift`、`KidHabitTracker/Services/PendingChildDeletion.swift` | 不動 | 全歸 B | — |
| `KTT/TimeTravelHarness.swift` | `TimeTravelAdapter.ageServer`／`ageOutbox`／新增 `ageMirror`（`:792-834`） | `switchTo`、`makeDevice`、`TimeTravelSeed`、`TimeTravelDevice`（`:47-80`、`:351-369`、`:571-630`） | 新工具一律放新檔（`+Bulk.swift`、`+CreatorSibling.swift`） |
| `KTT/FakeFamilyCloudGateway.swift` | `saveMemberRecord`（`:363`） | 不動 | — |
| 新測試檔 | `TimeTravelLongIdleScenarioTests.swift`（X1、H4）、`CreatorEventPinsTests.swift` 等 | `TimeTravelCreatorSiblingScenarioTests.swift`（6b、L4） | **不要改** `TimeTravelSyncScenarioTests.swift`，避免兩人衝突 |
| `KidHabitTracker.xcodeproj/project.pbxproj` | 由 xcodegen 產生 | 由 xcodegen 產生 | `project.yml` 用 glob 收 `KidHabitTrackerTests/`（`:120-131`）。兩邊都新增測試檔，pbxproj 一定會衝突：**合併時不要手動解，重新跑 `xcodegen generate`** |
| `Localizable.xcstrings` | 這一案不新增文字 | 不新增 | 真的需要時只能由 A 在檔尾附加 |
| `SYNC_1.17_SPEC.md` | §2.4 `starEventsJSON` 那一列（`:264`）的大小與視窗、§3.1 步驟 6b／7（`:344-351`）、`:361`（limitExceeded）、§4.4 I3（`:586-594`）、§9 F2／F13 的緩解欄 | §3.2 (h)（`:394-399`）、§4.7 最後一條（`:646`）、§5.3 的暫存範圍 | 不同段落 |
| `SYNC_REVIEW_2026-10-30.md` | — | — | 第四節已知待辦的 X1、P3-2、L4 和第一節 H4 的處置，由**指揮官**在合併後更新 |

### 每一項完成時要跑的測試類別（序列參數，不跑全量；全量留到合併後統一跑）

- A：`FamilyRecordExtrasTests`、`StarEventLedgerTests`、`StarEventRecorderTests`、`MemberRecordStoreTests`、`MemberRouteTests`、`CreatorPublishTests`、`CreatorRouteTests`、`MemberActivationTests`、`MemberActivationKeepStarsTests`、`PreActivationStarRestoreTests`、`MemberDepartureTests`、`TimeTravelSyncScenarioTests`（確認既有 12 支沒變紅），再加上新增的類別。
- B：`CreatorPublishTests`、`CreatorRouteTests`、`HeldChildDeletionTests`、`CreatorDeletionRouteTests`、`CreatorDeletionDetectorTests`、`DeletionVaultTests`、`MemberMergeGateTests`、`RecentDeletionsModelTests`、`TimeTravelSyncScenarioTests`（確認 G6 預設 nil 不改變既有行為），再加上新增的類別。
- 星星性質測試（`StarSimulatorTests`，2,000 個序列）：A 合併前跑一次。X1 改了 A 的修剪，H4 改了上傳內容，兩者都碰到 §11.2 的不變式。

### 工作量總表

| 項 | 實作者 | 估計 | 風險 |
|---|---|---|---|
| X1 | A | 2–2.5 天 | 中（核心不變式；誤丟會掉星星） |
| H4＋P3-2 | A | 3.5–4 天 | 中高（outbox 是 F2 的核心） |
| 6b | B | 約 1.5 天（含共用骨架的一部分） | 低到中 |
| L4 後半 | B | 約 1.5 天 | 低到中（漏做 vault fallback 會讓每一輪都中止） |
| 共用骨架 G5–G9 | B | 約 1 天（已經算進 6b） | 低 |

A 合計約 6 天，B 合計約 3 天。B 做完之後，可以接手 A 的 H4-3（批次讀逐筆重試，`FC/MemberRecordStore.swift:1174-1212`）和 X1 的可選 C3 來平衡負擔，但要先和 A 約好那幾段由誰改。

---

## 7. 已知殘留（實作完成後要寫進規格 §9 和 PR 說明）

1. **混版本建立者**：1.17.0／1.17.1 建立者裝置仍會照天數修剪 A（X1）、仍會把鏡射來的刪除暫存丟掉（6b）、仍只用 preRound 偵測（L4）。X1 的 C3 可以部分補回，其餘要等那些裝置更新。不能用 minBuild 擋（不能改 Production appconfig）。
2. **混版本成員**：舊版成員兄弟裝置不記 `upAt`，所以 X1-b 在它們身上仍然存在；舊版成員照舊會寫出大記錄（H4）。
3. 建立者久未開之後的大量積壓，受 A 的 8,000 筆上限加 120 天保留期限制，消化會變慢（H4，既有限制）。
4. L4 衝突重試時，第一次嘗試記下的 journal 殘留（第 4 節 (c) 第 6 點，可選補強）。
5. 永遠沒有結局的成員事件（指向已永久刪除的小孩）仍然會留著，只是大小被視窗框住（H4-4 留到下一案）。
