<!-- 1.17.3 同步另案二（實作者 B：3a 結案、.suspend F1–F6、骨架 G13–G16）。由 agent 在 2026-10-31 寫成，原檔在該 session 的暫存區，此為入 repo 的副本；文中的 scratchpad 路徑不在 repo 內。行號以各文件標示的 commit 為準。 -->

# 1.17.3 實作者 B（建立者端）報告：3a 永無結局事件結案、`.suspend` 長期成立

- worktree：`/private/tmp/claude-501/-Users-austinweng-Git-Claude--claude-worktrees-tokyo-disney-vlog-edit-af16da/e776134e-1da6-48fe-bf1d-ebeba70a1509/scratchpad/kht-fu2-b`
- 分支：`fix/1.17.3-creator-side`（自 47a3044 切出），7 個 commit，**沒有 push、沒有 merge**，工作區乾淨
- 縮寫：`SVC`＝`KidHabitTracker/Services/CloudKitSyncService.swift`，`FC/`＝`KidHabitTracker/Services/FamilyCloud/`，
  `KTT/`＝`KidHabitTrackerTests/FamilyCloud/`。行號以分支 HEAD（951aecd）為準。
- 設計：`DESIGN_sync_followups_2.md` 第 3 節 3a、第 4 節、第 5 節 G13–G16。

## 結論

3a 與 `.suspend`（F1–F6）照設計的建議方案做完，骨架 G13–G16 也補齊，規格 §3.2 步驟 3a、§4.4 I3（新增一行）、I5、§4.5 最後一列已改，
§9 沒動（要補的文字在本報告最後）。所有新情境測試在修正前都實跑過、確認是紅的，修正後全綠。
最後一次在 HEAD 上跑設計第 6 節列給 B 的全部類別，再加上新類別與 4 個相關類別，共 391 支，0 失敗；`StarSimulatorTests` 的 2,000 個序列也通過。
沒動 CloudKit schema、Production appconfig、`FamilySnapshotData`；名單 JSON、ext、成員記錄都沒加欄位；沒新增畫面文字、沒動 xcstrings；
SVC 只動建立者路線（diff 的 11 個 hunk 全在 :1629–:2070），成員路線 :1325-1566、:2155-2200、:2530-2585 一行都沒碰。

| commit | 內容 |
|---|---|
| `bb4157a` | 骨架 G13 `addKid`、G14 `ageChildDeletion`＋自測 |
| `191d6d3` | 3a：`HeldEventResolution`、planner 結案、`memberSnapshotChildIds`、診斷 `heldResolved=`、情境 |
| `9a5e691` | 骨架 G15 `seedActiveMembers`（＋`housekeepingTouchMemberRecord`） |
| `288af84` | `.suspend` F1：`fetchTargets(lastAttemptedAt:)` 輪流讀 |
| `e6a6b29` | `.suspend` F2／F3：`PinState`、`PinDecision`、`CreatorEventPins.decide`，`make` 改成空狀態的包裝 |
| `1f5bc3d` | `.suspend` F4–F6＋G16：SVC 接線、`CreatorSyncStore` 的 `pins` 區塊、診斷、`ageMirror` 推 PinState、三支情境 |
| `951aecd` | 規格 §3.2、§4.4 I3／I5、§4.5 |

---

## 3a：指向已永久刪除小孩的成員 held 事件，建立者以略過結案（`191d6d3`）

**改了什麼**
- 新檔 `FC/HeldEventResolution.swift:37` `permanentlyGone(held:snapshot:parked:heldTombstoneChildIds:deletionLog:starsWrittenBefore:memberSnapshotChildIds:now:)`：
  六個條件**全部**成立才算永久（快照沒有；不 parked、不在延遲清單；刪除紀錄沒有 profile 紀錄；寫入之前的 `extStarsWritten` 沒有；
  合併鏈成員快照沒有；profile 墓碑最新一筆 ≥ 90 天）；只收 `isMemberAuthored`；沒有墓碑的不結案。
- `FC/CreatorPublishPlanner.swift:325` `CreatorRoundContent.memberSnapshotChildIds`（init 多一個預設參數）；`:408` `CreatorPublishPlan.heldResolved`；
  `:750` 結案那一段（`decided.record(id, .skipped, …)`，和 A 同一次條件寫入；已在 A／已決定的不重記）。
- `SVC:1889` 組 content 時用 `plan.chain.dropFirst()` 的小孩 id 填；`SVC:2052` 診斷 `heldResolved=<n>`（放在 `held=` 後面，每輪都印）。

**新增測試**（全部綠）
- `KTT/HeldEventResolutionTests.swift`（新檔，13 支）：正例、剛好 90 天、墓碑 89 天、沒有墓碑、非 profile 墓碑、有刪除紀錄（starsClamped 紀錄不算）、
  parked、延遲清單、`extStarsWritten` 有他、成員快照有他、快照有他、建立者事件不收、以最新一筆墓碑為準。
- `KTT/CreatorPublishTests.swift:1575` `testMemberEventsForAPermanentlyDeletedChildAreSkippedInTheSameWrite`：已決定含兩筆成員事件、建立者自己的不收、
  A 不含、其他小孩照常套用、V 不變、寫上伺服器的已決定也有；89 天、暫存還有他、成員快照有他三個對照都不結案。
- `KTT/TimeTravelCreatorHousekeepingScenarioTests.swift:118` `testH4_4_eventsForAPermanentlyDeletedChild_areResolvedAndStopBlocking`（設計第 3 節 (e)）：
  實跑的數字＝記錄上 2,047 筆 kid2 事件；刪除當下 `held=2047 heldResolved=0`；推 91 天後第一輪 `heldResolved=0`（`extStarsWritten` 還帶著 kid2）、
  第二輪 `heldResolved=2047`；成員下一輪拿掉、outbox 剩沒上傳過的 53 筆；送上去後 `heldResolved=53`；kid1 加一顆 → canonical 11。
- **修前紅**：把 planner 記錄那一行停用（`where false &&`）跑一次，整合測試 4 個失敗、情境 7 個失敗（前置斷言全綠，第 5 步開始紅；
  連第 7 步「kid1 的新星星」都送不上去＝10≠11，正是 H4-4），log `logs-fu2-b/3a-red.log`；恢復後全綠（`3a-green.log`，248 支）。

## `.suspend` 長期成立（`288af84`、`e6a6b29`、`1f5bc3d`）

**F1**　`FC/FamilyRoster.swift:102` `fetchTargets(lastAttemptedAt:)`；`:90` 無參數版本＝傳空字典＝舊順序（既有測試不改）。
**F2／F3**　`FC/CreatorEventPins.swift:48` `PinState`、`:73` `PinDecision`、`:132` `decide`、`:98` `make`（空狀態、targets＝`roster.fetchTargets` 的包裝）、
`:219` `eventIds(onRecord:)`（記憶只解 id）。P3-8 的 `reallowedRecords`／`reallowSettlement` 原樣保留。
**F4**　SVC：`:1634` 回合開頭讀 `PinState`（和鏡像同一處）；`:1720`／`:1741` ③a 用輪流名單讀、記下這一輪真的嘗試讀的名字（只在第一次嘗試取）；
`:1875` build 用 `decide`、存 `lastPinDecision`；`:1941` commit 之後、`noteCreatorRound` 之前存回（沒變就不寫）；`:2066` 診斷改用 `lastPinDecision`，不再重算。
**F5**　`pins=suspend(unread)`／`pins=suspend(no-identity)`／`pins=memory:<n>`／`pins=lapsed:<n>`（後兩者可並列）。
**F6**　`FC/CreatorSyncStore.swift:223` `loadPins`、`:230` `savePins`、`:253` `StoredFile.pins`（optional）、`:259` `StoredPinState`（ids 16 B 打包、base64）。
確認過 `saveMirror`／`recordDecision`／`clearApprovals` 都是讀-改-寫整個檔（不會洗掉 pins），`clear(code:)` 整檔刪——有測試釘住。

**新增測試**（全部綠）
- `KTT/FamilyRosterTests.swift:284` `testFetchTargetsRotateByLastAttemptAndCoverFortyActiveInTwoRounds`
- `KTT/CreatorEventPinsTests.swift:117` 起 8 支：`testMemoryOfAnUnreadMemberJoinsThePins`、`testUnreadMemberWithoutMemorySuspendsThirtyDaysThenLapses`、
  `testReadingOnceClearsFirstMissedAtAndMissingRemembersNothing`、`testMembersNoLongerActiveAreForgotten`、`testIdentityMismatchDoesNotUpdateTheMemory`、
  `testNeedsUpgradeRecordIdsGoIntoTheMemory`、`testUnknownSelfSuspendsWithoutTouchingTheMemory`、`testMakeIsDecideWithAnEmptyState`
- `KTT/CreatorPublishTests.swift:1973`／`:1987`／`:2003`：`testPinStateRoundTripsThroughTheCreatorFile`、`testCreatorFileWithoutPinsStillLoads`、
  `testMirrorAndApprovalWritesKeepThePinState`
- 情境（`KTT/TimeTravelCreatorHousekeepingScenarioTests.swift`）：
  - `:192` `testSuspend_moreThanTwentyActiveMembers_pruningResumesAndNobodyStarves`：實跑診斷＝第 1 天第一輪 `pins=suspend(unread)`（剛升級、還沒記憶），
    第二輪起每輪 `pins=memory:2`；第 122 天 A 不含 e、含 x1；第 123 天 x 回來重寫記錄不重複套用、成員 +1 兩輪內合併。
  - `:251` `testSuspend_oneMemberUnreadableWithMemory_pruningContinues`：第 30–122 天每輪 `pins=memory:1`、A 剪掉 e、保住 y1；第 130 天 y 回來不重複套用。
  - `:295` `testSuspend_unreadableWithoutMemory_suspendsThirtyDaysThenLapses`：第 1、29 天 `pins=suspend(unread)`，第 31 天起 `pins=lapsed:1`，第 152 天 A 不含 e。
- **修前紅**：三支情境在 G15 那一版（還沒有 F1–F6）跑過，全紅，38 個失敗（第一支連「兩輪內 e、x1 進 A」都紅＝餓死；第二、三支是 A 不修剪、
  沒有 memory／lapsed），log `logs-fu2-b/suspend-red.log`；修後全綠（`suspend-green1.log`）。F1、F2／F3 的單元測試用的是新 API，修前是編不過，不是跑紅。

## 骨架 G13–G16

- `KTT/TimeTravelHarness+Housekeeping.swift:26` G13 `addKid(on:stars:name:)`：`SettingsView` 新增小孩的資料面（小孩、連續紀錄、內建任務指派、排程今天的實例），加完跑一輪。
- `:62` G14 `ageChildDeletion(_:byDays:)`：伺服器 dataJSON 的 profile 墓碑（`extDataHash` 原本對得上才重算）、`extDeletionLogJSON`／`extHeldTombstonesJSON` 裡他的項目、
  **每筆成員記錄內容裡他的墓碑**（`contentHash` 重算、changeTag 不動）、每台 `Family.tombstones`、每台 `deletions.json`（journal／decisions／held）、
  每台 vault（檔名帶 deletedAt → 改名，記錄與 journal 的 vaultRef 跟著換）。前置：所有 store、canonical、成員記錄內容都已經沒有他，否則 XCTFail 不動。
  自測 `TimeTravelCreatorHousekeepingScenarioTests.swift:23` `testHarness_ageChildDeletionMovesOnlyThatChild`（範本與指派的墓碑不動、extDataHash 對得上、
  下一輪沒有 §4.7 卡、成員重寫記錄後仍是推過的時間、kid2 沒復活）。
- `:228` G15 `seedActiveMembers(count:idle:modifiedDaysAgo:events:idPrefix:)`、`:276` `housekeepingTouchMemberRecord`。
- `KTT/TimeTravelHarness.swift:906` G16 `TimeTravelAdapter.ageMirror`：同一個檔的 PinState 三種時間一起推（沒有鏡像也推）。

## 改掉的既有測試（逐支理由）

| 測試 | 改了什麼 | 理由 |
|---|---|---|
| `CreatorRouteTests.testCreatorSyncBodyKeepsTheStructuralGuarantees`（`:1175`） | 原始碼比對字串 `"fetchMembers(names: roster.fetchTargets)"` 換成 `"roster.fetchTargets(lastAttemptedAt: pinState.lastAttemptedAt)"`＋`"fetchMembers(names: targets)"` | 呼叫點改成帶輪流參數，舊字串一定紅；它釘的是「成員記錄只在 ③a 讀一次」，語意不變（設計第 4 節 (f)） |
| `CreatorRouteTests.testConfirmingTheDeletionDropsTheParkedBaselineButKeepsHeldEventsForExpiry`（`:496` 說明、檔頭表格 `:24`） | **只改說明文字**，斷言不動 | 「保留到 90 天過期」現在只對建立者自己的事件成立；這支的墓碑是當下、刪除紀錄還在，3a 不結案、`held=2` 照舊（設計第 3 節 (f)） |
| `FamilyRosterTests.testFetchTargetsTakeActiveFirstAndCapAtTwenty` | 只改一則失敗訊息（「成員超過 20 位時輪流讀」→ 指向有參數的新版本），斷言不動 | 無參數版本已不是輪流讀（設計第 4 節 (f)） |
| `CreatorEventPinsTests.testMoreActiveMembersThanTheFetchLimitSuspendsPruning` | 只補一句說明（有記憶時見新測試），斷言不動 | 三參數包裝＝空狀態，結果仍是 `.suspend` |

## 與設計不同的決定與理由

1. **3a 結案放的位置**：不是緊接在 `recordDecisions` 之後，而是在名單決定與刪除紀錄合併、修剪之後（`CreatorPublishPlanner.swift:750`）。
   設計要「`deletionLog`＝合併、修剪後的 extDeletionLogJSON」，那一份在 `recordDecisions` 當下還沒算出來。延遲清單用「這一次要寫的 ∪ 記錄上的」（保守）。
   已在 A／已決定的不重記，所以不會蓋掉 P3-8 在同一輪記的略過。
2. **配對的扣星與退回**：只把 `heldForMissingChild` 裡的判掉。退回若在等 held 的扣星（`waitingForPairedDebit`），這一輪不動，下一輪照既有配對規則
   跟著扣星的略過走（`skippedWithPairedDebit`），淨額仍是 0，只是晚一輪。
3. **`.suspend` 情境一**：設計寫 `seedActiveMembers(count: 21, idle: true)` 且其中一位 x 帶 x1。x 的記錄若是 200 天前，x1 一被讀到就是 expired、永遠不會進 A，
   後面「靠記憶保留 x1」就測不到。改成 20 位閒置＋1 位 x（記錄是剛寫的），一樣是 22 位 active。另外加了「第 123 天 x 回來重寫記錄」：
   不加的話 x 的記錄超過 90 天、x1 再被讀到也只是 expired，「漏了記憶就重複套用」在 canonical 上看不出來；情境二的「第 130 天 y 回來」同理。
4. **情境一的「都不含 pins=suspend」**：從第 1 天第二輪起算。第一輪一定是 `pins=suspend(unread)`（剛升級、22 位裡有 2 位從沒讀過、還沒有記憶），這是 F3 的設計行為。
5. **記憶只解 id**（`CreatorEventPins.eventIds(onRecord:)`）：每輪最多 20 筆記錄，常帶上千筆的記錄不必整筆重解（日期解析最貴）。單筆解不開的一樣略過、
   整包解不開＝空；和 `StarEvent.decodeList` 的差別只在「bonusset 格式壞掉的 id 也會進記憶」，多保留是安全方向。
6. **G14 也推成員記錄內容裡的墓碑**（設計清單沒列）：不推的話，成員重寫過的記錄帶著原時間的墓碑，建立者合併時取較新的那一筆，墓碑又變回「剛刪」，3a 永遠不會成立。
   vault 是改檔名（檔名就是 deletedAt），並同步改 vaultRef。
7. **G15 不寫 `activation`**：建立者路線（`MemberMergeGate`、名單、pins）都不讀它，只有成員自己的 §6 用。
8. **PinState 沒變就不寫檔**（`SVC:1941`）：沒有成員的家庭每輪不多一次 fsync。
9. **`EventPinning.diagnostic`** 保留（現在只剩測試在用），說明補一句「1.17.3 起建立者路線改用 `PinDecision.diagnostic`」。

## 要補進規格 §9 的文字（B 的部分：F2；另附 F1 建議）

**F2**（緩解欄，替換現有殘留裡的兩段）：
- 把「指向已永久刪除小孩的事件仍不會有結局；它們佔著上傳視窗（記錄上已有的一律帶上），累積到事件預算 512,000 B 以上時，同一個 Apple ID 的新事件全部送不出去（1.17.1 要到整筆 1 MB 才卡住）」換成：
  > （1.17.3 已修，3a）指向已永久刪除小孩的成員事件由新版建立者以略過結案（六個條件全部成立，§4.5 最後一列），成員看到就移除，不再佔著上傳視窗。剩下：不可逆——小孩在刪除 90 天後才被成員卡片［保留］或因編輯而復活時，那段期間成員送出的星星不會回來；1.17.0–1.17.2 建立者不結案（held 仍佔著記錄，新事件只能靠成員端的保留預算前進）；墓碑已被 180 天修剪的 held、malformed、沒人處理的舊世代確認卡不自動結案；1.17.0–1.17.2 成員會把這種結案算進「家長略過了 N 筆」。
  （3b 保留預算那半句由 A 的報告補。）
- 把「`.suspend` 長期成立（active 成員超過 20 位＝一輪讀不完，或某位 active 成員的讀取一直失敗）時 A 永遠不修剪，約一年碰到 8,000 筆上限，之後全家的新事件都是 refusedAtCapacity、留在記錄上把視窗佔滿，等於星星同步停住，只有同步實驗室的 `pins=suspend` 看得到」換成：
  > （1.17.3 已修，審查 P3-2）`.suspend` 長期成立：待讀清單改成依這台上次嘗試讀取的時間輪流（active ≤ 40 位兩輪讀遍，也修掉「記錄常更新的成員永遠排不進前 20、內容與事件永遠不合併」的餓死），這一輪沒讀到的 active 成員用建立者本機記憶當保留集合，從沒讀到過的 30 天後 lapsed、不再擋修剪（同步實驗室看得到 `pins=memory:<n>`／`pins=lapsed:<n>`／`pins=suspend(unread|no-identity)`）。剩下：1.17.2 建立者裝置照舊 suspend；降版 build 會丟掉本機狀態（回到 1.17.2 行為）。

**F1 建議補一句**（設計第 7 節第 5 點，屬重複套用）：
> 1.17.3 `.suspend` 的記憶有空窗：成員在上次讀到之後才寫上、同一個 id 又剛好從別處被套用、接著那筆記錄連續讀不到 120 天以上，仍會重複套用一次；從沒讀到過的成員 30 天後 lapsed，他記錄上若有別台建立者套用過的 id，同樣可能重複。

## 驗證

每次 xcodebuild 前看負載（1 分鐘負載 > 40 就先做不需編譯的事，用 `scratchpad/waitload.sh` 等），一律背景跑、同時只跑一個；模擬器 iPhone Air
`FCE40412-…`，參數照指示，用完 `simctl shutdown`（實作者 A 用的是另一台 48BC1AAC，沒有互搶）。腳本 `scratchpad/run-tests-b2.sh`，
DerivedData `scratchpad/dd-fu2-b`，log 與 xcresult 在 `scratchpad/logs-fu2-b/`。

| 跑的東西 | 結果 | log |
|---|---|---|
| G14 自測 | 1 支綠 | `g14-selftest.log` |
| 3a 修前（planner 那一行停用） | 2 支整合／情境紅，11 個失敗；13 支單元綠 | `3a-red.log` |
| 3a 修後：HeldEventResolution、CreatorPublish、CreatorRoute、HeldChildDeletion、CreatorDeletionRoute、RecentDeletionsModel、新情境、CreatorSibling、LongIdle、Sync、MemberMergeGate | 248 支，0 失敗 | `3a-green.log` |
| `.suspend` 三支情境修前（G15 那一版） | 3 支紅，38 個失敗 | `suspend-red.log` |
| `.suspend` 修後：新情境、CreatorEventPins、FamilyRoster、CreatorPublish、CreatorRoute | 196 支，0 失敗 | `suspend-green1.log` |
| **HEAD 最終**：設計列給 B 的 11 類＋HeldEventResolution＋新情境＋TwoAppleIDFriendScenario＋MemberRecordStore＋FamilyMembersFlow | **391 支，0 失敗** | `b-final1.log` |
| `StarSimulatorTests`（合併前） | 6 支：5 綠、1 跳過（`testStarProperty_exploreRange` 要設 `STAR_PROPERTY_RANGE` 才跑，排查用）；2,000 序列 40.8 秒通過 | `b-starsim.log` |

（log 都在 `/private/tmp/claude-501/-Users-austinweng-Git-Claude--claude-worktrees-tokyo-disney-vlog-edit-af16da/e776134e-1da6-48fe-bf1d-ebeba70a1509/scratchpad/logs-fu2-b/`）
最終那一次是在 F4 的「沒變就不寫」小改之後、所有 commit 的同一份程式上跑的。

## 沒做到的事與殘留

- **沒跑全量測試**（照指示）。HEAD 上跑過的類別見上表；其他類別沒跑。
- **中間 commit 沒有逐一 build**：`288af84`（F1）與 `e6a6b29`（F2／F3）只新增 API、舊呼叫點不變，照理各自編得過，但只在最終狀態實跑過；
  `9a5e691`（G15）只加骨架工具。`bb4157a`、`191d6d3` 是在各自那一版實跑的。
- **3b 的情境斷言**（第 3 節 (e) 最後一段）照設計留給指揮官在 A、B 都合併後補；我的 3a 情境在沒有 3b 的分支上跑，數字是 2,047／53。
- **合併注意**：pbxproj 兩邊都加新檔，合併後重跑 `xcodegen generate`；規格 I3 我是在「A 到上限時…」（`:617`）之後新增 `:618`，A 改的殘留那一行在 `:614`，
  中間隔兩行，應該能自動合併，衝突時兩段都留。
- **PinState 的時間以整秒存**（沿用 `snapshotEncoder` 的 ISO8601）：同一秒內的兩輪嘗試時間會相同，排序退回比 `lastSeenAt`、memberId，不影響「兩輪讀遍」。
- **記憶解碼的成本沒有在實機量**：每輪對讀到、身分驗過的 active 記錄各解一次 id（最多 20 筆），在 @MainActor 的 build 裡。
- 設計第 7 節第 3–5 點的殘留照舊（3a 不可逆、只有新版建立者做、記憶空窗），已寫進規格 §4.4 I3 與 §4.5，§9 待指揮官補。
- 沒有派 Codex 或 fresh agent 審查。

---

## 審查補修（fresh Opus 審查 P3-2、P3-3、P3-5、P3-6；2026-10-31）

分支已快轉到整合分支 b44db4d（含 A 的全部與 §9）之後再改，4 個 commit，**沒有 push、沒有 merge**，工作區乾淨。
`CloudKitSyncService.swift` 與 `MemberActivationFlow.swift` 一行都沒動（對 b44db4d 的 diff 是 0 行）。

| commit | 項目 | 一句話 |
|---|---|---|
| `ddbbb39` | P3-2（做） | 3a 加第七個條件：這一輪 held 的事件有一筆指向這個小孩、`at` 晚於他最新的 profile 墓碑，就不結案 |
| `f36f0bc` | P3-3（只寫說明） | `HeldEventResolution` 說明寫明 `dropFirst()` 依賴「合併鏈第一折是 canonical」，不改行為 |
| `a9bd2e6` | P3-5（做） | H4-4 變體劇本：待送 4,500 筆，分三次結案（實跑 2,303 → 2,047 → 150） |
| `666828c` | P3-6（只寫殘留） | lapsed 殘留補「這台升級前自己套用過的 id」：規格 §9 F1、§4.4 I3 新增那一行、`decide` 說明 |

### P3-2（`ddbbb39`）
- `FC/HeldEventResolution.swift`：第七個條件，不分作者（建立者自己的晚到事件也擋，多擋只是不結案）；比的是事件記錄時的 `at`，
  「剛好等於墓碑」不算晚於；看的是**最新**的 profile 墓碑（刪除→保留→再刪除時，兩次刪除之間記的不擋）。說明寫明補的兩種情況
  （［保留］了但內容沒進合併鏈；另一台建立者 park 著、續帶只撐 30 天）與擋不住的殘留：那段期間沒有人替他記過星星的，滿 90 天
  照樣結案。時鐘偏快的裝置在刪除前一刻記的事件也可能晚於墓碑，方向是不結案（由 3b 的保留預算讓新事件前進）。
- **骨架 G14 跟著改**：`ageChildDeletion` 一併把指向這個小孩的事件 `at` 往回推（每台 outbox 熱檔／封存檔的 events 與 expired、
  每筆成員記錄上的事件；`upAt` 不動）。不推的話，bulk 事件的 `at` 分布在「200 天前到現在」，墓碑推到 91 天前之後有一半的事件
  變成「晚於墓碑」，H4-4 兩支劇本會因為骨架造出的假象不結案。自測 `testHarness_ageChildDeletionMovesOnlyThatChild` 多驗一筆
  held 事件的 `at` 在記錄上與 outbox 裡都推了 91 天、仍早於墓碑。
- 新測試：`HeldEventResolutionTests` 的 `testHeldEventRecordedAfterTheTombstoneKeepsTheWholeChildOpen`、
  `testLateCreatorEventAlsoKeepsItOpen`、`testOnlyEventsOfThatChildStrictlyAfterTheTombstoneCount`、
  `testLateEventIsMeasuredAgainstTheNewestTombstone`；`CreatorPublishTests.testMemberEventsForAPermanentlyDeletedChildAreSkippedInTheSameWrite`
  加「對照四」（成員［保留］之後記的一筆送上記錄 → 整個小孩不結案）。
- 改到的既有測試（都是這個分支 3a 自己加的）：`HeldEventResolutionTests` 的事件預設時間由「現在」改成 120 天前、
  `testCreatorEventsAreNotResolved` 的建立者事件改記在刪除之前；`CreatorPublishTests` 那支整合測試的兩筆成員事件與建立者事件改記在
  刪除之前（100 天前，記錄的伺服器時間仍是 1 分鐘前）。理由：原本的事件 `at` 是「現在」，第七個條件正確地把它們當成「刪除之後還在用」，
  而那幾支要測的是其他條件；斷言本身沒有放寬。
- **修前紅**：把第七個條件停用跑一次，新加的 4 支裡 3 支紅（第四支是正例對照）、整合測試對照四 3 個斷言紅，log
  `logs-fu2-b/r2-p32-red.log`；恢復後全綠。
- 規格：§4.5 最後一列改成七個條件，補上兩種情況與殘留；§9 F2「剩下」補同一段。

### P3-3（`f36f0bc`）
查證後補充審查的前提：建立者路線傳給 `fold` 的 canonical 是 `state.decoded.snapshot`，**型別上不是 optional**（dataJSON 缺或
解不開時 `CreatorServerState` 先以 `noBaseline` 停下、不發布），所以目前 `dropFirst()` 一定丟的是 canonical。說明寫在
`HeldEventResolution.permanentlyGone` 的文件註解（不放 SVC，避開 A 正在改的檔）：之後若有呼叫端改傳 optional 的 canonical，
要改成明確排除 canonical。

### P3-5（`a9bd2e6`）
`testH4_4_eventsForAPermanentlyDeletedChild_backlogBeyondOneWindowResolvesOverTwoRounds`：斷言 `leftInOutbox` 非空、之後第一次
結案的 `heldResolved` 大於 0、之後幾次加起來＝第一次沒結到的筆數、4,500 筆全部略過、沒有一筆進 A、outbox 與記錄清空、kid1 +1。
實跑診斷：`held=2303 heldResolved=2303` → `held=2047 heldResolved=2047` → `held=150 heldResolved=150`。
（原劇本 3a-6c 那一輪實跑是 `heldResolved=0`，正是審查說的空轉。）

### P3-6（`666828c`）
只改文字。§9 F1 那一句、§4.4 I3 新增那一行改成「別台建立者、或這台升級到 1.17.3 之前自己套用過的 id（升級前沒有記憶）」；
`CreatorEventPins.decide` 的說明補同一個殘留。

### 驗證
只跑指定的三個類別（iPhone Air，負載規則照舊，背景跑、用完關模擬器）：

| 跑的東西 | 結果 | log |
|---|---|---|
| P3-2 修前（第七個條件停用）：HeldEventResolutionTests＋3a 整合測試 | 18 支，6 個失敗（預期） | `r2-p32-red.log` |
| HeldEventResolutionTests、CreatorPublishTests、TimeTravelCreatorHousekeepingScenarioTests | **99 支，0 失敗**（17＋76＋6） | `r2-green.log` |

這次跑的就是最後 commit 的同一份程式（4 個 commit 是從同一份已測的檔案拆出來的，提交後逐檔 `cmp` 過）；中間 3 個 commit 沒有各自 build。
沒跑全量、沒跑 StarSimulatorTests（第七個條件只影響 planner 裡的 3a，模擬器呼叫的 `recordDecisions` 沒變）。

### 殘留
- 第七個條件擋不住「那段期間沒有人替他記星星」的兩種情況（已寫進規格 §4.5、§9 F2）。
- 時鐘偏快的裝置在刪除前一刻記的事件，`at` 可能晚於墓碑，讓那個小孩一直不結案；方向安全（不掉星星），held 事件靠 3b 的保留預算讓新事件前進，
  但會一直佔著記錄。
- repo 裡 `docs/1.17.3/` 的報告副本沒有跟著更新（這一節只寫在 scratchpad 這份）。
