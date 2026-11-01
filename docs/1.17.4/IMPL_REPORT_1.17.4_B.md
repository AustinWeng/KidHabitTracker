# 1.17.4 實作者 B 報告：第 2 項「同 Apple ID 加入守門」＋第 3 項「殘留 1.7 裝置的保護」

Worktree：`scratchpad/kht-dup-b`，分支 `fix/1.17.4-join-guard-legacy`（base 43ca818）。沒有 push、沒有開 PR、沒有動 main。
模擬器只用 iPhone 17e `E0979390-…`，每次跑完都已 shutdown；一次只跑一個 xcodebuild。

## 做了什麼（commit 清單，由舊到新）

| commit | 內容 | 紅／綠 |
|---|---|---|
| 417c103 | 骨架 G20（`TimeTravelHarness+Legacy17.swift`：`writeLegacyV3`、`apply17`、`serverSnapshotAs17`、`l17ShowsSyncAlert`、`Legacy17Snapshot`＝1.7 v3 格式的測試內副本）、G22（`FakeFamilyCloudGateway` 只加 `setLastModifier` 與帶 `lastModifier` 的 `saveOverwritingFamilyRecord`）、骨架自測 `testHarness_legacyV3WriteKeepsExt` | 綠 |
| 2b3365d | 3a 情境測試四支（`LegacyAlertMimicTests`） | 紅（3 支紅、對照組 1 支綠） |
| 67b58e9 | 3a 修法：新檔 `FC/LegacyAlertMimic.swift`；`CreatorPublishContext.recordDeviceName`（`CreatorPublishPlanner.swift` 發布時 `deviceName` 改寫它）；SVC 建立者路線與 1.16 路線各接「學」與「用」；`performSync` 閘門註解寫明這是指揮官的決定 | 綠 |
| fee941a | 3b 文案測試（三語） | 紅 |
| a49bfa0 | 3b：`LegacyWritersCard` 與 §4.7 舊版覆寫卡加一句「舊版裝置若跳出『收到同步資料』，請按［略過］、不要按［套用］，並盡快更新到最新版」；SVC 檔頭改寫成實際範圍；規格 §4.7 加一條、§8 建立者 Apple ID 表加 1.7 一列 | 綠 |
| 3912a8e | 第 2 項情境測試四支（`SameAppleIDJoinScenarioTests`） | 紅（四支全紅） |
| e28bf58 | 第 2 項修法：新檔 `Services/SameAppleIDJoin.swift`（決策表、`PendingSameAppleIDJoin`、`resolveIfArrived`、`relinkIfStoreHasFamily`、文案）；SVC `lookupFamilyForJoin`（`fetchSnapshot` 不改）；`OnboardingView` 查詢後分流、等待頁、`joinFamily` 第一行再檢查；新檔 `Views/Launch/SameAppleIDJoinWaitingView.swift`（等待頁＋`PendingSameAppleIDJoinResolver`）；`ContentView` 掛 resolver；三語 10 句；規格 §2.2 加一條；`SameAppleIDJoinPolicyTests` 7 支 | 綠 |

**指揮官決定、供 Austin 否決**：3a 在**開關關閉的 1.16 路線也做**（`SVC` `performSync` 閘門那段註解已改寫成「只動既有欄位 `deviceName` 的值，不多寫位元、不多一個 await、不問身分」，並標「指揮官決定、待 Austin 確認；不同意的話只在建立者路線做」）。否決的話：刪掉 `performSync` 1.16 段的 `LegacyAlertMimic.learn(...)` 一行、`deviceName` 改回 `.string(deviceIdentifier)`，再刪 `testLegacyRouteAlsoMimics`。

## 與設計不同的決定

1. **1.16 路線學的時候不問身分**：設計寫「`resolvedName(lastModifiedUserRecordName) == me`」。1.16 路線手上沒有 `me`（開關關閉時連身分都不問，`MemberRouteTests.testIdentityIsOnlyAskedWhenTheSwitchIsOn` 的精神），所以只認伺服器回的 `__defaultOwner__`；`gate.me` 有值時（建立者路線、state-only 那一輪）才比實名。純函式 `LegacyAlertMimic.isSameAppleIDWriter`。假設：CloudKit 對同一個 Apple ID 寫的記錄，`lastModifiedUserRecordID` 和 `creatorUserRecordID` 一樣回 `__defaultOwner__`（沒有實機驗證；若實際回實名，1.16 路線就學不到，建立者路線不受影響）。
2. **學在合併之前、每次讀到記錄都做**（建立者路線在建 `publishContext` 前、1.16 路線在 `mergeRemote` 前、衝突重試會再學一次）。建立者路線衝突重試才讀到的 v3，下一輪才生效。
3. **v4 寫入不更新 `lastSeenAt`**：180 天的計時只看「再看到 v3 寫入」。我們自己沿用名字寫出去的 v4 不算。
4. **§4.7 卡的那一句加在 `SyncConfirmationCardsView.legacyCard`**：設計第 5 節的分檔表沒列這個檔，但派工要求「§4.7 卡加一句」，卡片就在這個檔（只加一個 `Text`，共用 `LegacyWritersCard.skipLegacyApplyHint`）。
5. **`resolveIfArrived` 不挑「主家庭」**：`primary` 是 A 的 D1，B 這邊還沒有。改成看 store 裡**所有** Family 的小孩 id，任何一份和快照有交集就接上。另外比 `looksLikeSameFamily` 嚴一點：快照有小孩而 store 還沒有任何小孩（鏡射途中 Family 先到）時**繼續等**，不套「一邊沒有小孩就放行」——否則空殼一到就會接上。快照本身沒有小孩時照 `looksLikeSameFamily` 放行。
6. **ContentView 的觸發**：除了 `families` 由空變非空，也在家人數變動時觸發（Family 先到、小孩後到的情況），兩個 `onChange` 包成 `PendingSameAppleIDJoinResolver` modifier（放在等待頁那個檔）。原因：`ContentView.body` 的修飾鏈已在型別檢查時限邊緣，直接多掛兩個 `.onChange` 會讓編譯器在 `.onAppear` 那段報「unable to type-check in reasonable time」（實測兩次），包成一個 modifier 就過。**A 也要改 `APP` 的話要注意同一件事。**
7. **接上時的副作用拆兩半**：服務檔寫代碼、`FamilyRoleStore.clear`、`FamilyDeletedNotice.clear`、`removePendingZoneWipe`、清 pending；旅行引擎 `resetState` 與說明卡重看放在 resolver（同設定頁「重新連結」的那一串，但不碰 store）。
8. **等待頁的兩個出口**：［再等等］＝請 ContentView 直接問 store 有沒有 Family（`refreshIfRemoteDataArrived`，`OnboardingView` 新增 `onCheckArrived` 參數）；［不等了，在這台建立一份］→ 確認框 → 清 pending、回到加入表單（代碼帶好、重新查一次），由家長照舊按［加入家庭］，表單上顯示「之後會出現兩份、要到設定合併」。重新開啟 App 時 pending 還在就直接顯示等待頁（`mode` 預設也改成 `.join`，避免切分頁時把代碼清掉）。
9. **`joinFamily` 再檢查遇到不相干的家庭**：顯示「這台裝置剛從 iCloud 載入了另一個家庭的資料，沒有再建立一份…」，pending 留著（和 `resolveIfArrived` 的 notRelated 一致）。
10. **`apply17` 的簽名**：`apply17(_ snapshot: Legacy17Snapshot, on device:, family:)`，snapshot 是 1.7 格式的型別（`serverSnapshotAs17()` 從伺服器解出來）。`writeLegacyV3` 以記錄建立者的身分寫（Fake 開了 `enforceCreatorWrite`），寫完把身分換回目前那台。
11. **第 2 項情境沒有用 G17／G18**（A 的工具）：照派工在測試內做最小替身——`onboardingSearch`／`onboardingJoin`／`contentViewSawFamilies` 逐行照抄 `OnboardingView`／`ContentView` 的資料面（紅 commit 抄的是舊流程、綠 commit 抄的是新流程，斷言不變）；`mirrorCreatorFamily` 以同樣的 id 複製 Family 與每位家人（含照片、星星），再 `mergeRemote(canonical)` 補範本與指派；空 store 的 iPad 用「不放進 store 的佔位 Family」包成 `TimeTravelDevice`，鏡射到了再用 `adopt` 換成真正的 Family。**合併後可換成 A 的 `joinByCode`／`mirror`**；測試名稱照設計，但放在 B 自己的 `SameAppleIDJoinScenarioTests`（設計寫在 A 的 `TimeTravelDuplicateChildScenarioTests`）。
12. **三語文案檢查放在 B 自己的測試類別**（`SameAppleIDJoinPolicyTests.testNewCopyExistsInThreeLanguages`、`LegacyAlertMimicTests.testSkipLegacyApplyHintInThreeLanguages`），沒有改 `FamilyLifecycleTests`——避免和 A、低風險組同時改同一支測試。合併後要不要搬進 `testAllWP1CopyExistsInThreeLanguages` 由指揮官決定。
13. 日文用語對齊既有譯法「iCloud同期を有効にする」（無空格）。

## 測試結果

| 類別 | 支數 | 結果 |
|---|---|---|
| `LegacyAlertMimicTests`（新） | 8 | 全綠（骨架自測、3a 四支、單元兩支、3b 文案一支） |
| `SameAppleIDJoinPolicyTests`（新） | 7 | 全綠 |
| `SameAppleIDJoinScenarioTests`（新） | 4 | 全綠 |
| 派工指定：`FamilyLifecycleTests`、`FamilyMembershipTests`、`CreatorPublishTests`、`CreatorRouteTests`、`TimeTravelCreatorSiblingScenarioTests`、`FamilyMembersFlowTests`，加跑 `MemberRouteTests`、`CloudKitSyncServiceBehaviourTests` | 與新類別合計 334 | 0 失敗（log：`scratchpad/logs-dup-b/b_regress.log`） |
| 加跑相鄰：`ConfirmationCardsTests`、`TwoAppleIDFriendScenarioTests`、`TimeTravelSyncScenarioTests`、`CreatorDeletionRouteTests`、`RecentDeletionsModelTests`、`CreatorEventPinsTests` | 106 | 0 失敗（`logs-dup-b/b_regress2.log`） |

紅轉綠的證據（log 都在 `scratchpad/logs-dup-b/`）：
- 3a（`3a_red.log` → `3a_green.log`）：修法前 `serverDeviceName` 是 `dev-C1`、1.7 會跳「收到同步資料」（建立者路線、1.16 路線、vaultRef 那支各紅）；修法後是 `legacy-17`、不跳，`extWriter` 結尾仍是 `|dev-C1`、刪除紀錄的 vaultRef 仍指向 `dev-C1`。
- 3b（`3b_red.log` → `3b_green.log`）：三語都缺 → 都有。
- 第 2 項（`2_red.log` → `2_green.log`）：修法前 iPad 上 **2 個 Family、小孩兩列、家長 `["Ruby-iPad", "Ruby"]`、角色 member**（重現事故形狀）；iCloud 關時沒有警告；不相干的家庭照樣寫代碼；查詢後鏡射先到仍建第二個 Family。修法後 1 個 Family、小孩一列、家長只有 Ruby、角色 unknown、代碼接上，下一輪走建立者路線。

既有測試沒有任何斷言被放寬或改動。`KidHabitTrackerApp.swift` 沒有 `modelContext.delete(`（`FamilyLifecycleTests` 綠）。

## 沒做或做不到的

- **畫面沒有開模擬器目視**：等待頁、加入表單的警告、兩張卡的新句子只有編譯與文案三語測試，沒有截圖驗證（等待頁要有 pending 狀態才進得去，沒有加截圖鉤子）。建議合併後用 `-screenshot…` 鉤子或實機看一次。
- **實機假設沒驗**：同一個 Apple ID 寫的記錄，`lastModifiedUserRecordID` 是否回 `__defaultOwner__`（影響 1.16 路線學不學得到）；`creatorUserRecordID` 回 `__defaultOwner__`（設計已假設）。
- `MemberDeparture.clearLocalSyncState`（離開／清除時清本機 1.17 狀態）沒有加 `LegacyAlertMimic.<code>` 與 `PendingSameAppleIDJoin`：不在 B 的分檔範圍。殘留無害（前者以代碼為鍵、180 天自動忘；後者只在 Onboarding 出現時有作用），合併時可順手補。
- G18 沒寫（照派工，由 A 寫）。
- §9 沒動。

## 建議寫進規格 §9 的殘留文字（不自己改 §9）

- **F33（同 Apple ID 的 ≤1.7「套用」）**：1.17.4 起 1.17 學到同一個 Apple ID 上 ≤1.7 的識別碼（v3、最後寫入者＝自己、`deviceName` 不是自己）之後，寫 family-<code> 的 `deviceName` 沿用它，1.7 不再跳「收到同步資料」。殘留：學到之前（那台從沒在 1.17 之後寫過）、它重裝換了識別碼、同一個 Apple ID 有兩台以上的 ≤1.7（只壓得住最後寫入的那台）、同一個 Apple ID 有兩台 1.17 建立者時只有讀到那筆 v3 的那台學得到（值在本機、不上傳）、1.16 路線只認 `__defaultOwner__`——這些情況它仍會跳；學到之前已經按過的［套用］造成的本機刪除（30 天以前的實例、90 天以前的兌換、已退役的範本與獎勵、parked 與「只在這台」的小孩含日記）救不回來。不同 Apple ID 的 ≤1.7 成員照舊會跳（它的［套用］只影響它自己的 Apple ID）。緩解：舊版裝置清單與 §4.7 卡請家長按［略過］並更新那台。開關關閉時也做是指揮官的決定，待 Austin 確認。
- **F32 的加入那一半（同 Apple ID 用代碼加入）**：1.17.4 起同一個 Apple ID、iCloud 同步開著（鏡射中）時不建 Family，等鏡射帶來再接上代碼（角色 unknown）。殘留：只擋得住 1.17.4 以後的加入，已經加入、鏡射也到了的裝置要靠合併工具；拿不到 Apple ID 關係時 fail-open 照舊加入；建立者那台沒開 iCloud 同步時鏡射永遠不來，使用者要按［不等了，在這台建立一份］（之後要合併）；同一個 Apple ID 想以第二個家長名字加入的路不再有；鏡射帶來的家庭和查到的小孩 id 沒有交集時不接，設定頁照舊顯示「家庭代碼遺失」卡；這台 iCloud 同步關著時照舊加入，之後若打開同步一樣會出現兩份（表單上有警告）。

---

## 審查補修（`review_1.17.4_opus.md`，派工 `REVIEW_FIX_1.17.4_B.md`）

Worktree `scratchpad/kht-dup-fix-b`，分支 `fix/1.17.4-review-b`（base f5e36b1，已含三路合併）。沒有 push。沒有動 `KidHabitTrackerApp.swift`、`SettingsView.swift`、`Family+Primary.swift`、`DuplicateFamilyMerge.swift`（P3-7 的變異檢查暫時改過 APP，跑完已還原，沒有提交）。模擬器 iPhone 17e，跑完已 shutdown。

| 審查項 | 紅 commit | 綠 commit | 測試證據 |
|---|---|---|---|
| P2-3（`resolveIfArrived` 半邊） | 6dc39b8 | 0ba0092 | `testResolveWaitsUntilEverySnapshotChildArrived`、`testRelinkWaitsWhileMirrorIsPartial`：修前只到一個小孩就 `.attached`、寫代碼；修後 `.waiting`、不寫代碼，第二個小孩到了（分在哪一份都算）才 `.attached`（`logs-fix-b/red.log` → `green.log`） |
| P3-2 | 6dc39b8 | 9868d39 | `MemberDepartureTests.testClearLocalSyncStateClearsDuplicateGuardState`：修前日誌檔、等待、學到的識別碼三者都留著；修後都清掉，別的代碼學到的識別碼不動 |
| P3-6 | 6dc39b8 | b7f7d88 | `LegacyAlertMimicTests.testKeepsLatestWriterAndForgetsAfter180Days`：修前讀到帶著學到名字的 v4 記錄不更新 `lastSeenAt`、從 v3 起 181 天就忘掉；修後會更新、不忘；記錄上換成別的名字不算，180 天後才忘 |
| P3-7 | 6dc39b8（釘住現況，一開始就綠） | — | `SameAppleIDJoinPolicyTests.testOnboardingAndContentViewAreWiredToTheGuard`。變異檢查（`logs-fix-b/p37_mutation.log`）：暫時把 `searchFamily` 改回 `fetchSnapshot`、改掉 `relinkIfStoreHasFamily` 的名字，這支測試就紅（第三條 resolver 的斷言因為 `XCTUnwrap` 先中止，沒跑到）；跑完已還原 |
| P3-10（`ProfilePickerView.swift:1101-1102`） | 6dc39b8 | 0ba0092 | `testUnrelatedArrivalLeavesANoticeOnThePending`：修前 `pendingNotice` 一律 nil；修後 notRelated 時記在等待狀態上、回傳原因，接上之後清掉 |

最後一輪（`logs-fix-b/green.log`）跑了 `SameAppleIDJoinPolicyTests` 11、`SameAppleIDJoinScenarioTests` 4、`LegacyAlertMimicTests` 8、`MemberDepartureTests` 30，以及 `FamilyLifecycleTests`、`FamilyMembershipTests`、`CreatorPublishTests`、`CreatorRouteTests`、`TimeTravelCreatorSiblingScenarioTests`、`FamilyMembersFlowTests`，共 288 支，0 失敗。

### 補修裡的決定與殘留
- **P2-3 的規則**：快照的小孩 id 全部都在 store 裡（任何一份 Family 都算）才接上；只對上一部分＝繼續等；一個都對不上、而 store 已經有小孩＝`notRelated`；快照沒有小孩時照舊用 `looksLikeSameFamily` 放行。殘留：快照之後建立者那台又刪了小孩，鏡射卻還留著那一列時，比對的方向是「快照包含於 store」，不受影響；反過來，快照之後才新增的小孩不在快照裡，也不擋接上。如果鏡射一直缺一個小孩（例如那一列在另一台已經被刪掉，但查到的快照還有），就會一直等，使用者要按［不等了］。
- **P3-6 的解讀**：派工寫的是「讀到 v3 記錄就更新」，但現有程式本來就是每次讀到 v3 都更新。問題出在只開來看的 1.7 根本不寫入，所以改成：讀到的記錄上 `deviceName` 等於學到的名字，就更新 `lastSeenAt`。這包含這台或兄弟裝置沿用名字寫出去的 v4。結果是 180 天的計時變成「記錄上已經 180 天不是它的名字」，實務上只要這台持續在同步，就不會忘掉。1.8 以後的版本不讀 `deviceName`，所以一直沿用也沒有副作用。建議 §9 F33 的「180 天忘掉」照這個寫法改。
- **P3-2**：新增 `MemberDeparture.clearDuplicateGuardState`，負責清不以代碼為鍵的兩份狀態（等待、合併日誌），日誌用 A 已有的 `DuplicateMergeJournal.clear`。`clearLocalSyncState` 會呼叫它；`DeviceLocalWipe.armClearingLocalState` 在沒有代碼時也呼叫，因為等待停在 notRelated 時這台根本沒有代碼。`clearLocalSyncState` 多一個預設 nil 的參數 `mergeJournalDirectory`，只給測試用。
- **P3-10 只做到一半**：原因已經記在 `PendingSameAppleIDJoin.unrelatedArrivedAt` 上，`SameAppleIDJoin.pendingNotice()` 會回傳原因，等待頁也會顯示。但 notRelated 時 store 已經有家庭，換頁之後通常進的是選人頁，不是等待頁，所以使用者實際看得到的地方是設定頁的「家庭代碼遺失」卡；`SettingsView` 不在我能改的範圍，還沒接上。要接只需一行：卡片的 subtitle 改成 `SameAppleIDJoin.pendingNotice() ?? Self.familyCodeMissingMessage`，交給 A 或指揮官。`joinFamily` 的 `joinError` 留著，換頁之前仍看得到。
- 畫面同樣沒有截圖驗證，只有編譯與單元／情境測試。
