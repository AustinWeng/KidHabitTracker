<!-- 1.17.1 第二輪實作報告（S4：第三波 F14/F13/M14/M15/L4/L2/L3/L5/F9）。由實作 agent 在 2026-10-30～31 寫成，原檔在該 session 的暫存區，此為入 repo 的副本；文中提到的 scratchpad 路徑與截圖不在 repo 內。行號以各報告標示的 commit 為準。 -->

# 1.17.1 第二輪 S4（第三波）實作報告

分支 `fix/1.17.1-sync-round2c`（自 60a2566），worktree `scratchpad/kht-sync4`。九項全做，各一個 commit（未 push）。路徑省略 `KidHabitTracker/`，`FC/`＝`Services/FamilyCloud/`，行號為最終版。

| 項 | commit | 改了哪裡（檔案:行號） | 決策 | 新增測試 |
|---|---|---|---|---|
| F14 | `06fc5bd` | `FC/AppConfigSwitch.swift:131-168`（`effectiveOn` 加 `appConfigEverRead`、新純函式 `needsAppConfigReadBeforeRouting`）；`Services/CloudKitSyncService.swift:645-656`（進閘門前補讀）、`:911` | 記錄上開關是開、本機**一次都沒讀完過** AppConfig（快取 nil）→ 進閘門前 await 讀一次；讀不到當關閉。讀完但冒名／unverifiable 維持原判讀（冒名記錄不能拿來關）。開關沒開過的家庭呼叫序列不變 | `AppConfigSwitchTests.testNeverReadAppConfigIsTreatedAsOff`、`testNeedsAppConfigReadBeforeRoutingOnlyWhenTheRecordIsOnAndThereIsNoCache`；`MemberRouteTests.testF14NeverReadAppConfigReadsOnceAndHonoursMinBuildOnTheFirstRound`、`testF14NeverReadAppConfigAndTheReadFailsIsTreatedAsOff` |
| F13 | `818b54f` | `FC/FamilyRecordExtras.swift:423-426`（`ExtDay.isBeforeEpoch`）；`FC/StarEventLedger.swift:612-613` | 任一端時間早於 2026-01-01＝時鐘設錯，接受窗口直接當窗口內（含成員端 `min(at, now)` 的情形）。只動 brief 指定的兩小段 | `StarEventLedgerTests.testClockBeforeEpochStartIsTreatedAsWithinTheWindow` |
| M14 | `66ec5e8` | `FC/CreatorDeletionDetector.swift:138-151`（`readOnlyFirstRound`）；`CloudKitSyncService.swift:259`、`:1576`、`:1591-1609`、`:1792-1793` | 本機 store 無小孩／範本／獎勵而 canonical 有 → 這一輪只把 canonical 合併進本機、不讀成員記錄、不發布，接著 followUp 補一輪（用 `mergeRemote`＝只有 canonical 一折；同代碼每次開 App 只一次，不會卡住）；兩邊都空（新家庭）照常 | `CreatorDeletionDetectorTests.testReadOnlyFirstRoundOnlyWhenTheLocalStoreIsEmptyAndCanonicalIsNot`；`HeldChildDeletionTests.testEmptyStoreCreatorFirstRoundReadsOnlyThenDetectsTheMembersDeletion` |
| M15 | `1030e56` | `FC/DeletionVault.swift:251-259`、`:357-373`（範本切片帶同輪被刪的指派）；`FC/RecentDeletions.swift:266-272`（復原快照）、`:395-418`（新錯誤）、`:531-588`（restore）、`:592-600` | 範本 vault 帶同一輪被刪、指向它的指派（殼層小孩）；復原範本＝指派一起回來、兩種標記都移除、指派那幾列也記 restored。先按指派［復原］而範本已刪 → `templateDeletedFirst` 擋下（不再被 reconcile 停用卻記成已復原）。`TaskSchedulerService`／`TaskManagementView` 不需改 | `RecentDeletionsModelTests.testRestoringATemplateAlsoRestoresTheAssignmentsDeletedWithIt` |
| L4 | `99b5321` | `CloudKitSyncService.swift:579-583`（提示文案）、`:1698-1705`（vault 少一筆 ref＝中止）、`:1711` | vault 寫失敗比照 journal：不合併、不發布、`syncError` 提示；journal 失敗也補同一句提示。偵測時鐘只看 preRound 的「假刪除紀錄」那半（`CreatorDeletionDetector:127-129`）**沒做** | `CreatorDeletionRouteTests.testVaultWriteFailureSkipsTheMergeAndTheSaveLikeTheJournal` |
| L2 | `2fd8301` | `CloudKitSyncService.swift:122-124`、`:1535-1536`、`:2084-2098`；`Views/Parent/TwoWaySyncSettingsViews.swift:162`、`:187`、`:230-235`、`:281-285` | 建立者路線回合開頭算未提示的過期事件 → `creatorExpiredStarEvents`，同步卡下方提示（建立者版文案），［知道了］共用 `SeenExpiredStarEvents` | `CreatorRouteTests.testCreatorExpiredOutboxEventsAreAnnouncedUntilAcknowledged` |
| L3 | `41e484a` | `Views/Parent/FamilyMembersView.swift:327-331`（移除卡片）、`:418-428`（重新允許 PIN 說明） | 重新允許的卡片與確認頁補「那台裝置之後要再做一次第一次加入時的檢視」 | `FamilyMembersFlowTests.testReallowConfirmationSaysTheDeviceRedoesTheFirstTimeReview` |
| L5 | `cdf6e42` | `FC/MemberMergeGate.swift:210-215`；`CloudKitSyncService.swift:125-127`、`:1444-1448`；`TwoWaySyncSettingsViews.swift:163`、`:188`、`:236-238`、`:286-290`；`Views/Launch/FamilyDeletedView.swift:231-237`、`:244-256` | pending 成員：同步卡顯示「這台刪除的 N 筆要等允許才同步」；家庭被刪頁顯示 outbox 未合併的星星變動筆數（0 不顯示） | `MemberMergeGateTests.testUnmergedDeletionCountIsMemberTombstonesMinusCanonical`；`MemberRouteTests.testPendingMemberSeesHowManyDeletionsAreNotSyncedYet`；`MemberDepartureTests.testFamilyDeletedPageCountsUnmergedStarEvents` |
| F9 | `d4dcb06` | `CloudKitSyncService.swift:1610-1616`；`FC/ConfirmationCards.swift:315-318`（說明） | 選「建立者路線的 §4.8 卡只給［以家庭資料為準］」：建立者路線每輪都記 `StarSiblingWriters`。理由：建立者路線上鏡射進來的差異只可能來自同 Apple ID 的另一台，而它（1.17 發布事件、舊版直接寫 family-<code>）一定自己送進家庭資料，補加永遠可能雙加；另一案（看 AppliedMirror／私有庫的 deviceIdentifier）在「A 從沒發布過」時拿不到證據，關不掉 F9。要補星由家長用「校正星星」 | 改寫既有 `ConfirmationCardsTests.testCreatorRouteAddToFamilyAddsExactlyTheMirroredStars` → `testCreatorRouteNeverOffersAddToFamilyEvenWhenThisDeviceWroteLast` |

## 改掉的既有測試
- `ConfirmationCardsTests.testCreatorRouteAddToFamilyAddsExactlyTheMirroredStars`：它斷言的正是 F9 要拿掉的行為（建立者路線、上一次是自己寫 → 給［加進家庭］+5），改成新行為並改名。
- `CreatorDeletionRouteTests.testJournalWriteFailureSkipsTheMergeAndTheSave`：原本用「刪除檔目錄被檔案佔住」，那樣 vault 也寫不進去，L4 之後會先在 vault 那一關停（診斷變 `deletion-vault-write-failed`）。改成只佔住 `<code>.deletions.json`，仍測日誌失敗，另加 `syncError` 斷言；vault 失敗由新測試涵蓋。
- `TwoWaySyncScreenWiringTests.testEveryNoticeInTheVerdictTableIsRenderedBySettings`：清單加 `creatorExpiredStarEvents`（只加不減）。
- `CloudKitSyncServiceBehaviourTests.testCloudSayingOnMovesThisDeviceOntoTheMemberRoute`、`CreatorRouteTests.testCreatorRouteWithNoMembersPublishesInOneSaveAndReturnsTrue`（F14）：兩支斷言逐字呼叫序列、而且都沒有 AppConfig 快取；F14 之後沒快取會在閘門前多一次 `fetchAppConfig`。改成測試開頭存一份 unverifiable 快取（＝冷啟動已讀過、記錄不存在，和原本 `?? 0` 的判讀等價），斷言本身不動；沒快取的路徑由 F14 新測試涵蓋。

## 驗證
- build-for-testing：0 error。
- 針對性測試：22 個類別（動到的 14 個＋可能受 F14／M14／F9 影響的 8 個：TwoAppleIDFriendScenario、CreatorPublish、MemberActivation、MemberActivationKeepStars、RecentDeletionsPolish、DeletionVault、SyncSafetyReview、FamilyLifecycle），序列參數、iPhone Air：**579 個／0 失敗**（`scratchpad/s4_t3.log`、`s4_t3.xcresult`）。第一輪抓到 5 支，已處理：2 支呼叫序列（見上）、2 支原始碼結構檢查（M14 原本用 `mergeRemoteChain`，改用等價的 `mergeRemote` 單折，日誌先於合併的結構保證不變）、1 支是我新測試把舊 world 提早放掉（`withExtendedLifetime` 修正）。
- 全量依指揮官指示不跑（合併後統一跑）。中間 commit 沒有逐一編譯（只編譯、測試最終版）；各項的程式與測試互不依賴，拆分以「全部項目＝工作區、沒有項目＝HEAD」驗證過。
- iPhone Air 模擬器用完已關。
- 新字串 6 句（M15、L4、L2、L3、L5×2）補 en／ja；xcstrings 只在尾端附加，其餘位元組不變。

## 沒做到／留意
- L4 的第二半（偵測時鐘只看 preRound，canonical 被第三方更新時多一筆假刪除紀錄，`CreatorDeletionDetector.swift:127-129`）沒做：要改偵測器簽名、和 brief 指定的「比照 journal」無關。
- F13 只修接受窗口；成員 outbox 的 90 天過期（`StarEventOutbox.expire` 以 `at` 計）遇到時鐘設錯仍可能把事件移進 expired——那一段屬 S1 的 D 項範圍，沒碰。
- 合併注意：`CloudKitSyncService.swift` 的 L5 計算在成員路線 `differsFromCanonical` 之後（用到 `status`、`remote`），S2 的 M3 會搬動 removed 判定那一段；`TwoWaySyncNoticesView` 的新提示都放在建立者提示之後，避開 S1 D 項可能動的成員提示區。
