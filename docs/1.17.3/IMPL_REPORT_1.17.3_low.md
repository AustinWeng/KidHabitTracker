<!-- 1.17.3 同步另案二（低風險 P3-6/7/8/9）。由 agent 在 2026-10-31 寫成，原檔在該 session 的暫存區，此為入 repo 的副本；文中的 scratchpad 路徑不在 repo 內。行號以各文件標示的 commit 為準。 -->

# 1.17.3 低風險四項實作報告（P3-6／P3-9／P3-8／P3-7）

- worktree：`/private/tmp/claude-501/-Users-austinweng-Git-Claude--claude-worktrees-tokyo-disney-vlog-edit-af16da/e776134e-1da6-48fe-bf1d-ebeba70a1509/scratchpad/kht-fu2-low`
- 分支：`fix/1.17.3-low-risk`（自 main e981ca1 切出），四個 commit，**沒有 push、沒有 merge**，工作區乾淨
- 縮寫：`SVC`＝`KidHabitTracker/Services/CloudKitSyncService.swift`，`FC/`＝`KidHabitTracker/Services/FamilyCloud/`，
  `KTT/`＝`KidHabitTrackerTests/FamilyCloud/`。行號以分支 HEAD（47a3044）為準。

## 結論

四項都做完，每項一個 commit、各附測試；每項動到的測試類別在 iPhone Air 模擬器上全部通過。
P3-9 與 P3-8 的新接線／情境測試另外在「拿掉呼叫點」的狀態下跑過，確認是紅的（測得到 bug），再還原跑綠。
沒有新增測試檔（都加在既有類別裡），所以不需要跑 `xcodegen generate`，pbxproj 沒有變動。
沒動 CloudKit schema、Production appconfig、`FamilySnapshotData`；成員記錄 JSON 格式不變
（P3-8 只是在既有的 `extDecidedStarEvents` 多寫幾筆，格式不變）。

| 項目 | commit | 一句話 |
|---|---|---|
| P3-6 | `0d69e64` | 完整事件裡有被上傳視窗延後的，狀態卡改說「已送出一批，還有 N 筆在這台排隊」，不再一律「已是最新」 |
| P3-9 | `d321756` | 舊版留下的目前世代 `expired` 搬回 committed，記錄上有的以記錄那一版的伺服器時間補記 upAt |
| P3-8 | `e417b74` | 重新允許的成員轉回 active 的那一次，把移出前、已超出接受窗口的舊事件記成已決定（略過） |
| P3-7 | `47a3044` | 「只清除這台」的建立者分支改看 role（不看 activated）；journal 一律盤點，outbox 才看 activated |

---

## P3-6（`0d69e64`）上傳狀態講出還在排隊的筆數

**改了什麼**
- `FC/MemberRecordStore.swift:262`：`MemberUploadState` 新增 `submittedWithBacklog(at:waiting:)`；
  `:270` 純函式 `afterMemberWrite(wrote:events:onRecord:at:)`：完整事件（6b 的那一份、視窗之前）裡有 id 不在
  記錄上＝被視窗延後 → 排隊中、帶筆數（寫了沒寫都一樣）；沒有延後的才照舊分「已送出」（寫了）與「已是最新」（沒寫）。
- `SVC:1553`：成員路線 ⑦ 之後改用它；「記錄上的 id」和補記 upAt 共用同一份（寫了看寫完那一版、沒寫看目前那一版）。
- `KidHabitTracker/Views/Parent/TwoWaySyncSettingsViews.swift:285`：`TwoWaySyncNoticeText.memberUploadBacklog`；
  `KidHabitTracker/Views/Parent/SettingsView.swift:3671`：狀態卡在「已送出」之前先判這一種。
- `Localizable.xcstrings`：新句「已送出一批，還有 %lld 筆星星變動在這台排隊，建立家庭的手機合併這一批之後會接著送出（%@）。」
  補齊 zh-Hant／en／ja（en、ja 用 `%1$lld`／`%2$@`），用既有格式寫入（json indent 2 往返驗過一字不差）。
- 診斷：同步實驗室的 `upload:` 一列本來就印 `String(describing: memberUploadState)`，現在會印出 `submittedWithBacklog(…, waiting: N)`
  （視窗計數）；`content-deferred` 診斷代號不變。
- 規格：§3.1 步驟 8 補一段；§9 F2 的「視窗滿而 noChange 時顯示已是最新」殘留標成已修。

**新增測試**
- `KTT/MemberRecordUploadWindowTests.swift:193` `testUploadStateSaysHowManyEventsTheWindowHeldBack`（純函式判斷表）
- `:212` `testUploadBacklogTextIsLocalized`（文案帶筆數與時間；en／ja／zh-Hant 三個 lproj 都查得到、兩個參數都在）
- `KTT/MemberRouteTests.swift:1547` `testUploadStateKeepsCountingEventsHeldBackByAFullWindow`（接線：outbox 2,600 筆，
  第一輪寫一窗、第二輪 noChange 不重寫，兩輪都是排隊中、筆數＝2,600－記錄上的筆數；修正前第二輪是 `.upToDate`）

**假設**：「寫了一窗但還有剩」也用排隊中（不是「已送出」），因為那一句同時說明「已送出一批」。

---

## P3-9（`d321756`）舊版 `expired` 搬回 committed、補記 upAt

**改了什麼**
- `FC/StarEventOutbox.swift:370` `reviveExpired(epoch:recordedIds:recordedAt:code:)`：
  - 目前世代的 `expired` 搬回 `events`（committed）。
  - 在記錄上的（`recordedIds`）補記 upAt＝`recordedAt`（記錄那一版的伺服器時間；和 1.17.2 A「沒寫入時也用記錄那版時間補記」同一個原則，只會比真正第一次上傳晚）。不在記錄上的不補，寫上去那一輪由既有的 `markUploaded` 記。
  - 其他世代的 `expired` 不動；`events` 已有同一個 id 時保留原本那一筆、只補 upAt；兩個檔各自處理；冪等。
- `SVC:1463`：成員路線在 §6 閘門之後、upAt 規則（`pruneSiblingResolvedMemberOutbox`）之前呼叫一次；
  `SVC:2209` `reviveLegacyExpiredMemberEvents`：沒有目前世代的 `expired` 就不解記錄、不寫檔。
  原本 `mergeEvents` 併入目前世代 `expired` 的那一段保留，當成搬檔寫入失敗時的退路（註解已更新）。
- 規格：§4.4 I3 殘留 (c) 與 §9 F1 標成已修，寫明剩下的邊角。

**新增測試**
- `KTT/StarEventOutboxTierTests.swift:217` `testReviveExpiredMovesTheCurrentEpochBackAndStampsWhatIsOnTheRecord`
  （**模擬舊格式 outbox 檔**：單檔、沒有 `up`、沒有 `archivedCount`，`expired` 有在記錄上／不在記錄上／其他世代三種；
  斷言搬回與 upAt、其他世代留著、搬回後 `resolvedBySibling` 認得它、冪等、consolidate 後不變）
- `KTT/MemberRouteTests.swift:1592` `testLegacyExpiredEventsOfTheCurrentEpochMoveBackWithTheRecordsUploadTime`
  （接線：升級第一輪，記錄上已有的 upAt＝記錄那一版的時間（10 天前）、不是這一輪寫入時間；不在記錄上的照常送、寫入那一輪補記；其他世代不送）
- `:1637` `testLegacyExpiredEventHandledBySiblingIsNotResentAfterRevival`
  （X1-b 套在舊版 `expired` 上：搬回時 upAt＝100 天前；兄弟裝置把它從記錄上拿掉之後，下一輪從 outbox 移除、不送回記錄）
- 紅燈：只把 `SVC` 的呼叫點註解掉，兩支接線測試都紅（3 個失敗：沒有搬回、沒有 upAt），log `logs-fu2-low/p39-red.log`。

**假設**：指示的「其他世代的照舊清掉」解讀為「照舊處理」——其他世代的 `expired` 本來就不送、不算進顯示值，
只在離開／清除時隨 outbox 清掉，這次不另外刪（刪掉也不會改變任何行為，保留比較保守）。

---

## P3-8（`e417b74`）移出超過 120 天又重新允許：轉回 active 時把舊事件記成略過

**分析**
- 根因：移出期間成員的記錄不在保留集合（C1 只收 active，而且 removed 根本不讀），A 照天數剪掉他已套用的事件。
  閒置裝置沒走 `retire`，記錄停在移出前那一版、outbox 也還在。重新允許後那台一開 App，記錄上與 outbox 裡的事件
  一起以新的修改時間送回，建立者再套用一次。
- 建立者自己在移出期間不會重套：那一版記錄的伺服器時間早就超出接受窗口（90 天），ledger 判過期。真正的觸發點是
  閒置裝置「用新的修改時間救回來」。

**選擇與理由**（指示給的兩個方向都評估過，最後走第二個方向的精神、但換一個訊號）
1. 鏡像補回（沿用 C3）：**不可行**。`AppliedMirror` 只記這台成功寫出去的 A，移出期間剪掉 A 的那一次發布同時也剪掉
   鏡像；「鏡像裡還有」只會發生在剪的是別台（舊版）建立者，而那種情況 C3 對 active 成員本來就涵蓋（成員轉回 active、
   記錄上還有它 → 進保留集合 → 從鏡像補回）。
2. 在 roster 轉換時記下訊號、讓成員端剪掉：**採用，但訊號用已決定集合，不用 `absorbedTag`**。
   - `absorbedTag` 的意思是「這一版內容合併過」，設了會讓合併關卡跳過那一版的內容；
   - 成員端在正常流程也會遇到「`absorbedTag` 相符、記錄很舊、上面的事件還沒有結局」（held、舊世代卡），分不出哪些能剪，
     要剪就得新加一條成員端規則，有掉星星的風險；舊版成員 build 也看不懂。
   - 已決定集合是既有的「這一筆有結局了」管道：成員端照 I5 移除 outbox、`mergeEvents` 不再帶、提示「家長略過了 N 筆」，
     1.17.1／1.17.2 的成員 build 一行都不用改就認得。只改建立者端。

**改了什麼**
- `FC/CreatorEventPins.swift:33` `ReallowedRecord`；`:86` `reallowedRecords(roster:batch:plan:)`：
  這一輪讀到、pending、名單上 `lastMergedAt` 有值、身分驗證通過（`plan.skipped` 的 `.pendingApproval`）的記錄
  → 那一版的伺服器時間與事件 id。`lastMergedAt` 只有真的合併過內容才寫、`apply` 不清（只有 §4.6 的
  `resetAllToPending` 會清），所以「pending 而且有值」＝被移出後重新允許；第一次加入的一定是 nil。
- `:114` `reallowSettlement(...)`：只在「允許」真的把他從 pending 轉成 active、以前 active 過、
  而且那一版**已經超出接受窗口**（直接用 `StarEventLedger.isWithinAcceptanceWindow`）時，回傳記錄上不在 A／已決定的 id。
- `FC/CreatorPublishPlanner.swift:289`（`CreatorRosterChanges.reallowedRecords`）、`:698`
  （決定迴圈：`apply` 之後把回傳的 id 以 `.skipped`、今天的日子記進 `extras.decided`，和 A 同一次寫入）。
- `SVC:1851`：組 content 時填 `changes.reallowedRecords`。
- 規格：§4.4 I3 殘留 (b) 與 §9 F1 標成已修，寫明剩下的邊角。

**為什麼只處理超出接受窗口的那一版**：窗口外的事件這一輪本來就不會被套用，記成略過不改變建立者這一輪的結果，只擋掉
閒置裝置的救回；窗口內的那一版，已套用的事件 A 從記錄的伺服器時間起算 120 天還沒被剪，轉回 active 之後又有 C1 保護。
**和沒閒置的裝置一致**：被移出的裝置下一輪會 `retire`，outbox（含還沒有結局的）整個清掉、記錄刪掉；閒置的這台只是晚了一步，
所以窗口外、還沒有結局的舊事件一起記成略過是同一個語意（多了一句提示）。

**新增測試**
- `KTT/CreatorEventPinsTests.swift:233` `testReallowedRecordsOnlyCoverPendingMembersThatWereActiveBefore`
- `:266` `testReallowSettlementOnlySettlesStaleRecordsOfReturningMembers`（判斷表：第一次允許、窗口內、沒有時間、
  沒讀到、移除、重複允許、重新允許本身都不處理；A／已決定裡已有的不重複記）
- `KTT/TimeTravelLongIdleScenarioTests.swift:163` `testP3_8_reallowedAfter120Days_idleDeviceDoesNotResendAppliedEvent`
  （第 0 天 iPad 送出 e、第 1 天套用、第 2 天移出、第 121 天 A 剪掉 e、第 130 天重新允許、第 131 天允許 → e 記成略過；
  第 135 天 iPad 回來不送回、顯示值＝10＋δ，建立者 canonical 仍是 10＋δ）。`decideRoster` 是這個類別裡的 private 工具
  （`:215`），沒動骨架本體。
- 紅燈：只把 `SVC` 填 `reallowedRecords` 那一行換成空字典，情境測試 7 個斷言紅（iPad、canonical、建立者都是 12≠11），
  前置斷言全綠，log `logs-fu2-low/p38-red.log`。

---

## P3-7（`47a3044`）關閉期間「只清除這台」恢復盤點 journal

**決定：恢復 journal 的盤點，outbox 照 1.17.2 不算。** 理由（查證過）：
- journal（`PendingPublishJournal`）只在建立者路線偵測到刪除時寫，只在建立者路線發布成功後清；
- 開關關閉時建立者走 1.16 路線，唯一會碰 ext 的 state-only 發布（`CreatorStateOnlyPublish.fields`，
  `FC/CreatorPublishPlanner.swift` 約 :839）只帶**記錄上既有**的 `deletionLog`，不帶 journal；
- 所以開著時偵測到、還沒發布的刪除紀錄（例如最後一輪發布失敗），整個關閉期間都送不出去，1.17.2 之後會在沒有任何確認的情況下
  跟著 vault 一起被清掉。重新打開、第一次發布成功之前（`activated` 也是 false）同理，但那時送一輪可能就發出去了。
- outbox 不同：關閉期間建立者照 1.16 上傳星星，效果已經在上傳的值裡（1.17.2 P3-7 的理由仍成立）。

**改了什麼**
- `FC/MemberDeparture.swift:79` 新增 `hasCreatorRole(code:defaults:)`（role＝creator，不看 activated；沒有 key 一樣 false）；
  `:106` `creatorReadiness(code:outbox:deletionStore:countsOutbox:)` 多一個 `countsOutbox`（預設 true，舊呼叫點不變）。
- `KidHabitTracker/Views/Parent/SettingsView.swift:1409`：建立者分支的進入條件改成 `hasCreatorRole`；送完一輪後
  `let countsOutbox = MemberDeparture.isCreatorRoute(code: code)`，盤點改成 `creatorReadiness(code: code, countsOutbox: countsOutbox)`。
  開關從沒開過（沒有 key）仍走和 1.16 逐字相同的兩行。
- 規格 §3.5 表格「建立者裝置只清除這台」補一句。

**新增測試**
- `KTT/MemberDepartureTests.swift:505` `testCreatorClearStillCountsTheJournalWhileTheSwitchIsOff`
  （真的 `activate`／`deactivate`：關閉期間 outbox 一筆、journal 一筆 → `hasCreatorRole` true、`isCreatorRoute` false、
  盤點＝0 筆星星／1 筆刪除紀錄、要問；journal 清掉後不問；重新打開兩邊都算；沒有 key 時兩個判定都是 false）

**改掉的既有測試（逐支理由）**
- `testCreatorClearThisDeviceSyncsAndAsksBeforeWiping`（`:399`）：原始碼比對，釘的分支字串是
  `isCreatorRoute(code: familyCode)`（要 activated 才進建立者分支）——正是這次要反轉的行為。改成找
  `hasCreatorRole(code: familyCode)` 與帶 `countsOutbox` 的盤點；「送 → 盤點 → 問 → arm」的順序斷言不變。
- `testCreatorClearThisDeviceRechecksTheRouteAfterSyncing`（`:488`）：原本釘「再判通過才盤點」（關閉就整個不盤點），
  正是要反轉的行為。改成：分支不得再出現 `isCreatorRoute(code: familyCode)`；送完才再判；再判的結果（`countsOutbox`）
  在盤點之前。
- `testIsCreatorRouteIsFalseWhileTheSwitchIsOffSoClearingDoesNotAskAgain`（`:453`）：**斷言一行都沒改**，只改說明文字與
  一則失敗訊息（原文「關閉期間不走建立者的盤點：不多問」已不正確，改成「outbox 不算、不為它多問」，並指向新測試）。

---

## 驗證

每次 xcodebuild 前看負載（1 分鐘負載高於 40 就先做不需編譯的事，用 `scratchpad/waitload.sh` 等降下來），一律背景跑、
同時只一個，模擬器 iPhone Air `FCE40412-…`，參數照指示（`-parallel-testing-enabled NO` 等），用完 `simctl shutdown`；
DerivedData `scratchpad/dd-fu2-low`，腳本 `scratchpad/run-tests-low2.sh`，log 在 `scratchpad/logs-fu2-low/`。

| 項目 | 跑的類別 | 結果 | log |
|---|---|---|---|
| P3-6 | MemberRouteTests、MemberRecordUploadWindowTests | 73 支，0 失敗 | `p36.log` |
| P3-9 | StarEventOutboxTierTests、MemberRouteTests | 74 支，0 失敗 | `p39.log` |
| P3-9 紅燈 | 兩支新接線測試（呼叫點註解掉） | 2 支、3 個失敗（預期） | `p39-red.log` |
| P3-8 紅燈 | P3-8 情境（`reallowedRecords` 換成空字典） | 1 支、7 個失敗（預期，前置全綠） | `p38-red.log` |
| P3-8 | CreatorEventPinsTests、TimeTravelLongIdleScenarioTests、FamilyMembersFlowTests、CreatorPublishTests | 108 支，0 失敗 | `p38.log` |
| P3-7 | MemberDepartureTests | 25 支，0 失敗 | `p37.log` |

（log 都在 `/private/tmp/claude-501/-Users-austinweng-Git-Claude--claude-worktrees-tokyo-disney-vlog-edit-af16da/e776134e-1da6-48fe-bf1d-ebeba70a1509/scratchpad/logs-fu2-low/` 底下）
P3-8 多跑了 FamilyMembersFlowTests、CreatorPublishTests：它們沒有被我改，但走過 planner 的「家長決定」迴圈（允許／移除），
是這次改到的產品碼路徑。

## 沒做到／沒驗的事

- **沒跑全量測試**，只跑了動到的類別。沒跑到、但用到改過的產品碼的類別：TwoAppleIDFriendScenarioTests、
  TimeTravelSyncScenarioTests、TimeTravelCreatorSiblingScenarioTests、CreatorRouteTests、MemberOutboxSiblingResolutionTests、
  StarEventRecorderTests、MemberActivation*Tests、TwoWaySyncScreenWiringTests、StarSimulatorTests。合併前建議跑一次全量。
  其中 `TwoAppleIDFriendScenarioTests:176` 斷言 iPad 狀態是 `.submittedWaitingForMerge`——事件只有幾筆、視窗不會延後，判斷不受影響，但沒實跑。
- P3-6、P3-7 沒有做「拿掉修正會紅」的實跑：它們的新測試用到新 API（新的 enum case、新參數），拿掉就編不過；P3-6 接線測試修正前第二輪是
  `.upToDate` 是從程式碼推的。
- P3-7：確認框文案沒改。關閉期間只剩 journal 筆數時，訊息是「這台還有 0 筆星星變動、N 筆刪除紀錄還沒發布給家庭…要先連上網路再試一次嗎？」，
  其中「先連上網路再試」在關閉期間並不會讓它送出去（要等雙向重新打開）。要精確的話需要一句新文案（三語），這次沒做。
- P3-8 剩下的邊角（已寫進規格）：允許那一輪沒讀到他的記錄（待讀超過 20 位、讀取失敗）不處理；以前 active 時從沒合併過內容
  （`lastMergedAt` 是 nil）的成員不處理；那幾筆已套用過的事件，成員端提示會算進「家長略過了 N 筆」（值是對的，提示字面有點誤導）；
  P2-1（兄弟裝置刪掉共用記錄）仍是另案。
- P3-9 剩下的邊角（已寫進規格）：升級前這台就已經閒置超過 120 天、記錄上已經沒有的那幾筆，搬回時沒有 upAt 可補，仍會重送。
- 沒有派 Codex 或 fresh agent 審查，沒有 push、沒有開 PR。
