<!-- 1.17.1 第二輪實作報告（S3：TimeTravelSyncScenarioTests 時間流逝情境測試（基準上 10 紅 2 綠））。由實作 agent 在 2026-10-30～31 寫成，原檔在該 session 的暫存區，此為入 repo 的副本；文中提到的 scratchpad 路徑與截圖不在 repo 內。行號以各報告標示的 commit 為準。 -->

# 1.17.1 時間流逝同步情境測試（agent S3）回報

**結論**：在基準 60a2566 上跑 `TimeTravelSyncScenarioTests` 共 12 支：10 支目標行為測試全紅，紅的原因都對得上審查描述；2 支對照組全綠。commit `f4ae5da`（分支 `fix/1.17.1-scenario-tests`，未 push）。只動測試，沒改 production 程式碼。

## 檔案
- `KidHabitTrackerTests/FamilyCloud/TimeTravelHarness.swift`：劇本骨架、`HookedFamilyCloudGateway`、`TimeTravelAdapter`
- `KidHabitTrackerTests/FamilyCloud/TimeTravelSyncScenarioTests.swift`：12 支測試
- `KidHabitTracker.xcodeproj/project.pbxproj`：用 xcodegen 加入上面兩個檔案（+8 行，比照 7cda2ec）。合併時若有衝突，重跑 `xcodegen generate` 即可。

## 每支測試的結果（基準上）
| 測試 | 發現 | 結果 | 失敗訊息關鍵句／判讀 |
|---|---|---|---|
| testB1_T1_dailyBonusReadByTheCreatorOnDay8StillCounts | B1 | 紅（判讀：紅得對） | 第 8 天手機 13≠15；canonical 13≠15（全勤 +2 掉進 staleBonus，兩端都沒算） |
| testH1_F1_T1_pendingThirtyDaysThenGenerationBump_everyStarSurvives | H1／F1 | 紅（紅得對） | §6.5 後 37≠62；新世代自己的事件合計 0≠25；canonical 37≠62 |
| testF2_M2_T1_creatorAwayNinetyOneDays_memberStillShowsKeptStars | F2／M2 | 紅（紅得對） | 第 91 天手機 37≠43（K 與 E 用 at 計齡被判過期）。後段兩項是綠的，見下方說明 1 |
| testF3_recordWriteFailsThenChildEarnsThenRetry_keepsEveryStar | F3 | 紅（紅得對） | 新賺的星星沒有記成事件；重試後 42≠43；canonical 42≠43 |
| testF4_fastCreatorClock_memberStarSurvivesTheMergeStep | F4(a) | 紅（紅得對） | ③ 之後本機 12≠11（被 canonical 蓋回）。一輪結束後的值是綠的（⑥a 會補回，符合審查說的「要到 ⑥a 才修」） |
| testF4_fastCreatorClock_siblingMirroredStarsStillRaiseTheUnexplainedFlag | F4(b) | 紅（紅得對） | 鏡射來的 +4 被蓋掉 12≠16；§4.8 旗標沒有成立 |
| testF8_switchOffThenReopenWithNewGeneration_keptStarsSurvive | F8 | 紅（紅得對） | 開關關閉那一輪 37≠42；重開換世代後 37≠42；canonical 37≠42 |
| testH2_T1_…／testH2_T2_creatorDeletesChildMemberKeepsIt_canonicalKeeps42 | H2 | 紅（紅得對） | 小孩復活了，但 canonical、建立者本機、成員最終都是 0≠42（就是審查描述的「復活但 0 顆」） |
| testF10_sameAppleIDSecondDevice_doesNotListKeptStarsAsADifference | F10 | 紅（紅得對） | 第二台掃描仍列出差額 5。記錄上沒有多事件、第二台最終 42，這兩項是綠的（符合「結果正確、文案錯」） |
| testControl_T1_dailyBonusReadWithinTheRegisterWindowCounts | 對照 B1 | 綠 | 同一個劇本，建立者第 3 天就開，全勤有算進去，證明 B1 紅是時間造成的，不是劇本寫錯 |
| testHarness_advanceAgesOutboxRecordAndBonusDay | 骨架自我檢查 | 綠 | advance 會把 at、全勤日期、伺服器時間往回推，事件 id 不變 |

說明 1（意外綠）：F2「沒能傳回提示不把 K 當遺失」是綠的，因為 §6 ⑤ 會把 K 移出 outbox、只留在記錄上，提示本來就數不到它。第 120 天 canonical 含 K 也是綠的：成員第 62 天強制重寫過記錄，建立者用記錄的伺服器時間計齡，照樣套用（M2 說的「之後星星又回來」）。
說明 2：H2 第一次跑時，canonical 根本沒有這個小孩（不是 0）。原因是骨架造成的假象，不是產品行為：advance 往回推了成員記錄的伺服器時間，建立者合併時 (e) 夾限把成員快照的時鐘也夾到過去，結果輸給建立者那邊沒推的刪除標記。改法是讓成員在建立者合併的同一天重寫記錄（天天用的那台本來就會），改完之後就照審查描述紅成「復活但 0 顆」。這個限制寫在 Harness 檔頭：要斷言「內容」的劇本，必須讓成員在合併當天重寫記錄。

## 碰到的內部 API（全部集中在 `TimeTravelAdapter`）
- `MemberActivationCoordinator`（init、prepare、unlock、keepLocalStars、activate、report.starDiffs、offersKeepLocalStars、mode、phase、diagnostic、backupURL），以及 `StarDiffItem.keepCurrentDelta`
- `PendingChildDeletionDecision.keep`、`PendingChildDeletions.ids`、`CreatorDeletionStore(directory:)`
- `UnexplainedStarStore.load`
- `StarEventOutbox` 的 load、fileURL、encoder、`writeAtomicallyWithFsync`、expiredEvents，以及 `StoredStarEvent`
- `StarEventSource.parseDailyBonus／dailyBonusSet`、`StarEventLedger.dayKey`、`MemberRecordCoder.encoder`
- 事件分類用 src 前綴（`adj:`、`asg:`、`bonusSet`）
- 劇本本身只走 `syncAndWait`、`PointsService`（同 TwoAppleID 測試的資料面）和伺服器記錄。保留事件不用 id 認，而是用「`adj:` 前綴＋by 是自己」來認，所以 S1 改保留事件 id 格式也不會壞。

## 環境
- 指定的 mkt27（98C73D7D）第一次開機就失敗，之後 erase 也開不起來（`launchd_sim could not bind to session`），兩次測試都卡在啟動階段。我沒有 killall CoreSimulatorService（會打斷其他 agent 的模擬器），改用同一個已安裝的 iOS 27 runtime 新建一台 `iPhone 17 Pro Max s3-timetravel`（沒有下載 runtime）。照指揮官指示，跑完已經 shutdown 並 delete。mkt27 目前是 Shutdown 狀態，需要重建。
- 只跑了這一個測試類別，沒有跑全量。

## 給 S1 的觀察（沒有寫成測試）
F3 修法 C 在 ③b 之後啟用記錄器。但如果 ④ 失敗到重試之間跑了一輪同步，成員路線會因為 activation 不在記錄上，又把記錄器停用（`CloudKitSyncService.swift:1366-1374`）。這段期間賺的星星就會再變成直接改值。F3 測試照 brief 寫的是「中間沒有同步」的情況。
