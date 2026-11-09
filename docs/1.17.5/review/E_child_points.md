FAIL

# 區塊 E：小孩端 Views、點數／排程／成就／約定／通知服務、家長端任務獎勵管理 — 靜態 code review（1.17.5 (15)）

審查方式：唯讀讀碼（grep／sed／cat），未改檔、未跑 build 或模擬器。路徑一律相對 `KidHabitTracker/`（測試相對 `KidHabitTrackerTests/`）。
結論：找到 1 條阻擋級（撤銷約定後補救任務標 `.expired`，被排程日索引判成「有排任務卻沒做完」，連勝被永久斷在那一天，連勝加成星星因此少算），其餘為疑點與建議。點數帳在單機內的收支是平衡的，沒有找到能讓 `currentStars` 變負或 `totalStarsEarned < currentStars` 的序列。

---

## 阻擋級

### E-P1-1 撤銷約定把補救任務標成 `.expired`，該天從此被連勝／徽章判成「有排任務但沒做完」

- 位置：
  - `Views/Parent/AgreementSheetView.swift:800`（`AgreementHistoryView.revoke`：未完成的補救任務 `instance.status = .expired`，不刪）
  - `Services/TaskSchedulerService.swift:350-351`（`ScheduleIndex.init`：`byDay` 把 **所有狀態** 的 `makeupInstances` 依 `date.startOfDay` 併進每日任務）
  - `Services/TaskSchedulerService.swift:363-372`（`isScheduled`：那天有任何實例＝有排；`isComplete`：`allSatisfy(isCompleted)`，`.expired` 不算完成）
  - 消費端：`Models/StreakRecord.swift:16-25`（`effectiveStreak` → `hasMissedScheduledDay`）、`Services/PointsService.swift:383-391、397`（`updateStreak` 前向補記 `broken = true`、`derivedRun`）、`Services/AchievementService.swift:25-28、94-100`（early_bird／clean_star 的排程日序列）
- 一句話：撤銷（parent 明確表示「這筆約定不算」）之後，補救任務以 `.expired` 永久留在小孩的 `makeupInstances`，排程日索引把它建立的那一天算成「有排任務、未完成」，而且這個狀態再也不可能變成完成。
- 觸發情境（操作順序）：
  1. 週六（小孩的指派是平日限定，週六原本是「中性日」）家長記一筆約定並指派補救任務 → `TaskInstance(makeupFor:…, date: 週六 00:00)`。
  2. 週日家長長按「撤銷這筆約定」→ 星星退回、記錄刪除、補救任務改 `.expired`。
  3. 週一小孩做完所有任務、家長核准 → `updateStreak`：`scheduledDays(after: 上週五, through: 週一)` 掃到週六：`byDay[週六]` 只有那筆 `.expired` 補救 → `isScheduled = true`、`isComplete = false` → `broken = true` → 週一的連勝重置為 1（原本例如 12 天）。
  4. 同一時間 `effectiveStreak`：`today.daysFrom(last) > 1` 時 `hasMissedScheduledDay` 在週六回 true → 今天頁與「我的」頁顯示連續 0 天；`awardPoints` 用 `streakBonus(for: effectiveStreak)` → 當天每個任務少拿 1～3 顆連勝加成星星。
  5. 之後 `derivedRun` 也永遠在週六停住，連勝再也回不到撤銷前的長度；`clean_star`／`early_bird` 的排程日序列同樣被這天切斷。
  - 平日也會發生：週三所有正常任務都已核准（但補救還 pending 所以週三尚未計入連勝），週四撤銷 → 週三永久不完成 → 週四核准時連勝重置為 1。
- 影響：連勝斷錯（永久、不可修復，除非刪資料），連勝加成星星少算（每任務最多 3 顆），streak_3／habit_master／streak_14 延後解鎖，clean_star／early_bird 序列被切斷。`PenaltyServiceTests`／`StreakScheduleTests` 都沒有涵蓋「補救任務任何狀態下的排程日語意」。
- 建議修法方向（擇一）：
  - `ScheduleIndex.init`（:350）過濾掉 `.expired` 的補救實例（撤銷＝這筆從來不算），`todaysTasks`（:278-287）本來就不顯示它，兩處口徑一致；或
  - 撤銷時把補救實例從 `makeupInstances` 移除並寫 tombstone（註解說「history is sacred」是針對 assignment-backed 實例；補救實例的歷史已由 PenaltyRecord 的 tombstone 承載）。
  - 同時補測試：撤銷後 `isDayComplete(建立日)`、`updateStreak` 不重置、`effectiveStreak` 不歸零。

---

## 疑點（附信心）

### E-Q-1（中）`partialApproveTask` 在 `transactionFailed` 守門之前就呼叫 `checkAchievements`（內含 `try? context.save()`）
- `Views/Parent/ApprovalQueueView.swift:244-275`：順序是 `awardPoints` → `checkDailyBonus` → **`AchievementService.checkAchievements`（`Services/AchievementService.swift:120` 會 `try? context.save()`）** → `guard !transactionFailed`（:265）→ `abortStarChange`（rollback）。`approveTask`（:121-173）的順序正確（守門 :167 在 `checkAchievements` :173 之前）。
- 情境：雙向同步開啟、`awardPoints` 事件寫成功、`checkDailyBonus` 的 `bonusSet` 事件寫 outbox 失敗（`transactionFailed = true`，星星沒加）。`checkAchievements` 的 `save()` 把 `awardPoints` 已改的星星與 `.partial` 狀態落地；接著 `abortStarChange` 的 `rollback()` 已無可回捲，`discard()` 卻把整筆交易（含那筆成功的 award 事件）丟掉。結果：星星落地、事件消失（F2 的「下一輪重算抹掉」）。
- 為何只是疑點：需要 outbox 寫入失敗（磁碟／編碼錯誤）才會觸發；且 `ApprovalQueueView` 屬其他審查者範圍。驗證方式：單元測試用會失敗的 `StarEventRecorder` stub 跑 `partialApproveTask`，斷言 `child.currentStars` 不變。建議把 `checkAchievements` 移到守門之後（與 `approveTask` 對齊）。

### E-Q-2（中）補救任務一旦被退回且小孩不再重交，全家該小孩的連勝與全勤永遠卡住
- `Services/TaskSchedulerService.swift:278-287`：`.pending/.submitted/.rejected` 的補救任務「不論建立日期」都算今天的任務。`allTasksCompletedToday`（:311-315）因此永遠 false → `checkDailyBonus` 永遠 0、`updateStreak` 不會再把任何一天記成完成、`isComplete(today)` 恆 false。
- 家長唯一的脫困方式是「撤銷約定」（會退星，而且踩到 E-P1-1）。設計上刻意「補救任務跨日帶著走」，但沒有「放棄補救、不退星」的出口。建議加「結束補救任務」動作（標 `.expired` 且同步修 E-P1-1 的索引口徑）。信心中（行為確定，是否算 bug 看產品定義）。

### E-Q-3（中）家長端的週／月總覽與兌換紀錄沒有按家庭或 `.live` 過濾
- `Views/Shared/RedemptionHistoryView.swift:12-15`（`childFilter == nil` 時回傳 **整個 store** 的 `allRedemptions`）、`Views/Shared/WeeklySummaryView.swift:77-101`、`Views/Shared/MonthlySummaryView.swift:12-44`（同樣只在有 `childFilter` 時篩小孩）。`Views/Parent/RewardManagementView.swift:17-23`（`pendingRedemptions` 只篩 `status == .requested` 與 WP2 隱藏名單）。
- 1.17.4 的註解說同一家庭多個 `Family` 列、同 id 多列是常態；在合併第一階段把輸家列拿出家庭（`family = nil`）之前或途中，這些畫面會把另一列小孩的兌換／任務列出來（重複列），待處理兌換也可能顯示孤兒列的申請，按下「拒絕」會把星星退到孤兒列。影響是顯示重複與退錯列（星星總帳由合併決定），不是資料毀損。驗證：在測試 store 建兩個 Family 各一個同 id 小孩各一筆 `.requested` 兌換，看 `pendingRedemptions.count`。

### E-Q-4（低）同指派同日兩筆都已核准時，`generateTodaysTasks` 會刪掉其中一筆已發星星的實例
- `Services/TaskSchedulerService.swift:50-53`：`extra.assignment === canonical?.assignment` 分支不看狀態直接 `context.delete(extra)`。單機正常排程不會產生兩筆（:36 先查 `existingInstances`），只有跨裝置各自生成再合併才會；此時星星由 `asg:<assignmentId>:<day>:award` 事件 id 去重（`PointsService.swift:56-58`），但被刪那筆的 `pointsAwarded` 從「本週獲得的星星」明細消失。屬合併工具視角，交由區塊 C 審查者判定。

### E-Q-5（低）`TaskManagementView` 列出的是 `child.assignments.filter { isActive }`，不看範本是否還活著或還在家庭裡
- `Views/Parent/TaskManagementView.swift:162-173`：範本在另一台被刪（`isActive = false`）但本機 `reconcileAssignments` 尚未跑、或範本被合併拿出家庭（`family = nil`）、或關聯懸空（`template == nil`）的指派，仍會列成一列（標題空白、圖示 `circle`）。`templates`（:7-10）雖套了 `.live` 但這個 View 沒用到它。同一檔 `requestAssignmentDeletion`（:82-89）與 `ForEach` 分別讀 `child.assignments`，SwiftData 的 to-many 關係陣列順序不保證穩定，offset→id 的對應理論上可能錯列（S2.2.9 只處理了 `@Query` 的情況）。建議列表與刪除共用一份排序過的陣列，並加 `template?.isActive == true && template?.family != nil` 過濾。

### E-Q-6（低）`AgreementNoticeTracker.dayFormatter` 與 `TodayView.celebrationDayFormatter` 是 static，時區固定在第一次使用的值
- `Views/Child/AgreementNoticeView.swift:772-777`、`Views/Child/TodayView.swift:738-744`：`timeZone = .current` 只取一次。裝置在 App 存活期間換時區（旅行）後，「今天」字串與 `isCreatedToday`（用每次呼叫的 `Calendar.current`）口徑不一致，可能重彈一次扣星提示或漏彈一次首播煙火。只影響提示，不影響資料。

---

## 建議（不影響 PASS）

- E-S-1 `Views/Parent/RewardManagementView.swift:165-167`：拒絕兌換的退星直接寫 `child.currentStars += pointsSpent`（有記事件、有推 `starsUpdatedAt`，行為正確），是 `PointsService` 之外唯一的正式星星寫入點，建議收進 `PointsService.refundRedemption` 以維持「星星只在一處改」的不變式。其餘寫入點（`App/KidHabitTrackerApp.swift:593-595` DEBUG 截圖鉤子、`Views/Parent/DashboardView.swift:886/891` 是本地 struct 欄位、`DataSeeder`、合併／雲端服務）都不是 UI 路徑。
- E-S-2 刪除範本或移除任務後，當天**已被退回**的實例仍留在小孩今天頁且可重交、可核准、照發星星：`Views/Parent/TaskManagementView.swift:118、462` 只刪 `.pending`；`Services/TaskSchedulerService.swift:263` 的可見性過濾也只藏 `.pending`。若家長預期「移除就消失」，`.rejected` 應一併刪除或標 `.expired`。
- E-S-3 `Views/Parent/TaskManagementView.swift:851`：`tmpl.family ?? families.primary!` 是整個區塊唯一的 force unwrap；範本被合併拿出家庭（`family = nil`）且 store 沒有任何 Family 時會 crash。改成 `guard let` 並顯示錯誤即可。
- E-S-4 `Views/Child/RewardShopView.swift:53-67`：「本週獲得的星星」只算 `.approved` 且 `assignment?.assignedTo?.id == child.id`，漏掉 `.partial`（有發一半星星）與補救任務賺回（`assignment == nil`）；「賺到」總數因此少於實際入帳。週／月總覽已改用 `owningChild`（`WeeklySummaryView.swift:35-47`），這裡可比照。
- E-S-5 `Services/TaskSchedulerService.swift:257-290`：沒有任何正常指派的日子（平日限定排程的週末）只要補救任務當天被核准，`allTasksCompletedToday` 就為 true → 發全勤獎勵並把那天記成完成連勝日。若產品定義是「補救任務不是新的賺星」，全勤判定應要求當天至少有一個 assignment-backed 實例。
- E-S-6 `Services/NotificationService.swift:71-91`：全員完成後把重複提醒換成「明天同一時間」的一次性提醒；若之後家長當天又新增任務，今天不會再提醒。可接受，但可在新增指派時呼叫 `restoreDailyReminderIfNeeded`。
- E-S-7 `Services/TaskSchedulerService.swift:13-74`：跨時區（往東跨過午夜）時舊「今天」的 pending 實例與新「今天」不同日，會再生一筆、舊的 7 天後過期並被排程日索引算成漏做日。極端情境，列為已知限制即可。
- E-S-8 測試 `MyProfileLegacyLookTests`／`RewardShopLegacyLookTests`／`VisualStyleTests`／`VisualStyleSwitcherTests` 以讀原始碼字串比對為主（例如 `MyProfileLegacyLookTests.swift:50-101`）；它們鎖的是程式碼長相不是行為，重構時會大量假紅燈。

---

## 逐項檢查

### 1. 點數帳的守恆
- 期望：所有改 `currentStars`／`totalStarsEarned` 的 UI 路徑都在 `PointsService` 內、都推 `starsUpdatedAt`；每條路徑收支平衡；找不到讓 `currentStars < 0` 或 `totalStarsEarned < currentStars` 的序列。
- 實際：全專案非測試碼的寫入點（grep `(currentStars|totalStarsEarned)\s*(\+=|-=|=)`）：`PointsService.swift:65-66、98、131-132、175-176、192-193、235-236、280、304、329`（九處全推 `starsUpdatedAt`：:68、:100、:134、:178、:195、:238、:282、:306、:331）；`RewardManagementView.swift:165`（拒絕退星，推 :167，見 E-S-1）；其餘為合併／雲端／種子／DEBUG，非本區塊 UI。收支逐條：
  - 核准：`+ (maxPoints + streakBonus)` 到兩欄；`pointsAwarded == 0` 守門（:39）擋重複；退回→核准允許（`ApprovalQueueView:124`）但同一守門。
  - 部分完成：`+ max(1, base/2)` 兩欄；`.partial` 是終態，`approveTask` 不收 `.partial`。
  - 撤銷審核：程式中不存在這條路徑（grep `status = .submitted` 只在小孩提交）。
  - 兌換：`-cost` 只動 `currentStars`，守門 `currentStars >= cost`（:80）；拒絕 `+pointsSpent`（快照值，獎勵改價不影響）；同意不動星星。
  - 全勤：`+bonus` 兩欄，`lastDailyBonusDate` 同日去重；撤銷 `-oldAmount` 兩欄、調整 `±diff`，皆 `max(0, …)`。若小孩已把星星花掉，`currentStars` 夾在 0 而 `totalStarsEarned` 仍扣全額——仍滿足 `total ≥ current`（扣前 `total ≥ current`，兩邊同減且下界 0）。
  - 約定：扣星 `actual = min(stars, currentStars)` 只動 `currentStars`（floor 0）；補救賺回 `min(remaining, makeupPointValue)` 且 `statusEnum == .active` 守門（冪等）；撤銷退 `remainingStars`（淨值），撤銷後補救實例標 `.expired` 不刪（但見 E-P1-1 的副作用）。`makeupPointValue` 在建立時已夾到實扣（`AgreementSheetView:202、231`），賺回不可能超過扣除。
  - 每日上限：`todaysPenaltyTotal` 以 `createdAt` 同日、`stars`（實扣）加總；撤銷的記錄被刪除自然退出；餘額 0 時實扣 0 不消耗上限。
  - 家長校正 `adjustStars`：`correctedDeltas` 強制改完 `total ≥ current ≥ 0`。
- 結論：單機內收支平衡、兩個不變式成立；唯一的 UI 外部寫入點（E-S-1）行為正確。沒有找到讓星星變負或累積小於目前的序列。跨裝置的加總與去重由事件帳本與合併引擎決定，屬區塊 A／B／C。

### 2. 排程與今日任務
- 期望：跨午夜、時區、週幾、起訖日、停用指派、補救任務都不會誤刪或重複；去重不刪已發星星的那筆；啟動 reconcile 不在正常資料上誤刪。
- 實際：
  - 跨日：`App/KidHabitTrackerApp.swift:482-486`（`NSCalendarDayChanged`）與 `:438-449`（回前景）都呼叫 `regenerateTodaysTasks`（reconcile → generate → expire），前景跨日有處理。
  - 週幾／單次：`ruleFires`（:88-93）單次用 `isSameDay`；`custom:` 解碼空集合退回 `.daily`（`Enums.swift:263`）；`once:` 以本地時區編碼解碼。起訖日用 `startOfDay` 比較（:97-102），建立當天即生效。
  - 去重：以範本分組、同日取 `mergeRank` 最高再比 id（:44-49）；同指派分支不看狀態（E-Q-4）；跨指派分支只刪 `.pending`。
  - 停用：`reconcileAssignments` 只刪 `.pending && 今天`（:169-173、181-184、198-201），已提交／核准保留；`template == nil` 完全不動（WP2）。正常資料不會被誤刪。
  - 補救任務：`generate`／`reconcile`／`expire` 都只走 `assignments → instances`，不會碰 `makeupInstances`；`todaysTasks` 另行併入。撤銷後的 `.expired` 補救被 `todaysTasks` 藏起來，但被 `ScheduleIndex` 算進去（E-P1-1）。
  - 時區：極端情境見 E-S-7。
- 結論：每日排程本身正確；阻擋級問題在補救實例進入排程日索引的口徑（E-P1-1）。

### 3. 連勝與成就
- 期望：斷連判定時機正確、部分完成算完成、補救任務口徑一致、成就冪等。
- 實際：
  - 斷連判定在「下一個有排任務的日子被判定時」（`updateStreak` 前向掃描 :383-391；顯示用 `effectiveStreak` 立刻反映，今天本身不判）；`partial` 算完成（`isCompleted` :296-298）；今天用 `todaysTasks`（含帶著走的補救），過去日用 `byDay`（含所有狀態的補救，含 `.expired`）——兩個口徑在 `.expired` 補救上不一致，即 E-P1-1。
  - `derivedRun` 回看 60 天（:409-424），`longestStreak` 只增不減。
  - 成就：本機以 `earnedIds` 去重（`AchievementService.swift:10`）；合併端以 `childId|badgeId` 去重（`SnapshotMergeService.swift:491、1977`），兩台各解鎖一次合併後只留一筆。`checkAchievements` 內的 `try? context.save()`（:120）造成 E-Q-1 的順序問題。
- 結論：成就冪等成立；連勝規則除 E-P1-1 外與測試描述一致；E-Q-2 是設計上的死路。

### 4. 小孩端權限與範圍
- 期望：小孩端不能審核、改星星、改範本、看別的小孩；所有 `@Query` 按主家庭與 `.live` 過濾；範本停用後處理符合家長預期。
- 實際：
  - 權限：小孩端只能提交（`TodayView.swift:627-634`，`pending/rejected → submitted`）、兌換自己的星星（`RewardShopView.swift:561-583`，`redeemReward` 守門）、換內建頭像（相簿照片與生日都過 `ParentPINGateSheet`，`MyProfileView.swift:912-930、1050-1060`）。`approveAllTodaysTasks` 只在 `#if DEBUG`。`RewardShopView.swift:917-936` 的 `.task` 會從小孩端呼叫 `checkDailyBonus`——這是根據家長已核准狀態的自動發放、同日去重，不算越權。身分由 `appState.currentProfile` 決定，看不到別的小孩。
  - `@Query` 逐一判定：`TodayView:14/15/18`（`liveRow`／`.primary`／按小孩 id 篩）✓；`RewardShopView:18`（`.live` + `isActive`）✓、`:22/:24`（按小孩 id）✓、`:26/:27` ✓；`MyProfileView:18`（`liveRow`）✓；`WeeklySummaryView:77/80`、`MonthlySummaryView:12/15`、`RedemptionHistoryView:9`：有 `childFilter` 時按小孩篩 ✓、`childFilter == nil` 的家長側沒有家庭／`.live` 過濾 ✗（E-Q-3）；`TaskManagementView:7`（`.live` 但未使用）△、`:11/:12` ✓、`TaskCreationView:268`（`isActive` + `.live`）✓、`:273/:282` ✓、`EditAssignmentView:756/757`、`TaskTemplateEditView:975/976`（只供同步）✓；`RewardManagementView:7`（`.live` + `isActive`）✓、`:11`（`pendingRedemptions` 無家庭過濾）✗（E-Q-3）、`:12/:13`、`:508/:509`、`:676/:677` ✓；`AgreementSheetView:25/26、720/721`（只供同步）✓。
  - 範本停用：`deleteTemplates`（`TaskManagementView.swift:444-473`）停用範本與所有活躍指派、寫 tombstone、刪今天 `.pending`；已提交／核准／部分保留以便審核與歷史——與家長預期一致，但 `.rejected` 仍可重交核准（E-S-2）。
- 結論：沒有越權；`@Query` 在小孩端全部有篩，家長側共用畫面與待處理兌換缺家庭過濾（疑點，非阻擋）。

### 5. UI 直接改 model 與 crash 風險
- 期望：小孩端與三個家長 View 不繞過服務層改星星；`onChange`／`onAppear` 不造成重繪迴圈；無 force unwrap／越界；慶祝與約定提示互斥且每日一次的 key 按小孩隔離、跨日重置。
- 實際：
  - 直接寫 model：小孩端只寫任務提交欄位（`status/submittedAt/updatedAt/rejectionReason`）與個人欄位（`avatarName/avatarImageData/birthDate` + `updatedAt`，不推 `starsUpdatedAt`，符合 B1 設計）。家長三個 View 寫範本／指派／獎勵欄位都推 `updatedAt`；退星見 E-S-1。
  - `onChange`／`onAppear`：`TodayView.swift:265-280` 的 `onChange(of: todaysAgreements.map(\.id))` 與 `onChange(of: allTasksDone)` 只改 `@State`，不寫 model；`MyProfileView.swift:66-70` 的 token 消費後設 nil，無迴圈。Doodle 的 `repeatForever` 全部是 `.animation(_, value:)` 綁定 + `onAppear` 改一次值（`MascotView.swift:100-104`、`DoodleDecor.swift:93-96、636-641`、`FloatingDoodles.swift:55-58`），不是 `withAnimation` 反模式。`CelebrationEffects.swift:52-135` 與 `AgreementFallingStars`（`AgreementNoticeView.swift:446-490`）都是 `TimelineView + Canvas` 以 hash 決定粒子，沒有會成長的陣列。
  - Force unwrap／越界：整個區塊只有 `TaskManagementView.swift:851`（E-S-3）。`ForEach(0..<task.maxPoints)`（`TodayView.swift:862`）由 `maxPoints ≥ 1` 保護；`segmentedProgressBar` 有 `totalCount > 0` 守門；`WeekdayPickerView` 的 `dayNames[day - 1]` 來自固定 7 個符號；`RewardCardView.fillRatio` 守 `cost > 0`；`AgreementSheetView` 步進鈕夾在 `[0或1, maxDeductible]`。
  - 互斥與每日一次：`presentAgreementNoticeIfNeeded` 守 `!showCelebration && agreementNotice == nil`；`autoCelebrateIfNeeded` 守 `agreementNotice == nil`；煙火收場與提示收場互相補查。煙火 key `fireworksCelebratedDate-<childId>` 存 `yyyyMMdd`；約定帳本 `agreementNoticeState-<childId>` 存 `{date, ids}` 跨日整包重建（`AgreementNoticeTracker` :780-833）。兩者都按小孩隔離、跨日重置，只有 E-Q-6 的 static 時區。
- 結論：無阻擋級 crash 風險；一處 force unwrap 與一處時區快取列為建議／疑點。

---

## 測試品質

- 真正斷言行為的：`PenaltyServiceTests`（7 測試／39 斷言，涵蓋 floor、每日上限、賺回夾值與冪等、撤銷淨退、`totalStarsEarned` 不動）、`StreakScheduleTests`（9／28，遲核准記在昨天、平日排程跳過週末、漏做重置、亂序修復、冪等）、`StreakExpiryTests`（3／7，含「過期連勝不加成」）、`PartialCompletionTests`（4／20，partial 算完成、全勤與連勝、半星）、`MakeupClampTests`（3／15）、`BadgeConsistencyTests`（9／10，early_bird／clean_star 排程日語意）、`AgreementNoticeTrackerTests`（8／15）、`RecurrenceRuleTests`（7／32）。沒有恆真斷言。
- 偏弱的：`AchievementServiceTests` 只測 bookworm（5／5）；`NotificationForegroundTests` 只測常數回傳；`MyProfileLegacyLookTests`／`RewardShopLegacyLookTests`／`VisualStyleTests`／`VisualStyleSwitcherTests` 大量讀原始碼字串比對（E-S-8）。
- `TaskSchedulerService.generateTodaysTasks`／`reconcileAssignments` 在本區塊清單內沒有專屬測試（只在 `DuplicateAssignmentTests`、`MergeSemanticsTests` 等合併測試被間接呼叫）；`checkDailyBonus` 的撤銷／調整、`redeemReward` 的不足／連點、`awardPoints` 的 `pointsAwarded > 0` 守門都沒有直接測試。
- 最該補的 3 個情境：
  1. 撤銷含補救任務的約定後，建立日的 `isDayComplete`、`updateStreak`、`effectiveStreak` 不受影響（直接對應 E-P1-1）。
  2. `generateTodaysTasks` 單機冪等與 `.once`／`custom` 的邊界（今天恰為 `startDate`、`.once` 昨天不產生、同範本兩個不重疊排程只產一筆）；`reconcileAssignments` 只刪 `.pending`。
  3. `revokeOrAdjustTodayBonus`：小孩已花掉全勤星星時撤銷後 `currentStars == 0`、`totalStarsEarned` 扣全額且仍 `≥ currentStars`；調整金額的 `bonusHistory` 單筆更新。

---

## 讀過的檔案與行數範圍

- `Services/PointsService.swift` 1-425（全）
- `Services/TaskSchedulerService.swift` 1-450（全）
- `Services/AchievementService.swift` 1-149（全）
- `Services/NotificationService.swift` 1-172（全）
- `Services/ReviewPromptService.swift` 1-36（全）
- `Services/SnapshotMergeService.swift` 479-491、757-778、1755-1790、1966-1982（成就去重與小孩匯入）
- `Services/FamilyCloud/StarEventLedger.swift` 619-631；`Services/FamilyCloud/FamilyRecordExtras.swift` 648-658（dayKey）
- `Models/UserProfile.swift` 1-203、`Models/UserProfile+Live.swift` 1-32、`Models/TaskTemplate+Live.swift` 1-14、`Models/Family+Primary.swift` 1-44、`Models/TaskInstance.swift` 1-104、`Models/TaskAssignment.swift` 1-49、`Models/StreakRecord.swift` 1-106、`Models/PenaltyRecord.swift` 1-109、`Models/Achievement.swift` 1-42、`Models/RewardRedemption.swift` 1-56、`Models/LevelDefinition.swift` 1-111、`Models/TaskTemplate.swift` 1-61、`Models/Reward.swift` 1-71、`Models/Family.swift` 1-40、235、`Models/Enums.swift` 62-104、147-270
- `Utilities/DateExtensions.swift` 1-51
- `Views/Child/TodayView.swift` 1-1260（全）、`Views/Child/RewardShopView.swift` 1-1249（全）、`Views/Child/MyProfileView.swift` 1-1258（全）、`Views/Child/AgreementNoticeView.swift` 1-861（全）、`Views/Child/ChildTabView.swift` 1-414（全）
- `Views/Shared/WeeklySummaryView.swift` 1-200、`Views/Shared/MonthlySummaryView.swift` 1-160、`Views/Shared/RedemptionHistoryView.swift` 1-90、`Views/Shared/WeekdayPickerView.swift` 1-139（全）；`AvatarView`／`AvatarPickerGrid`／`PhotoCropSheet` 僅 grep crash 樣式
- `Views/Parent/TaskManagementView.swift` 1-1115（全）、`Views/Parent/RewardManagementView.swift` 1-771（全）、`Views/Parent/AgreementSheetView.swift` 1-1154（全）
- `Views/Parent/ApprovalQueueView.swift` 100-290（點數呼叫端上下文）、`Views/Parent/SettingsView.swift` 2690-2720（新增小孩配 StreakRecord）、`Views/Parent/DashboardView.swift` 870-900（確認 :886/:891 是本地 struct）
- `App/KidHabitTrackerApp.swift` 436-492、570-610、712-724；`App/AppState.swift` 1-67
- `Views/Doodle/CelebrationEffects.swift` 52-135、`MascotView.swift` 85-105、`DoodleDecor.swift` 80-100、620-645、`FloatingDoodles.swift` 40-60；其餘 Doodle／`Utilities/DoodleTheme.swift`／`VisualStyle.swift`／`ParentUIStyle.swift` 僅 grep force unwrap／`repeatForever`／`TimelineView`
- 測試：`PenaltyServiceTests.swift` 1-197（全）、`StreakScheduleTests.swift` 1-80 與案例名、`StreakExpiryTests.swift` 1-104（全）、`PartialCompletionTests.swift` 40-111、`AchievementServiceTests.swift` 1-60 與案例名、`BadgeConsistencyTests.swift`／`MakeupClampTests.swift` 案例名；其餘 11 個測試檔以 grep 統計測試數、斷言數與原始碼字串比對數
