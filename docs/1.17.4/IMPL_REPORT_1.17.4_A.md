# 1.17.4 實作者 A 報告：重複小孩合併（D0、D1、D2、D3 全部完成）

Worktree：`scratchpad/kht-dup-a`，分支 `fix/1.17.4-dup-children`（基準 43ca818）。模擬器 iPhone Air FCE40412（測完已關）。沒有 push、沒有開 PR、沒有動 main。

## 做了什麼（commit 清單）

| commit | 內容 |
|---|---|
| 32f0765 | 骨架 G17–G19（`KidHabitTrackerTests/FamilyCloud/TimeTravelHarness+Mirror.swift`）：`mirror(_:into:scope:)` 四種 scope、`joinByCode(on:)`（G18）、`families(of:)`、`rows(of:on:)`、`roundWithFamily(_:pick:)`；骨架自測 `testHarness_mirrorCreatesSameIdDistinctRows` |
| dc52f89 | D0 紅燈：`testDuplicateIdSnapshotDoesNotOverwriteStars` |
| 907328b | D0：`Services/ChildSnapCollapse.swift`＋套用點；`ChildSnapCollapseTests` 13 支 |
| 00f0ec7 | D1 紅燈：`testPartialMirrorRaceMakesThirdCopy` |
| 8839d67 | D1：`Models/Family+Primary.swift`（`Sequence<Family>.primary`）取代 25 個檔 83 處；`FamilyPrimaryTests` 7 支 |
| fdac03e | D2 紅燈：G21（`mergeDuplicates`、`finishMergePhaseTwo`）＋9 支情境＋`DuplicateFamilyDetectorTests`，產品端只有 API 骨架 |
| 4e37fe6 | D2：`Services/DuplicateFamilyMerge.swift`（偵測、計畫、第一階段、備份、日誌、第二階段）；APP 只呼叫 |
| 2ddf263 | D3：`Views/Parent/DuplicateMergeCard.swift`（橫幅＋卡）、`DashboardView` 橫幅、設定「小孩管理」卡、`ParentPINGateSheet.alsoAccept`、24 個三語 key、DEBUG 截圖鉤子 `-screenshotDuplicateMerge` |
| 16065d9 | 規格：§4.5 新增一列、§6.4 之後新增 §6.4a（§9 沒動） |

## 與設計不同的決定

1. **D0 多一個套用點**：`canonicalWinsMerge`（§6.2）的 canonical 也先 collapse；設計只列 standard 配對前。不收的話 §6 那一步的 `canonicalChildrenById` 一樣是後蓋前。
2. **D0 apply**：除了「同一個 snap id 只認領一次」，本機同 id 多列時寫進 `ChildSnapCollapse.preferredRow` 選的那一列（和匯出取同一列，否則下一輪匯出又拿回舊值）。本機列平手時多一層 `createdAt` 早者。
3. **D1 範圍**以 grep 為準，多了 `TravelShareEngine`（3 處）與 `TravelShareModelActor`（1 處）的 `fetch(FetchDescriptor<Family>()).first`。
4. **D2 輸家列從家庭拿掉**：第一階段把輸家小孩列 `family = nil`、空了的同 id 指派 `assignedTo = nil`（只改關係、不刪，第二階段才刪）。設計說「搬 profiles 到保留 Family」——照做的話選人頁、匯出、同步在第二階段之前會看到兩個同名小孩，同 id 指派也會兩筆一起匯出。設定與總覽的小孩清單（用 `allProfiles` 的兩處）因此加了 `family != nil` 過濾（合併前的各份仍然都列，只隱藏合併後等刪的空列）。
5. **D2 第二階段的「有東西不刪」**：有內容的輸家列不刪，並接回保留列所在的家庭（沒有保留列就回主家庭），偵測下一次就會再找到、卡片重新出現；設計只說「重新跑偵測」，但孤兒列不在任何 Family 裡偵測不到。第二階段刪小孩列多一個前提：同 id、屬於某個家庭的保留列還在（防止把唯一一列刪掉）。Family 只在「空的而且還有別的 Family」時刪。
6. **D2 葉節點**：同 id 的實例／兌換／成長／約定直接留勝者那一列、刪其他（設計寫「勝者欄位寫進保留列」，結果相同：一列、勝者的欄位）。範本／獎勵的容器取 `createdAt` 最早、欄位取 `updatedAt` 新者。
7. **日誌與備份是本機檔案**（日誌 `Application Support/DuplicateMerge/journal.json`，以 `PersistentIdentifier` 定位列；備份寫在 `PreActivationBackup` 同一個目錄，檔名 `<code>-merge-<時間>.json`，所以離開／只清除這台時 `PreActivationBackup.clear(code:)` 一起清、設定頁的備份清單也列得出來）。測試給每台自己的目錄（骨架的 per-device key 清單在骨架本體，沒去動）。
8. **PIN 接受任一份**：在共用的 `ParentPINGateSheet` 加 `alsoAccept: [Family]`（預設空，其他呼叫點行為不變；鎖定與冷卻照舊共用同一組 key）。
9. **骨架**：`joinByCode` 在 store 只有 `makeDevice` 建的空 Family 時直接把它當加入時新建的 Family；`.replace` 保留同 id 的 Family 物件只換內容；「App 選哪個 Family」集中在 `appChoice(_:)`（D1 紅燈時是 `order.first`，D1 commit 改 `order.primary`）。`bringUpWithIPad` 在建立者家庭補一位家長（測試用中性稱呼「媽媽」）。
10. **`testMergeNeverLosesStars` 的 +2**：用「成員完成一個任務並上傳、建立者還沒套用」造出未套用事件（實際差額依任務點數），斷言寫成 10＋差額／7＋差額；改選那一支拆成 `testMergeNeverLosesStars_parentPicksOtherValue`。I 在合併前先跑一輪讓記錄器啟用（否則校正不記 `adj:`、會變成 §4.8 差異）。
11. **協調者提醒（APP 修飾鏈）**：APP 沒有新增任何 `.onChange`／修飾子，第二階段的呼叫放進既有的冷啟動區塊、回前景區塊與 `handleMirrorEvent`，另加兩個 private func；整份 App 編譯通過。

## 既有斷言的修改（理由）

- `MemberDepartureTests` 一處、`TwoWaySyncScreenWiringTests` 兩處原始碼字串比對：`families.first` → `families.primary`（D1 機械改名，意圖不變、沒有放寬）。

## 測試結果

| 階段 | 紅燈證據 | 綠燈 |
|---|---|---|
| 骨架 | — | `testHarness_mirrorCreatesSameIdDistinctRows` 綠（`logs-174a/d0_red.log`） |
| D0 | `testDuplicateIdSnapshotDoesNotOverwriteStars` 4 條紅：成員本機、建立者、canonical、成員再一輪都是 7≠10（`d0_red.log`） | 15/15；回歸 12 類別 477/477（`d0_regress.log`） |
| D1 | `testPartialMirrorRaceMakesThirdCopy` 2 條紅：空殼被寫入、K 三列（`d1_red.log`） | 回歸＋旅行共享＋新類別 633/633（`d1_regress.log`） |
| D2 | 9 支情境全紅、`DuplicateFamilyDetectorTests` 8/9 紅（`d2_red.log`） | 20/20（`d2_green4.log`）；回歸 564/564（`d2_regress.log`） |
| D3 | 沒有紅燈步驟（畫面；文案三語檢查是新增的綠測試） | 回歸 566/566（`d3_regress.log`）；模擬器實測截圖 `scratchpad/shots-174a/`：dashboard.png（橫幅）、card.png（卡）、pin.png、merged_alert.png（合併完成）、dashboard_after.png（合併後只剩一位）、settings_card.png |
| StarSimulatorTests | — | 6 支：5 綠、1 支略過（測試本身的 skip 條件，非失敗），0 失敗（`starsim.log`，在 D3 commit 上跑） |

回歸類別（設計第 5 節 A 列）：SnapshotMergeTests、MergeSemanticsTests、CanonicalWinsTests、StarEventLedgerTests、CreatorRouteTests、CreatorPublishTests、MemberRouteTests、FamilyLifecycleTests、FamilyMembershipTests、TravelStoreSplitTests、TimeTravelSyncScenarioTests、TimeTravelCreatorSiblingScenarioTests，加 MemberDepartureTests、TwoWaySyncScreenWiringTests 與四個新類別。全量沒跑（留合併後統一跑）。

## 沒做或做不到的

- **實機驗證（假設 2）沒做**：第二階段刪空列在另一台還沒匯入搬移時的 cascade 順序，骨架模擬不了。
- **退路沒實作**（指揮官決定）：只做了本機旗標 `duplicateMerge.phaseTwoEnabled`（預設開）整個關掉第二階段；關掉時輸家空列永遠留著（`family = nil`，畫面清單已排除），空殼 Family 也留著（`primary` 不會選到）。
- `testLegacyApplyOnUnlinkedFamilyMakesThirdCopy` 用的是測試檔內的最小 `apply17` 副本（只有小孩認領那一段），`testDuplicateIdSnapshotDoesNotOverwriteStars` 用的是測試檔內的 `writeDuplicateIdV3`；都標了 `// TODO 合併後改用 +Legacy17`。
- 既有問題（不是這次造成的，沒修）：設定「小孩管理」清單以 `ForEach(..., id: \.element.id)` 列小孩，同 id 兩列時 SwiftUI 會把兩列當同一個身分（截圖裡兩列都顯示 42 星，合併卡裡是 42／39）。合併後只剩一列就沒事。
- D3 沒有 iPad 版面截圖、沒有英日文介面截圖（只做了 zh-Hant iPhone）。

## 建議寫進規格 §9 的殘留文字（不要自己改 §9）

- **F32 同一個 Apple ID 的重複資料**：1.17.4 起自動做兩件不刪列的事（快照同 id 只取一筆、主家庭固定選有成員且最早建立的那一份），已經長出來的重複由家長在合併卡確認後合併（兩階段：先搬、等這台匯出到 iCloud 再過 10 分鐘才刪空列）。殘留：(1) 第二階段在同一個 Apple ID 另一台還沒匯入搬移時的刪除順序沒有實機驗證；(2) 合併前主家庭改成最早建立的那一份，用代碼加入時建的那一份暫時不在選人頁（資料都在，設定與總覽的清單看得到）；(3) 合併卡的 PIN 接受任一份的密碼，合併後以保留那一份的名稱與密碼為準，加入時另設的密碼失效；同一個 Apple ID 的兩位家長名字都保留、不去重；(4) 1.17.0–1.17.3 的同 Apple ID 裝置在第二階段之前會在清單上看到合併後等刪的空列（它們用 `allProfiles`、沒有 `family != nil` 過濾）。
- **F34 同名不同 id 的重複**：只出資訊卡、不合併。家長只能自己刪掉其中一位，那一位的日記與歷史隨 cascade 刪除（要先匯出）；其他 Apple ID 的 1.13 會串聯硬刪那一份。
- 快照同 id 多筆時取哪一筆是規則決定（星星時鐘最新 → 累積較大 → 指派數較多 → 先出現），不保證是家長心中的值；舊版（v3 沒有時鐘）寫的兩筆會取累積較大的那一筆，§4.7 卡兜底。
