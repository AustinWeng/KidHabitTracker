# 1.17.1 熱修根因分析（2026-10-30）

> 使用者回報：同事主要在手機集點、iPad 沒在用；更新到 1.17 後手機的星星不見了，疑似被同步成 iPad 的狀態；想手動加回去但「最多只能加 5 點」。
> 以下兩節是分析 agent（Fable 5.1 與 Opus 5.5）對 main c09776b（1.17.0 build 11）的唯讀程式碼分析，行號以該 commit 為準；修法見 PR 與 `WHATS_NEW_1.17.1.md`。

---

# 第一節：星星為什麼消失


路徑一律相對 `KidHabitTracker/`；行號為 c09776b。

## 結論（單一最可能解釋，信心：中高）
**H1 成立**：手機是「用代碼加入」的成員裝置（或其 Apple ID ≠ 釘住的建立者），1.16 期間加的星只在本機；升 1.17 後家長進家長區被自動帶進 §6 檢視，輸入 PIN、按「我知道了，開始雙向同步」後，`applyCanonicalWins` 把小孩星星整筆改成 canonical（＝建立者裝置上次發布的舊值）。這條路徑**不是靜默發生**，但畫面沒有「保留這台星星」的選項，家長只能全收或維持單向。
要跟使用者確認：(1) 家庭當初在哪台、哪個 Apple ID 建立？手機是「建立新家庭」還是「輸入家庭代碼加入」？兩台是否同一 Apple ID？(2) 更新後手機是否出現過全螢幕「開始雙向同步之前」、輸入 PIN 並按了開始？設定 → 資料管理 → 雙向同步前的備份裡有沒有檔案？（有檔＝走過 §6）

## H1 手機是加入的那台 — **可能**（與描述完全吻合）
- 成員路線前提：記錄上 `extSyncState.on`（只有 1.17 建立者寫得出）且 build ≥ minBuild（`Services/FamilyCloud/AppConfigSwitch.swift:138-147`）；建立者已有 extEpoch＋名單，否則 `memberWaitingForCreatorUpgrade`、不做 §6（`Services/CloudKitSyncService.swift:1281-1285`）。**所以建立者裝置必須已開過 1.17 build ≥ 4**。
- (d) 未按啟用時行為＝1.16：`performMemberSync` ③ 是 1.16 原樣 `mergeRemote`（`:1301`），星星依 `starsUpdatedAt` 仲裁、本機較新保留（`Services/SnapshotMergeService.swift:942-944`）；接著 `memberNeedsActivationReview = true` 並 return（`:1357-1364`），不寫任何東西。`.canonicalWins` 全 repo 唯一呼叫點是 `MemberActivationFlow.swift:454`。
- (b) 不會無聲自動：`ParentTabView.swift:126-137` 家長一進家長區自動跳全螢幕；`prepare` 掃描有 `starDiffs`（任一小孩 currentStars 或 totalStarsEarned 不同即列，`LegacyChangeScanner.swift:223-235`）→ report 非空 → `.locked` 等 PIN（`MemberActivationFlow.swift:408-412`）；只有 report 全空才自動啟用（`:408-409`）。
- (a) 移除範圍（`SnapshotMergeService.swift:636-777` canonicalWinsMerge）：兩邊都有的小孩**整筆取 canonical 含星星群組與時鐘**（`:657`、`:665-676`，apply 寫入 `:1732-1738`）；本機多的兌換硬刪（`:716-728`）；任務實例不刪但狀態退回 canonical（`:699-709`）；只在這台的小孩保留（§6.3）。
- (c) 文案：首段「下面這些修改會從這台移除」（`Views/Parent/MemberActivationView.swift:345`）；星星區寫兩個數字「X：這台 42 顆，家庭資料 37 顆」（`:444`），**沒有「星星會變少」字樣**；按鈕只有「先匯出備份／我知道了，開始雙向同步／暫時不要，維持單向」（`:560-579`），**沒有保留或部分選擇**。

## H2 角色誤判 — **條件成立才可能**（機率低）
- 判定純看釘住值與記錄建立者（`FamilySyncRoute.swift:42-51`），不看 `familyRole`（`:34-35`）。沒釘住 → `.waitingForPin`，先釘再判（`:44`；每次成功讀記錄 `pinIfAbsent`，`CloudKitSyncService.swift:631`、`:2696-2701`；之後不改 `FamilyMembership.swift:135-141`）。所以「舊家庭沒釘住」本身不會誤判。
- 真正建立者被判 member 的唯一條件：記錄的 creatorUserRecordID ≠ 手機現在登入的 Apple ID。情境：(i) 記錄曾被別的 Apple ID 新建／重建——Production `_icloud`＝Create（`FAMILY_DELETE_1.16_SPEC.md:29`），1.13 以前客戶端遇 unknownItem 直接建（`CloudKitSyncService.swift:2606-2608` 註解）、2026-09-19 02:04–12:21 曾是 Write（`FAMILY_DELETE_1.16_SPEC.md:405`）；(ii) 手機換過 iCloud 帳號。釘住值與記錄不一致則 `.haltedPinMismatch`＝1.16 行為、不會 §6（`FamilySyncRoute.swift:50`）。

## H3 同 Apple ID 兩台 — **不可能**（1.17 程式碼未找到此路徑）
- 同 Apple ID 的兩台都走建立者路線（`__defaultOwner__` 解析成 me，`FamilyMembership.swift:103-110`；`FamilySyncRoute.swift:45-48`），§6 只在成員路線（`CloudKitSyncService.swift:1357`）。
- 建立者路線寫本機星星只在 `CreatorPublisher.swift:280-313`：本機時鐘較新且值對不上 → `isUnexplained`（`StarEventLedger.swift:832-838`）→ **不覆蓋**、記旗標、30 分鐘＋2 輪後出卡片（`:841-845`）；覆蓋只在家長按［以家庭資料為準］（`CloudKitSyncService.swift:1182-1193`）。
- 1.16 路線結算 `finishLegacyRewrites`（`:1955-1980`）只針對這台自己的扣退事件。`starsUpdatedAt` 寫入點全是 PointsService／合併／帳本，**未在程式碼找到 migration 或 backfill 動它**。iPad 鏡射舊值蓋掉手機屬私有庫欄位層級 LWW，是 1.16 既有風險；1.17 反而會以卡片攔住。

## H4 其他路徑
- `ICloudImportGate` 只在 store 為空才等待（`Services/ICloudImportGate.swift:40-48`），不清資料 → 不可能。
- `DeviceLocalWipe` 只由使用者在被移出／已刪除／清除這台頁面按下才 arm（`Views/Launch/RemovedFromFamilyView.swift:206`、`FamilyDeletedView.swift:333`、`SettingsView.swift:1357-1364`）→ 不可能自動。
- `PendingChildDeletions` 只隱藏整個小孩，且只在收到 profile tombstone（`App/KidHabitTrackerApp.swift:565`）；使用者描述是星星變少非小孩消失 → 不符。
- **§4.8 確認卡［以家庭資料為準］**（`Views/Parent/SyncConfirmationCardsView.swift:207-245`）：`addableDelta` 為 nil 時它是主要按鈕（`:225`、`:244`），按下即覆寫成 canonical（`CloudKitSyncService.swift:1182-1193`）→ 條件成立才可能，仍需家長按。
- 成員啟用後每輪 `recalculateLocalStars` 把本機改成 canonical＋自己待套用事件（`:2098-2206`）；事件被建立者「略過」或 90 天過期會回退——設計行為，需建立者端動作。

## 備份檔與還原
- 目錄 `Application Support/PreActivationBackup/`，檔名 `<code>-<yyyyMMdd-HHmmss>.json`（`MemberActivationFlow.swift:30-44`）；內容＝`SettingsView.familyExportData` 完整 `FamilySnapshotData`（小孩星星三欄、範本、獎勵、實例、兌換、約定、成長、tombstones；不含日記照片；`hiddenChildIds: []`，`SettingsView.swift:1646-1651`、`MemberActivationFlow.swift:536-548`）。
- 既有入口：設定 → 資料管理 → 雙向同步前的備份（`TwoWaySyncSettingsViews.swift:366-376`）**只能分享**；說明文字指引用「匯入家庭資料」選這個檔。匯入走 standard `mergeRemote`（`SettingsView.swift:1734`）：備份的 `starsUpdatedAt` 比對齊後的 canonical 時鐘新 → 備份星星贏；啟用後匯入會把差額記成 `import:` 事件送建立者（`:1732-1736`、`StarEventRecorder.swift:504`、`ImportStarDeltaTests`）。**沒有一鍵還原**。現場救援順序必須是「先完成啟用、再匯入備份」，啟用前匯入會再被對齊掉；副作用：捨棄過的範本／獎勵會一併合併回本機（捨棄清單仍擋上傳）；建立者裝置要再開 App 同步一次事件才進 canonical。
- 「一次最多加 5 點」：程式碼**沒有手動加星功能**；`in: 1...5` 只在「每日完成獎勵額外星數」（`SettingsView.swift:3662`），使用者多半是靠它或任務點數補星。

## 測試與實測覆蓋
- 單元：`CanonicalWinsTests.swift:582-608`（本機 42 → canonical 37）、`:865-901`；`LegacyChangeScannerTests.swift:101`；`TwoAppleIDFriendScenarioTests.swift:509-542`（啟用前提交退回 pending，未斷言星星）。`MemberActivationTests` 的差異素材是獎勵，無以星星差為主的啟用測試。
- 實測 `TWO_PHONE_TEST_1.17.md`：1-3／2-3 的星星差方向是「這台 0、家庭 4」（成員少、canonical 多，`:497`、`:537`），預期啟用後對齊成 4；**「成員本機多、canonical 少」方向只在 §1.5 文字承認會被移除（`:100`、`:103`），沒有實測步驟**。預期結果＝對齊 canonical（星星變少），屬設計行為（SPEC §6.2「星星設為 canonical 的值」）。

## 修法方向（風險由低到高；皆不動 Production schema）
1. **§6 星星差補送**（建議的 1.17.1 主修）：`activate` ④ 對每個 starDiff 加一筆 `adj:`（或 `legacy:`）事件 dCur＝local−canonical、ep＝目前世代，放進 `activationEvents` 的結果（`MemberActivationFlow.swift:472-475`；事件型別已存在 `StarEventLedger.swift:217`），建立者照一般事件套用；畫面提供「保留這台的星星」勾選與明確「42 → 37」文案。動 `MemberActivationFlow.swift`、`MemberActivationView.swift`、`LegacyChangeScanner.swift`（StarDiffItem 帶 delta）＋測試。相容性：成員只在建立者已 1.17 時啟用，1.13/1.16 建立者走不到；重複加星風險極低（成員 1.16 期間寫不回）。
2. **備份一鍵還原星星**：`PreActivationBackupsView` 加「還原這份備份的星星」，讀 JSON 算 delta 記 `import:` 事件（重用 `FamilyImportStarDelta`），只動星星不動其他實體。動 `TwoWaySyncSettingsViews.swift`、`StarEventRecorder.swift`。給已經出事的使用者用。
3. **純文案護欄**：星星區預設展開、寫「這台的星星會從 42 變成 37」、開始前二次確認。最低風險但不修根因。
4. 不建議：改 canonicalWins 讓星星走 starsUpdatedAt 仲裁——下一輪 `recalculateLocalStars` 會判成 §4.8 差異出卡片，且星仍傳不回建立者。

---

# 第二節：「最多 5 點」是什麼、建立者裝置不開時會怎樣、有哪些復原路徑

（Opus 5.5 agent 分析，2026-10-30；基準 main c09776b＝1.17.0 build 11。只讀程式碼，沒有實機驗證。路徑省略 `KidHabitTracker/`；`FC/` 代表 `Services/FamilyCloud/`。）

## A. 家長能讓星星增加的入口
| 入口 | 上限／限制 | 位置 |
|---|---|---|
| 任務核准 | 每題 1/2/3 星，由難度決定；連續加成 +1/+2/+3，單題最多 6 星；部分完成給 max(1, 基礎/2) | Models/Enums.swift:74-80、Views/Parent/TaskManagementView.swift:866,1096、Services/PointsService.swift:16-21,41-50 |
| 每日完成獎勵「額外獎勵星數」 | `Stepper … in: 1...5`；預設關閉、1 星；每人每天一次且當天任務全完成 | Views/Parent/SettingsView.swift:3659-3664、Models/Family.swift:26-29、PointsService.swift:109-140 |
| 改額外獎勵星數時補差額 | 只調整今天已發的那一筆，最多到 5 | SettingsView.swift:3677-3683、PointsService.swift:155-201 |
| 約定的補救任務 | 賺回 1–20 但夾到實扣星數；扣星 ≤ min(20, 今日剩餘額度)，額度預設 5（1–10）；淨額 ≤ 0 | AgreementSheetView.swift:86-88,190-205,229,659-677、SettingsView.swift:3730-3736、Family.swift:34-37、PointsService.swift:239-258 |
| 撤銷約定 | 退回 remainingStars，淨額 0 | PointsService.swift:266-282 |
| 拒絕兌換時退回 | 退回 pointsSpent（獎勵價 1–9999） | RewardManagementView.swift:146-165,642 |
| 確認卡［改成 N］／［手動輸入…］ | 目標值 ≥ 0 無上限，記 `adj:` 事件；**只在偵測到舊版覆寫或無法解釋差異時出現** | SyncConfirmationCardsView.swift:70-92,106-121、CloudKitSyncService.swift:1118-1158 |
| 匯入家庭資料 | 整份合併；星星以 starsUpdatedAt 較新者為準，差額記 `import:` 事件 | SettingsView.swift:1688-1736、FC/StarEventRecorder.swift:566-590 |

ApprovalQueueView.swift:620 的 `min(task.maxPoints, 5)` 只限制畫 5 顆星圖示，不是加星上限。

**判定**：全 App 唯一上限 5 的加星控制項是設定頁「每日完成獎勵 → 額外獎勵星數」`Stepper(in: 1...5)`（SettingsView.swift:3659-3662）。次要候選「約定＋補救」看似 +5 但淨額 0。**程式碼沒有「家長直接調整星星總數」功能**；SyncConfirmationCardsView.swift:225 文案卻請家長「再手動調整星星」，指向不存在的功能。

**加「星星校正」要動**：EditChildView（SettingsView.swift:2356）加一列接 ParentPINGateSheet.swift:16；PointsService 新增 `adjustStars(child:dCur:dTot:)` 照 :217-230 寫法（先 `record(writing: child, { StarEvent.general(src: StarEventSource.adjustment(), …) }) != .failed` 再改值＋`starsUpdatedAt = Date()`），src 沿用 `adj:`（FC/StarEventLedger.swift:215-217，每次新 id、要防連點）；StarEventRecorder 不用改（未啟用回 `.notRecording`，FC/StarEventRecorder.swift:264-270,322-327）；SnapshotMergeService／建立者 ledger 不用改（`adj:` 當一般事件加總後夾 0，StarEventLedger.swift:779-800；成員快照星星群組被中和 FC/MemberMergeGate.swift:436-437）；快照 schema 不加欄位（事件在成員記錄 starEventsJSON，1.13/1.16 只看合併後值）；測試 `KidHabitTrackerTests/FamilyCloud/StarEventRecorderTests.swift:911-914` 規定 PointsService 恰有 8 個 `record(writing: child, {`，要改 9。

## B. 建立家庭的裝置（iPad）一直不開 App 時
1. **iPad 從沒開過 1.17**：記錄無 extSyncState，effectiveOn=false（FC/AppConfigSwitch.swift:145），手機走 `.legacy`（FC/FamilySyncRoute.swift:42）＝1.16 行為（星星時鐘較新者勝 SnapshotMergeService.swift:942-944；寫回被拒）；設定頁顯示「建立家庭的那支手機更新到最新版後，才能開始雙向同步」（SettingsView.swift:3574-3575）。此路線星星**不會**被蓋回、§6 不會發生。星星被清掉＝iPad（或同 Apple ID 他機）至少用 1.17 開過一次。同 Apple ID 則手機自己走建立者路線（FamilySyncRoute.swift:34-35,45-48）。
2. **iPad 開過一次後不再開**：手機走成員路線（CloudKitSyncService.swift:1268-1470）；§6 有星差即鎖住要 PIN、列「這台 N 顆，家庭資料 M 顆」；按「我知道了，開始雙向同步」才備份＋canonicalWins（FC/MemberActivationFlow.swift:408-412,437-457；MemberActivationView.swift:113-118,439-448,571）。之後每輪 ⑥a 把星星重算成「canonical＋這台未套用事件」，時鐘沿用 canonical（CloudKitSyncService.swift:2099-2209、StarEventLedger.swift:820-824）。名單 pending 時手機照記事件（FC/MemberRecordStore.swift:746-750），建立者端不合併也不收（MemberMergeGate.swift:374-383）。
3. **時效**：60 天只擋建立者吸收成員 dataJSON，事件照收（MemberMergeGate.swift:142-143,408-411）。成員端事件 90 天過期：outbox 移到 expired（FC/StarEventOutbox.swift:94-96,228-240、CloudKitSyncService.swift:1986-1988），顯示接受窗口 90 天（FC/FamilyRecordExtras.swift:438-440,503-505；StarEventLedger.swift:664-666）→ iPad 不開，手機 90 天前賺的星星會逐日從顯示消失，只留「有 N 筆星星變動超過 90 天沒能傳回」（TwoWaySyncSettingsViews.swift:202-207）。過期事件仍留在成員記錄 starEventsJSON（MemberRecordStore.swift:728-741），iPad 日後開啟可能又被套用——要實測。
4. **提示**：只有設定頁同步卡文字（SettingsView.swift:3580-3585），不隨等待天數變化，總覽無橫幅；iPad 端等待允許的成員只在設定「家庭成員」列有提示點（SettingsView.swift:3350-3368）。
5. **iPad 在手邊**：iPad 開 1.17 第一輪寫開關再自動補跑（CloudKitSyncService.swift:799）；新成員靠發現查詢（10 分鐘一次 FC/FamilyRoster.swift:421-422；開「家庭成員」頁不受限 CloudKitSyncService.swift:165,1105-1108）；要按［允許］＋PIN（FamilyMembersView.swift:170-210、CloudKitSyncService.swift:1092-1095）。**合併只套用手機啟用後的事件**（MemberMergeGate.swift:436-437），§6 被改掉的舊星星不會自己回來。

### 復原路徑
| 路徑 | 狀態 | 說明 |
|---|---|---|
| 啟用前備份檔 | 現有可用 | `Application Support/PreActivationBackup/<家庭代碼>-<yyyyMMdd-HHmmss>.json`，與匯出家庭資料同格式（FC/MemberActivationFlow.swift:29-56,535-547；SettingsView.swift:1646-1651）；「設定 → 資料管理 → 雙向同步前的備份」只能分享（TwoWaySyncSettingsViews.swift:366-447）；清除裝置不刪它（DeviceLocalWipe.swift:155-158；FC/MemberDeparture.swift:126-152） |
| 手機上「匯入家庭資料」選備份 | 現有但多半沒用 | 星星以時鐘較新者為準（SettingsView.swift:1733 → SnapshotMergeService.swift:942-944）；canonicalWins 已把手機時鐘改成 iPad 舊時鐘（:1732-1738），只有啟用後完全沒加扣過星才會贏；她之後有集點／試加 5 星，手機時鐘必較新 |
| 備份分享到 iPad、在 iPad 匯入 | 現有可用、需實測 | iPad 時鐘比備份舊 → 備份贏；差額記 `import:` 事件由建立者套用發布（StarEventRecorder.swift:566-590） |
| 確認卡［手動輸入］ | 用不到 | 只在偵測到覆寫／無法解釋差異時出現 |
| 最近刪除／DataSeeder | 用不到 | 不改星星（FC/RecentDeletions.swift:27；DataSeeder.swift:285） |
| 離開家庭並清除 → 建新家庭 → 匯入備份 | 現有、副作用大 | SettingsView.swift:1124-1137,1160-1165；代碼換新、與 iPad 斷開、小孩可能重複 |
| 接手建立者／以本機為準重設／啟用後退回單向 | 要新寫 | 程式碼沒有；「暫時不要」只在 §6 當下（MemberActivationFlow.swift:430-432） |
| 同步實驗室 | 一般使用者不能用 | TestFlight/Xcode 且 Apple ID 在允許名單（FC/AppConfigSwitch.swift:503-523；CloudKitSyncService.swift:2777-2789） |

## 建議的最小熱修（1.17.1）
1. 星星校正（A 節）；2. SyncConfirmationCardsView.swift:225 文案接到新入口；3. 成員等合併超過 N 天在總覽顯示提示、建立者總覽對等待允許成員顯示橫幅；4. 另開案：接手建立者／以本機為準；建立者長期不開時 90 天過期行為。
給同事不用等熱修的做法：iPad 在手邊就開 1.17 並允許手機，再把手機備份分享到 iPad、在 iPad 匯入（先用測試機實測）。
