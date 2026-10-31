<!-- 1.17.1 第二輪實作報告（S1：修法 A–E、H（星星事件不因時間／世代／開關／重試／時鐘消失）＋合併後 F2／F4 補修＋fresh Opus 審查後 P2-1／P2-2／P2-3／P3-1／P3-5）。由實作 agent 在 2026-10-30～31 寫成，原檔在該 session 的暫存區，此為入 repo 的副本；文中提到的 scratchpad 路徑與截圖不在 repo 內。行號以各報告標示的 commit 為準。 -->

# 1.17.1 第二輪 S1（A、B、C、D、H、E）實作報告（Opus 5.5，2026-10-31）

**結論：六項都做完，各一個 commit，在 `kht-sync`（分支 `fix/1.17.1-sync-round2`），沒有 push、沒有 merge。** 每項都跑了相關測試類別，全部 0 失敗。照指揮官指示沒跑全量。E 的時鐘來源和規格原文不同（理由見 E）。路徑省略 `KidHabitTracker/`，`FC/`＝`Services/FamilyCloud/`，行號是 HEAD c83e262。

| 項 | commit | 相關測試（最後一輪） |
|---|---|---|
| A | af88be5 | 和 B 一起跑（A 單獨那一輪因為機器超載沒跑完） |
| B | 2a2ad9c | Scanner／KeepStars／Activation／MemberRoute 共 97 個，0 失敗 |
| C | 1d00b9d | KeepStars／Activation／MemberRoute／TwoAppleID／StarEventRecorder 共 147 個，0 失敗 |
| D | 3738423 | MemberRoute／Ledger／Wiring／KeepStars／Activation 共 181 個，0 失敗 |
| H | c0b1a73 | Ledger／StarSimulator／CreatorPublish／CreatorRoute／MemberRoute／Wiring 共 279 個（1 略過＝基準那一支） |
| E | c83e262 | 14 個類別共 398 個（含 StarSimulator 性質測試），1 略過、0 失敗 |

## A：掃描差額扣掉啟用後仍會留在記錄上的自己事件
- `FC/LegacyChangeScanner.swift:62-80`：`StarDiffItem` 加 `expectedStars／afterStars`，保留只算淨差額；`:133` 起 `scan(valuesAfterActivation:)`。**有留著的事件時淨差額 ≤ 0 不列**（規格原文）。沒有事件時照舊和 canonical 比，所以「這台比較少」的小孩照列，既有測試釘著這個行為。
- `FC/MemberActivationFlow.swift:254` `retainedOwnEvents`（用 activationEvents 的過濾）、`:270` `valuesAfterActivation`（和 ⑥a 同一個 displayValues，全勤事件、捨棄的扣星、夾到 0 都算對）。`Views/Parent/MemberActivationView.swift` 的「會變成 N 顆」改寫開始後的值。
- 新測試：`testStarDiffIsNetOfEventsThatStayOnTheRecord`、`testRetryScanCountsOnlyTheStarsAddedAfterTheKeepEvent`（canonical 37、K=+5 在 outbox、本機 45 → 淨差額 3）、`testSecondDeviceWithTheFirstDevicesKeepEventShowsNoStarDiff`（F10）。規格寫「本機 40 → 淨差額 3」，但照它自己的公式 40−37−5＝−2；45＝37＋K＋3 才是 C 之後真正會出現的數字。
- 改掉的既有測試：`testRetryKeeps…` 原本釘「本機 − canonical＝+3」，改成「淨差額 ≤ 0、不列、直接啟用」；`testRetryWithAnotherRecordFailure…` 的 ④ 失敗改在 prepare 的自動啟用時發生。

## B：三種檢視都提供保留，淨差額折進新的保留事件
- `MemberActivationFlow.swift:539`：`offersKeepLocalStars` 不再只限第一次啟用。`:341` `keepLocalStarEvents` 在啟用當下（③ 之前）用本機值減開始後的值重算。`:317` `nextKeepIndex`：保留事件 id 帶序號 n，取第一個還沒用過的（outbox、記錄、A、已決定都算用過）。n＝0 沿用 1.17.1 (12) 的名字，已經寫出去的 K 的 id 不變。
- `:832` `refreshKeptStars` 改成每個小孩都重算，並記下 §4.8 的出處。
- `Services/CloudKitSyncService.swift:2283` 關閉開關那一輪：目標值＝canonical ＋ 自己還沒有結局的事件（`:2310` `ownUnresolvedEvents`）。`:2357` `pausedKeptStars` 算出設定頁 `SettingsView.swift:3583` 那句「有 N 顆保留中的星星會在重新開啟後補回」。§6.5 提示在保留開著時改寫（`MemberActivationView.swift:321,366`）。`SYNC_1.17_SPEC.md` §6.5 與 §7.4 第 5 步各補一句。
- 新測試：`testGenerationChangeFoldsTheUnappliedKeepEventIntoANewOne`（規格 (1)，重跑不多一筆）、`testKillSwitchOffThenOnFoldsTheUnresolvedStarsIntoOneKeepEvent`（規格 (2)）、`testSecondDeviceIsNotOfferedToKeepStars` 與 F10 那一支（規格 (3)）、`testGenerationChangeFoldsEventsAccumulatedWhileTheRosterWasPending`（規格 (4)，20 筆折成 +20）、`testSecondDeviceWithGenuinelyExtraStarsKeepsOnlyTheNetDifference`。
- 改掉的既有測試：關閉開關「退回 canonical」的兩支（5→8、7→10，規格明令反轉）；`testKeepEventsSkipChildrenWhoseEventAlreadyExists` 改名為 `…TakeTheNextFreeIndex…`（不再整個小孩略過，改用序號）。

## C：啟用順序與失敗處理
- 保留事件改在 ③ **之前**寫進 outbox（`MemberActivationFlow.swift:648`），寫不進去就丟新的 `keepStarsFailed`（`:104`），本機一點都沒動。規格寫 ③ 之後寫，但那樣中止時本機已經對齊，下次掃不到差額，正是 F11 的情況。③ 失敗時把剛寫的保留事件拿掉。
- ③b（`:670`）啟用記錄器（不清 outbox）、清掉出處、重算本機。⑤（`:730`）只移除這次沒帶上記錄的事件，不再整檔清。
- S3 的觀察已處理：`CloudKitSyncService.swift:1390` 加 `keepsRecordingWhileAwaitingRecord`（`MemberActivationFlow.swift:167`）。只要 MemberSyncState 是「member、已啟用、epoch 與 generation 都是目前的」，等 ④ 期間成員路線就不停用記錄器；換世代之前的舊記錄器照停。
- 新測試：`testStarsEarnedAfterARecordFailureBecomeEventsAndTheRetryAddsNoNewKeep`（awardPoints +3 成為事件 → 記錄上是 K 與賺星事件、沒有新的保留事件、顯示 45）、`testKeepEventOutboxFailureAbortsBeforeAligning`、`testRecorderKeepsRecordingOnlyWhileTheCurrentGenerationAwaitsItsRecord`、`MemberRouteTests.testRecorderKeepsRecordingWhileTheActivationIsStillMissingFromTheRecord`。
- 改掉的既有測試：④ 失敗後本機從 37 改成 42（③b 已重算）；兩支斷言「outbox 清空」的，改成帶上記錄的事件留著。

## D：成員顯示值不套 90 天窗口，改提示天數
- `FC/StarEventLedger.swift:456` `ignoresAcceptanceWindow`。成員的 ⑥a（`CloudKitSyncService.swift:2159`）、§6 開始後的值與重算、關閉開關的保留值都設成 true；建立者照舊。
- `:1416`：移進 expired 的目前世代事件照樣上傳、照樣算進顯示值。
- `FC/MemberOutboxNotices.swift:131` `MemberCreatorQuiet`：天數（family 記錄的伺服器時間算起）≥ 1 而且有星星在等才有值。設定頁 `TwoWaySyncSettingsViews.swift:207` 取代原本「超過 90 天沒能傳回，已不再嘗試」的假警報；總覽 `DashboardView.swift:144,688` 在 ≥ 7 天時出 G1 樣式的橫幅。
- 新測試：`testOwnEventsOlderThan90DaysStillReachTheRecordAndTheDisplay`（改寫原本釘「不送、不算」那一支，第 91 天仍顯示 103）、`testQuietCreatorNoticeNamesTheDaysAndTheWaitingStars`（10 天、3 顆，文字含天數）、`testMemberDisplayIgnoresTheAcceptanceWindow`、`testCreatorQuietNeedsADayAndWaitingStars`。接線測試的清單把 memberExpiredStarEvents 換成 memberCreatorQuiet。

## H：每日完成獎勵超過 7 天不再作廢
- `StarEventLedger.swift` 的 admit 照常收下；`applyBonusSets` 對窗口外的日子（`:1006`）取當天最後一筆，δ＝金額，不寫回暫存器。`staleBonus` 改成診斷清單，`:641` `lateBonusEvents` 提供成員狀態卡的計數（`TwoWaySyncSettingsViews.swift:212`）。
- 新測試：`testMemberBonusFromDay1ReadByTheCreatorOnDay8StillCounts`（canonical +2，成員第 8 天顯示也含 +2）、`testStaleBonusDayUsesItsLastAmountOnly`。
- 改掉的既有測試：「超過暫存器就略過」改成套用（10→13）；「每一筆都落在一個桶子」的加總拿掉 staleBonus，值 11→14。
- 已知邊角：同一天的前一筆已經在 7 天內套用、後一筆超過 7 天才到，會多算前一筆的金額（暫存器那一格已經修剪，沒有值可扣）。

## E：時鐘
- `StarEventLedger.swift:465,845`：V 的時鐘＝max(伺服器時間估計, B＋1 秒)。估計值＝本機 now 減 `CreatorClockSkew`（`FC/CreatorPublisher.swift:344`），在每次成功發布後（`CloudKitSyncService.swift:1764`）用伺服器記下的寫入時間重量，經 `CreatorPublishContext.serverNow`（`CreatorPublishPlanner.swift:225,610`）傳進來。
- **和規格不同**：沒用「記錄 modificationDate＋1s」。試過之後有 11 個既有測試翻紅，原因是那個時間是上一次寫入的時間：
  - T1（建立者久未開）時它是好幾天前，前推出來的時鐘比這段期間成員與 1.16 裝置的修改都舊。1.16 裝置不再採用新值，同 Apple ID 的 1.16 兄弟會把舊值寫回去（§4.7）。
  - 連續發布時它又會落在未來一秒。
- `:875` `isUnexplained` 不再要求本機時鐘比 canonical 新。唯一例外是本機時鐘「等於」canonical：那是 1.17 照 canonical 時鐘重算寫回的值，例如被略過的事件退回後留下的幽靈星星。少了這個例外，沒有出處的重算值會誤出 §4.8 卡。
- 新測試：`testStarsClockUsesTheServerClockNotTheCreatorsFastNow`（建立者快 10 分鐘，成員 t(0) 加的星合併時不被蓋回）、`testCreatorClockSkewIsMeasuredFromTheServerWriteTime`、`testStarClockUsesTheServerNowEstimateWhenTheCreatorClockIsFast`、`testUnexplainedIsDecidedByValueNotByClock`（本機時鐘比較舊、值不同 → 照樣出卡；時鐘相等 → 不出）、`testRound2StringsAreLocalizedInEnglishAndJapanese`（7 個新字串都有 en／ja）。
- 改掉的既有測試：`testUnexplainedNeedsBothANewerLocalClock…`；`CreatorPublishTests.testCommitSkips…` 的本機時鐘從「比 canonical 舊」改成「等於 canonical」（原寫法依賴舊的時鐘規則，正式路徑合併之後也到不了那個狀態）。

## 沒做到／要注意
- 沒跑全量（照指揮官指示）。A 單獨那一輪因為機器超載中斷，A 的測試和 B 合在一起才跑完。
- 模擬器：大部分時間 iPhone 17 和 17e 都被別人佔用，`diskimagesiod` 卡在約 285% CPU。我自己建過一台模擬器但開不起來，已刪掉。最後幾輪都在 iPhone 17（48BC…）跑，跑完已關機。
- 開關關閉期間如果建立者（1.16 行為）改了同一個小孩的星星，LWW 會把成員本機退回 canonical，重開時那些事件就折不回來。這是 1.16 的既有基線，和 M9 同類，沒有處理。
- 新字串 7 個，en／ja 都有，英文沒有做複數變化。xcstrings 的新 key 插在相關的舊 key 後面，不是附加在檔尾，和另一條分支合併時比較不會撞。

## 補修：合併後 TimeTravel 三支（commit f0ecfb0，在 ae3ac8f 之上）

**三支都綠了。** 跑的是 TimeTravelSyncScenarioTests、StarEventLedgerTests、MemberRouteTests、CreatorPublishTests、CreatorRouteTests、TwoAppleIDFriendScenarioTests、StarSimulatorTests，共 302 支，1 支略過、8 個失敗斷言，全部在 H2 兩支（S2 的範圍）。

- **F2（:212）**：測試讀的是 outbox 的 `expired` 桶。C 之後保留事件 K 會留在 outbox，到第 91 天就被移進 expired。
  - 修法：成員路線不再呼叫 expire（`CloudKitSyncService.performMemberSync` 開頭）。理由是 D 的原則：成員自己的事件還沒有結局，照樣送、照樣顯示；「沒能傳回」的提示已經換成 `memberCreatorQuiet`。expired 裡舊版留下的事件照舊讀得到。
  - 代價：成員 outbox 只在建立者套用或決定之後才變少。建立者一直不開的話，會先撞到 H4 的成員記錄大小上限，outbox 的 5,000 筆上限還在後面。
  - MemberRouteTests 兩支原本釘的是「移進 expired、提示沒能傳回」，改了：
    - `testOwnEventsOlderThan90DaysStillReachTheRecordAndTheDisplay`：補回合併時被拿掉的 103 斷言。
    - `testStaleOwnEventsAreNotReportedAsLost`：從原本的 `testOnlyUnresolvedStaleEventsBecomeTheExpiredNotice` 改名改寫。
- **F4（:300、:330／:332）**：骨架和產品兩邊都有原因。
  - **骨架**：只在一輪結束時才把伺服器時間往回推，save 回應裡的 modificationDate 還是建立者自己的時鐘，偏差量不到。改成 `HookedFamilyCloudGateway` 在寫入當下就回伺服器時間，因為真的 CloudKit 在 save 回應裡給的就是伺服器時鐘。另外 `shiftLocalClock` 只推了本機星星時鐘、沒推 §4.8 出處，會造出假的 §4.8 差異，現在一起推。
  - **產品，採用 (a) 的精神**：
    - 偏差改用「送出寫入前的本機時間 − 回來的 modificationDate」量。
    - 偏差超過 5 分鐘時，前推改用伺服器時間的估計。B 的時鐘落在估計值未來超過 5 分鐘時也拉回，值沒變的小孩只改時鐘。
    - 這一輪量到的偏差比用掉的大超過 5 分鐘（第一次量到、或時鐘剛變快）時，掛 `followUpRequested`，在同一次 `syncAndWait` 再跑一輪把剛寫的未來時鐘拉回。
  - **沒採 (b)**：(b) 以「讀到的 modificationDate ＋ 經過時間」為估計，建立者久未開時那是好幾天前，會讓 1.16 裝置不再採用新值。
  - **為什麼還符合 F4 的意圖**：時鐘快的建立者，canonical 時鐘最多在第一次發布後一輪內留在未來；同一次同步就修正，之後一直用伺服器時間。偏差不到 5 分鐘、或沒量過時，行為和原本完全一樣，既有測試都沒翻紅。
- 新測試：`testFutureBaselineClockIsPulledBackWhenTheCreatorClockIsKnownToBeFast`；`testCreatorClockSkewIsMeasuredFromTheServerWriteTime` 加了容忍與補一輪的判定。

## 審查後修正（review_round2_opus.md 的 P2-1／P2-2／P2-3／P3-1／P3-5；在 0d9c0d7 之上，每條一個 commit）

**五條都改完了，每條都只跑了動到的類別加 TimeTravelSyncScenarioTests，全部 0 失敗；TimeTravel 12 支全綠（H2 已由 S2 修好）。** 行號以 HEAD 892a3f0 為準。

| 條目 | commit | 主要改動（檔案:行號） | 測試 |
|---|---|---|---|
| P2-1 | dbb1c05 | `FC/MemberActivationFlow.swift:635` activate 開頭先重讀家庭記錄；`:664` recheckFamilyRecord：recordChangeTag 和掃描時（`:985` 記下）不同，就重新讀脈絡並重新掃描（`:589` scanReport，重算淨差額與保留事件）。要捨棄的項目變了 → 回到清單；只有星星數字變了 → 直接開始。prepare 的自動啟用剛讀過記錄，不再重讀。 | 新增 `testCreatorAppliesTheOldKeepEventWhileTheReviewIsOpenSoNothingIsAddedTwice`（K 已被套用 → 沒有 K′、本機 42 不是 47）；KeepStars／Activation／MemberRoute／TwoAppleID／TimeTravel 共 119 支 |
| P2-2 | 12a739f | `Views/Parent/SettingsView.swift:3637` 文案改成「雙向同步暫停中。這台還沒傳回的 N 顆星星留在這台；如果建立家庭的裝置在這段期間也改了同一位小孩的星星，重新開啟時以家庭資料為準。」；xcstrings 舊 key 換成新 key（en／ja 一起換），產品行為不變 | 85 支 |
| P2-3 | 5c66c1d | `FC/CreatorPublisher.swift:398` needsCorrection 改成兩個方向（差超過 5 分鐘就補一輪）；`FC/StarEventLedger.swift:856` 拉回到 max(伺服器時間, B − 偏差)；CreatorClockSkew 註解寫明「時鐘不再嚴格單調；1.13／1.16 讀端在偏差 Δ 內可能不採用新值，Δ 是建立者時鐘的實際誤差」 | 補一輪判定加 (600→0)；新增「更快的時鐘寫的 B 只拉回 600 秒」；227 支 |
| P3-1 | f798e2b | `FC/StarEventOutbox.swift:214` remove 一併清 expired；pruneResolvedMemberOutbox 改成依 A／已決定清理 committed ∪ expired | 新增 `testResolvedEventsLeftInTheExpiredBucketArePrunedAndNeverResent`；114 支 |
| P3-5 | 892a3f0 | `FC/CreatorPublisher.swift:375` CreatorClockSkew.clear；`FC/MemberDeparture.swift:183` clearLocalSyncState 呼叫它（離開、只清除這台、刪除整個家庭都經過這裡） | testClearLocalSyncStateOnlyTouchesTheGivenCode 加斷言；31 支 |

**P2-3 (b) 和指揮官的期待不完全一樣：**
- 「不早於上一版時鐘 − 偏差」只防得住「拉過頭」。
- 防不住「時鐘修回正常那一輪用舊偏差，把正常的 B 拉到過去」：那一輪 B − 600 本來就早於伺服器時間的估計。這種情況靠 (a) 補一輪，下一輪用偏差 0，值有變的小孩回到 now。
- **值沒變的小孩，時鐘會停在過去一段時間**：要等它下一次改值才前推。時鐘在過去不會讓新值被蓋掉，只會讓讀端本機較新的值先保留，方向是安全的；沒有另外寫測試。

**要同步到文件的措辭（S2 改）：**
- SYNC_1.17_SPEC §6.5 那一句「1.17.1 起成員會在 §6.5 以一筆保留事件把差額折回」，後面補「關閉期間建立家庭的裝置（1.16 行為）若也改了同一位小孩的星星，以家庭資料為準，那幾顆不會折回（既有限制）」。
- §4.3／§9 F4：建立者的星星時鐘在偏差超過 5 分鐘時用「本機 now − 量到的偏差」，未來時鐘只抵銷偏差地拉回，不再嚴格單調。
- §6.2：按「開始」前重讀家庭記錄，版本變了就重新掃描。
