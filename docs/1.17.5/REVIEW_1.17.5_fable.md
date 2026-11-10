# 點點任務 1.17.5 (15) 整體 code review（Fable 5.1，2026-11-10）

**結論一句話**：1.17.5 (15) 在它修的範圍內（同事案例的重複範本／獎勵）是穩的，全量單元測試 1,885 支 0 失敗；但整個 codebase 這一輪審出 **7 條阻擋級**（4 條會讓星星數字錯——其中一條是連勝被永久毒化、2 條會讓已刪除或封存的東西影響活資料、1 條 PIN 側門），全部經指揮官逐行複核成立，建議開一個 1.17.6 修正版一次處理。

---

## 1. 審查對象與方法

| 項目 | 內容 |
|---|---|
| 基準 | GitHub `AustinWeng/KidHabitTracker` `main` **0c535d7**（PR #18 合併後，等於 App Store 1.17.5 (15) 的原始碼）；分離 worktree `~/Library/Caches/claude-kht/review-1175/`，審查期間零修改 |
| 規模 | Swift 共 144,224 行：App 程式 82k（Services 34.8k、Views 41.9k、Models 2.1k、Utilities 1.9k、App 1.0k）、測試 62k |
| 方式 | 依 COMMON.md 分工，派 **7 個 fresh Fable 5.1 agent** 各審一個區塊（唯讀靜態、不跑 build、不改檔），每個 agent 拿到 5 項逐項檢查清單＋固定回報合約；審查者沒有看過實作過程敘述。指揮官（本 session 的 Fable）對每一條阻擋級都回到原始碼逐行複核 |
| 佐證 | `xcodegen generate` 後 `git status` 乾淨（xcodeproj 與 project.yml 同步）；全量 `xcodebuild test`（iPhone Air，略過需真實錄音硬體的 `DiaryRecorderServiceTests`）：**Executed 1885 tests, 2 skipped, 0 failures, TEST SUCCEEDED**，與出貨前數字一致 |
| 分區報告 | `docs/1.17.5/review/{A_sync_engine,B1_familycloud_creator,B2_familycloud_member,C_dedupe_scheduler,D_parent_launch,E_child_points,F_diary_travel_growth}.md`（每份含逐項檢查「期望／實際」、疑點信心、讀過的行數範圍） |

### 1.1 區塊切分與判定總表

| 區塊 | 範圍 | 判定 | 阻擋 | 疑點 | 建議 |
|---|---|---|---|---|---|
| A | 同步快照引擎 `SnapshotMergeService`、`CloudKitSyncService`、身分與等待頁服務、Models | **FAIL** | 2 | 5 | 6 |
| B1 | `Services/FamilyCloud/` 建立者側（發布、刪除紀錄、遠端開關、舊版相容） | **FAIL** | 1 | 3 | 5 |
| B2 | `Services/FamilyCloud/` 成員側（星星事件帳本、啟用、離開）＋對應 UI | PASS | 0 | 4 | 8 |
| C | 1.17.4／1.17.5 去重工具、排程、點數、種子＋兩張卡 | **FAIL** | 2 | 4 | 8 |
| D | App 啟動、身分與等待頁、家長端 Views、PIN 守門 | **FAIL** | 1 | 4 | 11 |
| E | 小孩端 Views、點數／排程／連勝／成就／約定／通知 | **FAIL** | 1 | 6 | 8 |
| F | 日記、旅遊與 TravelShare、成長 | PASS | 0 | 4 | 12 |

---

## 2. 阻擋級（7 條，指揮官逐行複核全部成立）

編號沿用分區報告；「複核」是指揮官自己讀原始碼後的判斷。

### 2.1 星星數字會錯的四條

**A-P1-2　星星時鐘單側為 nil 時退回 profile 的 updatedAt，沒給過星的那台改個頭像就贏走整組星星**
- 位置：`Services/SnapshotMergeService.swift:962-964`、`:1766`；`Models/UserProfile.swift:36`（新建小孩 `starsUpdatedAt = nil`）。
- 情境：A 建小孩（starsUpdatedAt nil）→ B 給 3 顆（B 的時鐘 10:00）→ A 沒同步期間改頭像（profile updatedAt 10:05）→ A 同步：nil 退回 10:05 > 10:00 → A 以 0 顆贏 → 上傳 → B 下一輪也變 0。兩台同時歸零、沒有提示。
- 影響範圍：雙向開關未生效的家庭（1.16 路線；規格 §7.1 出貨時 `memberSyncEnabled = 0`、預設關）與任何 `starsUpdatedAt` 仍為 nil 的小孩列。雙向路線有 ledger 基準，不會由此遺失。
- 複核：`lStarsClock = l.starsUpdatedAt ?? l.updatedAt ?? distantPast` 連同註解「nil falls back to that side's profile updatedAt (pre-1.8 semantics)」都在；匯出端（`SnapshotSchema.swift:477`）原樣帶 nil。這是設計時沒想到的反向案例，既有測試只測「遠端明確時鐘較新」那一向。
- 修法方向：一側非 nil 就直接贏，兩側都 nil 才退回 profile 時鐘；或新建與 apply 時把 nil 初始化成 createdAt。`ChildSnapCollapse.starsClock`（:20、:62）要同步改。

**B1-P1-1　建立者發布的衝突重試只換 record 不重判開關，kill switch 關閉那一輪同 Apple ID 的另一台會把 outbox 再套一次**
- 位置：`Services/FamilyCloud/CreatorPublisher.swift:132-139`（serverRecordChanged 只 `record = fresher` 回迴圈頂）、`:112`（`CreatorServerState` 不看 `syncState.on`）；對照 `Services/CloudKitSyncService.swift:2148-2182`（關閉那一輪「交代不出來的小孩照 1.16 上傳、不結算」）、`:946-954`（`effectiveOn` 整輪只在開頭判一次）。
- 情境：同 Apple ID 兩台建立者 A、B 雙向開著；B 本機 +3 進 outbox、鏡射到 A；Austin 把 `memberSyncEnabled` 改 0；A 先回前景走 1.16 路線＋寫「關」，+3 以 LWW 進 dataJSON（A 裡沒有 B 的事件 id）；B 快取仍是「開」走建立者路線，條件寫入輸給 A → 重試拿到「已關、含 +3」的記錄 → planner 以它為基準再套 B 的 outbox → 多 3 顆，寫入成功、沒有卡片。
- 複核：重試分支確實只換 record；`noteFamilySyncGate` 每輪算一次 `effectiveOn`。機率低（要兩台同 Apple ID 建立者＋kill switch 當下＋幾秒窗口），但 kill switch 正是出事時才會按。
- 修法方向：重試分支看到較新記錄 `extras.syncState?.on == false` 且這一輪不寫開，就丟 `.stopped`，下一輪照 1.16 走；補 `setConflicts(1, serverFields: [extSyncState: off])` 的測試。

**C-P1-2　同步確認卡的兩個星星動作用 `allProfiles.first(where:)` 取小孩列，合併後殘留的孤兒列會被選中**
- 位置：`Views/Parent/SyncConfirmationCardsView.swift:403`、`:431-432`、`:436-438`；`Services/CloudKitSyncService.swift:1239`（`addUnexplainedDiffToFamily`）、`:1262`（`adoptCanonicalStars`）。
- 情境：同 Apple ID 的 iPad 用代碼加入後建了小孩 J，鏡射再帶來原列 O；家長合併，保留 O、J 變孤兒（`family = nil`，第二階段預設關＝永遠留著）。之後出現 §4.8「星星對不上」卡：［以家庭資料為準］寫到 J、O 不動、卡消失（靜默失效）；［加進家庭］用 J 的舊星星算差額、記錯事件、傳到全家。
- 複核：`Models/UserProfile+Live.swift` 檔頭明寫「所有拿 id 找那一列的地方一律走 `liveRow`」，這三處漏改；`testScreensUseLiveHelpers` 的掃描清單沒有這個檔。只在曾開過雙向的家庭會出現這張卡。
- 修法方向：三處改 `profiles.liveRow(id:)`；掃描測試加上 `SyncConfirmationCardsView.swift`。

**E-P1-1　撤銷約定把補救任務標 expired 不刪，排程日索引把它算成「那天有排任務」且永遠不算完成，那一天永久判漏做**
- 位置：`Views/Parent/AgreementSheetView.swift:800`（標 `.expired`）；`Services/TaskSchedulerService.swift:350-351`（`makeups = child.makeupInstances` 不分狀態進 `byDay`）、`:363-372`（`isComplete` 要 `allSatisfy isCompleted`）、`:296-298`（`isCompleted` 只認 approved／partial）；`Services/PointsService.swift:389`（`updateStreak` 遇到未完成日 `broken = true`）、`Models/StreakRecord.swift:23`（`effectiveStreak` 歸零）。
- 情境：家長記一筆約定（含補救任務）後撤銷 → 補救實例留著、狀態 expired → 建立日在索引裡「有排、未完成」→ 連勝重置、`effectiveStreak` 歸零、之後的 streakBonus 少 1～3 顆／任務；平日限定排程的週末原本中性，也會被毒化。
- 複核：三段程式都在；`isCompleted` 不含 `.expired`。影響是「小孩看到連勝歸零」與少發獎勵星，屬數字錯。
- 修法方向：索引建 `byDay` 時排除 `.expired` 的補救實例（或所有非 approved／partial 的補救實例）；補「撤銷含補救的約定後排程日完整性」測試。

### 2.2 已刪除或封存的東西影響活資料的兩條

**A-P1-1　小孩第三關「按名字」配對對兩邊都有 id 的列照樣生效，而 `.both` 只查 canonicalId 的墓碑——刪掉再新增同名小孩，舊小孩的指派／成長紀錄／星星會嫁接到新小孩，兩段式刪除卡永不出現**
- 位置：`Services/SnapshotMergeService.swift:355-382`（`fallbackKeyOf: { $0.name }`；`profileVerdict(id: canonicalId)`）、`:1279-1337`（`pairEntities` 第三關不限「至少一邊無 id」）、`:1737-1753`（apply 按名字認領後把本機列 id 改寫成快照 id）；`Services/PendingChildDeletion.swift:99-100`（刪小孩只寫 `.profile` 墓碑）。
- 情境：B 離線；A 刪「小明」(X) 後在 B 同步前再建一個「小明」(Y) 並上傳 `{Y, tomb X}`；B 上線：X 與 Y 按名字配成一對、canonicalId = Y、X 的墓碑從沒被查 → X 的指派、成長紀錄（星星看誰的時鐘新）併進 Y；apply 把 B 上 X 那一列（連日記）改成 Y；B 上傳 → A 的新小孩多出舊小孩的東西。家長「刪掉重來」的意圖被抵銷。
- 複核：`deleteProfileIds` 只在 `.both` 的 `.dies` 與 `remoteOnly` 的 `.dies` 寫入，沒有其他按本機 id 掃墓碑的路徑；既有測試 `testASameNameRecreatedChildDoesNotClaimTheParkedRow` 只蓋「墓碑先到、下一輪才來同名新列」。
- 修法方向：小孩的名字配對只在「至少一邊沒有 id」時啟用（v2 相容的原意）；或比照 1.17.5 P1 對範本／獎勵的做法，配對前先用各列自己的 id 與活動時鐘查 `killingTombstone`，被判死的列不進名字配對；apply 的名字認領加同樣條件。

**C-P1-1　builtinKey 層配對不看 isActive，有效範本／獎勵會被併進已封存的容器，排程器接著把小孩的有效指派停用並傳到全家**
- 位置：`Services/DuplicateFamilyMerge.swift:454`（`pass(builtinKey)` 沒有 `sameActiveOnly`；455 行註解「id 與 builtinKey 層不看」）、`:494-502`（欄位含 `isActive` 只在輸家較新時整組複製）、`:507`（輸家的指派一律改指容器）；`Services/DuplicateCatalogMerge.swift:39-40`、`:163-164`（scan／run 都把封存列納入配對池）；`Services/TaskSchedulerService.swift:174-180`（`reconcileAssignments`：範本停用 → 指派停用、`updatedAt = Date()`、刪今天 pending）；`Services/DataSeeder.swift:248`（`backfillBuiltinKeys` 依標題回填，封存列也會拿到）。
- 情境：同事案例家庭有兩份「刷牙」（都帶 `brush_teeth`），1.17.5 前家長手動封存了一份（記憶裡特別叮嚀過「上架前不要在編輯刪重複範本」，但家長已經做了的話就中）。升級後整理卡成組、家長按整理：封存的 A 若 createdAt 較早就是容器，有效的 B 併進去、B 的指派改指 A → 下次啟動 reconcile 把這些指派停用、刪今天 pending → 小孩的刷牙從所有裝置消失。封存的是 B 時走另一條（B 的 updatedAt 較新 → 整組複製 `isActive = false` 到容器 A）同樣結果。獎勵同理（有效獎勵從商店消失）。
- 複核：程式路徑可直接推；兩支現有 isActive 測試都沒帶 builtinKey。整理卡文案「星星和已核准的紀錄不受影響」在這個情境不成立（已核准紀錄確實不會丟，但有效任務會）。
- 修法方向：builtinKey 層比照標題層只配 `isActive` 相同的兩列；或 merge 閉包在 isActive 不同時容器取有效那份、不依 updatedAt。補 scan／run 各一支「同 builtinKey、一封存一有效 → 不成組」與「併完跑 `reconcileAssignments`，指派仍 isActive」。

### 2.3 PIN 側門與其他

**D-P1-1　「家庭已刪除」頁上的刪除確認 PIN 用記憶體計數，關掉 sheet 再開就重置鎖定——守著「匯出全部家庭資料」與「清除這台」**
- 位置：`Views/Parent/SettingsView.swift:2814-2959`（`VerifyDeletePINView`：`@State attempts`、`@State lockedUntil`）；掛載點 `Views/Launch/FamilyDeletedView.swift:158-169`（未登入即可見）；對照 `Views/Shared/ParentPINGateSheet.swift:13-16`（1.13 (#4) 就為了同一種側門改成持久化 `PINLockoutPolicy`，註解寫明「以前這裡是記憶體狀態（關掉 sheet 就歸零、每次可連猜 3 組）」）。
- 情境：拿到裝置的人在「家庭已刪除」頁反覆開關 PIN sheet，每次 3～5 次嘗試、無持久鎖定，可暴力猜 4 位數 PIN 後匯出整個家庭的 JSON。
- 複核：`@State private var attempts = 0`、`lockedUntil: Date?` 都在；`VerifyDeletePINView` 也只驗 primary 的 PIN（`:2944`），與 `ParentPINCandidates` 不一致（D-S-8）。沒有任何測試驗證「每個 PIN 閘都走 `PINLockoutPolicy`」。
- 修法方向：改走 `PINLockoutPolicy`＋`ParentPINCandidates`，或直接以 `ParentPINGateSheet` 取代；加一支掃描測試確保所有 PIN 閘共用同一組 lockout key。

---

## 3. 第二級：高信心疑點，建議同一版一起處理

| 編號 | 一句話 | 位置 | 信心 | 為何不算阻擋 |
|---|---|---|---|---|
| B1-Q-1 | ext 欄位（`extAppliedStarEvents` 等）解碼失敗時 fail-open：A 解成空集合寫回，成員記錄上所有舊事件再套一次（大量重複加星） | `FamilyRecordExtras.swift:79-87`、`:149-150`；`CreatorPublishPlanner.swift:683-686` | 機制高／觸發低 | 要記錄位元組損壞或被手改 |
| B2-Q-1 | 冷啟動空窗：`MemberSyncState` 不存 `excludedChildIds`，重啟後到第一輪同步前替「只在這台的小孩」加星會寫上公開記錄，建立者端永遠 heldForMissingChild、成員記錄永不 idle（違反 §6.3） | `StarEventRecorder.swift:40-57`、`:424-440`；`CloudKitSyncService.swift:1487-1493` | 高 | 顯示數字與家庭星星不受影響 |
| B2-Q-2 | `appendPending` 同 id 覆寫會把熱檔已 committed 的事件降成 pending，之後 `discard`／`dropPending` 整筆移除 → 第一次核准的星星被下一輪重算抹掉 | `StarEventOutbox.swift:260-261`、`:291`、`:303` | 中 | 要同日雙實例＋存檔瞬間被殺 |
| E-Q-1 | `partialApproveTask` 在 `transactionFailed` 守門前就呼叫 `checkAchievements`（內含 `try? context.save()`），事件寫失敗時星星已落地、事件被 discard | `Views/Parent/ApprovalQueueView.swift:244-275`（`approveTask` 順序正確） | 中 | 要 outbox 寫入失敗 |
| A-Q-1 | 等級／指派沒有 1.17.5 P1 的「墓碑只殺自己的 id」守門；範本／獎勵的 winner 在 remoteKilled 判定前選定，已死遠端列的欄位可蓋本機活列 | `SnapshotMergeService.swift:209-226`、`:977-998`、`:259`、`:310` | 中 | 要同一整秒刪再建 |
| A-Q-3 | LWW 平手一律留本機，同秒雙改或雙 nil 會兩台來回翻轉不收斂 | `SnapshotMergeService.swift:210/259/310/951/978` | 中 | 不丟資料，只是翻 |
| D-Q-1 | 目前身分的刪除守門只看 `allProfiles.count`，鏡射「刪一列插一列」不觸發，小孩端可能對已刪 model 讀屬性 trap | `App/CurrentProfileDeletionGuard.swift:11` | 中 | 要同一批匯入刪插各一 |
| D-Q-2 | 設定頁小孩清單不限主家庭、不收斂同 id，刪非主家庭那份時墓碑寫到主家庭 → 全家每台把保留的那份放進待刪卡 | `SettingsView.swift:203-206`、`:1266` | 中 | 可復原（兩段式刪除） |
| C-Q-1 | 重指容器時不推 `assignment.updatedAt`，遠端較新的同 id 指派會讓 merged templateId 指到有墓碑的輸家 id | `DuplicateFamilyMerge.swift:507` | 中 | 本機 apply 不改既有指派 |
| E-Q-2 | 補救任務被退回且不再重交時，該小孩全勤與連勝永遠卡住，家長唯一出口是撤銷（退星且踩 E-P1-1） | `TaskSchedulerService.swift:278-287` | 中 | 產品定義問題 |
| F-Q-1 | 「刪除所有資料」與進行中的 TravelShare `modelActor.apply` 競爭，apply 後沒再 `checkCurrent`，雲端旅程可能在本機清空後落地且 `familyId` 為 nil | `TravelShareEngine.swift:1020-1021`；`TravelShareModelActor.swift:116`、`:251` | 中 | 要刪除與同步同一瞬間 |
| F-Q-2 | 單張 asset 永久下載失敗會讓 `pendingAssetDownloads` 與「等待下載 N 張」永遠卡住 | `TravelShareEngine.swift:1233-1264` | 中 | 只影響旅遊照片顯示 |

其餘疑點與建議（A 另 2 疑點 6 建議、B1 2／5、B2 2／8、C 3／8、D 2／11、E 4／8、F 2／12）見各分區報告。F 區塊的正面結論值得記一筆：錄音五條停止路徑都收斂到 `stopRecording`、驗不過不刪原檔；日記與旅遊照片確實不在 `FamilySnapshotData`，與隱私政策承諾一致；手寫 zip 超過 4 GB／65,535 條目會明確 throw、HTML 相簿全部 escape。

---

## 4. 橫向主題（跨區塊重複出現的同一種錯誤）

1. **「主家庭／liveRow」範圍過濾沒有一致套用**。1.17.4 定下的規則（`UserProfile+Live.swift` 檔頭）在小孩端做了，家長端與服務層還有十幾處漏網：C-P1-2（確認卡＋兩個 service）、D-Q-2（設定頁小孩清單）、D-S-3（`parents`、提醒文案、審核徽章、待審清單）、D-S-4（選人頁與總覽 `children`）、E-Q-3（週／月總覽、兌換紀錄、待處理兌換）、E-Q-5（任務管理列指派）、C-S-5（總覽 held 名字）、C-S-7（`assignmentsUsing`）。建議一次 grep `allProfiles.first`、`families.first`、`@Query` 取 UserProfile／Redemption／Assignment 的地方全部改走 helper，並把 `testScreensUseLiveHelpers` 的掃描範圍擴到全部 Views 與 Services。
2. **配對規則與 isActive／墓碑的交互沒有一致的守門**。範本／獎勵在 1.17.5 加了「墓碑只殺自己的 id」與「標題層只配 isActive 相同」，但小孩（A-P1-1）、等級／指派（A-Q-1）沒有前者，builtinKey 層（C-P1-1）沒有後者。建議把這兩條守門提成 `pairEntities` 的參數，所有實體種類統一套用。
3. **時鐘的 nil 退路與平手規則**（A-P1-2、A-Q-3、C-Q-1）：nil 退回 profile 時鐘、平手留本機、重指不推時鐘，三處都是「看起來合理、反向案例會錯」。建議寫成性質測試（交換 local／remote 結果應對稱）。
4. **一次性判定之後的狀態不重判**：B1-P1-1（開關只在回合開頭判）、D-Q-3（「混了別的家庭」只在開始刪除時查一次，journal 續刪不再查）、B2-Q-1（排除集合只在同步成功後才有）。
5. **原始碼掃描型測試偏多**（A-S-6、B2-S-8、D 測試品質、E-S-8）：約三分之一的守門測試以子字串比對原始碼鎖行為，`XCTSkip` 在讀不到檔時整批靜默跳過。建議 CI 檢查 skip 數為 0，並逐步改成 Fake gateway 驗呼叫順序。

---

## 5. 建議的處理順序（1.17.6 提案）

| 順序 | 項目 | 理由 |
|---|---|---|
| 1 | C-P1-1 builtinKey 層看 isActive | 同事案例家庭升級後按整理卡就會中；修法一行＋兩支測試 |
| 2 | A-P1-2 星星時鐘 nil 規則 | 1.16 路線家庭（目前預設）日常操作就能觸發，星星直接歸零 |
| 3 | A-P1-1 小孩名字配對守門 | 「刪掉重來」是常見操作；修法與 1.17.5 P1 同型 |
| 4 | E-P1-1 排程日索引排除 expired 補救 | 一行過濾＋一支測試 |
| 5 | C-P1-2 三處改 `liveRow`＋橫向主題 1 一起掃 | 機械性修改，順便把十幾處漏網一起收 |
| 6 | D-P1-1 PIN 閘統一走 `PINLockoutPolicy` | 安全性；可直接換成 `ParentPINGateSheet` |
| 7 | B1-P1-1 重試分支重判開關 | 機率低但 kill switch 時才會中，修法小 |
| 8 | 第二級 B1-Q-1、B2-Q-1、B2-Q-2、E-Q-1 | 各一處守門或順序調整 |

每項都應先寫情境測試重現紅燈再修（1.17.2 起的慣例）；修完跑全量（iPhone Air）對照 1,885 支基準。

---

## 6. 已知殘留對照

規格 §9 F32–F37 列的已知殘留，程式行為與描述一致，不算新發現：F32 第二階段關閉時輸家空殼不再被偵測（C-S-6 建議加診斷說明）、F34 同名不同 id 不合併、F35 墓碑只殺自己的 id（守門 `SnapshotMergeService.swift:258-283` 與描述一致）、F36 第二階段接回的範本不出合併卡、F37 同 id 指派搬實例後同日兩筆已審核會被排程器收掉（E-Q-4 從排程角度再確認一次）。

---

## 7. 附錄

- 全量測試 log：`~/Library/Caches/claude-kht/review-1175-reports/full_review.log`（`Executed 1885 tests, with 2 tests skipped and 0 failures`；略過的兩支是 `DiaryAudioValidatorTests.testRealRecording*`，需真實錄音硬體）。
- 秘密掃描：repo 內 `[A-Z][12][0-9]{8}|password|apiKey` 命中 3 處，逐行判讀皆非秘密（Keychain 類別名、隱私政策文字、ASC 金鑰 ID 非私鑰）。
- 七份分區報告在 `docs/1.17.5/review/`，各含「讀過的檔案與行數範圍」。
- 審查用量：7 個 fresh Fable agent 合計約 3.1M tokens（每個 36～52 萬）；全部由 Fable 5.1 完成，沒有用到 Opus 5.5 備援。
