FAIL

# 區塊 C 審查：去重工具、排程、點數、種子、對應 UI（1.17.5 (15)）

審查方式：唯讀靜態讀碼（grep／sed／cat），沒有改檔、沒有 build、沒有跑測試。所有行號以 `/Users/austinweng/Library/Caches/claude-kht/review-1175/KidHabitTracker/` 下的檔案為準。規格 §9 F32–F37 已列為已知殘留的，程式行為與描述一致者標「已知殘留」、不算新發現。

結論一句話：合併引擎的三層配對、墓碑守門、實例搬移、交易回捲大體符合設計；但有兩個會讓結果錯的洞——(1) builtinKey 層配對不看 `isActive`，整理卡會把有效的範本／獎勵併進已封存的容器，排程器接著把小孩的有效指派停用並經 LWW 傳到全家；(2) 同步確認卡的兩個星星動作仍用 `allProfiles.first(where: id)` 取小孩列，合併後永久殘留的孤兒列（`family == nil`、同 id）會被選中，星星校正寫錯列或算錯差額。

---

## 阻擋級

### C-P1-1　builtinKey 層配對不看 isActive：有效範本／獎勵被併進封存容器，指派隨之被排程器停用

- **位置**
  - `Services/DuplicateFamilyMerge.swift:454`　`pass(builtinKey)`（沒有 `sameActiveOnly`；只有 456 行的標題層有）
  - `Services/DuplicateFamilyMerge.swift:494-502`、`:529-535`　merge 閉包只在 `loser.updatedAt > container.updatedAt` 時整組複製欄位（含 `isActive`），否則容器維持原狀
  - `Services/DuplicateFamilyMerge.swift:507`　輸家的指派一律改指容器
  - `Services/DuplicateCatalogMerge.swift:39-40`、`:163-164`　scan 與 run 都把 `isActive == false` 的列納入配對池
  - `Services/TaskSchedulerService.swift:178-180`　`reconcileAssignments`：範本 `isActive == false` → 指派 `isActive = false`、`updatedAt = Date()`、刪今天 pending
- **一句話問題**：封存的「刷牙」與有效的「刷牙」只要都帶 `builtinKey`（`DataSeeder.backfillBuiltinKeys` 依標題回填，兩份都會拿到）就會被配成一對，容器是否封存由 `createdAt`／`updatedAt` 決定，不由「誰還有效」決定。
- **觸發情境（整理卡）**：已按過 1.17.4 合併的家庭，主家庭裡有兩份 `brush_teeth`：A（原列，createdAt 較早）與 B（iPad 加入時照標題新建，createdAt 較晚），小孩的指派掛在其中一份。1.17.5 之前家長看到兩個刷牙，手動封存了一份（`TaskManagementView.deleteTemplates`，`isActive = false`、`updatedAt = Date()`＝T2、寫 `.template` 墓碑）。升級 1.17.5 後總覽出整理橫幅、卡上列「刷牙 ×2」（`testDetectIgnoresDifferentActiveAndSingles` 只測沒有 builtinKey 的標題層，這個組合會成組），家長按［整理］＋PIN：
  - 情況甲（封存 A，指派掛在有效的 B）：容器＝A（createdAt 早），`B.updatedAt`（建立時間 T1）< `A.updatedAt`（T2）→ 不複製欄位 → A 仍封存；B 的指派改指 A、B `family = nil`＋墓碑。下次啟動 `reconcileAssignments` 把這些指派停用並寫 `updatedAt = Date()`，刪今天的 pending → 小孩的刷牙從所有裝置消失（指派停用經 updatedAt 仲裁傳播）。
  - 情況乙（封存 B，指派掛在有效的 A）：容器仍是 A，輸家 B 的 `updatedAt`＝T2 較新 → 整組複製 → `A.isActive = false`、`A.updatedAt = T2` → 同樣觸發 reconcile 停用 A 上所有指派。
  - 跨家庭的 `runPhaseOne` 用同一個 `pairAcrossSources`，情境相同（兩個 Family 各一份 builtinKey 相同、一份封存）。獎勵同理（`dedupeRewards`）：有效獎勵併進封存容器後從商店消失，兌換紀錄改指封存獎勵。
- **影響**：有效任務（含今天 pending 卡）被停用且傳到全家；整理卡文案「任務指派與兌換紀錄會搬到留下的那份，星星和已核准的紀錄不受影響」與結果不符；恢復需家長到封存頁還原範本並重新建立指派（`reconcile` 停用的指派沒有還原入口）。已核准紀錄不會遺失。
- **建議修法方向**：builtinKey 層比照標題層只配 `isActive` 相同的兩列（`pass(sameActiveOnly: true, builtinKey)`），scan 的 Probe 自動跟進；或在 merge 閉包裡「isActive 不同時容器取有效那份的 isActive，不依 updatedAt」。補測試：scan 與 run 兩路各一支「同 builtinKey、一封存一有效 → 不成組、兩筆原狀」，並加一支「併完後跑 `reconcileAssignments`，指派仍 isActive」。
- 信心：高（程式路徑直接可推；兩支現有的 isActive 測試都沒帶 builtinKey）。

### C-P1-2　同步確認卡的星星動作用 `allProfiles.first(where: id)` 取小孩列，會選到合併後殘留的孤兒列

- **位置**
  - `Views/Parent/SyncConfirmationCardsView.swift:403`　`allProfiles.first { $0.id == id && $0.role == .child }`（卡上名字）
  - `Views/Parent/SyncConfirmationCardsView.swift:431-432`、`:436-438`　把 `allProfiles`（`@Query` 全部 UserProfile，含 `family == nil`）傳進去
  - `Services/CloudKitSyncService.swift:1239`　`addUnexplainedDiffToFamily`：`profiles.first(where: { $0.id == childId && $0.role == .child })`
  - `Services/CloudKitSyncService.swift:1262`　`adoptCanonicalStars`：同上，直接把 canonical 星星寫到找到的那一列
- **一句話問題**：第一階段把輸家小孩列改成 `family = nil` 但不刪（第二階段預設關閉＝永久留在 store），`@Query` 沒有排序，`.first` 可能拿到孤兒列。`Models/UserProfile+Live.swift` 標頭明寫「所有拿 id 找那一列的地方一律走 `liveRow`」，這三處漏改；`DuplicateMergeReviewTests.testScreensUseLiveHelpers` 只掃四個小孩畫面與五個清單，沒掃這個檔。
- **觸發情境（兩台同 Apple ID）**：iPad 用代碼加入後建了小孩列 J（rowid 較小），鏡射再把建立者的原列 O 帶來（rowid 較大、createdAt 較早）。家長在 iPad 按合併：保留 O、J 變孤兒（`family = nil`、關係全空、星星欄位維持合併前的值）。之後任何原因出現 §4.8「星星對不上」卡（例如另一台 1.16 路線直接改值、或 ledger 重算差一筆），家長按：
  - ［以家庭資料為準］→ `adoptCanonicalStars` 的 `.first` 依列順序先遇到 J → canonical 值寫進 J、O 不動、旗標被清、`SelfWrittenStars` 記成已處理 → 保留列星星仍是錯的，卡卻消失（靜默失效）。
  - ［加進家庭］→ `addUnexplainedDiffToFamily` 用 J 的舊星星算 `addableDelta` → 記一筆錯誤差額的 `adj:` 事件 → 建立者套用後 O 的星星被加／扣錯的量，傳到全家。
- **影響**：星星數字錯或校正靜默失效（屬「數字錯」）。
- **建議修法方向**：三處改用 `profiles.liveRow(id:)`（`family != nil` 且同 id 取 `ChildSnapCollapse.preferredRow`），或在兩個 service 函式內先 `profiles.filter { $0.family != nil }`；`testScreensUseLiveHelpers` 的掃描清單加上 `SyncConfirmationCardsView.swift` 並禁止 `allProfiles.first {`。
- 信心：高（機制）；觸發頻率中（需合併後再出 §4.7／§4.8 卡，但孤兒列永久存在，時間窗無限長）。

---

## 疑點

### C-Q-1（信心中）　重指容器時不推 `assignment.updatedAt`，遠端較新的同 id 指派會把 `templateId` 帶成已死的輸家 id
- `Services/DuplicateFamilyMerge.swift:507`（`assignment.template = container`，updatedAt 不動）→ `SnapshotMergeService.swift:977-990` `mergeChild` 以 id 配對後 `templateId: winner.templateId ?? loser.templateId` 取勝者。本機合併後若另一台在看到合併前編輯過該指派（時鐘較新），merged 快照的指派指到輸家 id（有墓碑、本機那列 `family == nil`）。本機 apply 對既有指派不改 `template`（`SnapshotMergeService.swift:1735-1760` 只在新建時解析 `templateRef`），所以本機無害；但上傳後，尚無該指派的裝置走標題 fallback（`$0.isActive && title ==`），標題被改過就 `continue` 跳過不建。
- 驗證：`SnapshotMergeTests` 加一支——local 指派 → A，remote 同 id 指派 → B（B 有墓碑、remote updatedAt 較新），斷言 merged 指派的 `templateId == A`。修法候選：重指時 `assignment.updatedAt = now`（代價是壓過遠端對該指派的真實編輯），或在 `mergeChild` 把被殺範本的 id 補進 `templateIdRemap`。

### C-Q-2（信心低）　輸家 Family 的墓碑無條件聯集進保留 Family
- `Services/DuplicateFamilyMerge.swift:294`。若輸家那份帶著 `.profile`／`.template` 墓碑、id 等於保留家庭仍活著的實體、且 `deletedAt` 晚於該實體時鐘，下一輪 standardMerge 會把保留的實體判死。要同 id 才成立，1.8+ 的刪除都走墓碑，所以是「某份副本刪過、另一份沒刪」的分歧情境；未找到必然發生的路徑。
- 驗證：寫測試把輸家 Family 塞一個指向保留家庭活小孩的 `.profile` 墓碑再合併、再 merge 一輪，看小孩是否進 `deleteProfileIds`。修法候選：聯集前濾掉 kind 為 `.profile` 且 id 在保留家庭活小孩集合內的墓碑。

### C-Q-3（信心低）　兩台同 Apple ID 同時各自合併
- 規則只看 `createdAt`／`updatedAt`／id（鏡射列兩台相同）→ 容器與墓碑一致，鏡射後收斂；`collapseDuplicateAssignments` 的 `extra.updatedAt = now` 與墓碑 `deletedAt = now` 兩台時間不同但都判死。沒有找到問題，但完全沒有測試覆蓋；實機才驗得出鏡射欄位級合併的交錯。

### C-Q-4（信心中）　`moveInstances` 「兩邊都有非 pending → 各留原位」後，留在停用指派上的歷史實例不會到新裝置
- `Services/DuplicateFamilyMerge.swift:752-769`。停用指派 `extra` 有墓碑 → 下一輪 merge 不進 `merged.children[].assignments` → apply 的 `assignmentsById` 沒有它 → 該實例的 snap 在 `SnapshotMergeService.swift:1836` `guard let assignment = assignmentsById[aid] else { continue }` 被跳過。既有裝置上的那筆實例不會被刪（apply 從不刪實例），只有合併後才第一次同步的新成員缺這筆歷史。與一般「停用指派下的歷史」行為一致，列疑點不列阻擋。

---

## 建議

- **C-S-1**　`DuplicateFamilyDetector.scan` 每次呼叫都全表 `fetch(UserProfile)`（`DuplicateFamilyMerge.swift:91-95` `orphanRows`），而 `DuplicateMergeBanner.body`／`DuplicateMergeCard.body`／SettingsView 每次重畫都呼叫 scan；建議只在 `DuplicateMergePhaseTwo.isEnabled()` 時才算孤兒列，或改由 phase two 自己算。
- **C-S-2**　標題層對 trim 後為空字串的標題也會配對（`:456` 的閉包永遠回非 nil）；建議空標題回 nil 不配。
- **C-S-3**　整理卡數字與完成訊息口徑不一致：卡顯示 `duplicateAssignmentCount`（只算 `sameSchedule` 桶，`DuplicateCatalogMerge.swift:22`），完成訊息顯示 `retired.count`（含 Codex P1-1 的同 id 收斂，`DuplicateFamilyMerge.swift:688-702`）；同 id、排程不同的兩筆指派 scan 不成組（`needsTidy` 可能為 false、卡不出現），run 卻會收。不影響資料正確性，但「卡上數字＝執行結果」在指派這一欄不成立。
- **C-S-4**　`DuplicateCatalogMerge.run` 不寫本機備份（註解理由是「輸家只是脫離家庭」），但它會寫 `.template`／`.reward`／`.assignment` 墓碑並經快照傳到其他 Apple ID 的裝置停用那些列——跨裝置的效果不可逆；建議至少把 `before` scan 與輸家 id、墓碑清單寫進日誌或備份檔。
- **C-S-5**　`Views/Parent/DashboardView.swift:426` `allProfiles.first(where: { $0.id == held.childId })?.name`——只影響顯示名字，但同樣可改 `liveRow`。
- **C-S-6**　`DuplicateFamilyDetector.relatedGroup` 不把沒有小孩的 Family 併進群組，第二階段關閉時輸家空殼永遠不會再被偵測到（F32 已知殘留）；`DuplicateDiagnostics.familyCount` 會一直顯示 2 份，使用者看到「2 份家庭資料」卻沒有合併卡，建議診斷列加一句說明或讓第二階段至少能收空殼 Family。
- **C-S-7**　`TaskManagementView.swift:848` `assignmentsUsing` 只看 `isActive`，P1-1 收斂留下的 `assignedTo == nil`、`isActive == true` 的同 id 副本會被算成「另一個共用者」，編輯難度時觸發不必要的範本 clone；建議過濾 `assignedTo != nil`。
- **C-S-8**　`DuplicateMergeTemplateTests.testPhaseTwoDeletesDetachedEmptyTemplatesAndReattachesBusyOnes` 的 `XCTAssertGreaterThanOrEqual(result.kept, 1)` 太寬，應斷言精確值。

---

## 逐項檢查

### 1. 三層配對與家庭內同 id 先收斂
- **期望**：scan 與 run 用同一套規則；在 isActive 不同、同標題不同 builtinKey、同 builtinKey 不同標題、三個以上來源、同來源同標題、同 id 收斂後換標題、大小寫／空白、空標題等輸入下都不誤合併、不漏合併；卡上數字與執行結果一致。
- **實際**：`pairAcrossSources`（`DuplicateFamilyMerge.swift:409-462`）先在每個來源內同 id 收斂（merge 閉包同一個、同 id 不加墓碑），再逐個來源三層配對：id → builtinKey（雙方非 nil 且相等）→ trim 後標題且 isActive 相同；每個輸家列只配 pool 裡尚未被同一輸家配走的一格，沒配到的等該來源配完才進 pool（三個以上來源可配到前面輸家留下的列）。同來源同標題不互併（`testSameTitleWithinOneSourceFamilyIsKept`）；整理卡以「同 id 一組＝一個來源」交給同一函式，所以同家庭同標題不同 id 會併（設計目的）。大小寫不折疊（保守；與 `DuplicateDiagnostics.normalizedName` 的 caseInsensitive／widthInsensitive 口徑不同，但那邊只報告不合併）。空標題會配（C-S-2）。同 id 收斂後標題換了：Probe 同步更新 title／isActive／updatedAt／builtinKey，scan 與 run 一致（`testSameIdCollapsesBeforeTitlePairing`）。**builtinKey 層不看 isActive（C-P1-1）**。scan／run 在範本／獎勵上一致；指派數字不一致（C-S-3）。
- **結論**：FAIL（C-P1-1）。

### 2. 墓碑規則與合併引擎守門
- **期望**：id 不同的輸家加墓碑、同 id 絕不加；`SnapshotMergeService` 墓碑只殺自己的 id；`killingTombstone` 用遠端列自己的時鐘；本機合併後拿舊快照當遠端、遠端在墓碑後編輯輸家、兩台同時合併都不會讓保留列被殺、輸家長回來、指派指到死 id。
- **實際**：`dedupeTemplates`／`dedupeRewards`（`:485-547`）符合；`collapseDuplicateAssignments`（`:675-730`）同 id 副本不加墓碑、不同 id 加前再確認「留下的裡沒有同 id」。`SnapshotMergeService.swift:258-283`／`:309-333`：`remoteKilled` 用 `r.updatedAt` 判遠端列自己的墓碑，被判死且本機 id 不同、沒被判死時 canonical 改本機 id、不 remap、不停用——與規格 F35 描述一致。舊快照當遠端：輸家 remoteOnly 被殺（`testTidyResultSurvivesMergeWithStaleRemote`）。遠端在墓碑後編輯輸家：`killingTombstone(B, B 較新時鐘)` 判復活、墓碑丟掉、canonical 取 B、本機容器 A 被 remap 到 B——這是引擎既有「刪除後編輯＝復活」規則，可接受；本機 `family == nil` 的 B 列仍在 store 但 `.live` 排除。指派 remap 到死 id：C-Q-1。兩台同時合併：C-Q-3。輸家 Family 墓碑聯集：C-Q-2。
- **結論**：PASS（附 C-Q-1／C-Q-2／C-Q-3）。

### 3. 指派收斂與實例搬移
- **期望**：只收排程完全相等的指派；同一指派同日多筆（不同 id、都已審核）不會讓已發星星失去紀錄；已審核實例搬到留下的指派；補救任務不被誤刪；`totalStars` 與實例對得上。
- **實際**：`sameSchedule`（`:776-786`）比 `recurrenceRuleRaw`、`startDate` 同日、`endDate` 皆 nil 或同日。`moveInstances`（`:752-769`）四分支：留下那天空 → 搬；多餘 pending → 刪；多餘非 pending 且留下全 pending → 刪留下 pending、搬多餘；兩邊都非 pending → 各留原位。`dedupeSameDayInstances`（`:733-748`）只刪 pending。`generateTodaysTasks`（`TaskSchedulerService.swift:36-52`）同指派同日分支不分狀態刪非 canonical——`moveRelations`（`:591-607`）與 P1-1 同 id 收斂把實例全搬過去後，同日兩筆已審核會被收掉＝**F37 已知殘留，程式行為與描述一致**。補救實例（`assignment == nil`、`makeupChild`）：`dedupeLeaves` 只在同 id 兩筆時以 `instanceWinner` 留一筆；排程器三函式只走 `assignment.instances`，不碰 makeup；`todaysTasks` 把未結案 makeup 一律列出。`totalStarsEarned` 是計數器不由實例重算，合併取星星時鐘最新列整組（設計；`testMergeNeverLosesStars`），F37 的情況會讓實例紀錄多於計數器（已知）。P1-1 的 `assignedTo = nil` 副本仍掛在 `template.assignments`（C-S-7）。
- **結論**：PASS（F37 已知殘留；C-S-7）。

### 4. 輸家的一致排除
- **期望**：`family == nil` 的範本／獎勵／指派／小孩在匯出、清單、排程器、點數與成就、小孩今日清單、獎勵商店、封存清單各處一致排除；第二階段只刪真正空的列。
- **實際（逐處）**：
  - 匯出 `FamilySnapshotData(from:profiles:)`（`SnapshotSchema.swift:401-450`）本身不過濾 family，但範本／獎勵走 `family.taskTemplates`／`family.rewards`（孤兒不在內）；小孩走 `ChildSnapCollapse.collapseRows(profiles)`，所有同步路線傳 `family.profiles ?? profiles`（`CloudKitSyncService.swift:811, 1352, 1509, 1668`）→ 孤兒不在；只有 `SettingsView.familyExportData`（`:1724`）與各畫面的 `sync(profiles: allProfiles)` 把孤兒列放進候選，靠 `preferredRow`（星星時鐘 → 累積 → 指派數 → createdAt）排除；孤兒關係全空、createdAt 不是最早時一定輸，只有「時鐘相同、累積相同、兩列都無指派、createdAt 相同」才看列順序——理論極端，低風險。
  - 清單：`TaskManagementView:10,272`、`RewardManagementView:10`、`ArchivedItemsView:26,31`、`RewardShopView:21` 套 `.live`；小孩四畫面 `liveRow`；`DashboardView:49`、`SettingsView:204` 用 `family != nil`；`ProfilePickerView:33` 走 `family.profiles`；`GrowthTracking:70`、`ApprovalQueue:218`、`DiaryExport:50`、`TwoWaySync:549`、`TaskManagement:18,279` 用 `liveChildren`。
  - 排程器：三個函式都從 `family.profiles` 出發（`TaskSchedulerService.swift:12, 160, 222`）；`PointsService`／`AchievementService` 從 child 關係出發；`localStars`（`CloudKitSyncService.swift:2333`）collapse。
  - **漏網**：`SyncConfirmationCardsView.swift:403, 431, 436` → `CloudKitSyncService.swift:1239, 1262`（C-P1-2）；`DashboardView.swift:426`（C-S-5，只顯示）。`RecentDeletionsView.swift:330` 只取 id 集合，孤兒同 id 無影響。
  - 第二階段（`DuplicateFamilyMerge.swift:1056-1130`）：小孩需「同 id 且 `family != nil` 的保留列存在」且八種關係全空；指派需同 id 存活且無活實例；範本／獎勵需（脫離家庭或同 id 存活）且無活指派／兌換，否則接回主家庭；Family 需 profiles／templates／rewards／levels 全空且另有 Family。`Family` 的反向關係只有這四個（grep `var family: Family?`：TaskTemplate、Reward、UserProfile、LevelDefinition），cascade 範圍已全部檢查；`TravelTrip.familyId` 是值、第一階段已改指保留 Family。不會刪仍有關係的列。
- **結論**：FAIL（C-P1-2）。

### 5. 交易完整性與 UI
- **期望**：save 失敗完整回捲；兩張卡入口都過家長 PIN；多 Family 時主家庭穩定。
- **實際**：第一階段備份先寫（寫不成 throw、什麼都不動），所有搬移、墓碑、`TravelTrip.familyId`、等級／葉節點刪除在同一 context 一次 `save()`，失敗 `rollback()`（`:349`）；日誌在 save 之後才寫，`try?` 失敗記診斷（P3-1 的孤兒偵測只補小孩，範本／獎勵孤兒無人回收，第二階段預設關、無害）；星星改選各自 `adjustStars` → save → 失敗 `discard`＋`rollback`（`:376-385`）。`runPhaseOne` 同步在主執行緒完成，autosave 不會插入。整理卡同樣單次 save／rollback（`DuplicateCatalogMerge.swift:180-184`），但無備份（C-S-4）。入口：兩張卡只在家長端（`DashboardView:121,124`、`SettingsView:3091,3095`），執行都包在 `ParentPINGateSheet.onVerifiedProof` 內，`ParentPINProof` 是 `private init`、只有 `verify(pin:family:)` 鑄造（`FamilyRoster.swift:437-445`），`testCardIsMountedAndGatedByPIN`／`testMergeEngineDoesNotMintProof` 釘住。主家庭：`primaryOrder`（有小孩 → 有成員 → createdAt → id）只看列內容；第一階段把輸家 Family 清空後它自然落後，不會換邊；合併卡的 `runMerge` 在 PIN 後重算 plan、完成後用 `families.primary` 同步。M5（不相干舊家庭）為 F32 已知殘留。
- **結論**：PASS。

---

## 測試品質

- 清單上約 70 支都讀過函式名與主要斷言，其中 `DuplicateMergeTemplateTests`（20 支）、`DuplicateCatalogTests`（13 支）、`DuplicateMergeReviewTests`（主要段）、`TimeTravelDuplicateChildScenarioTests`（合併搬歷史、星星、第二階段）逐行讀。斷言密度高、都檢查真實結果（實例集合、墓碑集合、`family == nil`、日誌內容、排程器跑完後的今日卡數），沒有把被測邏輯 mock 掉的情況。
- 偏弱的：原始碼字串掃描類約 7 支（`testListsUseLiveFilter`、`testScreensUseLiveHelpers`、`testCardIsMountedAndGatedByPIN`、`testEntryPointsUseCandidates` 等）只釘接線、不保證語意，而且掃描清單遺漏 `SyncConfirmationCardsView.swift`（C-P1-2 正是漏網處）；`XCTAssertGreaterThanOrEqual(result.kept, 1)`（C-S-8）；isActive 相關的兩支（`testArchivedAndActiveSameTitleAreNotMerged`、`testDetectIgnoresDifferentActiveAndSingles`）都沒帶 builtinKey，所以 C-P1-1 的路徑完全沒覆蓋。
- 最該補的 3 個情境：
  1. 同 builtinKey、一封存一有效 → scan 不成組、run 兩筆原狀，且併完跑 `reconcileAssignments` 後小孩指派仍 isActive（對應 C-P1-1）。
  2. 合併後 store 裡有孤兒列（`family == nil`、同 id、`@Query` 排在前面）時，§4.8 卡的［以家庭資料為準］／［加進家庭］寫到的是保留列、差額用保留列算（對應 C-P1-2）。
  3. 第一階段 `context.save()` 失敗（注入會 throw 的 context 或唯讀 store）→ 所有關係、墓碑、`TravelTrip.familyId` 回原狀、日誌不存在、備份檔存在；以及 C-Q-1「遠端較新的同 id 指派 ＋ 輸家範本墓碑」的 merged `templateId`。

---

## 讀過的檔案與行數範圍

`KidHabitTracker/` 下：
- `Services/DuplicateFamilyMerge.swift` 1–1129（全文）
- `Services/DuplicateCatalogMerge.swift` 1–203（全文）
- `Services/ChildSnapCollapse.swift` 1–131（全文）
- `Services/DuplicateDiagnostics.swift` 1–170（全文）
- `Services/TaskSchedulerService.swift` 1–450（全文）
- `Services/PointsService.swift` 1–425（全文）
- `Services/AchievementService.swift` 1–149（全文）
- `Services/DataSeeder.swift` 36–90、244–352 ＋ 全檔 grep
- `Services/SnapshotMergeService.swift` 100–200、240–350、936–1012、1070–1165、1277–1340、1340–1420、1500–1960
- `Services/SnapshotSchema.swift` 396–470 ＋ grep
- `Services/CloudKitSyncService.swift` 1232–1275、2008–2020 ＋ grep（sync／profiles／localStars／knownChildIds）
- `Services/FamilyCloud/StarEventRecorder.swift` 560–600
- `Services/FamilyCloud/FamilyRoster.swift` 437–445
- `Models/Family+Primary.swift`、`UserProfile+Live.swift`、`TaskTemplate+Live.swift`、`TaskAssignment.swift`、`TaskInstance.swift`、`TaskTemplate.swift`、`Reward.swift`、`RewardRedemption.swift`（全文）
- `Models/Family.swift` 223–268 ＋ 關係 grep；`Models/UserProfile.swift` 關係 grep；全 Models grep `var family: Family?`
- `Views/Parent/DuplicateMergeCard.swift` 1–336、`DuplicateCatalogCard.swift` 1–190（全文）
- `Views/Parent/TaskManagementView.swift` 80–116、380–392、440–470、840–856 ＋ grep
- `Views/Parent/RewardManagementView.swift`、`ArchivedItemsView.swift` grep（.live／delete／restore）
- `Views/Parent/DashboardView.swift` 40–80、420–430；`ParentTabView.swift` 36–48；`ApprovalQueueView.swift` 20–45；`SyncConfirmationCardsView.swift` 396–452；`Views/Child/RewardShopView.swift` 55–116；`Views/Launch/ProfilePickerView.swift` 28–48；`SettingsView.swift` 1720–1725 ＋ grep
- `App/KidHabitTrackerApp.swift` 455–475、562–572、826–870 ＋ grep
- 全專案 `@Query` 清單（grep）與各畫面對 `allProfiles`／`allTemplates`／`allRewards`／`allTaskInstances`／`allRedemptions` 的使用行（grep）

`KidHabitTrackerTests/`：
- `DuplicateMergeTemplateTests.swift` 1–510（全文）
- `DuplicateCatalogTests.swift` 1–363（全文）
- `DuplicateMergeReviewTests.swift` 56–110、170–260 ＋ 全檔斷言 grep
- `DuplicateAssignmentTests.swift` 108–150 ＋ 函式清單
- `DuplicateFamilyDetectorTests.swift` 135–162 ＋ 函式清單
- `FamilyCloud/TimeTravelDuplicateChildScenarioTests.swift` 182–262、313–435；`FamilyCloud/TimeTravelHarness+Mirror.swift` 192–223
- `ChildSnapCollapseTests`、`FamilyPrimaryTests`、`DuplicateDiagnosticsTests`、`StreakScheduleTests`、`BuiltinKeyTests`、`DataSeederRestoreTests`、`PenaltyServiceTests`、`TimeTravelDuplicateReviewScenarioTests`：函式清單與斷言數

文件：`SYNC_1.17_SPEC.md` 983–1040（§6.4a）、1185–1190（F32–F37）、649；`docs/1.17.4/DESIGN_dup_children_guard.md`（全文 378 行）；`docs/1.17.5/IMPL_REPORT_1.17.5.md`（章節與補修段 grep）。
