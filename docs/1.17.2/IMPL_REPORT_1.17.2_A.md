<!-- 1.17.2 同步另案（實作者 A：X1（C1/C2/C3）與 H4（H4-1/H4-2/H4-3）＋骨架 G1–G4）。由 agent 在 2026-10-31 寫成，原檔在該 session 的暫存區，此為入 repo 的副本；文中的 scratchpad 路徑不在 repo 內。行號以各文件標示的 commit 為準。 -->

# 1.17.2 實作者 A 報告：成員事件的生命週期（X1、H4＋P3-2）

工作樹 `scratchpad/kht-fu-a`，分支 `fix/1.17.2-member-events`（自 b87fa34），**沒有 push、沒有 merge**。
設計：`DESIGN_sync_followups.md` 第 1、2、5、6、7 節。路徑縮寫同設計：`FC/`＝`KidHabitTracker/Services/FamilyCloud/`、
`SVC`＝`KidHabitTracker/Services/CloudKitSyncService.swift`、`KTT/`＝`KidHabitTrackerTests/FamilyCloud/`。行號以分支 HEAD 為準。

## 0. 結論

- X1（C1＋C2＋C3）、H4-1、H4-2、H4-3、骨架 G1–G4、G10 全部完成，各自一個 commit，另加一個規格 commit；共 9 個 commit。
- 四支情境測試（X1-a、X1-b、H4、P3-2）都先在修復前跑過、確認是紅的，修完轉綠；骨架自測 `testHarness_advanceAgesExtDays` 在 X1 之前就是綠的。
- 最終驗收（A 的全部類別＋新類別＋共用 outbox 的類別，22 個類別）：**628 支全綠**（log `scratchpad/logs-a/final-a.log`）。
- StarSimulatorTests（合併前要跑的性質測試）：**通過**——2,000 個序列那一支 39 秒綠，另外 4 支綠；`testStarProperty_exploreRange` 照設計略過（沒設 STAR_PROPERTY_RANGE，排查用）。
- 實測每筆事件 273–298 B（1,000 筆混合平均 282 B）。預算常數：事件 512,000 B、整筆 900,000 B、額外開銷 8,192 B，一窗約 1,700–1,800 筆。
- 與設計不同的地方有 6 處（第 4 節），最重要的一處：**上傳視窗只在成員路線打開**，§6 啟用流程照舊整批寫——設計沒注意到 §6 會拿「寫上記錄的事件」反推要從 outbox 刪哪些，套視窗會掉星星（F2）。

## 1. Commit 一覽

| # | hash | 標題 | 主要位置 |
|---|---|---|---|
| 1 | 5b786c4 | X1 骨架 G1／G2：advance 推 A／已決定的天數與建立者鏡像，加骨架自測 | `KTT/TimeTravelHarness.swift:289-302`（advance）、`:835-900`（ageServer、extDayShift、agedExtDays、ageMirror）；新檔 `KTT/TimeTravelHarness+Bulk.swift`、`KTT/TimeTravelLongIdleScenarioTests.swift` |
| 2 | b628adc | X1 C1：修剪保留還在 active 成員記錄上的 id，有成員沒讀到就整輪不修剪 | 新檔 `FC/CreatorEventPins.swift:19-76`；`FC/FamilyRecordExtras.swift:243`（prune pinning）、`:505`、`:581`（keeping）；`FC/CreatorPublishPlanner.swift:319`、`:347`（CreatorRoundContent.eventPinning）、`:725`（prune 呼叫）；`SVC:1841`（組 content）、`SVC:2009`（pins=suspend 診斷） |
| 3 | 1153480 | X1 C2：outbox 記 upAt，上傳 90 天後記錄上與 A 都沒有就當兄弟裝置處理過 | `FC/StarEventOutbox.swift`（StoredStarEvent.upAt、markUploaded）；`FC/MemberOutboxNotices.swift:53`（resolvedBySibling）；`SVC:1450`、`SVC:2158`（移除點）、`SVC:1541-1547`（markUploaded）；骨架 ageOutbox 推 upAt |
| 4 | d983b4e | X1 C3：舊版建立者剪掉的已保留 id 用本機鏡像補回 | `FC/CreatorEventPins.swift:79`（restoringPinned）；`FC/CreatorPublishPlanner.swift:602-611`、`:631-632`、`:646-647`、`:655-656` |
| 5 | 6bc5fd6 | H4 骨架 G3／G4：大量塞 outbox、假公開庫擋超過 1 MB 的成員記錄 | `KTT/FakeFamilyCloudGateway.swift` saveMemberRecord；`KTT/TimeTravelHarness+Bulk.swift`（bulkFillOutbox 等） |
| 6 | 03b4f78 | H4-1：成員記錄上傳視窗 | `FC/MemberRecordStore.swift:656`（appliesUploadWindow）、plan 的視窗段、`:830-930`（常數、uploadWindow、contentDeferred）；`SVC:1501`、`SVC:1549-1551` |
| 7 | df0d6ac | H4-2（P3-2）：outbox 熱檔／封存檔兩層，上限可注入、預設 50,000 | `FC/StarEventOutbox.swift` 整檔（merged `:112`、defaultCapacity `:157`、archiveURL `:183`、markUploaded `:344`、consolidate `:361`、updateBoth `:399`）；`SVC:1324`、`SVC:1589`（consolidate 呼叫）；骨架 ageOutbox `:814` 兩檔各推 |
| 8 | d08e797 | H4-3：批次讀整批 limitExceeded 時同一批逐筆讀 | `FC/MemberRecordStore.swift:1272`（BatchFetch.sort）、`:1305`（fetchMembers） |
| 9 | 6c38353 | 規格：§2.4、§3.1 6b／7、limitExceeded、§4.4 I3、§9 F2／F13 | `SYNC_1.17_SPEC.md`；`KTT/StarEventLedgerTests.swift` 一支只改說明 |

情境測試沒有另開一個 commit：每支情境測試跟著讓它轉綠的那個 commit 一起進（X1-a→C1、X1-b→C2、H4→H4-1、P3-2→H4-2），每次提交前都先在工作樹裡跑過紅燈。

## 2. 新增測試與結果

### 情境（`KTT/TimeTravelLongIdleScenarioTests.swift`）

| 測試 | 修復前 | 修復後 |
|---|---|---|
| `testHarness_advanceAgesExtDays`（G10） | 綠（骨架本身，X1 之前就要綠） | 綠 |
| `testX1_T2_memberIdle125Days_eventAppliedOnce` | 紅：第 121 天 A 剪掉 e；第 125 天 iPad 12≠11、canonical 12≠11、建立者 12≠11 | 綠（C1 之後） |
| `testX1_siblingIdle125Days_outboxEventNotResent` | 紅：B1 outbox 留著 e、e 被送回記錄、B1 12≠11、canonical 12≠11 | C1 之後仍紅（預期），C2 之後綠 |
| `testH4_T1_creatorAway_backlogDrainsWithoutLimitExceeded` | 紅：memberDiag＝too-large、canonical 10≠4,510、A 0≠4,500 | 綠（H4-1 之後；第一窗 2,047 筆、記錄 513,890 B，3 個來回送完） |
| `testP3_2_memberOutboxPastFiveThousand_stillRecordsStars` | 紅：「adjustStars 寫 outbox 失敗」（atCapacity）、熱檔 5,000 筆 committed | 綠（H4-2 之後） |

### 單元

| 類別（新檔或新增的測試） | 內容 | 結果 |
|---|---|---|
| `KTT/CreatorEventPinsTests.swift`（新，17 支） | make：全讀到＝候選 id、missing 照樣 keep、active 被略過→suspend、active 超過 20→suspend、三個桶子都找不到→suspend、身分拿不到→suspend、pending 不算、身分不符不算、needsUpgrade 從記錄解 id、名單空；prune 的三種 pinning、suspend 照樣修剪暫存器與刪除紀錄；C3 補回、別的 epoch／suspend 不補、記錄上的天數不被覆寫、planner 整合（補回後 V 不變；對照：沒鏡像時再套用一次） | 全綠 |
| `KTT/MemberOutboxSiblingResolutionTests.swift`（新，10 支） | resolvedBySibling 正例＋五個反例（沒 upAt、89 天、還在記錄上、在 A／已決定、pending）、F13；upAt 只在有值時寫出、不進成員記錄；markUploaded 只填第一次 | 全綠 |
| `KTT/MemberRouteTests.swift`（加 3 支） | `testUploadedOutboxEventsRememberTheirFirstUploadTime`、`testOutboxEventUploadedLongAgoAndGoneFromTheRecordIsNotResent`（91／89 天）、`testSiblingRuleSkipsTheRoundWhenTheRecordedEventsCannotBeDecoded` | 全綠（第一支第一次跑時因為 outbox 是 ISO8601 整秒而紅，改成比到秒） |
| `KTT/MemberRecordUploadWindowTests.swift`（新，12 支） | 實測 bytes、最舊一批、記錄上已有的全帶（超過預算也帶）、全部放得下、配對同進兩個方向、內容延後、內容不餓死事件、plan 整合（idle 看完整事件）、plan 內容延後＋診斷、滿窗 noChange、不開視窗＝整批 | 全綠 |
| `KTT/StarEventOutboxTierTests.swift`（新，12 支） | consolidate 前後合併讀取相同（含 upAt）、兩次寫入之間被殺掉不多不少、committed 優先於 pending 重寫／discard、remove／expire／markUploaded／clear 跨檔、注入上限 10 跨檔、封存檔 5,000 筆照樣加星且不碰封存檔、壞封存檔改名留證、舊版單檔＝熱檔 | 全綠 |
| `KTT/MemberRecordStoreTests.swift`（加 2 支） | `testAnOversizedBatchFallsBackToOneByOneReads`、`testOneByOneFallbackStillStopsOnAnAccountLevelError` | 修前紅（整批 too-large 略過）、修後綠 |

## 3. 實測每筆事件 bytes 與預算常數

`MemberRecordUploadWindowTests.testPrintsTheRealEncodedBytesOfEachEventKind`（`MemberRecordCoder.encoder`：ISO8601＋sortedKeys；
memberId 用真的 userRecordName 形狀「底線＋32 個 hex」、ep 是 UUID 字串）：

| 事件 | bytes |
|---|---|
| asg 任務核准 | 287 |
| asgx 無指派核准 | 279 |
| adj 校正 | 273 |
| rdm 兌換扣星／退回 | 281／281 |
| pen 約定扣星／補救 | 279／279 |
| bonusset 全勤 | 280 |
| rdm 捨棄的扣星（discarded） | 298 |
| import 匯入 | 281 |
| 1,000 筆混合陣列 | 282,801 B，平均 282 B／筆 |

設計的假設 2（260–300 B）成立；規格 §2.4 原本寫的 150 B 偏低。常數（`FC/MemberRecordStore.swift:830-840`）：

- `uploadEventBytesCap = 512_000`：一窗約 1,700（最大的事件）到 1,800 筆（平均）。測試釘住「預算÷最大一筆 ≥ 1,300」。
- `uploadRecordBytesTarget = 900_000`：和建立者記錄縮減門檻 `FamilyRecordBudget.reduceThresholdBytes` 同一個值，比 CloudKit 1 MB 留 100 KB。
- `uploadRecordOverheadBytes = 8_192`：字串欄位與記錄本身。
- outbox 上限 `StarEventOutbox.defaultCapacity = 50_000`（可注入）。

骨架的 memberId（`_member_tt`）比真的短，所以骨架裡每筆約 250 B，第一窗 2,047 筆。

## 4. 與設計文件不同的決定及理由

1. **上傳視窗只在成員路線打開**（`MemberWriteInputs.appliesUploadWindow`，預設 false，`SVC:1501` 設 true）。設計把視窗放進 `MemberRecordPlanner.plan`，但 §6 啟用流程（`FC/MemberActivationFlow.swift:777-806`）也走 `plan`，而且寫完之後用「寫上記錄的事件」反推 `dropped = ownEvents − writtenEvents`、從 outbox 刪掉，還用 `writtenEvents` 重算本機星星。套上視窗，沒送出的事件會被當成捨棄刪掉（F2）。所以 §6 那一次照舊整批寫（和 1.17.1 相同）；`testPlanWithoutTheWindowWritesEveryEventLikeBefore` 釘住。殘留：§6 那一次的記錄大小仍交給 CloudKit 判（積壓超過約 3,500 筆時 §6 寫入會 too-large，和 1.17.1 一樣）。
2. **內容延後多算「最舊的那一組新事件」**。設計的規則是「dataJSON＋記錄上已有的事件 > 900 KB 才延後」。內容剛好卡在邊緣（例如 891 KB）、記錄上沒有事件時，內容不延後、每一筆新事件又放不進去，事件會永遠送不出去。現在延後的條件再加上最舊那一組的大小，保證每一輪至少送出一組（`testContentNeverStarvesTheEvents`，照設計原文會紅）。
3. **C1 保留集合多收 needsUpgrade 的記錄**、**身分拿不到時 `.suspend`**。設計的保留集合＝`plan.candidates`；但 active 成員的記錄比這台新時，關卡 (b) 整筆略過、事件不進候選，那些 id 會被剪掉，建立者升級之後讀到就重複套用。改成直接從那一筆記錄解出 id 補進來（身分已經驗過）。身分不符、pending、removed 的記錄照設計不算。`identityUnknown`（這台身分拿不到）時誰的事件都沒進候選，保守地整輪不修剪。
4. **C2 的 upAt 在「內容沒變、沒有寫」時也補記**，時間取記錄上那一版的伺服器時間。設計只寫「寫入成功的同一輪」。這個時間只會比真正第一次上傳晚（方向保守），好處是升級後一直 noChange 的裝置也會有 upAt。另外 **記錄上的事件有任何一筆解不開時，這一輪不套 upAt 規則**（不知道記錄上有什麼，就不能說「記錄上已經沒有」）。
5. **情境測試的天數與筆數**：X1-a 照設計是第 121 天修剪（A 的天數取成員記錄的修改時間＝第 0 天，第 121 天＞120）；H4 情境設計寫 3,000 筆，但骨架的 memberId 短、dataJSON 小，3,000 筆（約 750 KB）碰不到 1 MB、修復前不會紅，改成 4,500 筆。
6. **改到清單以外的行**（都和實作者 B 的段落不相鄰）：
   - `KTT/TimeTravelHarness.swift:289-302` 的 `advance(seconds:)`：要把「已走的時間」傳給 ageServer／ageMirror（小數天累計才對），並讓每台裝置也推鏡像。設計表只列了 adapter 的 `:792-834`。
   - `SVC:2009`（`noteCreatorRound` 尾端）：pins=suspend 診斷。設計 C1 第 5 點要求，但清單只列了 `:1808-1817`。用 noteCreatorRound 手上已有的 state／plan／fetch 重算一次，不另開變數。
   - `SVC:1484-1502`（成員路線組 `MemberWriteInputs` 那幾行）：加 `appliesUploadWindow: true`（第 1 點）。
   - `FC/CreatorPublishPlanner.swift` 的 `var extras = state.extras` 後兩行（`:646-647`）與 `recordDecisions` 的 appliedBefore／decidedBefore（`:655-656`）：C3 補回的 A／已決定要寫出去、決定記帳要用同一份。沒動 `:705-709`。
   - 診斷代號 `content-deferred` 在 `SVC:1549-1551`（成員路線寫入之後）。

## 5. 改掉的既有測試與理由

| 測試 | 改了什麼 | 理由 |
|---|---|---|
| `StarEventRecorderTests.testCapacityRefusesNewEventsInsteadOfDroppingOld` | 改注入 `StarEventOutbox(directory:capacity: 10)`，塞 10 筆 | 它用 `StarEventOutbox.capacity`（5,000）塞滿；上限改成可注入、預設 50,000 之後，照原樣要寫 50,000 筆約 15 MB。斷言語意（拒絕新的、舊的一筆都不丟）不變。設計 (f) 指定。 |
| `StarEventLedgerTests.testPrunedAppliedIdCannotComeBackBecauseTheEventIsAlreadyExpired` | 只改說明文字 | 斷言仍成立（它只測 ledger 的窗口）；說明的前提「修剪時年齡一定超過 90 天」改成新 I3 的說法。設計 (f) 指定。 |

其餘既有測試一支都沒改；設計 (f) 列的「預期不必改斷言」的都沒轉紅（`FamilyRecordExtrasTests` 三支、`MemberRouteTests.testMemberRecordWriteErrorsBecomeTheSection31Notices`、`StarEventRecorderTests:144`／`:184`）。G4 打開之後既有測試沒有寫出超過 1 MB 的成員記錄（MemberRouteTests、TimeTravelSyncScenarioTests 在 G4 那一輪就跑過）。

## 6. 跑過的測試

每次 xcodebuild 前看 uptime（ffmpeg 讓負載多次衝到 200–390，都等降到 40 以下才跑），一律背景跑、同時只一個、模擬器 iPhone 17（48BC1AAC…），用完 shutdown，DerivedData 用 `scratchpad/dd-a`。log 在 `scratchpad/logs-a/`。

| 階段 | 類別 | 結果 |
|---|---|---|
| G1／G2 | TimeTravelLongIdleScenarioTests、TimeTravelSyncScenarioTests | 15 支：G10 綠、既有 12 支綠、X1-a／X1-b 紅（預期） |
| C1 | CreatorEventPinsTests、TimeTravelLongIdleScenarioTests、FamilyRecordExtrasTests、CreatorPublishTests、CreatorRouteTests | 167 支，只有 X1-b 紅（預期） |
| C2 | MemberOutboxSiblingResolutionTests、MemberRouteTests、TimeTravelLongIdleScenarioTests、StarEventRecorderTests、TimeTravelSyncScenarioTests | 130 支，1 支因整秒比對紅→修測試 |
| C3 | CreatorEventPinsTests、MemberRouteTests、CreatorPublishTests、TimeTravelLongIdleScenarioTests | 145 支全綠 |
| G3／G4 紅燈 | TimeTravelLongIdleScenarioTests、TimeTravelSyncScenarioTests、MemberRouteTests | 74 支，只有 H4、P3-2 紅（預期） |
| H4-1 | MemberRecordUploadWindowTests、MemberRecordStoreTests、MemberRouteTests、TimeTravelLongIdleScenarioTests、MemberActivationTests、MemberActivationKeepStarsTests、TimeTravelSyncScenarioTests、StarEventLedgerTests | 262 支：P3-2 紅（預期）、視窗測試 1 支因測試本身的 at 被夾平而紅→修測試 |
| H4-2 | StarEventOutboxTierTests、StarEventRecorderTests、MemberRecordUploadWindowTests、TimeTravelLongIdleScenarioTests、TimeTravelSyncScenarioTests、MemberRouteTests、CreatorRouteTests、MemberDepartureTests、MemberActivationTests、MemberActivationKeepStarsTests、PreActivationStarRestoreTests、MemberOutboxSiblingResolutionTests、CreatorPublishTests | 366 支全綠 |
| H4-3 紅燈→綠 | MemberRecordStoreTests →（＋CreatorRouteTests、CreatorEventPinsTests、FamilyRosterTests） | 紅燈 2 支（預期）→ 156 支全綠 |
| 最終 | FamilyRecordExtrasTests、StarEventLedgerTests、StarEventRecorderTests、MemberRecordStoreTests、MemberRouteTests、CreatorPublishTests、CreatorRouteTests、MemberActivationTests、MemberActivationKeepStarsTests、PreActivationStarRestoreTests、MemberDepartureTests、TimeTravelSyncScenarioTests ＋ 新類別 CreatorEventPinsTests、MemberOutboxSiblingResolutionTests、MemberRecordUploadWindowTests、StarEventOutboxTierTests、TimeTravelLongIdleScenarioTests ＋ 共用 outbox／同步服務的 TwoAppleIDFriendScenarioTests、FamilyMembersFlowTests、ConfirmationCardsTests、CreatorDeletionRouteTests、CloudKitSyncServiceBehaviourTests | 628 支全綠 |
| 性質測試 | StarSimulatorTests | 5 支綠（含 2,000 個序列）、1 支照設計略過 |

## 7. 沒做到的事與殘留

1. 沒跑全量（照指示留到合併後）；沒跑實作者 B 的類別（HeldChildDeletionTests、CreatorDeletionDetectorTests、DeletionVaultTests、MemberMergeGateTests、RecentDeletionsModelTests）。H4-2 改了 outbox，RecentDeletionsModelTests 也用 outbox，合併後全量會涵蓋。
2. **pbxproj 會和 B 衝突**（兩邊都新增測試檔）：照設計第 6 節，合併時不要手動解，重跑 `xcodegen generate`。我新增的檔：`FC/CreatorEventPins.swift`、`KTT/TimeTravelHarness+Bulk.swift`、`KTT/TimeTravelLongIdleScenarioTests.swift`、`KTT/CreatorEventPinsTests.swift`、`KTT/MemberOutboxSiblingResolutionTests.swift`、`KTT/MemberRecordUploadWindowTests.swift`、`KTT/StarEventOutboxTierTests.swift`。
3. **讀伺服器工具重名**：我用 `bulkServerApplied`／`bulkServerDecided`（`+Bulk.swift`），和 B 的 `serverApplied` 不撞名。
4. 殘留（已寫進規格 §4.4 I3 與 §9 F2／F13）：
   - 舊版 1.17.0／1.17.1 建立者裝置照天數修剪；C3 只能在新版裝置下一輪補回，舊版裝置先處理閒置成員回來的那一輪仍會重複。
   - 舊版成員兄弟裝置不記 upAt，X1-b 在它們身上仍存在；舊版成員照舊把全部事件寫上記錄（可能接近 1 MB），新版只能「記錄上已有的全帶、不再加」。
   - 建立者久未開之後的大量積壓受 A 的 8,000 筆上限與 120 天保留期限制（既有限制）。
   - 指向已永久刪除小孩的事件仍不會有結局（H4-4 這一輪不做，大小由視窗框住）。
   - outbox 降版（只有 TestFlight 降得了）：舊 build 只讀熱檔，看不到封存的事件，顯示值少那幾筆，記錄上的那一份還在。
   - `.suspend` 長期成立（某位 active 成員一直讀不到）時 A 每天多約 20 筆；可從同步實驗室的 `pins=suspend` 查到。
   - §6 啟用那一次不套視窗（第 4 節第 1 點）。
5. 規格 §9 只改了 F2／F13 的緩解欄（照指示）；X1 本質是重複加星（F1），F1 那一列沒動，相關說明放在 §4.4 I3。
6. `SYNC_REVIEW_2026-10-30.md` 沒動（設計說由指揮官合併後更新）。

## 8. 審查補修（fresh Opus 審查 `review_1.17.2_opus.md` 之後，基準 7839b33）

分支 `fix/1.17.2-member-events` 先確認已快轉到 7839b33（`git log -1`），在 `kht-fu-a` 做。三個 commit，沒有 push、沒有 merge。

| hash | 內容 |
|---|---|
| 02aed8b | **P1-1（必修）**：`SVC` `pruneSiblingResolvedMemberOutbox`（約 :2180）加一道 `existing.state` 必須是 active 或 idle，否則不套 upAt 規則；新測試 `MemberRouteTests.testSiblingRuleIsNotAppliedToALeftRecord` |
| 8df2a1a | **P3-5 補測試**：`MemberRouteTests.testEventsHeldBackByTheUploadWindowGetNoUploadTime`（outbox 2,600 筆超過一窗，只有記錄上的有 upAt、延後的全是 nil） |
| c11cdab | **規格**：§3.1 6b（left 不套）、§4.4 I3（needsUpgrade 補進保留集合；「只有兩條路」改「正常路徑上」並列 P2-1／P3-8／P3-9 三條殘留與 P2-1 的另案根本修法）、§9 F1（X1 緩解＋殘留）、F2（left 不套；P3-4 永無結局事件擋住新事件、P3-6 上傳狀態誤顯示、P3-2 `.suspend` 長期成立、P3-3 降版遺失與孤兒封存檔）、F13（P3-1 §6 不開視窗的後果） |

測試（負載降到個位數時跑，iPhone 17，用完 shutdown；log `scratchpad/logs-a/p11-red.log`、`p11.log`）：

- 紅燈：只還原 `SVC` 的修法、留著兩支新測試跑 → `testSiblingRuleIsNotAppliedToALeftRecord` **紅**（事件被移出 outbox、沒有送回記錄，兩個斷言都失敗）；`testEventsHeldBackByTheUploadWindowGetNoUploadTime` 綠（目前實作本來就對，這支是防退化的守門測試）。
- 綠燈：MemberRouteTests、MemberOutboxSiblingResolutionTests（upAt 規則的單元測試在這個類別）、MemberRecordStoreTests、TimeTravelLongIdleScenarioTests，**125 支全綠**。

沒做的（照指揮官這一輪的範圍）：P2-1 的根本修法（離開時還有別台代號只移除自己的代號）、P3-1 §6 開視窗、P3-4 替新事件保留預算、P3-6 上傳狀態、P3-7 journal 盤點、P3-9 expired 搬回 events——都只寫進規格殘留，程式沒動。
