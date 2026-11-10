FAIL

# 區塊 A：同步快照引擎、CloudKit 服務層、資料模型 —— 靜態審查報告

審查對象：`/Users/austinweng/Library/Caches/claude-kht/review-1175/`（1.17.5 (15) 唯讀 worktree），審查者未參與實作，只讀程式碼與測試，未跑 build／模擬器。
結論：兩個阻擋級發現都在 `SnapshotMergeService.standardMerge` 的純函式路徑上，可以逐行追出、也可以用兩個 `FamilySnapshotData` 直接重現；其餘為疑點與建議。

---

## 阻擋級

### A-P1-1　小孩按「名字」配對會繞過 profile 墓碑：刪掉再新增同名小孩，舊小孩的指派／成長紀錄／星星會嫁接到新小孩上，兩段式刪除卡永遠不出現

- 位置：
  - `KidHabitTracker/Services/SnapshotMergeService.swift:355-382`（小孩配對 `fallbackKeyOf: { $0.name }`，`.both` 分支只對 `canonicalId` 呼叫 `profileVerdict`，本機那一列自己的 id 從未對墓碑檢查）
  - `KidHabitTracker/Services/SnapshotMergeService.swift:1279-1337`（`pairEntities` 第 3 關「fallback key」對**兩邊都有 id** 的列照樣配對）
  - `KidHabitTracker/Services/SnapshotMergeService.swift:1737-1753`（`apply` 認領小孩：id 找不到就按名字認領，然後把本機列的 `id` 改寫成快照的 id）
  - `KidHabitTracker/Services/PendingChildDeletion.swift:99-100`（刪小孩只寫 `.profile` 墓碑，不替他的指派／成長紀錄寫墓碑）
- 一句話問題：第 3 關的名字 fallback 原本是給沒有 id 的 v2 快照用的，但實作對 v3 以後兩邊都有 id 的列也套用；一旦舊小孩 X（本機活著）和新小孩 Y（遠端）同名，X 就被配進 `.both`，墓碑 X 整個不被檢查，X 的資料改掛到 Y 底下並被上傳。
- 具體觸發情境（兩台裝置）：
  1. 裝置 B（另一位家長或小孩的 iPad）在晚上關機／離線，本機有小孩「小明」(id X)，帶著指派、成長紀錄、星星（`starsUpdatedAt = tB`）。
  2. 裝置 A 在設定頁刪除「小明」(X)（`PendingChildDeletionDecision.confirmDelete` → 墓碑 X），**接著在 B 還沒同步前**用「新增小孩」再建一個「小明」(id Y)，A 上傳快照 `{children: [Y], tombstones: [X]}`。
  3. B 上線同步：local＝`{X}`，remote＝`{Y, tomb X}`。第 1 關 id 配不到；第 3 關按名字「小明」把 (X, Y) 配成一對。`canonicalId = Y`，`childIdRemap[X] = Y`，`mergeChild` 把 X 的指派（localOnly）與成長紀錄原樣併入 Y、`hasLocalOnly = true`；星星群組：X 的 `starsUpdatedAt = tB` 對上 Y 的 `nil ?? Y.updatedAt`，誰新誰贏——B 若在 A 新增 Y 之後才給過星，X 的星星就整組進了 Y。`profileVerdict(id: Y)` 查不到墓碑 → 活。墓碑 X 留在 union 裡但再也沒有對應的列。
  4. B 的 `apply`：按 id Y 找不到、按名字認領 X 那一列、把 `X.id` 改成 Y——B 上「被刪除」的小孩原列連日記一起變成新小孩 Y，`PendingChildDeletions` 不會被寫入，家長總覽那張「另一台裝置刪除了『小明』」卡永遠不出現。
  5. B 上傳 merged → A 合併：新小孩 Y 身上多出 X 的指派（remoteOnly）、成長紀錄，星星也可能被 X 的值蓋掉。A 家長「刪掉重來」的意圖被完全抵銷。
- 影響：已刪除實體以「嫁接」形式復活（指派／成長紀錄／可能含星星）；B 端的兩段式刪除守門（WP2 A3／A5）被繞過；若 Y 的 fallback 時鐘較新，B 上 X 的星星會被 Y 的 0 蓋掉並擴散。
- 既有測試為什麼沒抓到：`MergeSemanticsTests.testASameNameRecreatedChildDoesNotClaimTheParkedRow`（:487）先讓 B 單獨收到墓碑把 X park 起來、下一輪才收到 Y；本案是墓碑與同名新列**同一輪**到達、X 還活在本機快照裡，沒有任何測試覆蓋。
- 建議修法方向：小孩的第 3 關名字配對只在「至少一邊沒有 id」時啟用（v2 相容的原意）；或比照 1.17.5 P1 對範本／獎勵的做法，配對前先用各列**自己的** id 與活動時鐘查 `killingTombstone`，被判死的列不得進入名字配對。`apply` 的小孩名字認領同樣加上「snap 或本機列至少一方無 id」的條件。

### A-P1-2　星星群組時鐘的 nil fallback 讓「沒給過星的那一台」靠改頭像贏走星星：另一台剛給的星星在兩台上都歸零

- 位置：
  - `KidHabitTracker/Services/SnapshotMergeService.swift:962-964`（`lStarsClock = l.starsUpdatedAt ?? l.updatedAt ?? distantPast`，`starsWinner = rStarsClock > lStarsClock ? r : l`）
  - `KidHabitTracker/Services/SnapshotMergeService.swift:1766`（`apply` 把 `starsUpdatedAt` 原樣寫回，nil 維持 nil）
  - `KidHabitTracker/Models/UserProfile.swift:36`（新建小孩 `starsUpdatedAt = nil`）
- 一句話問題：一側有明確的 `starsUpdatedAt`、另一側是 nil 時，nil 那側退回用 **profile 的 updatedAt** 比大小；而 profile `updatedAt` 會被改頭像／生日／名字推新，所以「從沒碰過星星」的那一側只要後來改過 profile 就會帶著 0 顆星贏走整個星星群組。
- 具體觸發情境（兩台裝置，1.16 路線／雙向開關關閉的家庭）：
  1. A 新增小孩「小寶」（0 顆星、`starsUpdatedAt = nil`），同步；B 收到同一列（`starsUpdatedAt` 仍是 nil）。
  2. 10:00 B 審核任務給小寶 3 顆星（`PointsService` 寫 `starsUpdatedAt = 10:00`、`currentStars = 3`），上傳。
  3. A 這段時間在背景沒同步；10:05 A 的家長進小寶的資料改了頭像或生日（`child.updatedAt = 10:05`，`starsUpdatedAt` 仍 nil，星星仍 0）。
  4. 10:10 A 同步：`lStarsClock = nil ?? 10:05`，`rStarsClock = 10:00` → 本機贏 → merged `currentStars = 0、totalStarsEarned = 0、starsUpdatedAt = nil`，上傳。
  5. B 下一輪：`lStarsClock = 10:00`，`rStarsClock = nil ?? 10:05` → 遠端贏 → B 的小寶也變 0。3 顆星在兩台上同時消失，而且沒有任何提示。
- 影響：星星遺失（使用者可見）。影響範圍是**雙向開關未生效的家庭**（`AppConfigSwitch.effectiveOn` 在記錄沒有 `extSyncState.on` 時一律走 `.legacy`，§7.1 出貨時 `memberSyncEnabled = 0`），以及任何 `starsUpdatedAt` 仍為 nil 的小孩列（新建的小孩、從 1.7 升級後尚未在該裝置上發生過星星異動的小孩）。雙向路線的成員端有 `recalculateLocalStars`、建立者端有 ledger 基準覆蓋，這條 LWW 不是最終值，所以該路線下不會由此遺失。
- 既有測試為什麼沒抓到：`SnapshotMergeTests.testChildStarsGroupArbitratesOnStarsClockWithUpdatedAtFallback` 6c 只測「遠端有明確時鐘且**較新**、本機 nil 且 profile 較舊」；反向（本機 nil 但 profile 較新、遠端明確時鐘較舊）沒有測。
- 建議修法方向：一側 `starsUpdatedAt` 非 nil、另一側 nil 時，非 nil 那側直接贏（nil 只有在**兩側都 nil** 時才退回 profile `updatedAt`）；或在 `apply` 與新建小孩時把 `starsUpdatedAt` 初始化成 `createdAt`，讓 nil 不再出現在合併輸入。兩種做法都要同步調整 `ChildSnapCollapse.starsClock`（:20、:62）以免同 id 收斂與合併取不同列。

---

## 疑點（附信心）

### A-Q-1（信心：中）　等級與指派沒有套 1.17.5 P1 的「墓碑只殺自己的 id」守門；同一整秒內刪除再建立會把本機新列殺掉，勝者內容也可能取自已死的遠端列
- `SnapshotMergeService.swift:209-226`（等級）、`:977-998`（指派）：仍用 `canonicalId = r.id ?? l.id` 配上 `winner.updatedAt` 判墓碑。遠端 r.id 已有墓碑、本機 l.id 不同且活著（按 order／templateId 配到）時，若 `winner.updatedAt` 與墓碑落在同一整秒（`wholeSeconds` 的 `>=` 讓墓碑贏平手），`deleteLevelIds`／`deactivateAssignmentIds` 會收進**本機活著的 l.id**。
- 另外範本／獎勵（`:259`、`:310`）的 `winner` 在 `remoteKilled` 判定之前就選定：遠端那列已被判死但 `updatedAt` 較新時，merged 會用**已刪除列的欄位**覆蓋本機活列（id 保留本機）。
- 怎麼驗證：把 `testTombstoneDoesNotKillLiveRowPairedByTitle` 改寫成等級（`order` 配對）與指派（`templateId` 配對）版本，並把本機新列的 `updatedAt` 設在墓碑同一整秒內，看 `deleteLevelIds`／`deactivateAssignmentIds` 是否為空；再加一個「遠端死列 updatedAt 較新」的範本案例檢查 merged 標題。人為操作要在同一秒內刪除再建立，機率低，所以列疑點。

### A-Q-2（信心：中）　同 Apple ID 加入等待頁：公開快照比私有庫鏡射「新」時會永遠等不到
- `SameAppleIDJoin.swift:145`：`guard remoteChildIds.isSubset(of: localChildIds) else { return .waiting }`，要求查到的快照裡**每一個**小孩 id 都已在 store。建立者若已在本機刪掉小孩（硬刪，鏡射過來沒有他）但還沒成功上傳新快照（離線、上傳被拒），公開記錄仍列著那個小孩，鏡射永遠補不齊，等待頁只剩「在這台另外建立一份？」這個出口（`SameAppleIDJoinWaitingView.swift:82`）。
- 怎麼驗證：以 `resolveIfArrived(families:)` 餵「store 有 2 個小孩、pending.childIds 有 3 個」看是否永遠 `.waiting`；再對照建立者刪小孩後未上傳的時序。可考慮「交集非空且已等超過 N 分鐘就接上」的退路。

### A-Q-3（信心：中）　LWW 平手永遠「本機勝」，兩台裝置各自上傳時內容會來回翻轉、不收斂
- `SnapshotMergeService.swift:210、259、310、951、978` 都是 `r > l ? r : l`，平手留本機。快照只到整秒，兩台在同一秒各改同一筆（或 v3 時代兩列都是 nil updatedAt 但內容不同）時，A 合併留 A 的、B 合併留 B 的，每次上傳都覆蓋對方，沒有決勝鍵。不會遺失資料但會一直翻。
- 怎麼驗證：兩個快照同 id、同 `updatedAt`、不同標題，分別以 (local, remote) 與 (remote, local) 呼叫 `merge`，兩次結果不同即證實；修法可比照 `arbitrateTravelShare` 第 4 條加內容字典序決勝。

### A-Q-4（信心：低）　裝置識別碼存 Keychain，重裝 App 與「只清除這台」都不會清掉
- `CloudKitSyncService.swift:449-462`：`localDeviceIdentifier` 以 `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` 存 Keychain；iOS 的 generic password 會跨「刪 App 重裝」保留。`DeviceLocalWipe.arm()`／`performIfPending` 只清 UserDefaults 與 store 檔，不碰 Keychain。重裝或清除後同一台再用代碼加回來，`MemberActivation.reviewedByDevice` 仍含這台代號，§6 檢視（`performMemberSync` :1448-1451）會被跳過。事件本身留在成員記錄上並由 `mergeEvents` 聯集回來，看起來不會丟星星，但「這台在單向期間的舊修改」檢視就少了一次。要驗證得在實機重裝後觀察 `memberNeedsActivationReview`。

### A-Q-5（信心：低）　未知的 `TaskStatus`／`PenaltyStatus` 字串被當成最低等級
- `SnapshotMergeService.swift:1232-1233`、`:508-510`：解不開的 status 退成 `.pending`／`.active`。版本探測只看 `version` 整數，將來若在不升 version 的小版本新增狀態值，舊裝置會把新狀態判成最低 rank 而被自己的舊狀態蓋回。目前沒有這種值，列入提醒。

---

## 建議（不影響 PASS／FAIL）

- A-S-1　`performSync`（`CloudKitSyncService.swift:875-903`）對 `zoneBusy`／`requestRateLimited`／`networkFailure` 沒有讀 `retryAfterSeconds`、也沒有排一次背景重試，只寫 `syncError` 等下一次使用者動作或回前景（60 秒節流）。合併已先套到本機所以不會丟資料，但「上傳失敗後一直顯示紅字」會持續到下次觸發。
- A-S-2　`isSyncing` 由 `performSync`（:621-623）與 `markRemoteAsDeleted`（:2742-2744）共用，兩者各自 `defer { isSyncing = false }`；刪除家庭時若有同步在跑，任何一方結束就把旗標清掉，畫面會短暫顯示「沒在同步」。改成計數或分開兩個旗標。
- A-S-3　範本／獎勵 `.both` 的 `winner` 應排除「自己的 id 已被判死」的那一側（見 A-Q-1 第二段），否則 merged 內容取自已刪除的列。
- A-S-4　`hasLocalOnlyContent` 在「本機 LWW 贏了共有實體」時不會為 true（`MergeResolution` 註解只承諾 local-only 實體與墓碑）。今天 1.16 路線每輪必傳、成員路線另有 `differsFromCanonical` 雜湊兜著，所以沒事；若將來改成「有差異才上傳」而只看這個旗標，本機的編輯就不會推出去。建議把這個限制寫進 `MergeResolution.hasLocalOnlyContent` 的文件或補 `localWonSharedEntity` 旗標。
- A-S-5　`apply` 小孩段的名字認領（`:1738-1740`）與 merge 的名字配對應該共用同一個「只在無 id 時啟用」的條件（A-P1-1 的修法），否則兩邊一致性會再度分家。
- A-S-6　`FamilyMembershipTests`／`SyncSafetyReviewTests`／`FamilyLifecycleTests` 有多個「掃原始碼」測試（例如 `testRepairRebuildsBeforeDeletingTheTombstone` 以子字串位置斷言呼叫順序）。它們鎖的是文字而不是行為，重構時易誤報、改寫法時又可能漏報；建議逐步改成注入 Fake gateway 驗呼叫順序。

---

## 逐項檢查

### 1. 合併引擎的仲裁正確性
- 期望：id → builtinKey → 標題三層配對不會讓墓碑誤殺活列、不會讓已刪實體復活；星星群組只由真正的星星異動決定；兩台裝置最終收斂。
- 實際：範本／獎勵的 1.17.5 P1 守門（`:264-268`、`:315-319`）正確處理了「遠端死列按標題配到本機活列」；`killingTombstone` 用的是**遠端列自己的時鐘**（`r.updatedAt`），測試 (i)–(iv) 確實覆蓋。但（a）小孩按名字配對完全沒有這層守門，且 `.both` 只查 `canonicalId` 的墓碑（A-P1-1）；（b）等級／指派沒有 P1 守門（A-Q-1）；（c）星星群組的 nil fallback 讓 profile 編輯贏走星星（A-P1-2）；（d）平手留本機造成不收斂（A-Q-3）。`instanceWinner` 的「submitted 對上同一次提交的裁決」邏輯與 `childActivityClock` 不看 `instance.updatedAt` 的設計都正確；`foldingChain` 的「先聯集再扣掉 merged 裡還在的」處理了多折復活。
- 結論：**FAIL**（A-P1-1、A-P1-2）。

### 2. 快照向後相容
- 期望：v2／v3／1.8–1.17.4 的快照缺欄位或多欄位時解碼與合併安全；重複 id 規則一致。
- 實際：`FamilySnapshotData` 所有 v4 以後欄位都是 Optional（`SnapshotSchema.swift:45-78`）；日期一律 `.iso8601` 編解碼（`Family.swift:272-288`），與 1.2 起的慣例一致；`SnapshotVersionProbe`（`CloudKitSyncService.swift:13-27`）只擋 version > 4。未知 enum 字串在 `apply` 一律有預設（`:1629-1630、1686、1875、1935、1953`），`Tombstone.kind` 以原始字串保留，未來新種類可穿透。重複小孩 id 的收斂規則 `ChildSnapCollapse` 在匯出（`SnapshotSchema.swift:449`）、standard 配對（`:356-357`）、canonicalWins（`:673`）、`ServerDecodedSnapshot`（`StarEventLedger.swift:391`）、`apply` 認領（`:1731-1737`）、`localStars`（`:2333`）都呼叫同一份——一致。範本／獎勵／等級的同 id 重複列沒有對應收斂，第二筆會以 localOnly／remoteOnly 進 merged 再被 `apply` 以同一列覆寫（低風險，未列疑點）。
- 結論：PASS（附 A-Q-5 提醒）。

### 3. CloudKit 錯誤處理與並發
- 期望：錯誤分類不會讓本機與雲端不一致；syncNow 不重入；ModelContext 只在主執行緒；寫成功／失敗的視窗不會重複或遺失。
- 實際：三條路線都是「先 fetch → 本機合併並存檔 → 條件寫入」，`serverRecordChanged` 以較新記錄重合併重傳、上限 `maxConflictRetries`；寫入成功後才動本機（`finishLegacyRewrites` :860-862、`CreatorPublishCommit.commit` :1960）。每個 `await` 之後都有 `mayStillMerge` 或代碼比對（:800、:830、:891、:1401、:1416、:1570、:1703、:1752、:1768、:1956）。`sync()` 以 `syncInFlight`＋`followUpRequested` 處理重入（:523-528、:534-562），`syncAndWait` 掛在同一個 Task 上，`repairForeignDeletion` 先等前一輪結束再開 `.creatorRestore`（:3022-3025）。`CloudKitSyncService`、`SnapshotMergeService.apply`、`localDiaryActivity` 都是 `@MainActor`，`MemberMergeGate.prepare` 的背景部分只碰 DTO。成員路線每個出口都 `return false`（F12）。沒有看到會造成資料不一致的視窗；缺的是暫時性錯誤的退避重試（A-S-1）與 `isSyncing` 共用（A-S-2）。
- 結論：PASS（兩個建議）。

### 4. 身分與本機狀態
- 期望：狀態機沒有永遠等待；重裝後殘留不會導致錯誤身分；PIN 不進快照或 log。
- 實際：PIN 自 S2.1.1 起不在 wire format，`Family.parentPIN` 只存 PBKDF2 雜湊，log 不印代碼與 Apple ID（`:985-986`、`:1034`）。`FamilyCreatorPin` 只釘一次、拒收 `__defaultOwner__`；刪除整個家庭以釘住建立者預檢、先寫標記再刪記錄、失敗回滾（`:2751-2810`）；`RemoteDeletionCheck.evaluate` 拿不到帳號時判 `notChecked` 避免誤存「已被刪除」頁。`ICloudImportGate` 有 45 秒逾時與手動出口；`DeviceLocalWipe` 失敗保留旗標下次重試（設計如此）。`PendingChildDeletions` 自動收掉已不在 store 的 id。疑點：同 Apple ID 等待頁的 `isSubset` 條件可能永遠 `.waiting`（A-Q-2）；Keychain 的裝置識別碼跨重裝保留（A-Q-4）。
- 結論：PASS（兩個疑點）。

### 5. 測試品質
- 期望：測試斷言關鍵行為，不是恆真、不是只測 happy path、不把被測邏輯 mock 掉。
- 實際：見下節。
- 結論：PASS（有缺口，列於下節）。

---

## 測試品質

- `SnapshotMergeTests`（914 行）：全部直接打純函式 `merge`，斷言 merged 內容與 delete／deactivate 集合，沒有恆真斷言；覆蓋 LWW、v3 解碼、墓碑殺／復活、instance rank、B1／B2 星星時鐘、兌換、builtinKey 三層配對、旅行共享仲裁、1.17.5 P1 四案例。缺口：星星時鐘 nil fallback 的**反向**案例；小孩名字配對對上墓碑。
- `MergeSemanticsTests`（1013 行）：用 in-memory `ModelContainer` 走 `mergeRemote`／`apply`，驗 parking、保留、確認刪除、chain fold、同秒停用；`testASameNameRecreatedChildDoesNotClaimTheParkedRow` 只覆蓋「已 park 之後」的同名新列；`testAllWP2CopyExistsInThreeLanguages`、`testWiring` 是文案／原始碼掃描。
- `CanonicalWinsTests`（921 行）：含隨機快照的性質測試（`testInstancePairingPropertyHoldsAcrossRandomSnapshots`）與 scanner／merge 一致性矩陣，品質好。
- `ChildSnapCollapseTests`（186 行）：規則逐條有測，含 apply 不覆寫已認領列。
- `FamilyMembershipTests`／`FamilyLifecycleTests`／`SyncSafetyReviewTests`：決策表（角色、刪除選項、標記驗證矩陣）有實際斷言；但約三分之一是「掃原始碼子字串」與「三語文案存在」測試（A-S-6），這類測試對行為錯誤不敏感。四處 `XCTSkip` 只在讀不到原始碼時觸發，不是恆真。
- 最該補的 3 個情境測試：
  1. **刪小孩後同一輪新增同名小孩**：local＝`{X 活著、含指派／成長／starsUpdatedAt}`，remote＝`{Y 同名、tomb X}`，斷言 `deleteProfileIds == [X]`、merged 只有 Y 且 Y 沒有 X 的指派／成長紀錄／星星（A-P1-1）。
  2. **星星時鐘單側 nil 的反向案例**：local `starsUpdatedAt nil、updatedAt t2、stars 0`，remote `starsUpdatedAt t1 (< t2)、stars 3`，斷言 merged `currentStars == 3`（A-P1-2；目前程式會失敗）。
  3. **等級／指派版的「墓碑只殺自己的 id」**：本機新等級 order 3（id L、updatedAt 與墓碑同一整秒）、遠端舊等級 order 3（id R、有墓碑 R），斷言 `deleteLevelIds` 為空且 merged 保留 L；指派以 `templateId` 配對做同樣檢查（A-Q-1）。

---

## 讀過的檔案與行數範圍

- `KidHabitTracker/Services/SnapshotMergeService.swift`：1-2046（全檔）
- `KidHabitTracker/Services/SnapshotSchema.swift`：1-616（全檔）
- `KidHabitTracker/Services/ChildSnapCollapse.swift`：1-131（全檔）
- `KidHabitTracker/Services/CloudKitSyncService.swift`：1-60、485-1130、1184-1600、1617-2000、2190-2740、2738-2973、2973-3130、3130-3328（其餘 60-485、2000-2190 只以 grep 掃過函式簽名）
- `KidHabitTracker/Services/FamilyMembership.swift`：1-1059（全檔）
- `KidHabitTracker/Services/SameAppleIDJoin.swift`：1-205（全檔）
- `KidHabitTracker/Services/ICloudImportGate.swift`：1-84（全檔）
- `KidHabitTracker/Services/PendingChildDeletion.swift`：1-250（全檔）
- `KidHabitTracker/Services/DeviceLocalWipe.swift`：1-187（全檔）
- `KidHabitTracker/Services/CloudKitSharingService.swift`：1-139（全檔）
- `KidHabitTracker/Services/ModelStoreLayout.swift`：1-137（全檔）
- `KidHabitTracker/Services/FamilyUploadStatus.swift`：1-71（全檔）
- `KidHabitTracker/Services/DataSeeder.swift`：1-120、280-360
- `KidHabitTracker/Services/PointsService.swift`：40-110（其餘以 grep 掃 `starsUpdatedAt`／`currentStars` 寫入點）
- `KidHabitTracker/Services/TaskSchedulerService.swift`：只 grep 函式與 `context.delete`／`updatedAt` 寫入點
- `KidHabitTracker/Services/FamilyCloud/AppConfigSwitch.swift`：140-170（只為確認 `effectiveOn` 預設，未深審）
- `KidHabitTracker/Models/Family.swift`：1-288（全檔）；`UserProfile.swift`：1-203（全檔）；`Family+Primary.swift`、`UserProfile+Live.swift`、`TaskTemplate+Live.swift`（全檔）；其餘 Models 只 grep `updatedAt` 預設
- `KidHabitTracker/App/KidHabitTrackerApp.swift`：1-931（全檔）
- `KidHabitTracker/Views/Parent/TaskManagementView.swift`：95-125、435-475；`Views/Launch/SameAppleIDJoinWaitingView.swift`：94-113（只看介面交互）
- `KidHabitTrackerTests/SnapshotMergeTests.swift`：1-130、129-200、200-340、845-914，其餘以 `func test` 清單核對
- `KidHabitTrackerTests/MergeSemanticsTests.swift`：1-120、275-520、620-660，其餘以 `func test` 清單核對
- `KidHabitTrackerTests/CanonicalWinsTests.swift`：480-560，其餘以 `func test` 清單核對
- `KidHabitTrackerTests/SyncSafetyReviewTests.swift`：380-400，其餘以 `func test` 清單核對
- `KidHabitTrackerTests/FamilyMembershipTests.swift`、`FamilyLifecycleTests.swift`、`ChildSnapCollapseTests.swift`：以 `func test` 清單與恆真斷言掃描核對
- `SYNC_1.17_SPEC.md`：目錄、§0.2、§7.1、§9（失敗模式表）
