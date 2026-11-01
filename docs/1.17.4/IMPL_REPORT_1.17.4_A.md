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

---

## 審查補修（`review_1.17.4_opus.md`；worktree `kht-dup-fix-a`，分支 `fix/1.17.4-review-a`，自 f5e36b1）

### commit

| commit | 內容 |
|---|---|
| 9dab1b2 | 紅燈：`DuplicateMergeReviewTests`（15 支，全紅）、`TimeTravelDuplicateReviewScenarioTests`（6 支，5 紅）、`RecentDeletionsModelTests.testRestoreNeverWritesStarsDirectly`（紅：引擎鑄造憑證）；產品端只加 API 骨架（行為＝現況）；`apply17`／`writeDuplicateIdV3` 改用 B 的 `+Legacy17`；`bringUpWithIPad` 搬進 `+Mirror` |
| 3c60809 | P1-1／P2-2／P2-6 |
| 915c00f | P2-3（primary 半邊） |
| e7d357e | P2-4／P3-10（PIN 計次） |
| 75559d7 | P2-5 |
| 964763d | 第二階段預設關閉＋P2-1、P3-1、P3-3、P3-4、P3-8、P3-10（引擎）＋憑證不在引擎鑄造（ContentView 掛 P2-6 的 modifier 也在這個 commit） |
| e1c1dc1 | P3-10（文案與卡片） |
| ec04c95 | 測試隔離：兩個重複資料情境類別把 `LegacyAlertMimic.<code>` 加進 per-device key |

### 逐條

| 編號 | 修法 | 測試證據（紅 → 綠） |
|---|---|---|
| P1-1 | `Sequence<UserProfile>.liveRow(id:)`：只看 `family != nil`、沒刪的列，同 id 多列用 `ChildSnapCollapse.preferredRow`；Today／DiaryList／MyProfile／RewardShop 改用 | `testP1_afterPhaseOneChildScreensResolveTheKeeper` 紅 5 條（store 順序下解析到孤兒列、今天頁空白、清單同 id 兩列）→ 綠；`testLiveRowSkipsOrphanAndPicksPreferred`、`testScreensUseLiveHelpers`（原始碼掃描釘接線）紅 → 綠 |
| P2-2 | `liveChildren`；TaskManagement×2、GrowthTracking、ApprovalQueue、DiaryExport、TwoWaySyncSettings（星星校正清單）改用 | 同上兩支 |
| P2-1 | 第一階段把 `familyId ∈ 輸家` 的旅行改掛保留 Family；備份 `trips` 記原 familyId | `testP2_1_travelOnTheLoserFamilyStaysShared`（第二階段後 `snapshot.foreignIDs` 不含它）紅 2 條 → 綠 |
| P2-3（primary） | 有小孩 → 有成員 → `createdAt` → id | `testPrimaryPrefersFamilyWithChildrenOverParentOnly` 紅 → 綠；`FamilyPrimaryTests` 7/7 照綠 |
| P2-4 | `ParentPINCandidates.families`：自己＋重複群組其他份＋`alsoAccept`，排除預設 PIN；`ParentPINGateSheet` 與 `PINEntryView`（選人頁進家長模式）自己用 `@Query` 算，不必逐一改呼叫點 | `testPINCandidatesIncludeGroupExceptDefaultPIN`、`testEntryPointsUseCandidates` 紅 → 綠 |
| P3-10 PIN 計次 | 一次錯誤比對 N 組＝N 次失敗（`ParentPINCandidates.registerFailure(_:compared:)`） | `testFailureCountsEveryComparedPIN` 紅 → 綠 |
| P2-5 | `StarCorrectionSheet` 同步對 `families.primary`；設定頁 `.childStarCorrectionFlow(family: families.primary)` | `testStarCorrectionUsesPrimary`（原始碼掃描）紅 → 綠 |
| P2-6 | `CurrentProfileGuard.isStale`＋`CurrentProfileDeletionGuard`（ViewModifier，`allProfiles.count` 變動時檢查，已刪或不在 store 就登出） | `testCurrentProfileGuard` 紅 → 綠；實機（兄弟裝置停在輸家小孩畫面）沒做 |
| 決定 1 | `phaseTwoEnabled` 預設 false；同步實驗室開關；完成訊息改「暫時留在這台，畫面上不會再出現」 | `testPhaseTwoIsOffByDefault` 紅 → 綠；既有第二階段情境改成測試內明確打開（`enablePhaseTwoForTest`） |
| P3-1 | 偵測器 `orphanRows`；沒有日誌時第二階段（開著）收孤兒列；日誌寫入失敗記 `duplicateMerge.lastJournalError`、同步實驗室顯示 | `testP3_1_orphanWithoutJournalIsDetectedAndCollected`、`testJournalWriteFailureIsRecorded` 紅 → 綠 |
| P3-3 | 檔名前綴 `merge-`；`PreActivationBackup.files` 不列、`clear(code:)` 不分代碼一律刪 | `testMergeBackupNamingListingAndClearing` 紅 → 綠 |
| P3-4 | `localStars(of:)`（改 internal 供測試）、`MemberActivationFlow` 的 canonical、`PreActivationStarRestore.plan` 用同一條 collapse | `testLocalStarsAndRestorePlanUseCollapseRule` 紅 → 綠 |
| P3-5 | 補情境：iPad outbox 的 +2 記在輸家列、預設星星取輸家列 | `testP3_5_localEventOnTheLoserRowIsNotLostOrDoubled`：**一開始就綠**（缺的是測試，不是錯） |
| P3-8 | `noteMirrorExport` 只在剛記下第一次符合的匯出時回 true，App 只在那時排延遲任務 | `testNoteMirrorExportReportsOnlyTheFirstQualifyingExport` 紅 → 綠 |
| P3-10 其他 | 橫幅逐位列出份數；卡上顯示那一列的 `createdAt`；判斷不出保留列的小孩有一行提示；en "Will be kept"；ja「ほし」、按鈕名「ほしを調整」「お子さまの管理」、en "Correct Stars" in "Children"；同一指派同一天不同 id 的實例照排程器規則收；全勤獎勵非預設值勝；`LegacyTravelMigration` 用 `primary` | `testMergeCardCopyFixes`、`testP3_10_sameAssignmentSameDayInstancesCollapse`、`testP3_10_familyOnlySettingsSurviveTheMerge` 紅 → 綠 |
| 憑證鑄造（全量發現） | 刪掉 `DuplicateMergePlan.verifyPIN`；合併卡本來就經 `ParentPINGateSheet`（`alsoAccept`）；骨架在測試內代替閘門驗 | `RecentDeletionsModelTests.testRestoreNeverWritesStarsDirectly` 紅 → 綠（**沒有放寬那支測試**）；`testMergeEngineDoesNotMintProof` 紅 → 綠 |
| TODO | `apply17`、`writeDuplicateIdV3` 改用 B 的 `+Legacy17`（`writeLegacyV3` 從一台 store 裡同 id 兩列的舊版手機寫出） | 兩支既有情境照綠 |

### 與指示不同或要說明的地方

1. **P2-4 的接線**：沒有逐一改 `ParentPINGateSheet(` 的十幾個呼叫點，而是讓閘門（與 `PINEntryView`）自己 `@Query` 全部 Family、用 `ParentPINCandidates` 算接受的家庭。效果是所有家長入口都接受，呼叫點零改動。
2. **同一指派同一天的實例**：照排程器的保留規則（mergeRank 高者、平手比 id），但**只刪 pending**；已送出／審過的留著（星星已經發出去，要追得到；排程器對「不同指派」也是這樣）。排程器對「同一指派」會連進度深的也刪，我在合併時保守一點。
3. **全勤獎勵**：Family 沒有時鐘可比，規則是「保留 Family 還是預設值（關、1 顆）時採輸家改過的值」。
4. **P2-6 守門**只看 `allProfiles.count` 變動；「刪一列同時鏡射進一列」數量不變的情況不會觸發（之後下一次變動才會）。
5. **xcstrings**：新 key 附加在檔尾；另外改了 6 個**我自己這一案加的 key** 的 en／ja 值（指揮官點名的文案修正），沒動別人的 key。舊的兩個 key（`bannerChildrenKey`、`familyLineKey`）不再使用，留著沒刪。
6. **測試隔離（我造成的，已修）**：TODO 改用 B 的 `writeLegacyV3(asUser: creatorId)` 後，3a 會學到舊版識別碼、寫進 `LegacyAlertMimic.<code>`。我的兩個情境類別原本沒把它列進 per-device key，值漏進模擬器的 UserDefaults，之後連單跑 `TimeTravelCreatorSiblingScenarioTests` 都紅（`deviceName` 變成 legacy-17）。已在兩個類別 `override perDeviceKeys` 加上它（同 `LegacyAlertMimicTests` 的寫法），並手動清掉模擬器 plist 裡殘留的那個值。**全量跑之前，如果別的模擬器跑過紅燈 commit 9dab1b2 那一版，也要清 `LegacyAlertMimic.TIMETRAV01`**（或把它加進骨架本體的 `perDeviceKeys`，那是骨架本體，我沒動）。
7. P3-2（離開／清除這台時清日誌）不在分給我的清單裡，沒做。

### 測試結果

- 紅燈 `logs-174fix/review_red.log`：新測試 21 支裡 20 支紅（P3-5 本來就綠）＋ `testRestoreNeverWritesStarsDirectly` 紅。
- 第一次綠 `logs-174fix/review_green1.log`：新舊重複資料類別＋`RecentDeletionsModelTests` 77/77。
- 最終回歸 `logs-174fix/review_final.log`（在 ec04c95 上 build＋test）：33 個類別 **819/819**，包括設計第 5 節 A 列、`MemberDepartureTests`、`TwoWaySyncScreenWiringTests`、`TravelShareEngine／ModelActor／Safety`、`LegacyTravelMigrationTests`、`PreActivationStarRestoreTests`、`MemberActivation*`、B 的 `SameAppleIDJoin*`／`LegacyAlertMimicTests`／`FamilyMembersFlowTests`、`SyncSafetyReviewTests`、`RecentDeletionsModelTests`，以及全部新類別。全量沒跑。
- 沒有做模擬器的畫面實測（這一輪改的畫面：合併卡文案、同步實驗室開關、PIN 閘門的接受範圍），只有原始碼掃描與單元測試。模擬器已關。
