PASS

# 區塊 B2：FamilyCloud 成員側與星星事件、對應 UI——唯讀靜態審查報告

- 審查對象：`/Users/austinweng/Library/Caches/claude-kht/review-1175/`（1.17.5 (15) 上架版本的唯讀 worktree）
- 審查方式：只用 grep／sed／nl 讀原始碼與測試；沒有改任何檔案、沒有 git 操作、沒有 build、沒有開模擬器。
- 判定：**PASS**。五個逐項檢查都沒有找到「結果錯、數字錯、資料毀損、crash、秘密外洩」等級的問題。有 1 個高信心的規格偏離（§6.3）與 3 個較窄的邏輯洞列在「疑點」，由主對話決定是否升級處理。

---

## 阻擋級

無。

---

## 疑點

### B2-Q-1（信心：高）冷啟動空窗：只在這台的小孩的星星事件會被寫上公開記錄並永久卡住

- 位置：
  - `KidHabitTracker/Services/FamilyCloud/StarEventRecorder.swift:40-57`（`MemberSyncState` 只存 epoch／generation／by／role／activated，**沒有** `excludedChildIds`）
  - `StarEventRecorder.swift:424-440`（`prime()` 建的 `Session` 沒有排除集合）
  - `KidHabitTracker/Services/CloudKitSyncService.swift:1487-1493`（步驟 6b `MemberRecordPlanner.mergeEvents` 不過濾 `discarded.profileIds`）
  - `KidHabitTracker/Services/FamilyCloud/MemberRecordStore.swift:769-783`（`mergeEvents` 本身也沒有排除參數）
- 一句話問題：規格 §6.3 明寫「這個小孩上產生的星星事件不記錄」，但 App 重啟後到第一輪成員同步成功之前，記錄器用 `prime()` 的 session（沒有排除集合）照樣記他的事件；下一輪 6b 沒有再過濾一次，事件就被寫上成員記錄。
- 觸發情境（裝置操作順序）：
  1. 成員裝置（例如 iPad）已完成 §6 啟用，捨棄清單裡有 `kind = profile` 的「只在這台」小孩「小寶」。
  2. 關掉 App 再打開（或 iOS 在背景把它殺掉）。此時 `prime()` 讓記錄器啟用、但 `excludedChildIds` 是空的。
  3. 在第一輪成員同步完成前（離線、或剛開 App 的 60 秒內），家長替小寶核准任務／兌換 → `PointsService` 走 `record()`，事件進 outbox 並 committed。
  4. 連上網後第一輪 `performMemberSync`：`activate(... excludedChildIds: discarded.profileIds)` 把 session 修正了，但 `mergeEvents(recorded ∪ outbox)` 把小寶的事件一起送上記錄，`markUploaded` 補記 upAt。
- 影響：
  - 建立者端這筆事件永遠是 `heldForMissingChild`（建立者從沒有這個小孩，`knownChildIds` 不含他）。1.17.3 的 3a 結案要「profile 墓碑最新一筆已滿 90 天」，建立者端沒有他的墓碑，所以**永遠結不了案**。
  - 成員端：`pruneResolvedMemberOutbox` 只移除 A／已決定；`resolvedBySibling` 要求「記錄上已沒有」，但事件一直在記錄上 → outbox 與記錄都永久保留。成員記錄因此永遠不會 idle（`plan` 的 idle 要 `events.isEmpty`），這位成員的 dataJSON（200–300 KB）會一直留在公開庫（F14 那一類）。
  - 顯示數字**不受影響**：`noteCreatorQuiet`（CloudKitSyncService.swift:2576-2577）與 `recalculateLocalStars`（:2410-2412）都排除 `discarded.profileIds`，ledger 對不在 `knownChildIds` 的小孩把事件放進 held，不計入 M。家庭資料的星星也不受影響（小寶本來就不同步）。所以沒有列為阻擋級。
- 建議修法：二擇一或兩者都做——(a) `MemberSyncState` 多一個 optional 欄位持久化 `excludedChildIds`，`prime()` 讀回來；(b) `performMemberSync` 在 6b 之前把 outbox 裡 `child ∈ discarded.profileIds` 的事件從 outbox 移除（`StarEventOutbox.remove`），並讓 `mergeEvents` 吃一個 `excludedChildIds` 參數（§6 的 `activationEvents` 已經有同樣的參數）。
- 怎麼驗證：單元測試——建 `MemberSyncState(activated: true)` 與含 profile 項目的記錄 → `prime()` → `record` 一筆指向該小孩的事件並 commit → 跑一輪成員路線（FakeFamilyCloudGateway）→ 斷言寫上記錄的 `starEventsJSON` 不含該 id、outbox 也沒有它。現有 `MemberActivationTests.testLocalOnlyChildsEventsAreNotCarriedOntoTheRecord`（:233-262）只蓋 §6 啟用那一次寫入，沒有蓋穩態路線。

### B2-Q-2（信心：中）`appendPending` 同 id 覆寫會把熱檔裡已 committed 的事件降成 pending，之後 `discard`／`dropPending` 會把它整筆移除

- 位置：`KidHabitTracker/Services/FamilyCloud/StarEventOutbox.swift:260-261`（覆寫成 `.pending`）、`:291`（`discard` 移除 `st == .pending`）、`:303`（`dropPending` 移除所有 pending）。
- 一句話問題：同一個 src（同一個 id）第二次 `record()` 時，若第一次的那一筆還在熱檔（尚未 `consolidate` 進封存檔），它會被改成 `.pending`；第二次交易若回捲（`discard`）或在 save 之前被殺（下次啟動 `prime()` → `dropPending`），第一次**已確認**的事件就一起消失，而第一次的星星改動已經存檔——下一輪 ⑥a 重算（V ＝ canonical ＋ Σ事件）會把那幾顆抹掉（F2）。
- 觸發情境：同一個指派同一天有兩筆實例（§9 F37 承認「同日兩筆已審核」會發生：一筆本機排程器產生、一筆鏡射來的）。家長在同一輪同步之間先核准第一筆（事件 E 寫入並 committed，+5 已存檔），再核准第二筆（同 src → E 降成 pending）；第二筆在 `record()` 之後、`modelContext.save()` 之前 App 被殺，或 save 失敗走 `abortStarChange`（ApprovalQueueView.swift:206-208）→ E 被移除。
- 影響：那位小孩少 5 顆（第一次核准的 δ），沒有卡片、沒有提示。觸發要同日雙實例加上毫秒級的被殺／存檔失敗，機率低。
- 現有測試的缺口：`StarEventOutboxTierTests.testCommittedCopyWinsOverAPendingRewriteOfTheSameId`（:74-84）先 `consolidate` 再重寫，只證明封存檔那一份不會被帶走；熱檔那一份的情況沒有測試。
- 建議修法：`appendPending` 遇到既有 `.committed` 項目時**不降級**（保留 `.committed`，只更新內容或乾脆不動），或 `discard(ids:)` 只移除「這次交易之前就不存在」的項目（recorder 在 `record()` 時記下 id 是新增還是覆寫）。

### B2-Q-3（信心：低）`retireWhole` 告別寫入失敗後仍無條件刪除，與兄弟裝置同時 §6.4 啟用寫入會刪掉它剛寫上的 activation 與事件

- 位置：`KidHabitTracker/Services/FamilyCloud/MemberRecordStore.swift:1190-1202`（`_ = try? await save(farewell, base: base)` 吞掉 serverRecordChanged 後直接 `deleteRecord`）。
- 觸發情境：同一個 Apple ID 的 A、B 兩台。A 按「只清除這台」時讀到的 activation 只有 [A] → `departure` 判 `.retireWhole`；在同一秒 B 正在做 §6.4 第二台啟用、寫上 activation [A, B] 與自己的事件。A 的告別寫入因 serverRecordChanged 失敗（被吞掉），`deleteRecord` 照樣成功 → B 剛寫上的那一版被刪。
- 影響：B 下一輪 `locateMine` 回 `.absent` → 被迫重走 §6（第一次啟用），B 的事件還在它的 outbox（upAt 剛補、不滿 90 天，不會被 `resolvedBySibling` 誤丟），所以不遺失、不重複，只是多一次檢視。不是資料錯誤。
- 方向：刪除前以記錄名重讀一次，確認 activation 仍然只剩自己再刪；或告別寫入失敗（非 unknownItem）時改走 `detach` 重判。

### B2-Q-4（信心：低）成員路線每輪無條件 `StarEventRecorder.shared.activate(...)` 會重設進行中的交易，建立者路線與 §6 都有「同 session 不重做」的守門，成員路線沒有

- 位置：`KidHabitTracker/Services/CloudKitSyncService.swift:1469-1475` vs. `:2314-2323`（`activateCreatorRecorder` 的守門）與 `MemberActivationFlow.swift:942-946`（`activateRecorder` 的守門）；`StarEventRecorder.swift:447-461`（`activate` 把 `openTransaction`／`openProvenance`／`transactionFailed` 歸零）。
- 為什麼現在撞不到：所有變動點 record → 改 model → save → commit 都在同一個主執行緒同步區段（PointsService.swift、ApprovalQueueView.swift:156-181、RewardManagementView.swift:154-177、AgreementSheetView.swift:217-247、RewardShopView.swift:563-581、SettingsView.swift:3732-3800），`performMemberSync` 只在 await 邊界恢復，中間插不進去。
- 為什麼仍列疑點：`scheduleDeferredCommit`（StarEventRecorder.swift:407-415）是「忘了 commit」的安全網；若未來某個變動點在 record 與 save 之間有 await，成員路線的 `activate()` 可能先把 `openTransaction` 清掉，延遲 commit 變成空操作，事件停在 `p`、下次啟動被 `dropPending` 丟掉而星星已存檔（F2）。另外每輪都寫一次 `MemberSyncState` 到 UserDefaults 也是多餘的。
- 方向：比照 `activateCreatorRecorder`：session 相同、且 `MemberSyncState` 已是 activated／member／同 generation 時不重做。

---

## 建議（不影響 PASS）

- **B2-S-1** `MemberActivationCoordinator.prepare()`（MemberActivationFlow.swift:609）自動啟用（免 PIN、不顯示畫面）的守門只對 `.generationChanged` 檢查 `pendingStarEventCount > 0`；`.secondDevice`／`.firstTime` 有會被捨棄的事件時也應顯示「N 筆不會補送」。實務上因星星差異多半非空而走不到（事件的效果在本機值裡會形成 starDiff），但守門不對稱。
- **B2-S-2** `MemberDeparture.readiness()`（MemberDeparture.swift:132-143）把「已在記錄上、建立者還沒套用」的事件也算成「沒有傳回」。在 `.detaching` 且仍有兄弟裝置的情況，這些事件會留在記錄上照常落地（`TimeTravelDepartureScenarioTests.testP2_1_siblingDepartsBeforeTheCreatorMerges_itsSentEventsStillLand` 證實），確認框的數字偏高、會讓家長多擔心一次。可扣掉「記錄上已有」的 id（只在 `departure` 判 `.detach` 時）。
- **B2-S-3** 空報告自動啟用每次都寫一份完整明文備份（`performActivation` ①，MemberActivationFlow.swift:728）：④ 失敗重試、換世代、重裝後重判都會再寫一份，只在離開／清除時刪。建議報告為空時跳過備份，或限制同代碼保留份數。
- **B2-S-4** 兩層 PIN：小孩端入口 `ChildActivationEntry`（MemberActivationView.swift:845-862）先過一次 PIN 才開檢視，檢視畫面到 `.locked` 又要一次（:109-118）。UX，不是安全問題。
- **B2-S-5** 成員路線 ⑦ 衝突重試回 nil（`memberRouteActivationForConflictRetry` 判這台不在新一代或代號被摘，MemberActivationFlow.swift:236-240）時，`uploaded = saved ?? existing`（CloudKitSyncService.swift:1573-1592）用的是衝突**之前**那一版：`markUploaded`、狀態卡與「撤掉清理佇列同名項目」都以過期的記錄計算。只影響一輪，下一輪照記錄重判 §6；但「撤掉佇列項目」在「這一輪其實沒寫」的情況下仍會執行，和 P2-1 D5 的語意（寫上去了、或 noChange 而記錄就是自己的）有一點出入。
- **B2-S-6** `StarEventRecorder.activate(clearingOutbox:)`（StarEventRecorder.swift:447-453）產品碼沒有呼叫點（grep 只剩 CloudKitSyncService.swift:2311 的註解「永遠 false」），`StarEventRecorderTests.testActivateClearingOutboxEmptiesIt`（:253-258）測的是死路徑，而且它的 doc comment 還寫著「成員啟用與換世代要清空 outbox」——與 1.17.1 第二輪 C 之後的規格相反，容易誤導。建議移除參數或改成 `@available(*, deprecated)`。
- **B2-S-7** `locateMine`（MemberRecordStore.swift:1091-1097）撞名（F10）時用 `queryMemberRecords(limit: 20)` 找自己那一筆；若同家庭的成員記錄超過 20 筆且自己不在前 20，會以亂數後綴**新建第二筆** → 同一個 Apple ID 兩筆記錄、§6 重走、事件分兩處。F10 本身低機率，但「查到 20 筆」正是規格說代碼可能外流的情境。可在查詢結果滿 20 時回 `.undecided` 而不是 `.absent`。
- **B2-S-8** 測試中 12 處「讀不到原始碼就 `XCTSkip`」（例如 StarEventRecorderTests.swift:832、MemberRouteTests.swift:2391、MemberDepartureTests.swift:766）：這些是用原始碼比對釘住行為的關鍵測試（record 必在改值之前、成員路線沒有 `return true`…），CI 路徑一變會整批靜默跳過、看起來全綠。建議改成 `XCTFail` 或在 CI 檢查 skip 數為 0。

---

## 逐項檢查

### 1. 星星事件帳本的冪等

- **期望**：同一事件不會被寫上記錄兩次、也不會永遠寫不上；epoch／世代保護在每個寫入路徑都檢查；事件 id 不會碰撞。
- **實際**：
  - id：一般事件 `UUIDv5(frozen namespace, src)`（StarEventLedger.swift:587-606），同 src 跨裝置同 id；`bonusset`／`adj:`／`import:` 用隨機 UUID，不會和一般事件撞（不同 src 前綴）。保留事件與備份還原事件用可重現的 UUIDv5 token（MemberActivationFlow.swift:342-355；PreActivationStarRestore.swift:105-113），重跑不重複。
  - 套用端三道（A、批內重複、已決定）在 `apply` 最前面（StarEventLedger.swift:734-740），配對兩趟照 §4.9；`admit` 的 ep 檢查只對 `followingPair` 放行，其餘五道照走（:693-721）。
  - 成員端移除只在 A／已決定（CloudKitSyncService.swift:2225-2238）或 upAt 規則（90 天、記錄上沒有、A／已決定沒有、記錄 state 是 active/idle，:2246-2257）；舊版 `expired` 先搬回 committed 並補 upAt（:2262-2267）。
  - outbox：兩層檔合併去重、committed 優先、upAt 取最早（StarEventOutbox.swift:112-137）；fsync 三段落地（:481-509）；上限 50,000 拒新不丟舊（:253-256）；解不開改名留證不清空（:212-223）。
  - epoch：`record()` 用 session.epoch（每輪由 performMemberSync 以記錄上的 extEpoch 重設）；§6 啟用事件依 ep 分流（MemberActivationFlow.swift:267-286）；成員顯示值把 ep≠epoch 的事件放進 needsConfirmation、不計入（StarEventLedger.swift:696-698）。
  - 被殺：record 後 save 前被殺 → `prime()` 丟 pending（StarEventRecorder.swift:436-439）；save 後 commit 前被殺 → 延遲 commit 已排、但 App 若在這一刻被殺事件停在 `p` 而星星已存檔 → 這是設計 §3.4 已接受的毫秒級空窗（兩階段提交的固有限制），不另列。
- **結論**：通過。附 B2-Q-1（冷啟動排除集合缺失）、B2-Q-2（同 id 覆寫降級）、B2-Q-4（無守門 activate）。

### 2. 成員啟用狀態機

- **期望**：中途離線、被殺、重裝、iCloud 切換不會卡住或跳過必要步驟；§6 不會誤捨棄合法修改。
- **實際**（`MemberActivationCoordinator.Phase`）：
  ```
  idle ─prepare→ scanning ─loadContext/scan→ ┬ report 空 ──────────────→ activating ─┬→ activated
                                             └ report 非空 → locked ─PIN→ review ──┤  └→ failed（再試一次／稍後再說）
                                                                      └ decline → declined（維持 1.16）
  activate（按開始）先 recheckFamilyRecord：版本變 → 重掃；捨棄項目變 → 回 review；已啟用 → activated
  ```
  - 「要不要檢視」只有一個判定 `MemberActivationPlanner.mode`，同步側（CloudKitSyncService.swift:1448-1451）與畫面側（MemberActivationFlow.swift:1066-1069）共用，不會出現「同步說要、畫面說不用」的死結。
  - 離線：`loadContext` 讀不到家庭記錄或 `locateMine` 回 `.undecided` → `notReady` → `.failed` 可重試（:1013-1064）；**絕不**以亂數後綴新建。
  - ④ 寫記錄失敗：本機已對齊、記錄器以目前世代啟用、`keepsRecordingWhileAwaitingRecord` 讓同步側不停用（CloudKitSyncService.swift:1455-1458）；下一次掃描淨差額為 0 → 自動補寫。
  - ⑤ 之前被殺：outbox 不整檔清（第二輪 C），`dropped` 只扣規則捨棄的（MemberActivationFlow.swift:852-857）。
  - 重裝：`deviceIdentifier` 重裝不變（MemberRecordStore.swift:1320-1321 註解），記錄上 activation 仍含本台代號 → mode nil → 直接繼續；`MemberSyncState` 消失只影響 `prime()`（第一輪同步就補回）。
  - iCloud 帳號切換：me 變 → `locateMine` 找不到或身分不符 → `.absent` → `.firstTime` 重走；舊記錄成孤兒（§3.5 已列）。
  - §6 誤捨棄：清單只收 localOnly ＋ localOnlyChildren（:731、MemberActivationPlanner.discardList），profile 永久、其他帶版本（MemberRecordStore.swift:146-149、187-192）；第二台先以記錄上的清單過濾（MemberActivationFlow.swift:638）。排程器 pending 實例、衍生資料的排除在 `LegacyChangeScanner`（另一位審查者的區塊，未深入）。
  - 換世代時兄弟裝置拿到的是 `.secondDevice`（第一台已把 generation 寫新），`activation()` 走 `existing.reviewed(adding:)` 保留第一台代號——行為正確，只是模式名稱與 §6.5 的敘述不同（文案差異，未列）。
- **結論**：通過。附 B2-S-1、B2-S-3、B2-S-4。

### 3. 成員離開與清除

- **期望**：有兄弟代號時只摘自己（條件寫入）；離線走 `detach` 佇列；重新加入同家庭撤銷；不刪兄弟資料、離開後不再送事件。
- **實際**：
  - `departure()`（MemberRecordStore.swift:1022-1036）：無 activation／解不開／空／只剩自己 → `retireWhole`；其餘 `detach`，只清 dataJSON／contentHash、不碰 state／events／discardedJSON／label。
  - `detach()`（:1217-1267）條件寫入 base＝剛讀到的那一版；serverRecordChanged 重讀重算最多 2 次；unknownItem 視為收乾淨；其他錯誤入佇列 `mode = detach`。
  - 佇列 `drainCleanupQueue`（:1322-1350）：detach 項目若記錄名屬於目前代碼則跳過；成員路線 ⑦ 寫入成功或 noChange 而記錄是自己的 → `PendingMemberRecordCleanup.remove`（CloudKitSyncService.swift:1576）——涵蓋所有 mode。
  - 離開後不再送：`retire()` → `clearLocalSyncState` → `deactivate`＋`outbox.clear`（MemberDeparture.swift:159-168、190-227）；被移出時 `performMemberSync` 先 deactivate 再 retire（CloudKitSyncService.swift:1387-1397）。
  - 兄弟資料：`.detaching` 不刪記錄；`.removed`／`.leaving` 整筆刪除屬「整個 Apple ID 的事」（規格 §3.5／§3.6）。
  - 離開前盤點：`prepare` 先 `syncAndWait` 再 `readiness`，離線時不減任何一筆（:123-143）；SettingsView.swift:1385-1405 要家長確認後才 `retire()`。
- **結論**：通過。附 B2-Q-3（刪除前不重讀的競態）、B2-S-2（確認數字偏高）。

### 4. 上限與降級

- **期望**：接近 1 MB／32 KB 保留／outbox 上限時不靜默丟事件、不讓內容永遠補不上；顯示的待送筆數與 outbox 一致。
- **實際**：
  - 上傳視窗（MemberRecordStore.swift:866-955）：記錄上已有的一律帶上；新的依 at 由舊到新、配對同進；事件 ≤ 512 KB，`effectiveCap = max(512 KB, 已有 ＋ 32 KB)`；整筆 ≤ 900 KB；內容放不下時 `deferContent`（記錄縮小後再送）並保證至少送得出一組新事件（:938-940）；保留預算那一段再留 4 KB 不把內容擠成延後（:947-949）。
  - idle 判定看完整事件、`unchanged` 比視窗後的 id 集合（:814-826、984-992）；30 天強制重寫沿用記錄上的欄位（:849-856）。
  - outbox 上限：`appendPending` 以「熱檔筆數＋封存筆數」判（:253-256），拒新不丟舊；§6 啟用也套視窗（MemberActivationFlow.swift:814-815）。
  - 顯示一致：`MemberUploadState.afterMemberWrite`（MemberRecordStore.swift:282-286）以完整集合（recorded ∪ outbox − A − decided）減去記錄上的 id 算 backlog，資料來源與寫入用的同一份 `events`；`noteCreatorQuiet` 的 M（CloudKitSyncService.swift:2571-2592）排除 hidden／profileIds，與 ⑥a 同一個純函式。
  - 殘留（規格已列、程式一致）：舊版兄弟把記錄塞到接近 900 KB 時新事件送不出（F13）。
- **結論**：通過。

### 5. UI 與服務一致性

- **期望**：每個改資料的動作都過家長 PIN；畫面狀態與服務狀態一致；ModelContext 只在主執行緒。
- **實際**：
  - `SyncConfirmationCardsView`：四種決定（legacy 三鈕、unexplainedAdd／Adopt、oldGeneration 套用／略過）全部先進 `pendingAction` → `ParentPINGateSheet` → `perform(_:proof:)`（:96-105、:423-445）；資訊卡（重建已讀、夾到 0）免 PIN，符合設計。
  - `StarCorrectionViews`：PIN → sheet → `adjustStars` → save → commit → sync，`isApplying` 防連點（:210-237）。
  - `TwoWaySyncSettingsViews`：還原備份星星過 PIN（:520-533），確認框附「家庭資料目前 N 顆」；暱稱免 PIN（:38 有理由：不是家庭資料）。
  - `FamilyMembersView`：允許／不允許／移除／重新允許都過 PIN（:118-127、:406-409）；移除先有文案確認頁再 PIN。
  - `MemberActivationView`：`.locked` → PIN → `unlock()`；報告空時免 PIN 直接啟用（設計明寫）。
  - 狀態一致：`memberNeedsActivationReview` 由同步側設、畫面以同一個 `mode()` 重判；`memberUploadState` 獨立於 syncError／回傳值（F12）；UserDefaults 來源的卡片以 `@State` 在 `lastSyncTime`／`lastDownloadSyncTime` 變動時 reload（SyncConfirmationCardsView.swift:93-95）。
  - 執行緒：五個 View 與 `MemberActivationCoordinator` 都是 @MainActor，ModelContext 來自 `@Environment`；`MemberMergeGate.prepare` 是 nonisolated 背景解碼但不碰 context（MemberMergeGate.swift:536-549）。
- **結論**：通過。附 B2-S-4、B2-S-5。

---

## 測試品質

- 量與斷言：對應測試檔共 18 個、約 500 支測試，斷言具體（事件 id 集合、記錄欄位、phase、outbox 內容），沒有找到恆真斷言（grep `XCTAssertTrue(true` 等為 0）。性質測試（`StarSimulatorTests`）與時光機情境（`TimeTravel*ScenarioTests`）有涵蓋 X1／P2-1／P3-1／H4 等規格編號。
- 問題：
  1. 12 處原始碼比對測試在讀不到檔案時 `XCTSkip`（B2-S-8）——整批靜默跳過風險。
  2. `testActivateClearingOutboxEmptiesIt` 測死路徑且 doc comment 與現行規格相反（B2-S-6）。
  3. `testCommittedCopyWinsOverAPendingRewriteOfTheSameId` 只蓋封存檔那一份（B2-Q-2）。
- 最該補但目前缺的 3 個情境：
  1. **冷啟動排除集合**：`prime()` 後對「只在這台的小孩」`record()` → 跑一輪成員路線 → 斷言記錄上與 outbox 都沒有那筆事件（對應 B2-Q-1）。
  2. **熱檔同 id 降級**：committed（未 consolidate）→ 同 id `appendPending` → `discard`／`dropPending` → 斷言原 committed 仍在（對應 B2-Q-2）。
  3. **成員路線 ⑦ 衝突重試回 nil**：fresher 的 activation 已換代或無本台代號 → 斷言這一輪不寫、不撤佇列項目、`memberUploadState` 不以舊版記錄宣稱「已是最新」（對應 B2-S-5）；或 `retireWhole` 告別寫入 serverRecordChanged 後是否仍刪除（對應 B2-Q-3）。

---

## 讀過的檔案與行數範圍

- `SYNC_1.17_SPEC.md`：§2.2–§2.7（205-323）、§3（323-503）、§4 全（503-766）、§6 全（888-1018）、§9 全（1150-1194）
- `KidHabitTracker/Services/FamilyCloud/StarEventLedger.swift`：1-1101（全）
- `KidHabitTracker/Services/FamilyCloud/StarEventOutbox.swift`：1-523（全）
- `KidHabitTracker/Services/FamilyCloud/StarEventRecorder.swift`：1-590（全）
- `KidHabitTracker/Services/FamilyCloud/PreActivationStarRestore.swift`：1-222（全）
- `KidHabitTracker/Services/FamilyCloud/MemberOutboxNotices.swift`：1-185（全）
- `KidHabitTracker/Services/FamilyCloud/MemberRecordStore.swift`：1-1654（全）
- `KidHabitTracker/Services/FamilyCloud/MemberDeparture.swift`：1-262（全）
- `KidHabitTracker/Services/FamilyCloud/MemberActivationFlow.swift`：1-1118（全）
- `KidHabitTracker/Services/FamilyCloud/MemberMergeGate.swift`：1-651（全，只看介面兩端）
- `KidHabitTracker/Services/FamilyCloud/ConfirmationCards.swift`：1-341（全）
- `KidHabitTracker/Services/CloudKitSyncService.swift`：700-790、1330-1660、2200-2340、2340-2520、2547-2607（成員路線與 outbox 清理相關）
- `KidHabitTracker/Services/PointsService.swift`：40-135
- `KidHabitTracker/Views/Parent/MemberActivationView.swift`：1-220、780-907
- `KidHabitTracker/Views/Parent/SyncConfirmationCardsView.swift`：1-468（全）
- `KidHabitTracker/Views/Parent/TwoWaySyncSettingsViews.swift`：1-712（全）
- `KidHabitTracker/Views/Parent/FamilyMembersView.swift`：1-447（全）
- `KidHabitTracker/Views/Parent/StarCorrectionViews.swift`：1-238（全）
- `KidHabitTracker/Views/Parent/ApprovalQueueView.swift`：150-210；`RewardManagementView.swift`、`AgreementSheetView.swift`、`SettingsView.swift`（1380-1425、record/commit 呼叫點 grep）、`Views/Child/RewardShopView.swift`：只看 record／save／commit／await 的相對位置
- 測試：`KidHabitTrackerTests/FamilyCloud/` 目錄清單；`StarEventOutboxTierTests.swift` 70-100；`MemberActivationTests.swift` 186-265；`MemberActivationKeepStarsTests.swift` 434-462；`StarEventRecorderTests.swift` 216-260；`TimeTravelHarness.swift` 365-400；其餘 18 個對應測試檔只列測試名稱與 grep 斷言樣式
