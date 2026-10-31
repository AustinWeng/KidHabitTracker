<!-- 1.17.1 第二輪實作報告（S2：修法 I–L（建立者自刪小孩、只清除這台、小孩端入口、F5/F6/M3/M5/M12/M13）＋合併後 H2 骨架修正）。由實作 agent 在 2026-10-30～31 寫成，原檔在該 session 的暫存區，此為入 repo 的副本；文中提到的 scratchpad 路徑與截圖不在 repo 內。行號以各報告標示的 commit 為準。 -->

# 1.17.1 第二輪 S2 實作報告（I、J、K、L；Opus 5.5，2026-10-31）

**結論：I、J、K、L 四項都做完，五個 commit（L、J、K、I＋一個 L 的測試補正）在 `kht-sync2`（分支 `fix/1.17.1-sync-round2b`，從 60a2566），沒 push。相關的 19 個測試類別全綠；全量測試照協調者指示沒在這邊跑。**
路徑相對 `kht-sync2/`，行號是最終版（45bc586）。Commit：L `05137bb`、J `5a3e885`、K `78c84ca`、I `3aff043`、L 補 `45bc586`。

## L 小修（commit 05137bb）
- F5 `Services/PointsService.swift:221-257`：`adjustStars(child:dCur:dTot:src:)` dTot 預設＝夾過的 dCur（可負）；`correctedDeltas` 純函式夾「改完累積 ≥ 改完目前」。`Views/Parent/StarCorrectionViews.swift:110-115,144-161,212-213` 預覽「累積星星會變成 N（等級 X）」＋下修提示；`Models/UserProfile.swift:111-121` `levelName(forTotal:)`。`PreActivationStarRestore` 仍只補正差額。
- F6 `Services/FamilyCloud/PreActivationStarRestore.swift:93-134,163-210`：src＝`adj:<UUIDv5("restore:<檔名>:<childId>")>`；已還原過（本機 `PreActivationStarRestore.restoredEventIds` ∪ outbox）的小孩跳過，成功存檔才記。`Views/Parent/TwoWaySyncSettingsViews.swift:448-511,539-551,621-626` 清單先剔除已還原、確認視窗每位多一行「家庭資料目前 N 顆」；`Services/CloudKitSyncService.swift:2321-2330` `canonicalCurrentStars(code:)`（唯讀、離線回 nil 就不寫那行）。
- M3 `CloudKitSyncService.swift:1302-1336`：removed 判定移到 ③ `mergeRemote` 之前。
- M5 `Services/FamilyCloud/CreatorDeletionDetector.swift:231-249`：`heldUntil` 從 `max(標記, 偵測 now)` 起算，`tombstoneAt` 鍵不變。
- M12 `FamilyCloud/FamilyRoster.swift:95-107,132-136,170-182,241,322`（sawRecord／absorbed 記記錄 modificationDate、`staleContentMembers`）；`MemberMergeGate.swift:531-623`（Absorbed／SightedMember 帶 modificationDate）；`CreatorPublishPlanner.swift:657-665`；`Views/Parent/FamilyMembersView.swift:58-62,274-279` 標「超過 60 天沒同步」。
- M13 `MemberActivationFlow.swift:72-84` `PreActivationBackup.clear(code:)`；`MemberDeparture.swift:182-210` clearLocalSyncState 刪本代碼備份；`DeviceLocalWipe.swift:137-166`＋`App/KidHabitTrackerApp.swift:131-136` 刪整個資料夾；`FamilyMembership.swift:743-767` 確認頁有備份時多一段說明、`SettingsView.swift:1324-1326` 帶旗標。
- 新測試：`StarEventRecorderTests.testAdjustStarsUpThenDownRestoresTheTotal`／`testAdjustStarsNeverLeavesTheTotalBelowTheCurrentStars`；`PreActivationStarRestoreTests.testRestoreEventIdIsReproducibleFromBackupNameAndChild`／`testSameBackupAppliedTwiceRecordsOnlyOneEvent`／`testTwoDifferentBackupsEachRecordOneEvent`／`testRestoreSummaryShowsTheFamilyDataStars`／`testRound2S2StringsAreLocalizedInEnglishAndJapanese`；`MemberRouteTests.testRemovedMemberNoLongerMergesCanonical`；`FamilyRosterTests.testAReadableButLongUntouchedRecordShowsAsStaleContent`／`testPlannerRosterUsesTheRecordModificationDate`；`MemberMergeGateTests.testFoldCarriesTheRecordModificationDateForTheRoster`；`MemberDepartureTests.testClearLocalSyncStateDeletesThisCodesPreActivationBackups`；`FamilyMembershipTests.testDeviceClearPlanSaysTheBackupsAreDeletedToo`／`testWipeAlsoRemovesThePreActivationBackups`。
- **釘舊行為而更新的既有測試**（不是改錯）：`StarEventRecorderTests.testAdjustStarsRecordsAnAdjustmentWithTheClampedDelta`（下修 dTot 不再當 0）與 `testStarCorrectionSheetIsGatedAndCommitsOnlyAfterSaving`（呼叫改 `dCur: dCur`）；`CreatorDeletionDetectorTests.testSplitHoldsOnlyChildrenAndOnlyWhileTheHoldIsStillAhead`、`HeldChildDeletionTests` 兩處 heldUntil 等式＋`testTombstoneOlderThanTheHoldIsMergedImmediately` 改名 `…IsStillHeldFromDetection`（M5）；`FamilyRosterTests` 兩處、`MemberRecordStoreTests.testBatchResultsUpdateTheRosterInOneStep`（M12 lastSeenAt）；`PreActivationStarRestoreTests` 的 1.17.1 字串表與接線比對（F5 改文案、F6 帶檔名）。

## J 建立者「只清除這台」（commit 5a3e885）
- `MemberDeparture.swift:57-85` `isCreatorRoute`、`CreatorReadiness`、`creatorReadiness(outboxEvents:journal:)`（純）＋讀檔版；`SettingsView.swift:107-108,448-458,503-510,1393-1412`：建立者分支先 `syncAndWait` → 盤點 outbox 已確認事件＋journal → 非 0 出「還有變動沒有發布給家庭」，按「仍要清除」才 arm。開關關閉時 MemberSyncState 沒寫過，判定恆 false。
- 測試：`MemberDepartureTests.testCreatorReadinessReportsWhatIsStillUnpublished`、`testCreatorClearThisDeviceSyncsAndAsksBeforeWiping`（接線順序）。

## K 小孩端入口（commit 78c84ca）
- `Views/Parent/MemberActivationView.swift:785-894` `ChildActivationBannerModel.shouldShow`＋`ChildActivationEntry`（橫幅→`ParentPINGateSheet`→同一個 `MemberActivationView` 全螢幕；sheet／cover 掛外層 VStack；配色 `theme.orange/ink/inkSoft/paper`）；`Views/Child/TodayView.swift:110-112` 招呼列掛 `.modifier(ChildActivationEntry())`（只改一行，避開 iPad 外觀分支的衝突面）。
- 測試：`TwoWaySyncScreenWiringTests.testChildHomeShowsTheActivationBannerWhenThisDeviceNeedsTheReview`、`testChildHomeBannerLeadsThroughThePINToTheSameReviewScreen`。

## I 建立者自刪小孩（commit 3aff043）
- `SettingsView.swift:1253-1271` `deleteChild` 改走 `PendingChildDeletionDecision.confirmDelete`（既有掛鉤：cascade 前 vault、存檔後 journal decision＝deleted；`store.exists` 守門，1.16／成員零副作用）→ vault 內 30 天自動進 `parkedChildIds`，沿用既有 `extStarsWritten` 續帶，沒新增續帶邏輯。
- (g)：`MemberMergeGate.swift:190-205` `neutralizationStars(local:baseline:vaulted:)`（本機 > B > vault，成員新建照舊 0）；`DeletionVault.swift:205-216` `canonicalStars(childIds:code:)`；`CloudKitSyncService.swift:1568-1577` 建 Context 時用它。
- 測試：`CreatorDeletionRouteTests.testChildTheCreatorDeletedComesBackWithItsStarsWhenAMemberKeepsIt`（42 顆 → 成員保留 → canonical／本機 42，unexplained=0）、`testSettingsDeleteChildGoesThroughTheVaultAndJournal`；`MemberMergeGateTests.testChildMissingLocallyButKnownToTheBaselineIsNeutralizedToTheBaseline`。

## 測試結果
- 相關類別（序列參數、iPhone 17e）：19 類 565 個，第一次 3 個失敗——2 個是既有測試釘 M12 舊行為（`FamilyRosterTests.testTooManyUnknownRequestsMeanTheCodeMayHaveLeaked`、`MemberMergeGateTests.testChainIsCanonicalThenMembersOldestFirst`），1 個是我新測試的斷言寫錯（「久未同步」本來就含 pending）；改完在 45bc586，重跑那兩類 70 個 0 失敗。其餘 17 類（含 HeldChildDeletion、CreatorRoute、CreatorDeletionRoute、TwoAppleIDFriendScenario、RecentDeletions*、ConfirmationCards、CreatorPublish、MemberRecordStore）第一次就全綠。結果包 `scratchpad/s2_t2.xcresult`、`scratchpad/s2_t3.xcresult`。
- **全量沒跑**：協調者指示留到合併後統一跑。基準 1,546 個；這一輪新增 21 個測試（L 14＋J 2＋K 2＋I 3；HeldChildDeletion 改名的那支不算），合併前預期 1,567 個。
- 前段兩次啟動測試都卡在模擬器「Installing app」（機器負載 95–276、5 台模擬器同時開），各卡 1–1.5 小時後自己砍掉重開才跑得動；沒有用 killall CoreSimulatorService（會連帶打斷別的 agent）。模擬器已 `simctl shutdown`。

## 沒做到／注意
- 拆 commit 用腳本從最終版逆推中間版（xcstrings 依序重播新增），最終樹＝驗證過的工作樹；中間 L／J／K 三個 commit **沒有各自 build**（負載太高）。
- K 的橫幅、F5／F6／M12／M13／J 的新畫面文字**沒有開模擬器截圖驗**（只靠原始碼接線測試＋三語字串測試）。
- M12 語意變更：沒有任何修改、不重寫記錄的 idle 成員，30 天後會顯示「久未同步」（記錄本來就 30 天以上沒更新）；>20 位成員時批次讀的輪替順序改以記錄時間排序。
- I：建立者自刪後若成員保留，記錄上那筆刪除紀錄仍是 decision＝deleted（「最近刪除」會列他、可從 vault 復原）；沒有另外改成 kept。

## 合併後：時間旅行 H2 兩支（commit 653c501，基於 ae3ac8f）
- **結論：`testH2_T1_…` 與 `testH2_T2_…` 都轉綠。改的是測試骨架，不是產品碼。** 只跑了 `TimeTravelSyncScenarioTests`（12 支），失敗只剩 S1 範圍的 F2_M2、F4×2（3 支，4 個斷言），H2 兩支 passed。結果包：`scratchpad/s2_t5.xcresult`。
- **原因**：`TimeTravelHarness.deleteChildOnCreator` 自稱「SettingsView.deleteChild 的資料面」，但照抄的是 I 之前的寫法（先 `appendTombstone` 再硬刪），沒走 I 的 `PendingChildDeletionDecision.confirmDelete`。所以沒有 vault、沒有 journal，小孩不算 parked，`extStarsWritten` 也不續帶。成員按［保留］後，建立者合併時 B 沒有這個小孩，(g) 與 V 都從 0 起算。成員的［保留］與 (g) 那段本身都有正常走到。
- **修法**：`TimeTravelHarness.swift:506-517` 改呼叫 `TimeTravelAdapter.deleteChildFromSettings`（:730-735），內容是 `confirmDelete`，deletions.json 與 vault 放在這台的目錄，劇本本身不動。
- **為什麼沒改產品碼**：試過讓「30 天內有 profile 刪除標記、但沒有 vault 的小孩」也續帶基準。H2 兩支會綠，但 `CreatorRouteTests` 三支（`testTheDeletingDeviceDropsAStash…`、`testAnotherCreatorDevice…CarriesHisStashForward`、`testConfirmingTheDeletionDropsTheParkedBaseline…`）和 `HeldChildDeletionTests.testExpiredHoldParksTheChild…` 跟著紅。這四支釘的是 6b 的設計：這台認得的小孩，在 vault 過期或按［刪除］後就丟掉暫存；續帶只給這台不認得的小孩。所以撤回，改成修骨架。
- **剩下的缺口**（本輪沒做，建議另案）：同一個 Apple ID 的另一台建立者裝置刪了小孩，刪除經私有庫鏡射到這台，而這台上一輪認得他、也沒有 vault，暫存就會被丟掉。之後成員按［保留］，在這台合併仍是 0 顆。要補就得改上面那條 6b 規則。
