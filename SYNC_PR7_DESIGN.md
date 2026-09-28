# 1.17 第 7 個 PR 設計：介面與文案（SYNC_PR7_DESIGN.md）

> 2026-09-23 撰寫（只讀不改的設計輪）。依據：SYNC_1.17_SPEC.md §12 第 7 列（含交接三項）、§3.4、§3.5、§4.7、§4.8、§5.3、§5.4、§6、§7.3、§8；SYNC_PR5_DESIGN.md、SYNC_PR6A_DESIGN.md、SYNC_PR6B_DESIGN.md。
> 程式碼行號以本 worktree HEAD（da3cbd3，分支 claude/1.17）為準。既有測試 1,214 支。
>
> **範圍**：只出畫面、文案與「把既有服務層狀態接到 UI」的薄接線；合併邏輯只動三處小點（§3 交接項與 §2.4 的自翻出處），每一處都附「開關關閉時一行不多」的論證。

---

## 0. 鐵則與守門總表

**鐵則 1：開關關閉時看不到任何新介面，行為與 1.16 逐行相同。**

每一個新入口的守門條件（全部是「已存在的服務層狀態」，開關關閉時它們永遠是初始值）：

| 新介面 | 守門條件 | 為什麼開關關閉時看不到 |
|---|---|---|
| 設定頁「家庭成員」區塊＋頁 | 新增的 `creatorRoster != nil`（見 §1.1；只在建立者路線 `noteCreatorRound` 設） | `performCreatorSync` 只在 `FamilySyncRoute == .creator` 跑，而 `decide` 第一行 `guard effectiveOn`（FamilySyncRoute.swift:44） |
| 等待允許／已送出／等待更新等成員狀態卡 | `memberUploadState != .idle`、`memberWaitingForCreatorUpgrade`、新增的 `memberRosterStatus`（§1.2） | 只有 `performMemberSync` 會設（CloudKitSyncService.swift:714 起），成員路線同樣被 `effectiveOn` 擋 |
| 已被移出頁 | `memberRemovedFromFamily`（CloudKitSyncService.swift:741） | 同上 |
| §6 啟用畫面正式接線 | `memberNeedsActivationReview`（:784） | 同上 |
| 四種確認卡 | `creatorLegacyOverwrite`／`UnexplainedStarStore`／新增的 `creatorPendingConfirmations`／`creatorDeletionLog` 的 starsClamped | 全部只由兩條新路線寫入 |
| 最近刪除（既有） | `hasRecentDeletionsEntry`（`<code>.deletions.json` 存在，只有建立者路線會建檔） | 既有守門不變，只打磨 |
| §7.3 隱藏選單 | `DebugSwitchOverride.isAvailable`（AppTransaction 環境＋允許名單，AppConfigSwitch.swift:364） | 環境閘門與名單和開關無關，但它只覆寫 `effectiveOn`，不產生其他新 UI；App Store 環境永遠看不到 |
| 總覽橫幅（既有） | `creatorNewDeletionBanner`／`creatorHeldDeletions`（PR6b 已出） | 既有守門不變，只打磨 |

**鐵則 2：每個會改資料的動作都要家長 PIN。** 全部走 `ParentPINGateSheet` → `ParentPINProof`（FamilyRoster.swift:396：private init，型別層面擋「忘了驗 PIN」）。本 PR 的 PIN 點清單在 §8 驗收表。

**鐵則 3：文案照實寫。** 成員修改的延遲寫「幾分鐘到幾小時」（§3.3），不寫「即時」；移除成員寫明「沒有收回讀取權」（§3.5）；§6 寫「不會補送、會從這台移除」。

**鐵則 4：新文案一律進 Localizable.xcstrings（sourceLanguage zh-Hant），zh-Hant／en／ja 三語齊全。** 慣例：以繁中原文當 key（既有 1,139 個 key 中 1,131 個如此）；只有和既有 key 語意衝突時用 dot-key（先例：`recentDeletions.kind.*` 8 個）。**PR5 出的畫面有約 51 條字串還沒進 catalog（§6 表 A），en／ja 使用者現在看到繁中 fallback，本 PR 一併補上。**

**風格**：新畫面照 DESIGN_1.17_STYLES.md 的分支順序（VisualStyle.swift:16-19）：`\.parentUIStyle == .classic` → 原生樣式；否則依 `\.visualStyle`（candy／storybook）取 `\.styleTokens` 畫。全部新畫面都在家長端，三個分支都要能跑；`RecentDeletionsView` 的既有寫法（`parentFont`／`parentInk`／`doodleCardStyle`）就是範本。`MemberActivationView` 目前用固定 `Color.appBackground`＋`.font(.title2)` 混排，本 PR 順手改成同一套（§1.3）。

---

## 1. 畫面清單與狀態（任務 1）

### 1.1 設定頁「家庭成員」區塊與 FamilyMembersView

**服務層前置（本 PR 新增，兩個屬性＋一個佇列）：**

1. `CloudKitSyncService.creatorRoster: FamilyRosterPayload?` — 目前 UI 拿不到名單（`noteCreatorRound`（:1152）只存數字診斷）。在 `noteCreatorRound` 加一行：`creatorRoster = outcome.extras.roster`（最近一次成功寫出去的 `extRosterJSON`）；`resetFamilyStatus`（:1761 附近）清 nil。
2. `CloudKitSyncService.memberRosterStatus: String?`（§1.2 用，成員路線 ④ 設）。
3. **家長決定佇列** `pendingRosterDecisions: [CreatorRosterChanges.Decision]`（記憶體，@Observable）：UI 按下允許／不允許／移除／重新允許時 `enqueueRosterDecision(_:memberId:proof:)` 進佇列並立刻 `sync(...)`；`performCreatorSync` 組 `CreatorRosterChanges` 時消化（`changes.decisions = pendingRosterDecisions`），**寫入成功**（步驟 ⑦）才移除已消化的項目，失敗保留、列上顯示「還沒送出」。不持久化：App 被殺就重按一次（PIN 憑證本來就不能持久化）。

**入口列**：`parentSection`（SettingsView.swift:910-926）在 `syncStatusCard` 與 `parentRows` 之間插入：

```
 家庭成員                      2 位・1 位等待允許  >
```

- 顯示條件：`syncService.creatorRoster != nil`（見 §0 守門表）。名單空也顯示（成員數 0），因為「家庭代碼可能外流」的提示要有地方放。
- 右側副標：`active` 數＋`pending` 數（pending>0 時加「・N 位等待允許」並用 `theme.orange` 提示點）。
- 點入 push `FamilyMembersView`。`onAppear`：`syncService.requestMemberDiscovery(.memberScreen)` ＋ `sync(...)`（交接項 (1)，§3.1）。

**FamilyMembersView 的區段（由上而下）：**

1. **說明頭**：「用家庭代碼加入、且已更新到 1.17 的家長裝置會出現在這裡。允許之後，那台的修改會在這支手機合併後發布給全家。合併通常在幾分鐘到幾小時內完成，取決於兩邊何時打開 App。」（鐵則 3：照 §3.3 寫延遲。）
2. **外流提示卡**（條件 `MemberDiscoveryThrottle.codeMayHaveLeaked(code:)`，FamilyRoster.swift:505；§3.4）：「有很多不明的加入要求，家庭代碼可能已經外流。你可以不允許陌生的要求；換代碼的功能會在之後的版本提供。」7 天內顯示（`overflowNoticeDays`）。
3. **pending 核准卡**（每位一張，§3.4）：
   - 內容：「『媽媽的 iPhone』想同步修改」＋「首次出現：9/20 08:12」（`firstSeenAt`）。label 空時顯示「未命名的裝置」。
   - 補一行風險說明：「允許之後，這位成員就能修改與刪除全家的資料（家庭本身除外）。」（Austin 決定 2 的照實陳述。）
   - ［允許］［不允許］→ `ParentPINGateSheet` → `enqueueRosterDecision(.allow/.deny, …)`。核准短碼 Austin 已決定不做（§3.4），卡上不出現任何數字。
4. **active 列**：label、「上次合併：…」（`lastMergedAt`，nil 顯示「還沒合併過」）、狀態徽章：
   - `missingSince != nil` →「記錄已不在」徽章＋說明「這位成員可能已離開、換了 Apple ID 或刪除了 App」；
   - `staleMembers`（FamilyRoster.swift:96：missing 或 30 天沒看到）→「久未同步」徽章（§3.5）。
   - 滑動或詳情按鈕［移除］→ 確認頁（見下）→ PIN → `.remove`。
5. **removed 列**（收在「已移除」DisclosureGroup）：label＋移除日期＋［重新允許］→ PIN → `.reallow`（FamilyRoster.Decision:326：removed→pending，重走核准；`decidedAt` 清 nil）。
6. **footer**：診斷（`MemberDiscoveryThrottle.load(code:).lastFailure` 非 nil 時顯示「找不到新成員：雲端查詢暫時失敗」；F9 索引沒部署時使用者才看得到原因）＋「關於家庭同步資料」連結（隱私說明頁，§5）。

**移除確認頁文案（§3.5 鐵則，照實寫讀取權）**：
「移除後，這支手機不再採納『媽媽的 iPhone』的修改，對方的裝置會顯示已被移出。**移除並不會收回讀取權**：知道家庭代碼的人仍然讀得到家庭資料。更換代碼的功能會在之後的版本提供。」

**決定的資料流**：UI（PIN）→ `pendingRosterDecisions` → 下一輪 `performCreatorSync` 的 `CreatorRosterChanges.decisions` → `FamilyRoster.apply`（純函式，:350）→ 隨步驟 ⑥ 條件寫入 `extRosterJSON` → 成功後佇列出清、`creatorRoster` 更新。被移除的成員下一輪讀到 status=removed → 走既有 `retireMemberRecord`（PR5 已做）。

### 1.2 成員端狀態：等待允許、已送出、等待更新、暫停

成員端**不做全螢幕擋 App 的「等待允許頁」**——§3.4 明定 pending 期間成員照常使用（修改留在成員記錄，核准後合併）。狀態集中在設定頁 `syncStatusCard`（SettingsView.swift:1075）擴充成四態說明，資料全部已存在或本 PR 新增 `memberRosterStatus`：

| 優先序 | 條件 | 卡片文案（zh-Hant 原文＝key，三語見 §6） |
|---|---|---|
| 1 | `memberSyncHaltedPinMismatch` | 「這個家庭的雲端資料建立者和這台記得的不同，雙向同步已暫停。」（§2.2 原文） |
| 2 | `memberWaitingForCreatorUpgrade` | 「建立家庭的那支手機更新到最新版後，才能開始雙向同步；開始前會先請你檢視這段期間的修改。」（§8 混版本列原文） |
| 3 | `memberNeedsActivationReview` | 「這台有修改需要家長檢視後才能開始雙向同步。」＋［開始檢視］按鈕 → §1.3 畫面 |
| 4 | 新增 `memberRosterStatus == pending`（成員路線 ④ 讀到名單後設；名單沒有自己也算 pending） | 「已把這台的修改送到雲端，等建立家庭的手機上的家長允許後才會開始合併。」 |
| 5 | `memberUploadState == .submittedWaitingForMerge(at:)` | 「已送出，等建立家庭的手機合併（14:32）。合併通常在幾分鐘到幾小時內完成。」 |
| 6 | `memberUploadState == .upToDate(at:)` | 「這台的修改都已送出，和家庭資料一致（14:32）。」 |
| 7 | 其餘（含 `.idle`、`.waitingForReview` 已被 3 蓋住） | 維持 3d55e5b 的中性說明（既有 key，不動） |

另外兩個成員端提示（一次性，放同一張卡下方小字或 alert）：
- **過期事件**（§4.4 I5）：`starOutbox.expiredEvents(code:)` 有新項目 → 「有 N 筆星星變動超過 90 天沒能傳回，已不再嘗試。」看過記 UserDefaults（`SeenExpiredEvents.<code>`：記已提示的 event id 集）。
- **被略過**（§4.6）：成員路線 commit 移除 outbox 時，發現 id 是以 `skipped` 出現在 `extDecidedStarEvents` → 累計後顯示一次「家長略過了 N 筆星星變動，這些星星不會加進家庭資料。」（服務層新增 `memberSkippedEventNotice: Int?`，讀過清掉。）

### 1.3 已被移出頁（全螢幕）＋ §6 啟用畫面正式接線

**已被移出頁 `RemovedFromFamilyView`（新檔）**：
- 掛載：`KidHabitTrackerApp` body 分支樹（KidHabitTrackerApp.swift:361 起），插在 `blockingDeletedNotice` 之後、`memberActivationScreenshotFamily` 之前：`else if syncService.memberRemovedFromFamily { RemovedFromFamilyView(...) }`。狀態由成員路線 ④（:741）設；記錄清理（retire）PR5 已做，此頁純顯示＋兩個出口。
- 內容：「你已被移出這個家庭」＋說明「建立家庭的家長不再接收這台的修改。這台上的資料還在，你可以保留離線副本，或清除這台裝置上的資料。」
- 動作（都要 PIN，§3.5「保留離線副本或清除，都要 PIN；不自動清除」）：
  - ［保留離線副本，繼續使用］→ PIN → 呼叫既有 `FamilyDeletedNotice` 同款「keep」處理：這裡實作為設 `RemovedNoticeAcknowledged.<code>`（UserDefaults）讓此頁不再擋（設定頁留一列「已被移出（保留離線副本）」可重新進入此頁）；同步已由服務層自然停止（status=removed 每輪早退）。
  - ［清除這台裝置的資料］→ PIN → 走既有 `armDeferredDeviceWipe()` 同一條路（SettingsView.swift:2273；含 outbox 未送出警告——被移出時事件已送不出去，仍列數字讓家長知道）。
- 顯示條件加 `!RemovedNoticeAcknowledged`，避免永久擋死。

**§6 啟用畫面正式接線**（MemberActivationView 已完整，PR5；KidHabitTrackerApp.swift:370 註解明說接線在本 PR）：
- **不掛在 App 分支樹**（會擋到小孩使用；§6 是家長的事）。改掛 `ParentTabView`：`.fullScreenCover(isPresented:)` 綁 `syncService.memberNeedsActivationReview && !dismissedThisSession`，`onFinished` 收起。家長按「暫時不要」→ `declined`（coordinator 已處理，維持單向）→ cover 收起，本 session 不再自動彈。
- 設定頁常駐入口（`parentSection` 內、條件 `memberNeedsActivationReview`）：「開始雙向同步（有修改要先檢視）」→ 同一畫面（§6.2「之後可以從設定頁重新進入」）。
- 打磨兩件：(a) 文案 53 條進 catalog（§6 表 A）；(b) 風格改用 `parentFont`／`styleTokens` 分支（現況混用固定字體與 `Color.appBackground`，classic 分支長不出原生樣子）。結構與五條硬要求（不會補送／會移除、筆數＋展開、星星兩個數字、新修改照常傳回、暫時不要出口）不動。

### 1.4 最近刪除打磨（PR6b 驗收 B5 五項＋兩個補強）

現況：`RecentDeletionsView`（354 行）＋`RecentDeletionsModel`（RecentDeletions.swift）已出，文案已三語。B5 清單逐項：

1. **vaultRef 顯示裝置名稱而非 UUID。** `vaultRef = "<deviceIdentifier>|<檔名>"`（DeletionVault.swift:111），deviceIdentifier 是 Keychain 裡的 per-install UUID（CloudKitSyncService.swift:211），`.unavailable(device:)` 直接把它顯示成「完整資料存在『B79A…』」——人看不懂。修法（**ref 格式不動**，UUID 仍是比對鍵）：
   - `DeletionLogEntry` 的 JSON 加 optional 欄位 `vaultDeviceName`（1.17 自己的 `extDeletionLogJSON`，加欄位向後相容：舊 build 解不認識的欄位會丟掉，無害）；`CreatorDeletionDetector` 寫摘要時帶 `UIDevice.current.name`。`VaultFile` 也加同名欄位（本機檔）。
   - 列狀態 `.unavailable(device:)` 的參數改為顯示名：`RecentDeletionRows.state(of:)` 在 `parsed.device != input.device` 時，優先用 `entry.vaultDeviceName`，沒有（舊資料）就退回「另一台家長裝置」，**不再顯示 UUID**。
   - 底部 footer「完整資料存在『Austin 的 iPhone』。在其他裝置上只能看清單。」同樣改用顯示名。
   - 隱私注意：裝置名稱會進 `_world` 可讀的 `extDeletionLogJSON`。這和既有 `record.deviceName`（1.16 起就寫裝置識別）與 roster label 同級，§5 隱私頁照實寫一句。
2. **舊版寫入者提示**（§5.5 緩解 4）：`creatorLegacyOverwrite != nil`（§4.7 偵測，含 `deviceName`）或最近 30 天曾偵測（§2.1 的 `LegacyOverwriteStore` 有紀錄）時：
   - 「最近刪除」intro 下加一行警示：「『舊 iPad』還是舊版的點點任務。小孩的刪除發布之後，那台會立刻永久刪除，包括日記。」
   - 延遲中的列（`.held`）與總覽的 `heldDeletionBanner` 加同一句短版：「有舊版裝置，發布後會立刻永久刪除。」
3. **延遲中自己刪掉的列。** 情境：小孩在延遲清單（held，本機還活著）期間，建立者自己在設定頁刪了他（發起端硬刪＋寫自己的標記）。現況 `.held` 列仍顯示［撤銷］，按下去 `HeldChildDeletionDecision.revoke` 會把「已經不存在的小孩」updatedAt 前推——行為未定義。修法：`RecentDeletionRows.state(of:)` 判 `.held` 前多查一個輸入 `localChildIds: Set<UUID>`（`family.profiles` 現存小孩）：held 而小孩已不在本機 store 且不在 parked → 顯示狀態改「這台已刪除；到期後將從全家刪除」＋不給［撤銷］（要救走 vault 復原那條路，列會以 restorable 呈現於自己的那筆刪除？不會——自己刪的不是成員發起，不進偵測；所以這列只改文案與按鈕）。`Input` 加欄位由 `reload` 傳入。
4. **familyName 空字串。** 兩個來源已各自安全：到期合成標記用 `tombstonesOnly(familyName:"")`（CreatorDeletionDetector.swift:375-378，合併規則「remote 為空 → 本機名字贏」SnapshotMergeService.swift:571）；vault 復原殼層帶原 `snapshot.familyName`（DeletionVault.swift:402）。B5 要求的是**釘測試**：加一支單元測試斷言「vault 檔的 payload.familyName 為空字串時，restore 合併後 `family.name` 不變」（防止之後有人把 shell 改成寫死空字串）。UI 無事。
5. **`showsRecentDeletionsRow` 每次 body 都 stat 檔案。** SettingsView.swift:1137 是 computed property，每次 body 重繪都跑 `deletionStore.exists(code:)`（FileManager stat）。修法：改成 `@State private var hasRecentDeletions = false`，在 `.onAppear`、`.onChange(of: syncService.lastSyncTime)` 兩個時機重查一次（和 `RecentDeletionsView.reload` 同節奏）。行為相同、stat 次數從每繪一次降到事件驅動。

補強兩件（不在 B5，屬 §5.2／§5.3 的 PR7 既定項）：
6. **PendingChildDeletionCard 補發起人**（§5.2：「1.17 可以補一行『由媽媽的 iPhone 發起』」）：卡片 init 多吃 optional `byLabel`；DashboardView 端從 `syncService.creatorDeletionLog` 以 childId＋最近一筆查 `byLabel` 傳入；查不到維持中性「另一台裝置」。開關關閉時 `creatorDeletionLog` 永遠空 → 行為不變。
7. **starsClamped 列**：`RecentDeletionRows.build` 現把 `starsClamped` 條目濾掉（RecentDeletions.swift:150）。§4.3 要求顯示「星星不足，已從 0 起算」卡片——本 PR 把它做成**總覽一次性橫幅**（§2.3 第 4 卡），不進「最近刪除」清單（它不是刪除，不可復原），維持現有過濾。

### 1.5 成員刪小孩警語（§5.5 緩解 2）

位置：SettingsView 刪小孩確認 alert（:327-334）。在既有訊息之後**追加一段**（不改既有句子，BuiltinKey／文案測試不動）：

> 「家裡如果有還沒更新到 1.16 以上的裝置，那台裝置會立刻永久刪除這個小孩的紀錄，包括日記，無法復原。」

顯示條件：**成員路線才加**（`MemberDeparture.isMemberRoute(code:)`，一次 UserDefaults 讀取，開關關閉時永遠 false → 1.16 家庭看不到，字面不變）。建立者端不加（建立者刪自己小孩走 §5.4 延遲與 vault，不經 1.13 直發風險線——其實建立者發布同樣會讓 1.13 硬刪，但那是 1.16 既有行為，本 PR 不改既有文案語意；風險欄 §7 記一筆）。確認仍走既有家長 PIN 流程（既有）。

### 1.6 橫幅打磨（PR6b 已出，最小版）

- `memberDeletionBanner`（DashboardView.swift:294）與 `heldDeletionBanner`（:324）字串已三語。打磨：held 橫幅剩餘時間改用 `RecentDeletionsView.heldText` 同一支（分鐘級），並加 §1.4-2 的舊版提示短句（條件同）。
- 新增第 4 卡 starsClamped 橫幅（§2.3）。

---

## 2. 四種確認卡（任務 2）

四張卡都在**建立者裝置**出現（§4.8 也會在成員裝置出現），全部掛在總覽（DashboardView 的橫幅區，PendingChildDeletionCard 之前）＋設定頁同步區可重入。共同規則：**改星星的按鈕一律轉成 `adj:` 事件（走 `StarEventRecorder.record`，即 ledger 的一般套用流程），絕不直接改值**（§4.7：「不直接改值，否則下一輪重算會蓋掉」）；每個決定都要 PIN。

### 2.1 §4.7 舊版覆寫卡

- **觸發**：`CreatorServerState.legacyOverwrite`（CreatorPublishPlanner.swift:181：`SHA256(dataJSON) != extDataHash` ⇒ 上一次寫 dataJSON 的是建立者 Apple ID 上的舊版；逐小孩比 `extStarsWritten`，不同者進 `children`）。服務層已暴露 `creatorLegacyOverwrite`（CloudKitSyncService.swift:1159）。
- **持久化（本 PR 新增 `LegacyOverwriteStore.<code>`，UserDefaults）**：偵測是一輪性的——這一輪發布會把 `extDataHash`／`extStarsWritten` 更新成現值，下一輪偵測就消失，卡片會「閃現即逝」。所以 `noteCreatorRound` 偵測到 `changedStars` 時把 `(childId, recorded, current, deviceName, writtenAt)` merge 進 store（同 child 保留最新一筆），卡片讀 store；家長做完決定才清該 child。30 天自動修剪。同時 store 記「最近 30 天偵測過舊版寫入者」旗標供 §1.4-2 與 §5.5 緩解 4 的「最近 30 天寫過這個家庭的舊版裝置」清單（§4.7 最後一句：設定頁 iCloud 同步區列出 deviceName＋最後寫入時間＋「請更新那台裝置」）。
- **卡片內容**（每個 child 一張）：「建立家庭的 Apple ID 上有舊版裝置（裝置名稱：舊 iPad）改了『小倢』的星星：1.17 記錄的是 42 顆，現在是 37 顆。」＋副行「最近套用的變動可能被蓋掉。」
- **按鈕與後果**：
  - ［保留 37］→ PIN → 只清 store（接受舊版的值）。資料流：什麼都不寫；下一輪建立者發布自然把 `extStarsWritten[X]` 更新成 37，全家以 37 續走。
  - ［改成 42］→ PIN → `StarEventRecorder.record`：`src = adj:<新 UUID>`、`dCur = 42 − 目前 canonical(37) = +5`、`dTot = recorded.total − current.total`；清 store。下一輪 V=B+δ 發布，成 42。
  - ［手動輸入…］→ 數字輸入 → 同上以「目標值 − 目前 canonical 值」記 `adj:`。
  - 「目前 canonical 值」取卡片按下當下 `creatorLegacyOverwrite`（或 store 的 current）——若中間又有事件套用，adj 的 δ 也只是以家長看到的兩個數字為準，符合「家長的選擇轉成事件」語意（§4.5 表倒數第 4 列）。

### 2.2 §4.8 無法解釋差異卡（含 PR7 驗收核心：旗標要能自己翻回來）

- **觸發**：`UnexplainedStarStore.load(code:)` 的 diff 通過 `StarEventLedger.needsConfirmation(diff, now:)`（寬限 30 分鐘＋至少 2 輪成功讀取，StarEventLedger.swift:641）。兩條路線都寫這個 store：成員 `recalculateLocalStars`（CloudKitSyncService.swift:1293-1338）、建立者 `CreatorPublishCommit.applyStarsToLocalStore`（CreatorPublisher.swift:244-293）。
- **卡片內容**：「這台『小倢』的星星和家庭資料差 ＋3 顆，可能是同一個 Apple ID 上還沒更新的裝置加扣的。」（`diff.currentDelta`；totalDelta 不同時加副行。）
- **按鈕與後果**：
  - ［加進家庭］→ PIN → `adj:<uuid>` 事件：`dCur = diff.currentDelta`、`dTot = diff.totalDelta`。**不清旗標、不改本機**：事件套用發布後 canonical 追上，`isUnexplained` 自然轉 false、旗標按既有「差異消失」規則清掉（避免「先清旗標、事件還沒套用」的窗口把本機值覆寫回去）。
  - ［以家庭資料為準］→ PIN → 立即把該 child 覆寫成 `diff.canonicalPlusPending`（含它的時鐘）＋清旗標＋記 SelfWritten（見下）。這是規格明文「直接照 §4.3 覆蓋」的唯一直接改值點，且值就是重算值本身。
- **驗收核心——旗標自己翻回來（§4.8「已知殘留」與 §12 第 7 列驗收）**：
  - 問題：淨變動為 0 時 `apply` 不前推星星時鐘（`.advanceWhenChanged` 只在值變了才推，StarEventLedger.swift:606-611），「本機時鐘比 canonical 新」會一直成立；純顯示落差（兩台同時兌換、canonical 夾到 0）也會出卡片，而且**不能**用「沒有待套用事件就清旗標」——F18（同 Apple ID 的 1.16 加扣星）正好就是一筆待套用事件都沒有的情況，那樣會靜默蓋掉 1.16 的星星（§4.8 明文不採用）。
  - 修法（規格指定方向）：**記「這台自己最後寫進本機 store 的星星值」當出處**。新增 `SelfWrittenStars.<code>`（UserDefaults；childId → StarsValue 三元組 cur/tot/clock）：
    - 寫入點（＝1.17 同步機制寫本機 store 星星的全部三處）：(a) `recalculateLocalStars` 覆寫 child 後記 expected；(b) `applyStarsToLocalStore` 覆寫後記 expected；(c) §2.2 卡片［以家庭資料為準］覆寫後。
    - 判定（兩條路線的 §4.8 檢查處，`isUnexplained` 回 true 之後補一步）：`local == SelfWrittenStars[child]`（三元組全等）→ **這筆「較新的本機值」是這台自己寫的**（殘留，不是別台鏡射來的）→ 直接採用重算值（覆寫成 expected、清旗標、更新 SelfWritten），不出卡。不等（或沒有記錄）→ 照舊記 diff、走卡片。
    - F18 不犧牲的論證：1.16 鏡射來的值是 CloudKit 匯入寫的，不會經過 (a)(b)(c)，必不等於 SelfWritten → 照舊出卡片。家長在這台親手加扣星（PointsService 直接改值）有兩階段提交保證的 committed outbox 事件（StarEventRecorder.swift:23-33），expected 已含它 → `isUnexplained` 本來就是 false，不需要 SelfWritten 涵蓋；事件后来被略過（`extDecidedStarEvents`）的罕見情況，本機值≠SelfWritten → 出卡片由家長決定，方向安全。
    - 清理：`MemberDeparture.clearLocalSyncState`（離開／清除）與換家庭時一併清 key。
  - **負向釘點（測試）**：把判定改回「沒有待套用事件就清旗標」必須讓「F18：1.16 鏡射加星、無事件」測試轉紅（防回歸到 PR4 驗收時否決過的做法）。

### 2.3 舊世代事件卡（§4.6 第 2 條、§7.3「關閉後再次開啟」）＋ §4.6 第 1 條重建卡

- **資料源（本 PR 新增暴露）**：`noteCreatorRound` 把 `result.needsConfirmation`（ep ≠ extEpoch 的事件，StarApplyResult.needsConfirmation）存進 `creatorPendingConfirmations: [StarEvent]`。跨輪穩定：事件本體一直留在成員記錄／outbox（I5），每輪重算都會再出現，所以不用持久化。
- **卡片內容**（依 child 分組、可展開逐筆：來源動作描述＋δ＋時間＋by 的 roster label）：「有 N 筆星星變動來自重新開啟同步之前的世代。這些變動可能已經套用過，再套用可能會重複。」預設［略過］（§4.6 明文）。
- **按鈕與後果**（逐筆或整批，都要 PIN）：
  - ［略過］→ `CreatorSyncStore.recordDecision(ids, .skipped, code:, epoch:)`（CreatorSyncStore.swift:182）→ 下一輪 `loadApprovals` 進 planner → 以 skipped 寫進 `extDecidedStarEvents`（同一次條件寫入）→ 成員端看到後移出 outbox 並收到 §1.2 的「家長略過了 N 筆」提示。
  - ［套用］→ `recordDecision(ids, .applied, …)` → 下一輪進 `StarApplyInput.approvedOldGenerationIds`（跳過 ep 檢查，其餘關卡照走）→ 套用並以 applied 記進 `extDecidedStarEvents`。
  - 決定綁 epoch（再換世代自動作廢，CreatorSyncStore.swift:163-168），UI 不用處理。
- **§4.6 第 1 條重建卡**（同區塊、不同觸發）：`creatorExtrasRebuilt`（只有「有鏡像＝真的被舊版重建」才 true，CloudKitSyncService.swift:1156-1158）→ 資訊卡：「雲端的同步紀錄被舊版裝置重建過。成員需要重新允許（已全部改回等待允許）；無法確認的星星變動會等你確認，預設不套用。」＋［知道了］（看過即收，`SeenExtrasRebuilt.<code>` 記 epoch，同 epoch 不再顯示）。名單退 pending 的實際動作 PR6a 已做（`resetAllToPending`），卡片純告知＋引導去「家庭成員」重新允許。

### 2.4 星星卡（夾到 0 與過期，資訊性）

- **夾到 0**（§4.3）：`creatorDeletionLog` 裡 `kind == starsClamped` 的新條目（PR6b 已寫入 log；`DeletionBanner.build` 現把它濾掉）→ 本 PR 加一張一次性橫幅：「『小倢』的星星不足以扣完全部變動，已從 0 顆起算。」看過記 `seenBanners`（沿用 `CreatorDeletionStore.markBannerSeen` 同機制，key 用 bannerKey）。無按鈕決定（事實陳述；性質測試把夾到 0 列為明確例外）。
- **成員端過期提示**：§1.2 已列（「有 N 筆超過 90 天沒能傳回」）。

---

## 3. 交接三項（任務 3）

### 3.1 (1) 發現查詢接 `.manualSync`／`.memberScreen`

- 現況：`performCreatorSync` 寫死 `trigger: .syncRound`（CloudKitSyncService.swift:971），受 10 分鐘節流；`MemberDiscoveryThrottle.shouldQuery` 對 `.manualSync`／`.memberScreen` 本來就回「一定查」（FamilyRoster.swift:475-482），只差沒有人傳。
- 設計：
  1. `CloudKitSyncService` 加 `private var pendingDiscoveryTrigger: MemberDiscoveryThrottle.Trigger?` 與 `func requestMemberDiscovery(_ trigger:)`（只記最強的一個：manualSync/memberScreen 蓋過 nil）。
  2. `performCreatorSync` ③b 改 `let trigger = pendingDiscoveryTrigger ?? .syncRound`；**消化時機**＝這一輪真的執行了發現判斷之後清 nil（不論查成功與否，避免失敗時永久黏著；查詢失敗本來就不更新計時，下一輪 syncRound 仍會再試）。
  3. 呼叫點兩處：
     - 「家庭成員」頁 `onAppear` → `requestMemberDiscovery(.memberScreen)` ＋ `sync(...)`（§3.4「建立者打開設定頁的家庭成員」）。
     - 手動同步：`runSyncCheck()`（SettingsView.swift:1795）現況只 flush context＋抓鏡射診斷，**不跑家庭快照同步**。本 PR 在其中加：`if syncService.creatorRoster != nil { syncService.requestMemberDiscovery(.manualSync) }; syncService.sync(family:…)`——`sync` 對 1.16 家庭本來就是既有入口（其他 8 處 UI 已這樣叫），開關關閉時只是多跑一輪與 1.16 相同的同步；為了嚴守「逐行相同」，`requestMemberDiscovery` 一定包在 `creatorRoster != nil` 之內（開關關閉永遠 nil），`sync` 的追加對關閉家庭是行為中立（同一支既有 API、既有節流）。若審查認定「多一輪 1.16 同步」也算行為變化，退一步只在 `creatorRoster != nil` 時多呼叫 `sync`。
- 成員端不需要（發現查詢是建立者的事）。

### 3.2 (2) 「匯入家庭資料」完成後立即觸發一輪同步

- **現況已有一半**：`applyImport`（SettingsView.swift:2651 起）最後一行本來就呼叫 `syncService.sync(family:profiles:context:)`（:2710 附近，1.16 既有）——「匯入完成後立即觸發一輪同步」**已存在**，B 會在這一輪拿到匯入的小孩（V 只覆寫「有值的小孩」，B 沒有、又沒有事件的小孩不會被 ledger 動到，快照原樣帶 42 顆上雲）。
- **殘餘缺口與補強**：交接項描述的事故是「下一輪同步前先加星」——匯入小孩不在 B，這時他有事件 → `apply` 對 B 沒有的小孩以 `.zero` 起算（StarEventLedger.swift:583）→ V=δ 覆寫掉匯入的 42。既有 sync() 把窗口縮到幾秒，但離線時窗口拉長；而且**成員路線**匯入帶星星的小孩還有第二個洞：建立者端 (g) 中和會把成員新建（含匯入）小孩的星星中和成 0、星星全由事件決定（§3.2 (g)），沒有事件的話 42 顆永遠傳不出去。規格 §4.2 的事件表本來就預留了解法：「匯入家庭資料帶來的星星差異 → `src = import:<隨機 UUID>`，δ＝匯入後值−匯入前 canonical 值」（`StarEventLedger.familyImport` 已定義於 :204，**尚無呼叫點**）。
- 設計（三件）：
  1. `applyImport` 在 `mergeRemote` 前後各取一次每個小孩的星星（前值＝合併前本機重算基準：已啟用時就是「canonical＋待套用」的顯示值；未啟用時 recorder 未啟用、第 2 步整個 no-op），對「值有變的小孩」逐筆 `StarEventRecorder.record { session in …familyImport()… }`（dCur／dTot＝差額）。recorder 未啟用時一行都不做（1.16 行為原封不動）——這正是 `record` 的既有守門（StarEventRecorder.swift:9-12）。
  2. 保留既有 `sync()` 呼叫並在匯入完成 alert 加一句（已啟用時）：「匯入的星星差異會作為一筆調整傳給全家。」
  3. 匯入確認頁（:267-269 的兩種說明）在已啟用時各加一句「匯入後會立刻同步一次」。
- 這一項含一個 ledger 呼叫點的新增（不是 UI），影響面小、有 `record` 的環境守門與既有兩階段提交保護；測試見 §7。

### 3.3 (3) 「parked 保留後同一輪事件從 0 起算」缺口評估——**已被暫存機制蓋掉，建議移除交接項**

§12 第 7 列第 (3) 項寫於 e8f7867（2026-09-22，PR6a 驗收時）。其後 PR6a 複驗與 PR6b 已落地三層機制，把該缺口的兩個半邊都關掉了：

1. **「按［保留］那一輪 V 從 0 起算、原本的星星回不來」——已解。** 8810ce3（複驗必修）起，建立者每次寫入把 parked 小孩在 B 裡的星星群組留在 `extStarsWritten`（§4.7 最後一條），讀取時 **B ＝ dataJSON ∪ extStarsWritten 裡 dataJSON 沒有的小孩**——程式碼在 `CreatorServerState.init`：`baseline = ServerBaseline(serverSnapshot:).merging(recorded: extras.starsWritten)`（CreatorPublishPlanner.swift:174-177，且在 §4.6 還原之後才算）。家長按［保留］那一輪，小孩回到匯出快照，B[X] 從暫存補回，V[X] = B[X] + δ，不從 0 起算。
2. **「park 期間的事件套進沒有落點的 V、id 進 A、星星永遠回不來」——已解。** 0d533a7 起，ledger 的 `knownChildIds` 從**合併後匯出快照**推（不含 PendingChildDeletions；CreatorRoundContent.knownChildIds 的長註解，CreatorPublishPlanner.swift:313-324），park 中小孩的事件落 `heldForMissingChild`、**不進 A**、留在成員記錄與 outbox（I5）；家長按［保留］後下一輪才套用，此時 B 已由暫存補回 → V = 暫存 + δ。交接項提議的「成員事件對不在 B 裡的小孩多留一輪」實質上就是這個 `heldForMissingChild` 機制，而且做得更準：不是多留一輪，是留到小孩回來為止；「建立者自己的 outbox 事件不受此限」的顧慮也不存在——建立者新建小孩第一輪就在匯出快照裡（knownChildIds 有他），事件正常套用，B 沒有他時 V 從 0 起算正是新小孩的正確語意（§3.2 (g) 同款）。
3. **多裝置與雙重事故的邊角——已解或已拍板接受。** 另一台建立者裝置 park 的小孩由「續帶」處理（a557d0e：`AppliedMirror.carriedForward`，CreatorSyncStore.swift:33-37＋CreatorPublishPlanner 步驟 6）；舊版重建洗掉 ext 時暫存由鏡像還原（`starsWritten` 不看 epoch 補回，CreatorSyncStore.swift:70-79）；「重建＋無鏡像」同時發生＝F24，Austin 2026-09-22 拍板接受（§9）。［刪除］後 30 天內復原的種子同樣走這份暫存（PR6b B1：無種子提示先同步，絕不補差額事件）。
4. **機器釘點已存在**：PR6b B3 的 `testHeldEventSurvivesDeletionAndLandsAfterVaultRestore`（park→事件 held 不進 A→刪除→暫存續留→復原→套用 25/35 一顆不差）與 8810ce3 的「［保留］那一輪 B 不從 0 起算」測試；StarSimulator 的 `actDeleteChildHeld`／`actRestoreFromVault` 已進 2,000 序列動作池。

**結論：交接項 (3) 的缺口在 PR6b 的暫存＋held 機制下已不存在。** 本 PR 動作：把 §12 第 7 列的第 (3) 項從交接清單移除（規格文件的這一格改為「已由 6a/6b 落地，見 SYNC_PR7_DESIGN.md §3.3」），不再新增合併邏輯。補一支輕量端對端（若尚無完全同型）：「park 期間成員加星 → 家長按［保留］→ 同一輪事件套用、V=暫存+δ」——B3 已覆蓋刪除→復原線，［保留］線在 8810ce3 測試若只驗 B 不驗事件同輪套用，就補這一口（§7 測試計畫）。

---

## 4. §7.3 本機除錯覆寫的隱藏選單（任務 4）

基礎已在 PR3：`DebugSwitchOverride`（AppConfigSwitch.swift:353-408）含環境閘門（`AppTransaction.shared` 是 `.sandbox`／`.xcode` 才可用；TestFlight 與 App Store 同一顆 Release 執行檔，執行期判斷是唯一解）＋允許名單（Austin `_1095e3d7…` 與測試帳號 `_0544601f…`）＋`stored(environment:userRecordName:)` 的雙重守門（兩道檢查都收在讀取處，忘了問 `isAvailable` 也不會漏）。

**入口**：設定頁「關於」區的「版本」列（SettingsView.swift:1961）連點 7 次。
- 連點後才做兩個 async 檢查（**點下去那一刻才呼叫**，絕不在同步路徑上，AppConfigSwitch.swift:372-375 的註解）：`DebugSwitchOverride.currentEnvironment()`＋`gateway.currentUserRecordName()`；`isAvailable` 不過 → 什麼都不發生（不彈任何提示，App Store 使用者連點只是點了版本號）。
- 通過 → `ParentPINGateSheet`（副標「開發者選項需要家長同意」）→ sheet「同步實驗室」。

**內容（sheet）**：
1. 覆寫三態 Picker：跟隨遠端開關（nil）／強制開啟（true）／強制關閉（false）→ `DebugSwitchOverride.setStored`。效果照 `effectiveOn` 第 1 條（AppConfigSwitch.swift:143）：只影響**這台**的 effectiveOn 與「建立者寫 extSyncState 時採用的值」；說明文照實寫「限 Austin 的家庭試跑（TestFlight），不影響其他使用者」。
2. 唯讀診斷：AppConfig 快取（verdict／fetchedAt／generation／minBuild／heldChildDeletionHours）、`extSyncState`（on／generation）、這一輪 route（`FamilySyncRoute.diagnosticName`）、`memberUploadState`、`creatorRoundDiagnostic`、`memberRecordDiagnostic`。全部是既有屬性，**不含家庭代碼與 Apple ID**（PR3 log 規則沿用；redacted 顯示）。
3. ［立刻重讀 AppConfig］按鈕 → `refreshAppConfigIfStale` 的 force 版（`appConfigReader.refresh()`）＋跑一輪 sync。
4. ［清除覆寫］＝選回「跟隨遠端」。

**守門疊層（由外而內）**：連點入口（無害）→ 環境（sandbox/xcode）→ 允許名單（userRecordName）→ 家長 PIN → 覆寫值只進 `effectiveOn`。App Store 版（environment == .appStore）在第二層就斷，`stored` 讀取也回 nil（雙保險）。上線順序（§12「只在 Austin 家庭用 TestFlight 覆寫試跑兩週」）靠它。

---

## 5. 隱私說明（任務 5：F14、F23 寫進哪個畫面）

集中一頁＋兩個就地短句：

1. **新頁「關於家庭同步資料」**（`FamilySyncPrivacyView`，從「家庭成員」footer 與 §6 啟用畫面 footer 連入；靜態文字，無守門疑慮但只從 1.17 介面連入）：
   - 存放位置：「家庭共同資料與成員送出的修改，存放在 Apple iCloud 的公開資料庫。」
   - 可見範圍（F14 照實寫）：「成員送出的修改在合併前，以未加密的家庭資料格式存放；**知道家庭代碼、且登入 iCloud 的人可以讀取**。合併完成後會縮成極小的狀態記錄。」＋「離開家庭或清除裝置時，會刪除自己留在雲端的同步資料；離線時會在下次開啟 App 重試。」（§3.5 的清理與重試佇列。）
   - 久未同步（F14 緩解）：「30 天沒有更新的成員記錄會標成『久未同步』，由建立者決定是否移除。」
   - F23（Austin 2026-09-22 接受＋2026-09-23 範圍延長）：「被刪除、等待家長決定的小孩，他的**三個星星數字**（目前星星、累積星星、更新時間）會留在家庭記錄上，直到家長決定；按『刪除』後最多再保留 30 天，讓 30 天內的復原不會從 0 顆重新開始。這份暫存**只有數字、沒有名字**。」
   - 裝置名稱（§1.4-1 新增的 vaultDeviceName）：「刪除紀錄會包含執行偵測的裝置名稱，方便你找到存有完整資料的那台裝置。」
   - 被刪資料（§5.3 隱私取捨）：「被刪項目的完整內容**只存在偵測到刪除的那台裝置**，不上傳雲端，30 天後自動清除；雲端只留種類、標題、時間與暱稱的摘要。」
2. **「最近刪除」footer**（RecentDeletionsView:128-138）補 F23 一句：「等待決定與剛刪除的小孩，星星數字會暫留在雲端記錄上（最多 30 天），復原時才不會從 0 顆開始。」
3. **移除成員確認頁**（§1.1）已含讀取權句（F14 的另一半，§3.5 鐵則）。

App Store 隱私標籤不在本 PR（送審清單 PR9）。

---

## 6. 文案清單（任務 6）

規則：key＝繁中原文（sourceLanguage zh-Hant，`state: translated`）；插值用 `%lld`（數字）／`%@`（字串）；ja 一律丁寧語（です・ます），沿用既有詞彙：保護者／子ども／家族コード／ファミリーを作成した端末／同期／ほし（星星）／端末（裝置）；en 沿用 Parent／family code／stars。註記 `comment` 統一寫「1.17 §n …（PR7）」。

### 表 A：補收 PR5 既有字串（繁中已在程式碼定稿＝key，本表只補 en／ja）——51 條

**MemberActivationView（30）＋ MemberActivationFlow（4）＋ SettingsView 離開警告（3）：**

| key（zh-Hant） | en | ja |
|---|---|---|
| 開始雙向同步之前 | Before Two-Way Sync Starts | 双方向同期を始める前に |
| 重新開始雙向同步之前 | Before Two-Way Sync Restarts | 双方向同期を再開する前に |
| 這台裝置在之前只能單向同步的期間，有 %lld 項修改沒有傳給建立家庭的那支手機。1.17 不會補送這些修改：開始雙向同步後，這台會改成和家庭的共同資料一致，下面這些修改會從這台移除。 | While this device could only sync one way, %lld changes were never sent to the phone that created the family. Version 1.17 will not send them retroactively: once two-way sync starts, this device will match the family’s shared data, and the changes below will be removed from this device. | この端末が一方向の同期しかできなかった間に、%lld 件の変更がファミリーを作成した端末に送られていません。1.17 ではこれらを後から送ることはありません。双方向同期を始めると、この端末は家族の共有データに合わせられ、以下の変更はこの端末から取り除かれます。 |
| 這台裝置上還有 %lld 項修改沒有傳給建立家庭的那支手機（同一個 Apple ID 的其他裝置已經檢視過另一批）。1.17 不會補送這些修改：開始之後，這台會改成和家庭的共同資料一致，下面這些修改會從這台移除。 | This device still has %lld changes that were never sent to the phone that created the family (another device on the same Apple ID already reviewed a different set). Version 1.17 will not send them retroactively: once you start, this device will match the family’s shared data, and the changes below will be removed from this device. | この端末には、ファミリーを作成した端末に送られていない変更が %lld 件あります（同じApple IDの別の端末では、別の変更をすでに確認済みです）。1.17 ではこれらを後から送ることはありません。開始すると、この端末は家族の共有データに合わせられ、以下の変更はこの端末から取り除かれます。 |
| 雙向同步重新打開了。停用期間這台有 %lld 項修改沒有傳給建立家庭的那支手機。1.17 不會補送這些修改：繼續之後，這台會改成和家庭的共同資料一致，下面這些修改會從這台移除。 | Two-way sync is back on. While it was off, this device made %lld changes that were never sent to the phone that created the family. Version 1.17 will not send them retroactively: once you continue, this device will match the family’s shared data, and the changes below will be removed from this device. | 双方向同期が再びオンになりました。オフの間に、この端末で %lld 件の変更がファミリーを作成した端末に送られていません。1.17 ではこれらを後から送ることはありません。続行すると、この端末は家族の共有データに合わせられ、以下の変更はこの端末から取り除かれます。 |
| 這台有 %lld 筆星星變動還沒傳回去，這些也不會補送。 | This device also has %lld star changes that were never sent back — these will not be sent either. | この端末には、まだ送られていないほしの変動が %lld 件あります。これらも送られません。 |
| 只有這台有 | Only on This Device | この端末だけにあるもの |
| 這台改過 | Edited on This Device | この端末で編集したもの |
| 這台刪掉的 | Deleted on This Device | この端末で削除したもの |
| 星星（%lld） | Stars (%lld) | ほし（%lld） |
| %@：這台 %lld 顆，家庭資料 %lld 顆 | %1$@: %2$lld on this device, %3$lld in the family data | %1$@：この端末では %2$lld こ、家族のデータでは %3$lld こ |
| 累積星星：這台 %lld 顆，家庭資料 %lld 顆 | Total stars: %1$lld on this device, %2$lld in the family data | 累計のほし：この端末では %1$lld こ、家族のデータでは %2$lld こ |
| 只在這台的小孩 | Children Only on This Device | この端末だけにいる子ども |
| 「%@」只在這台。1.17 不會把他送到其他裝置；他會留在這台，但不會同步。你也可以先匯出他的日記，再刪除。 | “%@” exists only on this device. Version 1.17 will not send them to other devices; they will stay here without syncing. You can also export their diary first, then delete. | 「%@」さんはこの端末だけにいます。1.17 では他の端末に送られず、この端末に残りますが同期はされません。先に日記を書き出してから削除することもできます。 |
| 匯出日記 | Export Diary | 日記を書き出す |
| 移除前會自動存一份備份檔，可以在「設定 → 匯出家庭資料」找到。 | A backup file is saved automatically before anything is removed. You can find it under Settings → Export Family Data. | 取り除く前に、バックアップファイルが自動で保存されます。「設定 → 家族データをエクスポート」から確認できます。 |
| 開始之後，你在這台做的新修改都會正常傳回。 | After you start, new changes you make on this device will be sent back as usual. | 開始したあとは、この端末での新しい変更は通常どおり送られます。 |
| 先匯出備份 | Export Backup First | 先にバックアップを書き出す |
| 我知道了，開始雙向同步 | I Understand — Start Two-Way Sync | 内容を確認しました。双方向同期を始める |
| 暫時不要，維持單向 | Not Now — Stay One-Way | 今はやめて、一方向のままにする |
| 選「暫時不要」時，這台會維持現在的單向行為（看得到其他家人的修改，自己的修改不會傳出去）。之後可以在設定頁重新進來。 | If you choose “Not Now”, this device keeps its current one-way behavior (you see the family’s changes, but yours are not sent out). You can come back here from Settings anytime. | 「今はやめる」を選ぶと、この端末は現在の一方向のまま動きます（家族の変更は見えますが、この端末の変更は送られません）。あとで設定からいつでも再開できます。 |
| 正在比對這台和家庭的資料… | Comparing this device with the family data… | この端末と家族のデータを比較しています… |
| 正在存備份、把這台對齊家庭資料… | Saving a backup and aligning this device with the family data… | バックアップを保存し、この端末を家族のデータに合わせています… |
| 這台已經開始雙向同步了。 | Two-way sync is now on for this device. | この端末で双方向同期が始まりました。 |
| 之後你在這台做的修改都會傳回家庭；其他家人的修改也會在建立家庭的那支手機合併後傳過來。 | From now on, changes you make here are sent back to the family, and other members’ changes arrive after the phone that created the family merges them. | これからは、この端末での変更は家族に送られます。ほかの家族の変更も、ファミリーを作成した端末がまとめたあとに届きます。 |
| 備份檔：%@ | Backup file: %@ | バックアップファイル：%@ |
| 這台維持單向同步。 | This device stays on one-way sync. | この端末は一方向の同期のままです。 |
| 看得到其他家人的修改，自己的修改不會傳出去。之後可以在設定頁重新檢視。 | You can see the family’s changes, but changes on this device are not sent out. You can review again from Settings later. | 家族の変更は見えますが、この端末の変更は送られません。あとで設定から再確認できます。 |
| 這台裝置有一些修改沒有傳給建立家庭的那支手機。請家長輸入 PIN，看看有哪些。 | This device has changes that were never sent to the phone that created the family. Ask a parent to enter the PIN to review them. | この端末には、ファミリーを作成した端末に送られていない変更があります。内容を確認するには、保護者のPINを入力してください。 |
| 開始雙向同步會改動這台的資料，請輸入家長 PIN。 | Starting two-way sync will change data on this device. Please enter the parent PIN. | 双方向同期を始めると、この端末のデータが変更されます。保護者のPINを入力してください。 |
| 再試一次 | Try Again | もう一度試す |
| 稍後再說 | Later | あとにする |
| 現在還不能開始雙向同步，請稍後再試。 | Two-way sync can’t start right now. Please try again later. | 今は双方向同期を始められません。しばらくしてからもう一度お試しください。 |
| 備份沒有存成功，這台的資料一個位元都沒有變動。請確認儲存空間後再試一次。 | The backup could not be saved, and nothing on this device was changed. Please check your storage and try again. | バックアップを保存できませんでした。この端末のデータは一切変更されていません。空き容量を確認して、もう一度お試しください。 |
| 對齊家庭資料時失敗了，請再試一次。備份檔已經存好。 | Aligning with the family data failed. Please try again — your backup file is already saved. | 家族のデータに合わせる処理に失敗しました。もう一度お試しください。バックアップファイルは保存済みです。 |
| 這台已經和家庭資料一致了，但還沒把狀態傳回雲端。下次開啟 App 會自動補上。 | This device now matches the family data, but its status hasn’t reached the cloud yet. It will be sent automatically next time you open the app. | この端末は家族のデータと一致しましたが、状態はまだクラウドに送られていません。次回アプリを開いたときに自動で送られます。 |
| 還有星星變動沒有傳回 | Star Changes Not Yet Sent | 未送信のほしの変動があります |
| 這台還有 %lld 筆星星變動沒有傳回家庭，清除之後就送不出去了。要先連上網路再試一次嗎？ | This device still has %lld star changes that were never sent to the family. After clearing, they can’t be sent. Connect to the internet and try again first? | この端末には、家族にまだ送られていないほしの変動が %lld 件あります。消去すると送れなくなります。先にインターネットに接続して、もう一度お試しになりますか？ |
| 仍要清除 | Clear Anyway | それでも消去する |

**LegacyChangeScanner 明細字串（16；出現在 §6 檢視清單的 detail 行）：**

| key | en | ja |
|---|---|---|
| 任務 %@ | Task %@ | タスク %@ |
| 成長紀錄 %@ | Growth record %@ | 成長記録 %@ |
| 名字 %@ → %@ | Name %1$@ → %2$@ | 名前 %1$@ → %2$@ |
| 名稱 %@ → %@ | Title %1$@ → %2$@ | 名称 %1$@ → %2$@ |
| 點數 %lld → %lld | Points %1$lld → %2$lld | ポイント %1$lld → %2$lld |
| 需要星數 %lld → %lld | Stars required %1$lld → %2$lld | 必要なほし %1$lld → %2$lld |
| 狀態 %@ → %@ | Status %1$@ → %2$@ | 状態 %1$@ → %2$@ |
| 已送出 | Submitted | 提出済み |
| 已通過 | Approved | 承認済み |
| 已退回 | Sent back | 差し戻し |
| 已過期 | Expired | 期限切れ |
| 待完成 | To do | 未完了 |
| 改成停用 | Set to inactive | 無効に変更 |
| 改成進行中 | Set to active | 有効に変更 |
| 點數 %lld → %lld（cost 版與 pointValue 版同 key，程式碼合併使用） | — | — |
| 點數 %lld → %lld（pointsAwarded 版同上） | — | — |

（後兩列與第 5 列是同一個 key 的三個呼叫點，catalog 只收一條；實收 14 條。）

### 表 B：PR7 新增字串——約 112 條

**B1 家庭成員區塊與頁（28）：**

| key | en | ja |
|---|---|---|
| 家庭成員 | Family Members | 家族のメンバー |
| %lld 位 | %lld member(s)（en 用 plural rule） | %lld 人 |
| %lld 位等待允許 | %lld awaiting approval | %lld 人が承認待ち |
| 用家庭代碼加入、且已更新到 1.17 的家長裝置會出現在這裡。允許之後，那台的修改會在這支手機合併後發布給全家。合併通常在幾分鐘到幾小時內完成，取決於兩邊何時打開 App。 | Parent devices that joined with the family code and are on 1.17 or later appear here. Once allowed, their changes are merged on this phone and then published to the whole family. Merging usually takes minutes to hours, depending on when each device opens the app. | 家族コードで参加し、1.17 以降に更新した保護者の端末がここに表示されます。許可すると、その端末の変更はこのiPhoneでまとめられ、家族全員に配信されます。反映には通常、数分から数時間かかります（両方の端末がいつアプリを開くかによります）。 |
| 「%@」想同步修改 | “%@” wants to sync changes | 「%@」が変更の同期を求めています |
| 首次出現：%@ | First seen: %@ | 初回検出：%@ |
| 未命名的裝置 | Unnamed device | 名前のない端末 |
| 允許之後，這位成員就能修改與刪除全家的資料（家庭本身除外）。 | Once allowed, this member can edit and delete the family’s data (except the family itself). | 許可すると、このメンバーは家族のデータを編集・削除できるようになります（ファミリー自体を除く）。 |
| 允許 | Allow | 許可する |
| 不允許 | Don’t Allow | 許可しない |
| 允許「%@」加入同步需要家長同意，請輸入家長 PIN。 | Allowing “%@” to sync requires parent approval. Please enter the parent PIN. | 「%@」の同期を許可するには保護者の確認が必要です。保護者のPINを入力してください。 |
| 上次合併：%@ | Last merged: %@ | 前回の反映：%@ |
| 還沒合併過 | Not merged yet | まだ反映されていません |
| 久未同步 | Inactive | 長期間未同期 |
| 記錄已不在 | Record missing | 記録が見つかりません |
| 這位成員可能已離開、換了 Apple ID 或刪除了 App。你可以把他移除。 | This member may have left, switched Apple ID, or deleted the app. You can remove them. | このメンバーは退出したか、Apple IDを変更したか、アプリを削除した可能性があります。削除（メンバーから外す）ことができます。 |
| 移除成員 | Remove Member | メンバーから外す |
| 移除後，這支手機不再採納「%@」的修改，對方的裝置會顯示已被移出。移除並不會收回讀取權：知道家庭代碼的人仍然讀得到家庭資料。更換代碼的功能會在之後的版本提供。 | After removal, this phone stops accepting changes from “%@”, and their device will show they’ve been removed. Removal does not revoke read access: anyone who knows the family code can still read the family data. Changing the code will come in a later version. | 外すと、このiPhoneは「%@」の変更を受け付けなくなり、相手の端末には外された旨が表示されます。ただし読み取りは止められません：家族コードを知っている人は、引き続き家族のデータを読み取れます。コードの変更機能は今後のバージョンで提供予定です。 |
| 移除「%@」需要家長同意，請輸入家長 PIN。 | Removing “%@” requires parent approval. Please enter the parent PIN. | 「%@」を外すには保護者の確認が必要です。保護者のPINを入力してください。 |
| 已移除 | Removed | 外したメンバー |
| 重新允許 | Allow Again | 再び許可する |
| 重新允許後，「%@」會回到等待允許的狀態，重新走一次核准。 | After re-allowing, “%@” returns to the approval queue and goes through approval again. | 再び許可すると、「%@」は承認待ちに戻り、もう一度承認の手続きを行います。 |
| 有很多不明的加入要求，家庭代碼可能已經外流。你可以不允許陌生的要求；換代碼的功能會在之後的版本提供。 | There are many unknown join requests — the family code may have leaked. You can deny requests you don’t recognize; changing the code will come in a later version. | 不明な参加リクエストが多数あります。家族コードが漏れている可能性があります。心当たりのないリクエストは許可しないでください。コードの変更機能は今後のバージョンで提供予定です。 |
| 找不到新成員：雲端查詢暫時失敗。 | Couldn’t look for new members: the cloud query failed for now. | 新しいメンバーを確認できません：クラウドの検索が一時的に失敗しました。 |
| 這個決定還沒送出，下次同步時會再試一次。 | This decision hasn’t been sent yet. It will be retried on the next sync. | この決定はまだ送信されていません。次回の同期で再試行します。 |
| 關於家庭同步資料 | About Family Sync Data | 家族の同期データについて |
| 決定「%@」的加入要求需要家長同意，請輸入家長 PIN。 | Deciding on “%@”’s request requires parent approval. Please enter the parent PIN. | 「%@」のリクエストを決定するには保護者の確認が必要です。保護者のPINを入力してください。 |
| 成員 %lld 位・等待允許 %lld 位 | %1$lld member(s) · %2$lld awaiting | メンバー %1$lld 人・承認待ち %2$lld 人 |

**B2 成員端狀態卡與提示（14）：**

| key | en | ja |
|---|---|---|
| 這個家庭的雲端資料建立者和這台記得的不同，雙向同步已暫停。 | The cloud record’s creator doesn’t match what this device remembers, so two-way sync is paused. | クラウド上のファミリー作成者がこの端末の記録と一致しないため、双方向同期を一時停止しました。 |
| 建立家庭的那支手機更新到最新版後，才能開始雙向同步；開始前會先請你檢視這段期間的修改。 | Two-way sync can start once the phone that created the family updates to the latest version. Before starting, you’ll be asked to review changes made in the meantime. | ファミリーを作成した端末が最新バージョンに更新されると、双方向同期を始められます。開始前に、この間の変更の確認をお願いします。 |
| 這台有修改需要家長檢視後才能開始雙向同步。 | Some changes need a parent’s review before two-way sync can start on this device. | 双方向同期を始める前に、保護者による変更内容の確認が必要です。 |
| 開始檢視 | Review Now | 内容を確認する |
| 開始雙向同步（有修改要先檢視） | Start Two-Way Sync (review needed) | 双方向同期を始める（要確認の変更あり） |
| 已把這台的修改送到雲端，等建立家庭的手機上的家長允許後才會開始合併。 | This device’s changes are in the cloud, waiting for a parent on the family creator’s phone to allow them before merging starts. | この端末の変更はクラウドに送信済みです。ファミリーを作成した端末の保護者が許可すると、反映が始まります。 |
| 已送出，等建立家庭的手機合併（%@）。合併通常在幾分鐘到幾小時內完成。 | Sent — waiting for the family creator’s phone to merge (%@). Merging usually takes minutes to hours. | 送信済み。ファミリーを作成した端末の反映を待っています（%@）。反映には通常、数分から数時間かかります。 |
| 這台的修改都已送出，和家庭資料一致（%@）。 | All changes from this device are sent, and it matches the family data (%@). | この端末の変更はすべて送信済みで、家族のデータと一致しています（%@）。 |
| 雙向同步暫停中，有 %lld 筆星星變動暫停傳回。 | Two-way sync is paused; %lld star changes are on hold. | 双方向同期は一時停止中です。ほしの変動 %lld 件の送信を保留しています。 |
| 有 %lld 筆星星變動超過 90 天沒能傳回，已不再嘗試。 | %lld star changes couldn’t be sent for over 90 days and will no longer be retried. | ほしの変動 %lld 件が90日以上送信できなかったため、送信を打ち切りました。 |
| 家長略過了 %lld 筆星星變動，這些星星不會加進家庭資料。 | A parent skipped %lld star changes; those stars won’t be added to the family data. | 保護者がほしの変動 %lld 件をスキップしました。これらのほしは家族のデータに加算されません。 |
| 你已被移出這個家庭 | You’ve Been Removed from This Family | このファミリーから外されました |
| 建立家庭的家長不再接收這台的修改。這台上的資料還在，你可以保留離線副本，或清除這台裝置上的資料。 | The parent who created the family no longer accepts changes from this device. Your data is still here — keep an offline copy, or clear this device. | ファミリーを作成した保護者は、この端末からの変更を受け付けなくなりました。データはこの端末に残っています。オフラインの控えとして保持するか、この端末のデータを消去できます。 |
| 保留離線副本，繼續使用 | Keep Offline Copy & Continue | オフラインの控えを保持して続ける |

（「清除這台裝置的資料」沿用既有 key，不新增。）

**B3 四種確認卡（26）：**

| key | en | ja |
|---|---|---|
| 建立家庭的 Apple ID 上有舊版裝置（裝置名稱：%@）改了「%@」的星星：1.17 記錄的是 %lld 顆，現在是 %lld 顆。 | An older-version device on the family creator’s Apple ID (device: %1$@) changed “%2$@”’s stars: 1.17 recorded %3$lld, but it’s now %4$lld. | ファミリー作成者のApple ID上の旧バージョンの端末（端末名：%1$@）が「%2$@」さんのほしを変更しました：1.17 の記録では %3$lld こ、現在は %4$lld こです。 |
| 最近套用的變動可能被蓋掉。 | Recently applied changes may have been overwritten. | 最近反映した変動が上書きされた可能性があります。 |
| 保留 %lld | Keep %lld | %lld こを採用 |
| 改成 %lld | Change to %lld | %lld こに戻す |
| 手動輸入… | Enter Manually… | 手動で入力… |
| 星星數 | Star count | ほしの数 |
| 調整「%@」的星星需要家長同意，請輸入家長 PIN。 | Adjusting “%@”’s stars requires parent approval. Please enter the parent PIN. | 「%@」さんのほしを調整するには保護者の確認が必要です。保護者のPINを入力してください。 |
| 家裡有裝置還在使用舊版的點點任務 | A device in your family still runs an older version | ご家族の端末に旧バージョンをお使いのものがあります |
| 「%@」還是舊版的點點任務。小孩的刪除發布之後，那台會立刻永久刪除，包括日記。 | “%@” is still on an older version. Once a child’s deletion is published, that device deletes them permanently right away — including the diary. | 「%@」は旧バージョンのままです。子どもの削除が配信されると、その端末では日記を含めて直ちに完全に削除されます。 |
| 有舊版裝置，發布後會立刻永久刪除。 | An older-version device will delete this permanently as soon as it’s published. | 旧バージョンの端末では、配信と同時に完全に削除されます。 |
| 最後寫入：%@ | Last write: %@ | 最終書き込み：%@ |
| 請把家裡所有裝置更新到最新版。 | Please update every device in your family to the latest version. | ご家族のすべての端末を最新バージョンに更新してください。 |
| 這台「%@」的星星和家庭資料差 %@ 顆，可能是同一個 Apple ID 上還沒更新的裝置加扣的。 | On this device, “%1$@”’s stars differ from the family data by %2$@, possibly changed by a not-yet-updated device on the same Apple ID. | この端末の「%1$@」さんのほしは家族のデータと %2$@ こ違います。同じApple ID上のまだ更新していない端末が増減した可能性があります。 |
| 累積星星差 %@ 顆。 | Total stars differ by %@. | 累計のほしは %2$@ こ違います。 |
| 加進家庭 | Add to Family | 家族のデータに加える |
| 以家庭資料為準 | Use Family Data | 家族のデータに合わせる |
| 有 %lld 筆星星變動來自重新開啟同步之前的世代。這些變動可能已經套用過，再套用可能會重複。 | %lld star changes come from before sync was re-enabled. They may have been applied already; applying again could double-count. | 同期を再開する前の期間からのほしの変動が %lld 件あります。すでに反映済みの可能性があり、再度反映すると二重になるおそれがあります。 |
| 套用 | Apply | 反映する |
| 略過 | Skip | スキップ |
| 全部略過 | Skip All | すべてスキップ |
| 全部套用 | Apply All | すべて反映する |
| 決定這些星星變動需要家長同意，請輸入家長 PIN。 | Deciding on these star changes requires parent approval. Please enter the parent PIN. | これらのほしの変動を決定するには保護者の確認が必要です。保護者のPINを入力してください。 |
| 雲端的同步紀錄被舊版裝置重建過。成員需要重新允許（已全部改回等待允許）；無法確認的星星變動會等你確認，預設不套用。 | The cloud sync record was rebuilt by an older-version device. Members need to be allowed again (all set back to awaiting approval); unverifiable star changes will wait for your confirmation and are skipped by default. | クラウドの同期記録が旧バージョンの端末によって作り直されました。メンバーは再度の許可が必要です（全員が承認待ちに戻りました）。確認できないほしの変動はご確認をお待ちし、既定では反映されません。 |
| 知道了 | Got It | わかりました |
| 「%@」的星星不足以扣完全部變動，已從 0 顆起算。 | “%@” didn’t have enough stars for all changes, so the count starts from 0. | 「%@」さんのほしが足りなかったため、0 こから数え直しました。 |
| 由 %@ 發起 | Started by %@ | %@ が実行しました |

**B4 最近刪除打磨（6）：**

| key | en | ja |
|---|---|---|
| 完整資料存在另一台家長裝置，請在那台裝置復原。 | The full data is on another parent device. Please restore there. | 完全なデータは別の保護者の端末にあります。その端末で復元してください。 |
| 完整資料存在「%@」。在其他裝置上只能看清單。 | The full data is on “%@”. Other devices can only view this list. | 完全なデータは「%@」にあります。他の端末では一覧のみ表示できます。 |
| 這台已刪除；到期後將從全家刪除。 | Already deleted on this device; it will be deleted for the whole family when the delay ends. | この端末では削除済みです。期限が来ると家族全員から削除されます。 |
| 等待決定與剛刪除的小孩，星星數字會暫留在雲端記錄上（最多 30 天），復原時才不會從 0 顆開始。 | For children awaiting a decision or just deleted, their star counts stay on the cloud record (up to 30 days) so a restore doesn’t start from 0. | 決定待ち、または削除直後の子どものほしの数は、復元時に 0 から始まらないよう、クラウドの記録に最長 30 日間残ります。 |
| 家裡如果有還沒更新到 1.16 以上的裝置，那台裝置會立刻永久刪除這個小孩的紀錄，包括日記，無法復原。 | If any device in your family hasn’t updated to 1.16 or later, it will immediately and permanently delete this child’s records — including the diary. This cannot be undone. | ご家族に 1.16 以上へ更新していない端末がある場合、その端末ではこの子の記録が日記を含めて直ちに完全に削除され、元に戻せません。 |
| 匯入的星星差異會作為一筆調整傳給全家。匯入後會立刻同步一次。 | Star differences from the import are sent to the family as an adjustment. A sync runs right after importing. | インポートによるほしの差分は、調整として家族に送られます。インポート後すぐに一度同期します。 |

**B5 隱藏選單（12）：**

| key | en | ja |
|---|---|---|
| 同步實驗室 | Sync Lab | 同期ラボ |
| 開發者選項需要家長同意，請輸入家長 PIN。 | Developer options require parent approval. Please enter the parent PIN. | 開発者向けオプションには保護者の確認が必要です。保護者のPINを入力してください。 |
| 本機開關覆寫 | Local Switch Override | この端末のスイッチ上書き |
| 跟隨遠端開關 | Follow Remote Switch | リモートスイッチに従う |
| 強制開啟 | Force On | 強制オン |
| 強制關閉 | Force Off | 強制オフ |
| 只影響這台裝置的判定，用於 TestFlight 試跑；不影響其他使用者。 | Affects only this device’s decision, for TestFlight trials. Other users are not affected. | この端末の判定にのみ影響します（TestFlightでの試験用）。他のユーザーには影響しません。 |
| 遠端開關狀態 | Remote Switch Status | リモートスイッチの状態 |
| 讀取時間：%@ | Fetched: %@ | 取得時刻：%@ |
| 這一輪的同步路線：%@ | Current sync route: %@ | 現在の同期ルート：%@ |
| 立刻重讀開關 | Re-read Switch Now | スイッチを今すぐ再読込 |
| 從未成功讀取 | Never fetched successfully | 一度も取得できていません |

**B6 隱私說明頁（10）：**

| key | en | ja |
|---|---|---|
| 家庭共同資料與成員送出的修改，存放在 Apple iCloud 的公開資料庫。 | The family’s shared data and members’ submitted changes are stored in Apple iCloud’s public database. | 家族の共有データとメンバーが送信した変更は、Apple iCloud のパブリックデータベースに保存されます。 |
| 成員送出的修改在合併前，以未加密的家庭資料格式存放；知道家庭代碼、且登入 iCloud 的人可以讀取。 | Before merging, members’ submitted changes are stored as unencrypted family data; anyone who knows the family code and is signed in to iCloud can read them. | メンバーが送信した変更は、反映されるまで暗号化されない家族データ形式で保存されます。家族コードを知っていて iCloud にサインインしている人は読み取れます。 |
| 合併完成後，成員記錄會縮成極小的狀態記錄。 | After merging, a member’s record shrinks to a tiny status entry. | 反映が完了すると、メンバーの記録はごく小さな状態記録になります。 |
| 離開家庭或清除裝置時，會刪除自己留在雲端的同步資料；離線時會在下次開啟 App 重試。 | Leaving the family or clearing the device deletes your sync data in the cloud; if offline, it retries next time the app opens. | ファミリーからの退出や端末の消去時には、クラウドに残した同期データを削除します。オフラインの場合は、次回アプリを開いたときに再試行します。 |
| 30 天沒有更新的成員記錄會標成「久未同步」，由建立者決定是否移除。 | Member records not updated for 30 days are marked “inactive”; the creator decides whether to remove them. | 30 日間更新のないメンバー記録は「長期間未同期」と表示され、作成者が外すかどうかを決めます。 |
| 被刪除、等待家長決定的小孩，他的三個星星數字（目前星星、累積星星、更新時間）會留在家庭記錄上，直到家長決定；按「刪除」後最多再保留 30 天，讓 30 天內的復原不會從 0 顆重新開始。這份暫存只有數字、沒有名字。 | For a deleted child awaiting a parent’s decision, three star numbers (current stars, total stars, updated time) stay on the family record until the decision — and up to 30 more days after “Delete”, so a restore within 30 days doesn’t start from 0. This holds numbers only, no names. | 削除され保護者の決定を待っている子どもについては、3つのほしの数値（現在のほし、累計のほし、更新時刻）が決定まで家族の記録に残ります。「削除」後も最長 30 日間保持され、30 日以内の復元が 0 こから始まらないようにします。この一時保存は数値のみで、名前は含まれません。 |
| 刪除紀錄會包含執行偵測的裝置名稱，方便你找到存有完整資料的那台裝置。 | Deletion records include the detecting device’s name, so you can find the device that holds the full data. | 削除記録には検出した端末の名前が含まれ、完全なデータを保持している端末を見つけやすくなります。 |
| 被刪項目的完整內容只存在偵測到刪除的那台裝置，不上傳雲端，30 天後自動清除；雲端只留種類、標題、時間與暱稱的摘要。 | The full content of deleted items stays only on the device that detected the deletion — never uploaded — and is cleared after 30 days. The cloud keeps only a summary: kind, title, time, and nickname. | 削除された項目の完全な内容は、削除を検出した端末にのみ保存され、クラウドにはアップロードされず、30 日後に自動で消去されます。クラウドには種類・名称・時刻・ニックネームの概要のみが残ります。 |
| 成員的暱稱由成員自己填寫，會和修改一起存放在雲端。 | Member nicknames are chosen by members themselves and stored in the cloud with their changes. | メンバーのニックネームはメンバー自身が設定し、変更と一緒にクラウドに保存されます。 |
| 想進一步了解，請見 App 的隱私權政策。 | For more details, see the app’s privacy policy. | 詳しくはアプリのプライバシーポリシーをご覧ください。 |

**B7 其他（16）：** 已被移出頁的「已被移出（保留離線副本）」設定列、匯入確認的兩處補句（已列 B4）、「另一台家長裝置」、starsClamped 橫幅（已列 B3）、隱藏選單診斷字（verdict 三態顯示「可信／不可信／無法驗證」＝3 條）、「等待允許」徽章、「同步暫停中」等散件。實作時以本表精神補齊，全部進 catalog。

**數量**：表 A 51 條（LegacyChangeScanner 去重後 14）＋表 B 約 112 條 ≈ **163 條**，三語各一（en 的複數用 `%#@…@` plural rule 者 2 條：成員數、`%lld member(s)`）。

---

## 7. 風險與既有測試影響（任務 7）

**風險：**

| # | 風險 | 緩解 |
|---|---|---|
| R1 | `runSyncCheck` 加 `sync(...)`（§3.1）讓 1.16 家庭的手動檢查多跑一輪家庭快照同步 | 該輪與回前景那輪完全同構（同一支既有 API），且 `requestMemberDiscovery` 包在 `creatorRoster != nil` 內。保守版：連 `sync` 也包進去。CI 用 `CloudKitSyncServiceBehaviourTests` 的呼叫序列斷言把「開關關閉時的 CloudKit 呼叫」釘住 |
| R2 | `SelfWrittenStars` 判錯方向：把別台的值誤判成自己寫的 → 靜默蓋掉（F18 復發） | 三元組全等（含 starsUpdatedAt 時鐘）才算；negative 釘點測試（§2.2）：1.16 鏡射情境必須出卡片 |
| R3 | roster 決定佇列不持久化：App 被殺掉決定丟失 | 可接受：UI 顯示「還沒送出」，家長重按一次；持久化反而要處理 PIN 憑證不可持久的矛盾 |
| R4 | `vaultDeviceName` 進公開紀錄（隱私面積 +1 欄位） | 與既有 `deviceName`／label 同級；隱私頁照實寫（§5）；欄位 optional，舊資料退回「另一台家長裝置」 |
| R5 | 匯入記 `import:` 事件（§3.2）改變已啟用裝置的匯入行為：δ 算錯會加錯星 | recorder 未啟用時 no-op（1.16 不變）；δ 只在「值有變」時記；性質測試已含 `adj:` 同型事件的套用路徑；補單元測試「匯入含星星差異 → 事件 δ 正確、雙路線收斂」 |
| R6 | 舊版覆寫卡的 `LegacyOverwriteStore` 沒清乾淨 → 卡片殭屍 | 家庭清除／離開時隨 `clearLocalSyncState` 清；30 天修剪 |
| R7 | §6 fullScreenCover 掛 ParentTabView：家長正在編輯時彈出打斷 | 只在 onAppear／onChange 觸發＋本 session dismiss 後不再自動彈；設定頁常駐入口兜底 |
| R8 | 新增 163 條 key 的 ja/en 品質 | 表 B 全文在本設計文件先審；上件前跑三語截圖（驗收） |
| R9 | 成員刪小孩警語只掛成員路線：建立者端刪小孩發布同樣會讓 1.13 硬刪，但沒加警語 | 1.16 既有行為與文案不動（鐵則 1 優先）；§5.5 緩解 4 的「舊版裝置」提示在建立者端由 §2.1 的清單補位 |

**既有測試影響（1,214 支）：**

- **原始碼比對類**（MemberRouteTests／CreatorRouteTests／RecentDeletionsModelTests 的禁字檢查）：本 PR 不在成員路線加 `saveFamilyRecord`／`return true`，不在復原路徑加 `StarEventRecorder`；`performMemberSync`／`performCreatorSync` 的修改限於：設 `memberRosterStatus`、消化 `pendingDiscoveryTrigger`、`pendingRosterDecisions`、SelfWrittenStars 判定（在 `recalculateLocalStars`／`applyStarsToLocalStore` 內）。提交前逐條跑這三組。
- **行為序列類**（`CloudKitSyncServiceBehaviourTests` 的四 key／呼叫序列斷言）：`runSyncCheck` 的變更不進 service；service 端新增欄位不影響 legacy 序列。
- **§4.8 相關**（PR4／PR6a 的 unexplained 測試）：`isUnexplained` 純函式不動；SelfWrittenStars 是外掛判定，既有測試不改仍應綠；新增測試覆蓋自翻與 F18 負向。
- **文案類**：`RecentDeletionsView` 靜態函式（kindLabel／heldText／decisionText）簽名不動；B5-1 改 `.unavailable` 顯示邏輯會動 `RecentDeletionRows.state` 的輸入（`Input` 加 2 欄位有預設值，既有測試不用改建構）。`FamilyUploadStatusTests`、`VisualStyleTests` 不受影響。
- **xcstrings**：加 key 不影響任何測試（無 key 掃描測試）；`BuiltinKeyTests` 只管內建任務 key。
- **新增測試（估 25–35 支）**：FamilyMembersView 決定佇列（enqueue→consume→失敗保留）；trigger 消化（manualSync 不受節流、用後清除）；`RecentDeletionRows` 的 held-自己刪掉／vaultDeviceName 顯示／familyName 空字串釘點；SelfWrittenStars 自翻＋F18 負向；import 事件 δ；LegacyOverwriteStore 生命週期；四張卡的 PIN 閘（UI 邏輯以 model 層測）；§3.3 的［保留］同輪事件端對端補洞（若 8810ce3 測試未覆蓋事件同輪套用）。

---

## 8. 驗收清單（對照 §12 第 7 列）

1. 三語截圖：家庭成員頁（pending/active/stale/外流）、§6 檢視、已被移出頁、最近刪除六態、四種確認卡、隱藏選單、隱私頁 —— zh-Hant/en/ja × candy/storybook/classic。
2. 家長 PIN 點全數驗證：允許／不允許／移除／重新允許／§6 進入與開始／復原／撤銷／舊版覆寫三鈕／§4.8 兩鈕／舊世代套用與略過／已被移出頁兩出口／隱藏選單。
3. VoiceOver：所有新卡片有 label；橫幅可聚焦；成員列讀出狀態徽章。
4. §4.8 旗標自翻：`SelfWrittenStars` 出處判定的正向（自己寫的→採 canonical、不出卡）與負向（F18 鏡射→出卡）測試皆綠；**「沒有待套用事件就清旗標」的寫法必然翻紅**。
5. 開關關閉煙霧測試：關閉狀態下走遍設定頁／總覽／刪小孩／匯入，畫面與 1.16 截圖逐像素一致（classic）；`creatorRoster == nil`、無任何新列。
6. 交接三項：(1) `.manualSync`／`.memberScreen` 接通且不受 10 分鐘節流（測試）；(2) 匯入後一輪同步觸發＋import 事件 δ 測試；(3) 規格 §12 第 7 列第 (3) 項標記為已由 6a/6b 蓋掉（引用本文件 §3.3）。
