<!-- 1.17.2 同步另案（實作者 B：6b 與 L4 後半＋骨架 G5–G9）。由 agent 在 2026-10-31 寫成，原檔在該 session 的暫存區，此為入 repo 的副本；文中的 scratchpad 路徑不在 repo 內。行號以各文件標示的 commit 為準。 -->

# 1.17.2 實作者 B 報告：建立者的刪除路徑（6b、L4 後半）

工作樹：`/private/tmp/claude-501/-Users-austinweng-Git-Claude--claude-worktrees-tokyo-disney-vlog-edit-af16da/e776134e-1da6-48fe-bf1d-ebeba70a1509/scratchpad/kht-fu-b`
分支：`fix/1.17.2-creator-deletion`（自 b87fa34），沒有 push、沒有 merge。工作樹乾淨。

## 結論

6b 與 L4 後半都修好了，每一項都先跑出紅燈再轉綠。最後一次跑設計文件第 6 節列給 B 的全部類別加上新增的類別，共 294 支、0 失敗。
釘住 6b 的既有測試斷言一支都沒改，全綠，只改了說明文字。

和設計文件不同的地方有兩處，都寫在下面「與設計文件不同的決定」：

1. L4 假刪除的情境測試多了一步「C2 那一輪讀不到成員記錄」。照設計文件的步驟，修法前也量不到假刪除。
2. 偵測器多了一條例外：只在 canonical 有、而這台自己的標記就殺得掉的實體，不算成員發起的新刪除。

## Commit 一覽（由舊到新）

| hash | 標題 | 主要檔案 |
|---|---|---|
| b59e33d | 骨架：同一個 Apple ID 的第二台建立者（G5、G6、G7、G9、G10） | `CloudKitSyncService.swift:431-445`（G6 覆寫）、`TimeTravelHarness.swift`（`TimeTravelDevice.deviceId`、`switchTo`、`makeDevice`）、新檔 `TimeTravelHarness+CreatorSibling.swift`、新檔 `TimeTravelCreatorSiblingScenarioTests.swift`、pbxproj |
| 18c6640 | 6b：刪除經私有庫鏡射過來時，沒有 vault 的那台建立者續帶暫存 | `CreatorPublishPlanner.swift:481-498`（`foreignVaultChildIds`）、`:725-729`（建立者路線 `recognized:`）、`:807-816`（state-only `recognized:`）；測試 |
| a3e890a | 骨架 G8：種子範本 id 與範本的資料面 | `TimeTravelHarness.swift`（`TimeTravelSeed.template1/2`、`seedCreatorWorld` 回傳）、`+CreatorSibling.swift:81-155` |
| 8e7beab | L4：偵測器在 preRound ∪ canonical 找實體，時鐘取三者最大值 | `MemberMergeGate.swift:50-95`（協定、舊簽名 extension、NoOp）、`CreatorDeletionDetector.swift:124-155`（`newDeletions`）、`:198-244`（`entityClock`、`locallyDeleted`）；單元測試 |
| dec6967 | L4：vault 切片在 preRound 切不到時改從 canonical 切 | `DeletionVault.swift:251-278`（`save(_:from:fallback:…)`）；單元測試 |
| ab3dbfd | L4：建立者路線把 canonical 與合併鏈交給偵測器、vault 用 canonical 當後備 | `CloudKitSyncService.swift:1738-1760`；情境測試兩支 |
| 993f893 | 註解更正：開關關閉時 isMemberRoute 不是永遠 false | `SettingsView.swift:374-378`、`:1373-1382`、`MemberDeparture.swift:48-55` |
| 1b5ae07 | 規格：§3.2 (h)、§4.7 最後一條、§5.3 | `SYNC_1.17_SPEC.md` |

## 新增的測試與結果

### 骨架自測（G10）
- `TimeTravelCreatorSiblingScenarioTests.testHarness_creatorSiblingSharesTheRecord`：綠。驗了五件事：C2 第一輪走建立者路線；記錄的 `deviceName` 是最後寫入那台的識別碼（`dev-C2`／`dev-C1`）；C2 的鏡像認得小孩；切到成員時覆寫被清掉；星星不動，也沒有 §4.8 差異。
- 同一輪也跑了 `TimeTravelSyncScenarioTests` 12/12。G6 預設 nil，沒有改到既有情境的行為。

### 6b（先紅後綠）
| 測試 | 修法前 | 修法後 |
|---|---|---|
| `CreatorPublishTests.testRecognizedChildGoneIsCarriedForwardOnlyWhenHisVaultIsOnAnotherDevice`（別台／這台／nil 三種） | 紅（別台、nil 都被丟） | 綠 |
| `CreatorPublishTests.testStateOnlyPublishCarriesTheStashOfAChildWhoseVaultIsOnAnotherDevice` | 紅 | 綠 |
| `CreatorPublishTests.testForeignVaultChildIdsReadTheDeviceOutOfTheVaultRef`（純函式） | 綠（函式已存在，呼叫點還沒接） | 綠 |
| `TimeTravelCreatorSiblingScenarioTests.testSixB_creatorSiblingMirroredDeletion_memberKeeps_canonicalKeeps42` | 紅：C2 發布後暫存是 nil、canonical 0／0、C2 本機 0、成員最終 0 | 綠：42 |
| `TimeTravelCreatorSiblingScenarioTests.testSixB_control_mergedOnTheDeletingCreator_canonicalKeeps42`（對照組，在 C1 合併） | 綠 | 綠 |

### L4 後半（先紅後綠）
紅燈的量法：協定與偵測器先換成新簽名，但行為照舊只看 preRound；vault 先加 `fallback:` 參數但不使用。這一版只用來看紅燈，沒有提交。

| 測試 | 修法前 | 修法後 |
|---|---|---|
| `CreatorDeletionDetectorTests.testCanonicalEditedAfterTheTombstoneIsNotANewDeletion` | 紅 | 綠 |
| `…testEntityOnlyOnCanonicalThatTheTombstoneKillsIsANewDeletion` | 紅 | 綠 |
| `…testAnotherMembersNewerCopyKeepsTheEntityAndTitlesPreferTheLocalCopy` | 紅 | 綠 |
| `…testChildDiaryClockCountsOnlyOnThePreRoundCopy` | 紅 | 綠 |
| `…testLegacySignatureForwardsWithoutCanonicalOrMembers` | 綠（轉呼叫） | 綠 |
| `…testEntityThisDeviceAlreadyDeletedIsNotAMembersNewDeletion`（設計文件之外新增，見下） | 沒有單獨量紅燈 | 綠 |
| `DeletionVaultTests.testSaveFallsBackToTheCanonicalSliceWhenThePreRoundLacksTheEntity` | 紅（0 筆 ref） | 綠 |
| `TimeTravelCreatorSiblingScenarioTests.testL4_creatorSiblingEditedTheTemplate_noPhantomDeletion` | 紅：C1 記了 T、vault 有 T、橫幅有 T | 綠 |
| `TimeTravelCreatorSiblingScenarioTests.testL4_templateOnlyOnCanonical_memberDeletes_isLoggedAndVaulted` | 紅：沒有紀錄、沒有 vault | 綠：紀錄有 T2，vaultRef 指向 `dev-C1`，vault 從 canonical 切出（含同一輪停用的指派），這一輪沒有中止 |

### 最後一次全跑（ab3dbfd 的樹，之後的 commit 只有註解與規格）
CreatorDeletionDetectorTests 23、DeletionVaultTests 11、MemberMergeGateTests 42、RecentDeletionsModelTests 14、RecentDeletionsPolishTests 10、CreatorDeletionRouteTests 12、HeldChildDeletionTests 10、CreatorRouteTests 59、CreatorPublishTests 72、MemberDepartureTests 24、TimeTravelCreatorSiblingScenarioTests 5、TimeTravelSyncScenarioTests 12，**共 294 支、0 失敗**。

原始碼比對測試（`HeldChildDeletionTests.testCreatorSyncBodyKeepsTheHeldDeletionGuarantees`、`CreatorRouteTests.testCreatorSyncBodyKeepsTheStructuralGuarantees`）照樣綠，呼叫順序沒有變。

log 都在 scratchpad：`b1_harness.log`、`b2_6b_red.log`、`b3_6b_green.log`、`b4_l4_red.log`、`b5_l4a_red.log`、`b6_l4_green.log`。

## 改掉的既有測試與理由

**沒有改任何斷言。** 只改了下面這些說明文字，把「這台認得 → 丟」改成「這台持有 vault（刪除紀錄指向這台）→ vault 過期後丟」：
- `CreatorRouteTests` 檔頭表格第 25 行。
- `CreatorRouteTests` 的 `testConfirmingTheDeletionDropsTheParkedBaselineButKeepsHeldEventsForExpiry`、`testTheDeletingDeviceDropsAStashAnotherDeviceCarriedForward` 的文件註解與行內註解。後者另外註明：這個類別的兩台共用同一個識別碼，B 台本來就不認得 X。
- `HeldChildDeletionTests.testExpiredHoldParksTheChildAndConfirmDeleteRewritesTheVault` round5 前的註解。
- `CreatorPublishTests.testStashOfAChildThisDeviceRecognizedLastRoundIsDroppedOnceHeIsGone` 的文件註解與檔頭表格。
- `testAnotherCreatorDeviceThatNeverHadTheChildCarriesHisStashForward`：B 台從頭到尾不認得 X，文字不需要改。

骨架 `TimeTravelHarness.swift` 只動了被指定的四處：`switchTo`、`makeDevice`（不再 private、多一個 `deviceId`）、`TimeTravelSeed`、`TimeTravelDevice`，外加 `seedCreatorWorld` 的回傳值（它要填 `TimeTravelSeed` 新增的兩欄，在設計文件劃給 B 的 `:571-630` 範圍內）。`ageServer`／`ageOutbox` 沒動，`TimeTravelSyncScenarioTests.swift` 沒動。

## 與設計文件不同的決定

1. **L4 假刪除情境多一步：C2 那一輪讀不到成員記錄。**
   - 照設計 (e) 的步驟跑時（成員刪 T → C2 改 T 並發布 → C1 一輪），修法前就是綠的。原因是 C2 那一輪合併了成員記錄，名單上這位成員的 `absorbedTag` 前進到記錄目前的 tag。C1 下一輪對同一份記錄的判定是 `MemberMergeGate.decodePolicy` → `.eventsOnly`：只解事件、不合併內容，所以沒有候選標記，根本不會出現假刪除。
   - 真實世界會出現假刪除，只限「C2 改了 T 並發布，卻沒有吸收到成員帶著標記的那一版記錄」，有三種可能：C2 那一輪讀成員失敗；C2 是直接寫 dataJSON 的舊版；成員 ③ 讀到舊 canonical 之後才寫記錄，而 C2 剛好在中間發布。
   - 測試用既有的 `gateway.setMemberFetchError(…, once: true)` 模擬第一種，並先斷言 `skipped=1`。加了這一步之後，修法前是紅（C1 記了 T、存了 vault、橫幅有 T），修法後是綠。
   - 這也表示**設計文件 (a) 的時間軸寫得太寬**：C2 正常吸收了成員記錄的話，L4 假刪除不會發生。實際風險窗口比設計文件描述的小，但確實存在。
2. **偵測器多一條例外（`CreatorDeletionDetector.locallyDeleted`）。** 只在 canonical 有、本機快照沒有，而本機快照自己的標記就殺得掉它（這台已經刪了、還沒發布）時，不算成員的新刪除。
   - 沒有這一條的話，新規則會把「這台自己刪、成員也刪」的東西多記一筆「成員刪除」。如果是小孩，還會多一筆 24 小時延遲。這是修 L4 時新冒出來的回歸，舊版只看 preRound，不會走到這裡。
   - 本機標記比 canonical 的實體舊（實體之後又被改過）時照常偵測。單元測試 `testEntityThisDeviceAlreadyDeletedIsNotAMembersNewDeletion` 兩個方向都有。規格 §3.2 (h) 已寫進這條例外。
3. **`createTemplate` 多一個 `kid:` 參數。** 產品碼 `TaskCreationView.createTask()` 建新範本時一定連指派一起建（每天、指派給某個小孩），照抄就需要指定小孩。
4. **state-only 發布的呼叫點**（`CreatorPublishPlanner.swift:807-816`）除了 `recognized:`，把 `carryable:` 也改成共用同一個 `deletionLog` 變數（修剪過的那一份）。這樣兩個集合不可能來自不同的刪除紀錄。寫法變了，語意沒變。
5. **G6 的清除。** 骨架的 `tearDown` 不在 B 可以動的範圍，所以 `makeDevice(deviceId:)` 和 `assignDeviceId` 改用 `addTeardownBlock` 在測試結束時清掉 `CloudKitSyncService.deviceIdentifierOverride`，`switchTo` 每次也會設定或清空。這樣接著跑的其他測試類別不會拿到 `dev-C*`。
6. **設計文件 6b 第 5 點（鏡像補回）和 L4 第 6 點（衝突重試撤回 journal）照指示不做**，列在殘留。

## 最後一項：SettingsView 的「isMemberRoute 永遠 false」註解

**結論：只改註解，成員分支不加 activated 判定。**

- **查證。** `StarEventRecorder.deactivate` 只把 `MemberSyncState.activated` 翻成 false，role 留著。所以開關開過再關之後 `isMemberRoute` 仍是 true，只有開關從沒開過才是 false。SettingsView 兩處和 `MemberDeparture.isMemberRoute` 的文件註解都寫錯了。
- **成員分支會不會「多問一次」？不算多問，是對的。** 關閉期間成員照 1.16 寫不進 family-<code>（不同 Apple ID，只有 Create 權限），建立者走 state-only 發布，不讀成員記錄。所以 outbox 裡沒有結局的事件確實沒進家庭資料。`MemberDeparture.readiness()` 讀記錄上的 A／已決定來算筆數，和關閉期間狀態卡「有 N 筆星星變動暫停傳回」是同一份。
- **為什麼不能比照 P3-7。** 成員記錄（含 dataJSON）還在公開庫，「只清除這台」要照 §3.5 把它清成 left 並刪除（F14）。加了 activated 判定，就會跳過這一段，留下孤兒記錄。建立者那邊不同：關閉期間它照 1.16 直接上傳星星，outbox 事件的效果已經在上傳的值裡，所以 P3-7 才不該再問。
- **刪小孩警語。** 開過再關時照樣追加。關閉期間的刪除標記留在本機，重新開啟後會經成員記錄送出，警語仍然成立。
- 改了 `SettingsView.swift:374-378`、`:1373-1382` 與 `MemberDeparture.swift:48-55` 的註解。`MemberDeparture.swift` 不在指揮官點名的檔案裡，但它是同一個錯誤說法的源頭，只改了文件註解。沒有行為改動，MemberDepartureTests 24 支 0 失敗。

## 沒做到的事與殘留

1. **過時的註解留給合併時處理（照指示沒動）：**
   - `CreatorPublishPlanner.swift:444-448` 的 `starsWritten` 文件註解、`:718-722` 呼叫點上方的註解，還寫著「認得而現在沒有 ＝ 這台按了［刪除］（或刪除已鏡射過來）」。那兩段不在指定給 B 的行號範圍，所以沒改，正確說法在 `foreignVaultChildIds` 的文件註解與規格 §4.7。
   - `CloudKitSyncService.swift` 建立者路線 (h) 的大段註解（`:1716`，「新刪除＝真的會殺掉 `preRound` 裡的實體」）也在指定範圍 `:1727-1745` 之外，沒改，正確說法在呼叫點新增的註解與協定文件。
   - 建議指揮官合併時順手改這三處。都只是註解。
2. **混版本殘留（不能調 minBuild）：**
   - 1.17.0／1.17.1 建立者仍會把鏡射過來的刪除暫存丟掉（6b）。
   - 它們也仍只用 preRound 偵測，會記假刪除、會漏記只在 canonical 有的刪除（L4）。
   - 6b 第 5 點的「鏡像補回」沒做。
3. **L4 衝突重試殘留。** 第一次嘗試偵測到、寫進 journal 之後收到 `serverRecordChanged`，第二次用較新的 canonical 重做時已經不算新刪除，但 journal 那一筆還在，照樣會發布（設計第 4 節 (c) 第 6 點，沒做）。
4. **刪除紀錄可能變多。** L4 會補記以前漏掉的「只在 canonical 有」的真刪除，所以刪除紀錄與橫幅會比以前多。這些都是真的刪除。
5. **中間 commit 沒有逐一編譯。** 只驗了最終的樹（294 支全綠）。照依賴關係推，每個中間 commit 都應該能編譯：8e7beab 的呼叫點用舊簽名的 extension，dec6967 的 `fallback` 預設 nil。但沒有實際逐一建置。
6. **沒跑全量**（照指示）。`TwoAppleIDFriendScenarioTests`、`StarSimulatorTests` 等不在 B 的清單、也沒跑。L4 改了建立者路線所有成員刪除的偵測，建議合併後全量時特別看這兩類。
7. **pbxproj。** 只有第一個 commit 新增了兩個測試檔，跑過 `xcodegen generate`，pbxproj 已一起提交。A 也新增了測試檔，合併時 pbxproj 一定會衝突，照設計文件建議重新跑 `xcodegen generate`，不要手動解。
8. **G9 的 `serverApplied`／`serverDecided` 已在 `+CreatorSibling.swift`。** A 如果在自己的 `+Bulk.swift` 也定義了同名的 extension 方法，合併時會撞名，要擇一保留。
