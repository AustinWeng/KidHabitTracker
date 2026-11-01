<!-- 1.17.3 同步另案二（實作者 A：P2-1、§6 視窗、3b、3c、文案、§9 與合併後收尾）。由 agent 在 2026-10-31 寫成，原檔在該 session 的暫存區，此為入 repo 的副本；文中的 scratchpad 路徑不在 repo 內。行號以各文件標示的 commit 為準。 -->

# 1.17.3 實作者 A（成員端）報告：P2-1 兄弟裝置離開、§6 上傳視窗、3b、3c、暫停中的確認框

- worktree：`/private/tmp/claude-501/-Users-austinweng-Git-Claude--claude-worktrees-tokyo-disney-vlog-edit-af16da/e776134e-1da6-48fe-bf1d-ebeba70a1509/scratchpad/kht-fu2-a`
- 分支：`fix/1.17.3-member-side`（自 47a3044 切出），11 個 commit，**沒有 push、沒有 merge**，工作區乾淨。
- 縮寫：`SVC`＝`KidHabitTracker/Services/CloudKitSyncService.swift`，`FC/`＝`KidHabitTracker/Services/FamilyCloud/`，
  `KTT/`＝`KidHabitTrackerTests/FamilyCloud/`。行號以分支 HEAD（13176c1）為準。

## 結論

指派的項目都做完了：G11、G12、P2-1 的 D1–D6、§6 的 E1–E3（E4 照舊不記 upAt）、3b、3c、確認框文案、規格。D7（盤點扣掉記錄上的事件）是可選項，**沒做**。
最後一輪（r10＋r11）跑了設計第 6 節列給 A 的所有類別，加上新類別、TwoWaySyncScreenWiringTests、TwoAppleIDFriendScenarioTests、
CloudKitSyncServiceBehaviourTests 與 StarSimulatorTests（2,000 個序列），全部綠（StarSimulatorTests 的 `exploreRange` 照設計跳過）。
r10 時 TwoWaySyncScreenWiringTests 有一支紅，是我 3c 改了呼叫字串、它用原始碼比對整段字串，已修（13176c1），r11 轉綠。

和設計不同、需要指揮官知道的兩點：
1. **3b 多加了一條限制**：照設計原式（只改事件上限）實測，建立者久未開時視窗滿的成員每一輪多送 32 KB，幾輪之後下一輪的 `deferContent`
   會被保留預算自己長出來的事件觸發，把 dataJSON 延後（單元測試量到帶內容算長到 1.1 MB、內容被延後）。我加了「超過原本上限的那段新事件，
   內容沒延後時整筆照帶內容算、再留 4 KB」——整筆上限與 deferContent 規則本身沒動，記錄上已有的不到「上限－保留」時結果逐位元組相同。
2. **3b 讓「視窗滿就 noChange」不再第二輪就成立**：建立者沒來消化時，成員每一輪多寫一次（最多 32 KB），直到帶內容的整筆接近 900 KB 才停。
   三支釘這個行為的既有測試因此改了（理由在下面）。

```
 P2-1 修後（離開／只清除這台）
 B2 retire(.detaching) ─► locateMine ─► departure(記錄, tag(B2))
     ├─ activation 還有別台代號 ─► 條件寫入：activation 少 tag(B2)、清 dataJSON／contentHash（事件、state 不動）─► 不刪
     │      └─ 寫不出去（離線、衝突重試用盡）─► 佇列 mode=detach
     └─ 只剩自己／沒有 activation ─► 告別（left、清三欄）＋刪除 ─► 刪不掉也記 mode=detach
 清佇列（開 App／回前景）：detach 項目屬於目前代碼 → 跳過（成員路線 ⑦ 寫入後撤掉）；否則重讀記錄、自己的 → 再判一次 departure
```

## Commit 一覽

| commit | 內容 |
|---|---|
| `168f7f4` | 骨架 G11、G12（新檔 `KTT/TimeTravelHarness+Departure.swift`）＋ P2-1 情境測試（新檔 `KTT/TimeTravelDepartureScenarioTests.swift`）＋ xcodegen |
| `1ce1b77` | P2-1 D1：`MemberRecordPlanner.departure` 純函式 |
| `a2fb259` | P2-1 D2／D3：`retire(.detaching)`、佇列 `mode`、`drainCleanupQueue(deviceTag:)` |
| `9780329` | P2-1 D4／D5：`MemberDeparture` 帶代號、預設 `.detaching`；`makeDeparture` 用服務的 outbox；⑦ 之後撤佇列 |
| `f906a2f` | P2-1 D6：隱私頁新句（三語） |
| `c665dee` | §6 E1–E3：啟用寫入開視窗、`forcedEventIds`、`dropped` 用完整集合 |
| `f2f0abb` | 3b：保留預算（含不擠掉內容的限制） |
| `8d60ce3` | 3c：「家長略過了 N 筆」不算本機已經不在的小孩 |
| `1e8b1f4` | 文案：開關關閉期間的確認框改說要等雙向同步恢復 |
| `70409f3` | 規格（A 的段落） |
| `13176c1` | 3c 補：接線測試的原始碼比對跟著呼叫多一個參數 |

## 各項改了什麼

### G11、G12（`168f7f4`）
- `KTT/TimeTravelHarness+Departure.swift`：`departThisDevice(_:confirmUnsent:beforeRetire:_:)`（:36）、`drainCleanup(on:asLeftDevice:)`（:60）、
  `queuedCleanups(on:)`（:72）、`bringUpWithMemberDeviceId(_:kidStars:)`（:92）、`joinDistinctSibling(of:deviceId:)`（:103）；另有讀伺服器的小工具
  `memberRecordOnServer()`、`reviewedDeviceTags()`、`deviceTag(of:)`。骨架本體與兩個禁改的情境檔沒有動。
- 骨架自測 `testHarness_distinctSiblingTagsAreBothOnTheRecord` 放在 `TimeTravelDepartureScenarioTests`（理由見「與設計不同」第 1 點）。

### P2-1
- D1 `FC/MemberRecordStore.swift:1005`（`DepartureDecision`）、`:1022`（`departure`）：照設計五種輸入；`clearedFields` 剛好兩個。
- D2 `FC/MemberRecordStore.swift:1155`（`case detaching`）、`retire`（多一個 `deviceTag:`）、`:1182` `retireWhole`（原 `.leaving` 那一段，
  farewell 條件改成 `reason != .removed`）、`:1217` `detach`（條件寫入；`serverRecordChanged` 以記錄名重讀重算最多 2 次；`unknownItem`＝已不在；
  其他錯誤 → 佇列 detach）、`:1273` `refetchMine`（以記錄名讀、`isMine` 才算）、`:1294` `retireMine`（undecided 依 reason 記 mode）。
- D3 `FC/MemberRecordStore.swift:1403` `Mode.detach`、`:1413` `Entry.mode`（optional）、`:1424` `enqueue(_:mode:now:in:)`、
  `:1323` `drainCleanupQueue(now:defaults:deviceTag:)`（讀 familyCode 在這裡）、`:1354` `drainDetaching`、`:46` `MemberRecordName.familyCode(of:)`；
  `SVC:2608` 只多傳 `memberDeviceTag`（函式本體仍不含 familyCode，原始碼比對測試照過）。
- D4 `FC/MemberDeparture.swift:44`（`deviceTag`）、`:152`（`retire(reason: = .detaching)`）；`SVC:1121` `makeDeparture` 改用 `starOutbox` 與
  `memberDeviceTag`。`RemovedFromFamilyView` 的 `.removed`、§3.6 的 `.leaving` 不變。
- D5 `SVC:1557`：⑦ 之後 `if let uploaded { PendingMemberRecordCleanup.remove(uploaded.recordName) }`（寫了或 noChange 而記錄是自己的）。
- D6 `KidHabitTracker/Views/Parent/FamilySyncPrivacyView.swift:37`；`Localizable.xcstrings` 移除舊 key、檔尾附加新 key（en／ja／zh-Hant）。
  保留子字串「之後每次開啟或回到 App 都會再試，最多 180 天（需要登入 iCloud）」。

### §6（`c665dee`）
- E1 `FC/MemberRecordStore.swift:689` `forcedEventIds`；`:822` 視窗呼叫用 `recordedIds ∪ forcedEventIds`；`appliesUploadWindow` 說明改寫。
- E2 `FC/MemberActivationFlow.swift:453` `writeInputs` 加兩個參數；`:785-786` `performActivation` 傳 `true` 與 `discarded` 事件 id；衝突重試的
  closure 也照重算後的事件重取 `forcedEventIds`。
- E3 `FC/MemberActivationFlow.swift:818-821`：`fullAfter = activationEvents(寫上去的或記錄上目前那一版 ∪ ownEvents)`，`dropped = ownEvents − fullAfter`，
  ⑥ 顯示重算用 `fullAfter`。E4：§6 沒有 `markUploaded`（grep 確認）。

### 3b（`f2f0abb`）
- `FC/MemberRecordStore.swift:875` `uploadNewEventReserveBytes = 32_000`、`:878` `uploadReserveSlackBytes = 4_096`、`:933` `effectiveCap`、
  `:948` `reserveFits`（多加的限制）；`uploadWindow` 多一個 `newEventReserveBytes:` 參數（預設常數，測試用來比對「沒有保留」）。

### 3c（`8d60ce3`）
- `FC/MemberOutboxNotices.swift:32`、`:38`：`resolve(…, knownChildIds: Set<UUID>? = nil)`，skippedIds 只收本機還在的小孩；`resolvedIds` 不變。
- `SVC:1337` 傳本機 role＝child 的小孩 id；`SVC:2180` `pruneResolvedMemberOutbox` 多一個參數。

### 文案（`1e8b1f4`）
- `KidHabitTracker/Views/Parent/TwoWaySyncSettingsViews.swift:292` `memberDepartureUnsent(_:paused:)`、`:300` `creatorDepartureUnpublished(_:paused:)`。
- `KidHabitTracker/Views/Parent/SettingsView.swift:110`（state）、`:450`、`:461`（兩個 alert 改用上面兩個函式）、`:1396`（成員：`memberPausedStarEvents != nil`，
  和狀態卡「雙向同步暫停中」同一個判定）、`:1426`（建立者：`!countsOutbox && twoWaySyncRoute != .creator`）。
- 新句兩句（zh-Hant／en／ja，檔尾附加）：
  - 「這台還有 %lld 筆星星變動沒有傳回家庭。雙向同步暫停中，要等它恢復才傳得回去；清除之後就送不出去了。」
  - 「這台還有 %lld 筆刪除紀錄還沒發布給家庭。雙向同步暫停中，要等它恢復才發布得出去；清除之後就送不出去了。」
  原本兩句（含「要先連上網路再試一次嗎？」）在雙向沒暫停時照用，key 不變。

### 規格（`70409f3`，只改第 6 節表列給 A 的段落，沒改 §9）
§2.4 `starEventsJSON` 列（3b、§6 也套視窗、捨棄標記扣星一律帶上）；§3.1 步驟 7（寫入後撤同名佇列項目）；§3.5 成員第一列（兄弟感知的離開、佇列 mode
與清理規則、暫停中的確認框）＋建立者列補一句暫停中的確認框；§4.4 I3 殘留 (a)（只剩舊版離開會整筆刪除、代號殘留的孤兒）；§6.2 第 4 步；§6.5「outbox
照舊清空」改成只移除規則捨棄的。

## 新增測試與結果

log 都在 `/private/tmp/claude-501/-Users-austinweng-Git-Claude--claude-worktrees-tokyo-disney-vlog-edit-af16da/e776134e-1da6-48fe-bf1d-ebeba70a1509/scratchpad/logs-fu2-a/`（`rN_*.log` 與 `.xcresult`）。

| 測試 | 修前 | 修後 |
|---|---|---|
| `TimeTravelDepartureScenarioTests.testHarness_distinctSiblingTagsAreBothOnTheRecord` | 綠（骨架自測） | 綠 |
| `…testP2_1_siblingClearsThisDevice_idleSiblingReturnsWithoutReviewOrResend`（主案） | **紅**（r1：記錄被刪、B1 被迫重走 §6、canonical 12≠11） | 綠 |
| `…testP2_1_siblingDepartsBeforeTheCreatorMerges_itsSentEventsStillLand` | **紅**（r1：f 被告別寫入清掉，canonical 10≠13） | 綠 |
| `…testP2_1_siblingDepartsOffline_queueDetachesInsteadOfDeleting` | **紅**（r1：佇列沒有 mode、清佇列刪掉 B1 的記錄） | 綠 |
| `…testP2_1_rejoinedDeviceKeepsItsRecord_queuedDetachIsCancelled` | **紅**（r1：回合開頭的清理把記錄刪了） | 綠 |
| `…testP2_1_lastDeviceLeaves_recordIsClearedAndDeleted`、`…Offline_queueStillDeletes`（守門） | 綠 | 綠 |
| `…testP3_1_reactivationWithABacklogBeyondOneRecord_drainsWithoutTooLarge` | **紅**（r4：§6 phase failed、canonical 10≠4510） | 綠 |
| `MemberRecordStoreTests.testDepartureDecisionOnlyDetachesWhileAnotherDeviceRemains` | 新 API，編不過 | 綠 |
| `MemberRecordStoreTests` D2／D3 六支（`testDetachingRetireOnlyWrites…`、`…RereadsAndRecomputesOnConflict`、`…QueuesADetachWhenItCannotWrite`、`…OfTheLastDeviceStillSaysFarewellAndDeletes`、`testCleanupQueueDetachEntriesFollowTheDepartureDecision`、`testCleanupQueueSkipsDetachEntriesOfTheCurrentFamilyButStillDeletesLegacyEntries`、`testCleanupQueueReadsTheOldFormatAndOnlyAddsAnOptionalKey`，共 7 支） | 新 API，編不過 | 綠 |
| `MemberDepartureTests.testRetireByDefaultKeepsTheRecordForASiblingButStillClearsThisDevice`、`testServiceDepartureUsesTheServicesOutboxAndDeviceTag` | 新 API，編不過 | 綠 |
| `MemberDepartureTests.testDepartureStringsAreLocalizedInEnglishAndJapanese`（D6） | 沒有分開跑紅燈（字串測試） | 綠 |
| `MemberRouteTests.testMemberWriteCancelsQueuedCleanupsOfTheRecordItIsUsing`（D5） | 新 API（Mode），編不過 | 綠 |
| `MemberActivationTests` 四支（`…MoreThanAWindowWritesAWindowAndKeepsTheRest`、`testDeferredActivationEventsAreNotTreatedAsDiscarded`、`testDiscardMarkedOldDebitIsAlwaysOnTheActivationRecord`、`testActivationConflictRetryRecomputesTheFullSet`） | **紅**（r5：4 支都是 record-too-large） | 綠 |
| `MemberRecordUploadWindowTests.testForcedEventsAreCarriedLikeRecordedOnes`（E1） | 新 API，編不過 | 綠 |
| `MemberRecordUploadWindowTests.testNewEventsKeepAReserveWhenRecordedEventsFillTheBudget`、`testReserveChangesNothingWhileTheRecordedEventsLeaveRoom`（3b） | 前者**紅**（r7，上限邏輯先退回舊式跑）；後者對照組綠 | 綠 |
| `MemberOutboxSiblingResolutionTests.testSkippedEventsOfAChildNoLongerOnThisDeviceAreRemovedButNotCounted`（3c） | 新 API，編不過 | 綠 |
| `MemberRouteTests.testSkippedEventsOfAChildNoLongerHereAreRemovedWithoutTheNotice`（3c 接線） | **紅**（r7：算成 2 筆） | 綠 |
| `MemberDepartureTests.testDepartureConfirmationSaysToWaitForTwoWaySyncWhilePaused`（文案） | 新 API，編不過 | 綠 |

最終（r10 at 70409f3＋r11 at 13176c1）：FamilyMembership 58、MemberActivationKeepStars 21、MemberActivation 21、MemberDeparture 29、
MemberOutboxSiblingResolution 10、MemberRecordStore 60、MemberRecordUploadWindow 16、MemberRoute 64、PreActivationStarRestore 22、
StarEventOutboxTier 12、TimeTravelDeparture 8、TimeTravelLongIdle 6、TimeTravelSync 12、TwoAppleIDFriend 17、TwoWaySyncScreenWiring 18、
CloudKitSyncServiceBehaviour 15、StarSimulator 6（1 支照設計跳過），全綠。

## 改掉的既有測試（逐支理由）

1. `MemberDepartureTests.testPR7FixStringsAreLocalizedInEnglishAndJapanese`：清單拿掉舊的隱私頁句子——D6 把那一句換成新字串、舊 key 已從 xcstrings 移除；
   新句子改由 `testDepartureStringsAreLocalizedInEnglishAndJapanese` 釘。
2. `MemberDepartureTests` 的工具 `makeDeparture`／`seedMyRecord`：前者多帶代號（`MemberDeparture` 現在一定要帶）、後者多一個有預設值的 `tags:`；
   既有斷言一行都沒改。
3. `MemberRecordUploadWindowTests.testPlanWithoutTheWindowWritesEveryEventLikeBefore`：只改說明（「§6 不套視窗」已不成立），斷言不變。
4. `MemberRecordUploadWindowTests.testRecordedEventsAreAlwaysCarriedEvenOverTheBudget`：原本釘「已經超過事件預算，新的不再加」——正是 3b 要反轉的行為。
   改成：記錄上已有的照樣全帶、新事件最多一份保留預算、加的是最舊的那一批。
5. `MemberRecordUploadWindowTests.testFullWindowWithoutChangesIsNoChange`：原本釘「視窗滿的第二輪就 noChange」——3b 之後建立者沒來消化時每一輪會再多
   送最多 32 KB。改成：一輪一輪餵回去，每輪只多不重寫、每輪 ≤ 32 KB、內容一直照送、帶內容的整筆 ≤ 900 KB、20 輪內收斂到 noChange。
   （這支的「帶內容整筆 ≤ 900 KB」斷言就是抓到「保留預算把內容擠掉」的那一支。）
6. `MemberRouteTests.testUploadStateKeepsCountingEventsHeldBackByAFullWindow`（低風險 P3-6 加的）：前置斷言「第二輪視窗滿而 noChange、writes == 1」被 3b 反轉
   （第二輪會再寫一次）。改成 outbox 5,000 筆（超過整筆預算）、跑到 noChange 為止（≤ 20 輪），每一輪都斷言 `.submittedWithBacklog` 與排隊筆數；
   P3-6 要釘的「noChange 那一輪仍是排隊中」保留。
7. `TwoWaySyncScreenWiringTests.testEveryNoticeInTheVerdictTableIsRenderedBySettings`：原始碼比對整段呼叫字串
   `pruneResolvedMemberOutbox(code: code, extras: gate.extras)`，3c 多帶第三個參數之後比不到；只把比對改成前段（呼叫仍在、仍帶 gate.extras）。

設計 (f) 列「預期不必改斷言」的測試全部沒改、全部綠（MemberDepartureTests 兩支、MemberRecordStoreTests 四支、`retryPendingMemberRecordCleanup`
不看代碼的原始碼比對、隱私頁子字串、MemberActivationTests 三支、MemberActivationKeepStarsTests）。

## 與設計不同的決定與理由

1. **骨架自測放在情境類別**：寫在 `TimeTravelSyncHarness` 的 extension 裡的 `test…` 方法會被每一個子類別（LongIdle、Sync、CreatorSibling…）繼承、
   各跑一次；照既有慣例（`testHarness_…` 都在情境類別裡）放 `TimeTravelDepartureScenarioTests`。G11／G12 工具本身在 `+Departure.swift`。
2. **最後一台離開的守門情境拆成兩支**（線上、離線），因為同一支裡不能 `stageA` 兩次。
3. **`.detaching` 判成最後一台、刪不掉時，佇列記 `detach` 而不是 nil**（設計寫「現行 `.leaving` 那一段原樣」）：清佇列時會重讀記錄、再判一次
   `departure`——這段期間同一個 Apple ID 又有別台加入的話就只摘代號，不刪它正在用的記錄；沒有別台時結果和刪除相同（告別已寫過就直接刪）。
   被移出與家庭被刪除照舊 nil。
4. **衝突重試與清佇列以記錄名重讀**（`fetchMemberRecords([name])`），不用 `locateMine`：名字已知（可能是亂數後綴那一筆），`locateMine` 從預設名字找起
   反而可能找不到同一筆；讀回來要 `isMine` 才算，不是自己的（換了 Apple ID、名字被搶）就不碰、留著。
5. **不認得的 mode 一律當 detach**（設計只定義 nil 與 detach）：只摘代號不會毀掉別人的資料，比當成刪除安全。同名項目已在佇列裡就不動（保留先排進去的 mode）。
6. **3b 多一條「保留預算不把內容擠成延後」**（`uploadReserveSlackBytes` 4 KB）：見結論第 1 點。設計 (b) 有提到「內容可能因此延後」，但那是 T1（建立者久未開、
   最常見的拓撲）每一輪都會走到的狀態，延後的內容要等建立者消化一輪之後才送得出去；加這條之後保留預算只在不影響內容時才用，held 事件佔滿預算的
   原目標情境（建立者有在跑、新事件下一輪就被套用）不受影響。內容本來就延後（`deferContent`）時保留預算照用。
7. **確認框文案是兩句**（成員、建立者各一）而不是一句：兩個確認框的原句不同（成員講星星變動、建立者講星星變動＋刪除紀錄），暫停中建立者只剩刪除紀錄
   （outbox 不算），一句蓋不住兩種。暫停的判定：成員用 `memberPausedStarEvents != nil`（和狀態卡同一個判定）；建立者用「這一輪不算 outbox 而且路線不是
   建立者」——重新打開、第一次發布還沒成功時路線是建立者，那時「先連上網路再試」是對的。
8. **`MemberDeparture.retire()` 的回傳值**：detach 成功也回 true（意思改成「這台在伺服器上的部分收乾淨了」）；呼叫端都沒用回傳值做判斷。
9. **單元測試的積壓用 5,000 筆**：測試的 memberId 短，4,500 筆只有 990 KB（r4 實測），不到 1 MB 就測不到修前的 too-large。情境測試照設計 4,500 筆（骨架的
   事件與欄位加起來超過 1 MB，r4 修前確實 too-large）。
10. **3c 的 knownChildIds＝本機 store 裡 role＝child 的全部**（含兩段式刪除卡停放中的小孩）：照設計「小孩還在本機 store 的」。
11. **D7 沒做**（可選）：盤點多讀一次記錄、而且盤點與 retire 之間判定可能變（兄弟同時離開），只為了少問一次家長，不值得。情境測試 (3) 照設計斷言盤點 1 筆。
12. D2／D3 的 commit 是和 D4／D5 一起跑的那一輪（r4）驗的：D2／D3 先暫存、D4／D5 寫完一起編譯測試，全綠後分兩個 commit 提交。

## 要補進 §9 的文字（指揮官合併後一次補）

- **F1** 殘留的第一句改成：「舊版（1.17.0–1.17.2）兄弟裝置離開並刪掉共用記錄之後、閒置的另一台超過 120 天回來重走 §6 會重送（1.17.3 起新版離開時還有別台
  代號只摘自己的代號、不刪共用記錄，§3.5；舊版離開仍會刪）」。其餘殘留照舊。
- **F13** 的「§6 啟用（含 §6.4／§6.5）那一次不套視窗……這台永遠傳不上去（資料不會掉……）」整段換成：「1.17.3：§6 啟用（含 §6.4／§6.5）也套視窗，outbox 以
  『寫上去的 ∪ outbox』重算的完整集合只移除規則捨棄的；記錄上已有的事件吃滿事件預算時新事件仍有 32 KB 保留（3b），保留的那段不把內容擠成延後。代價：
  視窗滿而建立者沒來消化時，成員每一輪多寫一次（最多 32 KB），直到帶內容的整筆接近 900 KB」。
- **F14** 補：「1.17.3：同一個 Apple ID 還有別台時，離開／只清除這台只摘自己的代號、清 dataJSON，記錄留給那幾台。殘留：同一個 Apple ID 的裝置沒走離開就
  消失（重置、刪 App、Keychain 換值）時它的代號留在 activation 上，最後一台真正的裝置離開只摘自己的代號，留下一筆清掉 dataJSON 的孤兒（idle 等級；
  名單 30 天後顯示久未同步，家長可移出）；降版到 1.17.2 以前時，佇列裡的 detach 項目會被舊版當成刪除」。

## 沒做到的事與殘留

- **D7 沒做**（見上）。
- **沒跑全量測試**，只跑了上面列的類別（設計第 6 節給 A 的全部＋新類別＋幾個相鄰的）。B 的類別（CreatorRoute、CreatorPublish、HeldChildDeletion…）沒跑；
  它們只在 setUp 的 key 清單裡用到 `PendingMemberRecordCleanup.key`，不受影響，但沒實跑。
- 3b 的情境斷言（3a、3b 合起來的那一段）照設計留給指揮官在 A、B 都合併之後補。
- §6 衝突重試之後又變成 noChange 時（`save(plan:)` 回 nil），完整集合用的是掃描時那一版記錄，顯示可能少算同一個 Apple ID 另一台剛寫的事件；下一輪 ⑥a 會補正。
  `dropped` 不受影響（規則是逐筆過濾）。
- 清佇列遇到「讀回來不是自己的」（換了 Apple ID）會留著到 180 天保留期，每次開 App 讀一次——和以前刪除失敗留著的成本相同。
- `APPSTORE_REVIEW_NOTES.md:121` 仍寫「離開會刪除自己留在公開資料庫的成員記錄」（沒提兄弟裝置），不在我的檔案範圍，沒改。
- 設計第 7 節第 1、2 點的殘留（舊版離開整筆刪除、代號殘留的孤兒）照舊存在，已寫進規格 §4.4 I3 (a) 與上面的 §9 文字。
- 沒有派 Codex 或 fresh agent 審查，沒有 push、沒有開 PR。

---

## 收尾（合併後，分支已快轉到 2162618）

兩件都做完，各一個 commit，沒有 push、沒有 merge，工作區乾淨。只跑了 TimeTravelCreatorHousekeepingScenarioTests（iPhone 17），5 支全綠。

| commit | 內容 |
|---|---|
| `2855a9d` | 規格 §9：F1、F2、F13、F14 |
| `67ad8fd` | 3a＋3b 合併情境斷言，並把 H4-4 劇本的筆數改成 3b 之後的行為 |

### 規格 §9（`2855a9d`）
- **F1**：「兄弟裝置離開並刪掉共用記錄…會重送」改成只剩舊版（1.17.0–1.17.2）離開會刪，新版只摘自己的代號（§3.5）；列尾加 B 建議的 `.suspend` 記憶空窗一句（和我的 F1 不衝突，合在同一列）。
- **F2**：照 B 報告替換兩段（3a 結案、`.suspend` 輪流讀＋保留記憶），並補上 3b 那半句：「成員端的上傳視窗另外替新事件保留 32 KB：記錄上已有的事件吃滿事件預算時，同一個 Apple ID 的新事件每一輪仍送得出約 110 筆（§2.4；1.17.0–1.17.2 成員沒有保留預算，仍會卡住）」。
- **F13**：拿掉「§6 啟用那一次不套視窗、約 3,500 筆以上一定 too-large」整段殘留，改寫成 1.17.3 的 §6 視窗與 3b；3b 的代價（視窗滿而建立者沒來時每輪多寫一次，直到帶內容的整筆接近 900 KB）列進殘留。
- **F14**：補「同一個 Apple ID 還有別台時只摘自己的代號」，以及兩個殘留：裝置沒走離開就消失時代號殘留成孤兒；降版時 detach 項目會被舊版當成刪除。
- 規格裡已經找不到「不套視窗」「照舊整批寫」的舊說法。

### 3a＋3b 合併情境（`67ad8fd`）
**合併後這支本來就是紅的**（r12，和你在整合分支看到的相同：`:159` 診斷寫的是 `heldResolved=2100`，劇本預期 2,047；`:167` outbox 預期還剩 53 筆，實際 0）。原因是 3b：第 4 步的成員輪裡，記錄上那一窗 kid2 held 事件（2,047 筆，約 512 KB）吃滿事件預算，保留預算讓沒上傳過的 53 筆（約 13 KB）也送上了記錄，所以第 5 步一輪就把 2,100 筆全部結案。
這不是產品 bug，我加斷言確認了三件事：
- 結案前記錄上的 kid2 事件剛好是全部 2,100 筆，一筆沒丟；
- `memberRecordDiagnostic` 是 nil：沒有 too-large，內容也沒延後；
- 整筆 ≤ 900 KB（整筆不超過 1 MB）。

**新加的 3a＋3b 斷言**（第 4 步之後、還沒到 90 天、held 不結案時）：
- 前置：記錄上的事件 JSON 大於「事件預算－保留預算」，代表視窗已經滿了。
- 成員替 kid1 `adjust(+1)` → `memberRound`：新事件上了記錄，記錄上已有的 held 照樣全帶。
- `creatorRound`：canonical kid1＝11；kid2 的事件仍然沒有結案。

**B 的預期改了哪些（新舊數字）**：
- 結案筆數：舊＝第一窗 `recorded.count`（2,047），新＝結案前記錄上的 kid2 事件（2,100）。
- outbox 剩下的：舊＝`bulkIds − 第一窗`（53 筆），新＝`bulkIds − 結案前記錄上的`（0 筆）。
- 結案後的 kid1：舊 10，新 11（多了第 4 步之後那一顆）。
- 最後的 kid1：舊 11，新 12。

測試說明（doc comment）補了一段，講 3b 之後的流程。

**沒做的**：沒有在沒有 3b 的版本上反跑新斷言。合併前 B 分支上這支是綠的、合併 3b 後同一條路徑的數字就變了（r12），算是間接證明這一段走的是保留預算。

log：`/private/tmp/claude-501/-Users-austinweng-Git-Claude--claude-worktrees-tokyo-disney-vlog-edit-af16da/e776134e-1da6-48fe-bf1d-ebeba70a1509/scratchpad/logs-fu2-a/r12_housekeeping_merged.log`（改之前）、`r13_housekeeping_3b.log`（改之後，5 支綠）。

---

## 審查修正（fresh Opus 審查 P2-A、P3-4；分支已快轉到 b44db4d）

兩項都做完，各一個 commit，沒有 push、沒有 merge，工作區乾淨。只跑了 MemberRouteTests、MemberActivationTests、MemberActivationKeepStarsTests、TimeTravelDepartureScenarioTests（iPhone 17），117 支全綠。

| commit | 內容 |
|---|---|
| `b1889bd` | P3-4：`APPSTORE_REVIEW_NOTES.md` 資料刪除段和新隱私頁一致 |
| `5baba0c` | P2-A：成員路線與 §6 的衝突重試都以重讀到的 activation 為底；規格 §3.1 步驟 7 補一段 |

### P2-A（`5baba0c`）
- **新純函式**（`FC/MemberActivationFlow.swift`，`MemberActivationPlanner`）：
  - `activationForConflictRetry(fresher:deviceTag:generation:now:)`（§6 用）：重讀到的那一版是這一代，就 `reviewed(adding: 這台)`；沒有 activation 或不是這一代，就是「這一代只有這台」（和 `.firstTime`／`.generationChanged` 一樣）。
  - `memberRouteActivationForConflictRetry(fresher:generation:deviceTag:)`（成員路線用）：重讀到的那一版要仍是這一代、仍有這台的代號（和同步閘門同一個 `mode` 判定）才用它，否則回 nil。
- **接線**：
  - `SVC` 成員路線 ⑦ 的重試 closure 設 `next.activation`。回 nil 時 `plan` 回 `.notActivated`，這一輪不寫，下一輪照記錄重判 §6。
  - `performActivation` 的重試 closure 設 `next.activation`。代號與世代先複製成區域常數，`@Sendable` closure 不碰 MainActor 屬性。
- **行為改變**（以前不同的一處）：成員路線重試時重讀發現記錄不見了（fresher＝nil），以前會用舊 activation 重建記錄，現在這一輪不寫，下一輪走 `locateMine` → absent → §6 firstTime，和平常記錄不見的路徑一致。
- **新測試**：
  - `MemberRouteTests.testConflictRetryRecomputesTheActivationFromTheFresherRecord`：三種情況，兄弟剛離開、兄弟剛加入、這台的代號不在了（這一輪不寫，寫入次數 1）。用 `HookedFamilyCloudGateway` 在第二次讀記錄前改代號清單，第一次寫入注入 `serverRecordChanged`。
  - `MemberActivationTests.testActivationConflictRetryRebuildsTheReviewedDevicesFromTheFresherRecord`：§6.4 畫面停在 PIN 時兄弟離開或加入，按開始後寫入衝突、重讀、重寫。
  - `MemberActivationTests.testConflictRetryActivationHelpers`：兩個純函式的判斷表。
- **紅綠**：
  - 修正暫時停用、只保留函式時（r14），兩支情境都紅，成員路線 6 個失敗、§6 2 個；舊行為就是把 `tag-b2` 寫回去、把 `tag-b3`／`tag-b4` 拿掉。
  - 還原修正後（r15）四個類別 117 支全綠，包括既有的 `testActivationConflictRetryRecomputesTheFullSet`。
- **殘留**：§6 重試時，重讀到的 activation 世代比這台檢視的**更新**（畫面開著、寫入那幾秒內 AppConfig 剛好換世代），會用舊世代寫「只有這台」。結果是大家下一輪多做一次 §6.5 檢視，不會掉資料。`activate` 前的 `recheckFamilyRecord` 會擋掉大部分這種情況，沒有另外處理。
- 規格 §3.1 步驟 7 補了重試時 activation 的規則（§6.2 第 4 步同理）。§9 沒有動；這個根因原本就是 F14 代號殘留的來源之一，修完之後殘留只剩「裝置沒走離開就消失」。

### P3-4（`b1889bd`）
`APPSTORE_REVIEW_NOTES.md`「資料刪除（Guideline 5.1.1(v)）」的 1.17 補充改成：同一個 Apple ID 還有其他裝置在同步時，只移除這台的紀錄並清掉家庭資料內容，記錄留給那幾台；最後一台離開才整筆刪除。後面附上 App 內「關於家庭同步資料」頁的中文原句與英文版，和 `Localizable.xcstrings` 逐字相同（用腳本比對過）。文件改動，沒有跑測試。

log：`/private/tmp/claude-501/-Users-austinweng-Git-Claude--claude-worktrees-tokyo-disney-vlog-edit-af16da/e776134e-1da6-48fe-bf1d-ebeba70a1509/scratchpad/logs-fu2-a/r14_p2a_red.log`（修正停用時）、`r15_p2a_green.log`（修後）。
