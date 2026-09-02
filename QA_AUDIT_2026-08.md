# 點點任務 全功能體檢報告（1.12.1，2026-08-27）

> 方法：四領域（任務／身高體重／日記／家長管理）各一個審查 agent 深讀程式碼＋專屬模擬器實操，找到的每一項再交獨立驗證 agent 以「預設懷疑」立場重現或反駁（單元測試 harness、模擬器操作、SQLite/plist 直讀）。**49 項全部確認為真，0 項誤報**，嚴重度為驗證者調整後結果。原始資料：workflow `wf_2c2af369-1a2`。

## 修復狀態（2026-09-02）

**1.12.2 hotfix 已修（10 項，含附帶）**：PIN 永久鎖＋錯誤計數衰減｜退回任務死路（小孩重交＋顯示理由＋家長改判）｜徽章從未觸發｜過期 streak 加成｜跨午夜不生成任務｜刪除資料家庭代碼分裂｜日記照片 3 倍尺寸｜錄音自動鎖屏｜身高體重 inf/0/負數（含快照第二道防線）｜工具列「取消」截斷。
驗證：129 單元測試全綠（新增 StreakExpiryTests）；模擬器實測退回→理由→重交→改判、PIN 5 次錯誤＝120 秒冷卻無永久鎖、「取消」完整顯示。

**1.13 已收（2026-09-02，四領域各由獨立 agent 修復後合併，209 測試全綠）**：任務 5 項（streak 改以排程日計算、同範本防重複指派、補救星數 clamp、partial 視為完成一半、徽章判定與描述一致）｜成長 6 項（上月/半年比較容忍區間＋基準日、同筆口徑、同日 tie-breaker＋重複提示、未改不寫回、生日下限、百分位標籤/負零）｜日記 9 項（重錄沿用授權、串流匯出、清單 lazy＋縮圖快取、暫存清理、字幕時間維度、權限順序、刪小孩警語、引擎硬體變更、照片背景壓縮）｜家長 10 項（等級門檻驗證、iCloud 診斷、週月摘要口徑、PIN 閘門共用冷卻、通知開關副作用、編輯即同步、匯入版本閘門、預設 PIN 提示、強制改 PIN 儲存與 0000 禁止）。
**刻意不做**：星星群組 newer-wins（已知同步取捨）、WHO 表接縫（資料源特性）、同日兩台各新增並存（設計如此）。

## 嚴重度總表

| 嚴重度 | 數量 |
|---|---|
| critical | 1 |
| high | 7 |
| medium | 12 |
| low | 26 |
| info | 3 |

## 任務（12 項）

### 1. 成就徽章系統從未被觸發：AchievementService.checkAchievements 在 app 內沒有任何呼叫點
**嚴重度**：high（整個徽章功能是死的，但不損毀資料；critical 略高估）　**驗證信心**：high

重現：(1) grep -rn checkAchievements KidHabitTracker → 只命中 Services/AchievementService.swift:7 定義本身；KidHabitTrackerTests/AchievementServiceTests.swift:49 是唯一呼叫者。Achievement(child:) 建構只在 DataSeeder.swift:439（demo 種子）與 SnapshotMergeService.swift:1237（從遠端快照複製）。ApprovalQueueView.swift:200-243 approveTask 只呼叫 awardPoints/updateStreak/checkDailyBonus；partialApproveTask(273-283)、RewardManagementView.swift:139-161 handleRedemption 也都沒碰成就。(2) 模擬器 95E6FE68 實測（build 3）：阿倢 currentStreak=7、今日 7/7 全 approved、且 demo 有一筆 status=.approved 的兌換（DataSeeder.swift:452-456），「我的」頁成就徽章仍只亮 demo 塞入的早起鳥/小書蟲/三連勝，「好習慣大師(7天)」「第一次兌換」皆灰。判定邏輯本身可用（AchievementServiceTests 全綠、我的 harness testF9 也能授予 streak/clean_star），純粹沒人呼叫。

### 2. app 未重啟跨午夜後不會生成今日任務（本機模式/未登入 iCloud/離線時永久卡住）
**嚴重度**：high（本機／未登入 iCloud 家庭）；iCloud 家庭為 medium（前景 sync 成功即自癒）　**驗證信心**：high

程式碼確認（無法在模擬器改時鐘，採靜態驗證）：generateTodaysTasks/reconcileAssignments/expireOldPendingTasks 的呼叫點僅 App/KidHabitTrackerApp.swift:294-296（ContentView.onAppear，冷啟動一次）、Views/Parent/TaskManagementView.swift:504-505,708-709（家長建立/編輯任務）、Views/Parent/SettingsView.swift:2093-2094（還原範本）、Services/SnapshotMergeService.swift:1302-1303（apply 尾端）、DataSeeder.swift:98-99。ContentView 的 .onChange(of: scenePhase)（KidHabitTrackerApp.swift:230-255）只做 checkForRemoteDeletionAndWipe、restoreDailyReminderIfNeeded、syncIfStale；全 repo 沒有 NSCalendarDayChanged/significantTimeChange 監聽（grep 只命中 ProfilePickerView.swift:318 的 iCloud 狀態刷新）。CloudKitSyncService.swift:127-137 的 sync() 在 -screenshotMode、familyCode 為空、isICloudSignedIn==false 時 return，且 performSync 只有拿到 serverRecord 才走 mergeRemote→apply（:185-203）。TaskSchedulerService.todaysTasks(:176-180) 以 Date().startOfDay 過濾，跨日後舊實例自然不在清單 → 顯示「今天沒有任務」。有 iCloud 家庭會在前景 sync 成功（60 秒節流、需網路）後自癒；本機/離線家庭要殺掉重開。

### 3. 漏做的日子不會歸零連續天數：header/儀表板顯示過期的 streak，且每個核可任務都按過期 streak 加成星星
**嚴重度**：high（每天都可能發生：漏一天後隔天核可的每個任務都多發星，火焰數字錯到下次全完成為止）　**驗證信心**：high

用 harness 對真實 service 重現（scratchpad/verify-copy/KidHabitTrackerTests/AdversarialVerifyTests.swift testF3，xcodebuild test 通過）：currentStreak=10、lastCompletedDate=5 天前，今天第一個 1 星任務 awardPoints → pointsAwarded=3（PointsService.swift:32-34 直接讀 currentStreak，streakBonus(10)=2）；第二個任務同樣拿 3；直到 allTasksCompletedToday 為真呼叫 updateStreak(:224-246) 才重置為 1。全 repo 唯一改 currentStreak 的地方是 updateStreak，而它只在 ApprovalQueueView.swift:219-221,226-228 全完成時被呼叫；顯示端 TodayView.swift:340-342、DashboardView.swift:234,260-267、MyProfileView.swift:286 都直讀 currentStreak，沒有 effectiveStreak 之類的過期判定。SnapshotMergeService 只搬運 currentStreak（:1045），也不歸零。

### 4. 一般任務被退回後是死路：小孩端顯示「再試試」與箭頭圖示但不能重交，家長填的退回原因從未顯示，推播卻說「再試一次吧」
**嚴重度**：high（核心審核迴圈的死路，且與文件／上架文案承諾相反）　**驗證信心**：high

模擬器實測重現：家長審核頁退回沛沛「整理房間」並填 bed not made → 以 child_young 開今天頁：卡片只有「再試試」紅字＋返回箭頭，看不到理由；點箭頭與卡片後截圖與前完全相同（狀態未變）；進度卡文案「還剩 2 個」把它算進未完成。程式碼：TodayView.swift:463-464 submitTask guard 只放行 pending 或 isMakeup 的 rejected；:700-720 非補救 rejected 分支只畫 Image 不掛 Button；grep rejectionReason 全 repo 只有 ApprovalQueueView.swift:265 寫入、沒有任何 View 讀取；NotificationService.swift:129 推播文案「再試一次吧」。且 DESIGN.md:101-108 明文「退回 → 小孩可重做」「已退回: 紅色叉叉 + 退回理由」、APPSTORE_COPY_1.11.md:65「退回讓孩子再試一次」——實作與設計文件及上架文案相違，不是刻意的產品決定。

### 5. 連續達成以「家長核可的日期」計算，且沒排任務的日子會打斷連續：晚一天審核或平日限定排程都會讓 streak 重置
**嚴重度**：medium　**驗證信心**：high

harness 重現（testF4a、testF4b 均通過）：(a) 昨天提交的實例今天核可 → TaskSchedulerService.allTasksCompletedToday(:223-227) 只看 todaysTasks（今天實例）→ false，lastCompletedDate 停在前天；今天任務全過後 updateStreak(PointsService.swift:226-236) 以 Date().startOfDay 算 daysDiff=2 → currentStreak 由 3 重置為 1。(b) 只排平日（.custom([2,3,4,5,6])）的小孩，週末 todaysTasks 為空 → allTasksCompletedToday 回 false（:225 guard !tasks.isEmpty else false），週一完成時 daysDiff=3 → 重置為 1；因此平日限定的小孩上限 5 天，永遠拿不到 habit_master(7)/streak_14(14)（AchievementService.swift:20-30）。DESIGN.md 未定義「無任務日視為中性」，但 (a) 兩天都做完卻斷連續明顯非預期。

### 6. 同一範本可重複指派給同一小孩：今天出現兩張相同任務卡、可領兩份星星
**嚴重度**：medium　**驗證信心**：high

harness 重現（testF6 通過）：同一 template 兩個 assignment 給同一小孩 → generateTodaysTasks 產生 2 個實例（TaskSchedulerService.swift:33-54 的去重是 per assignment，不是 per template）→ 各自核可後 currentStars=4（單一 2 星任務）。TaskManagementView.swift:473-508 createTask 沒有檢查 child 既有 active assignment；範本選單 @Query（:201-203）只過濾 isActive，不排除已指派者。模擬器現況亦可見：任務管理頁阿倢名下有兩個「寫作業」、今天頁兩張「寫作業」卡（前一階段建立、本階段截圖再次確認）。

### 7. 補救任務顯示/承諾的星數未 clamp 到約定實際扣數：餘額 0 或已達每日上限時，小孩看到 ⭐⭐⭐ 卻只賺回 0
**嚴重度**：medium　**驗證信心**：high

harness 重現（testF7 通過）：currentStars=0、applyPenalty(3) 實扣 0（PointsService.swift:155-163）→ record.stars=0，但 AgreementSheetView.swift:386-391 建立補救實例時 pointValue=makeupPoints（3）未 clamp → TaskInstance.maxPoints=3（TaskInstance.swift:78-80），今天頁卡片畫 3 顆星、審核列顯示 +3（ApprovalQueueView.swift:408-418）；通過後 redeemPenalty(:172-184) giveBack=min(remainingStars=0, 3)=0，星星不變、record 仍標 redeemed。同一筆約定在不同畫面兩種數字：AgreementNoticeView.swift:39 的扣星提示與 AgreementSheetView.swift:543 的約定卡用 record.remainingStars（+0），今天頁卡與審核列用 makeupPointValue（+3）。PenaltyRecord.swift:25-28 註解承認 stars 可為 0 而補救任務照樣存在。

### 8. [新發現] 家長端也無法撤回誤退回：「本週已審核」列表唯讀，退回後家長不能改判通過、小孩不能重交，該任務當天永久卡死
**嚴重度**：medium　**驗證信心**：high

與 F5 同根但修法位置不同：ApprovalQueueView.swift:290-362 ReviewedTaskRow 純顯示、無任何動作；approveTask(:201)/partialApproveTask(:274)/rejectTask(:263) 都 guard status == .submitted，rejected 實例沒有任何回到 submitted 的路徑（TodayView.swift:463-464 也擋住小孩重交）。模擬器實測：退回沛沛「整理房間」後，家長審核頁該列只剩「退回」狀態膠囊、無法再操作；小孩端點擊無反應。結果是一次誤按退回就讓小孩當天必定無法 100%、拿不到每日獎勵並斷 streak（updateStreak 只在全 approved 時呼叫）。

### 9. 部分通過（partial）永遠算未完成：只要有一個 partial，當天無法達成全完成、連續天數與每日獎勵一律拿不到，小孩端也無法再動作
**嚴重度**：low　**驗證信心**：high

harness 重現（testF8 通過）：一個 partial＋其餘 approved → allTasksCompletedToday=false（TaskSchedulerService.swift:226 allSatisfy == .approved）、checkDailyBonus 回 0、todaysCompletedCount 不計 partial。ApprovalQueueView.swift:273-283 partialApproveTask 不呼叫 updateStreak/checkDailyBonus；TodayView.swift:75-77 allTasksDone 同判定、:405-412 progressMessage 把 partial 算進「還剩」；:722-728 partial 卡片只畫「?」圖示無按鈕。DESIGN.md:81,109 只定義 partial 給 50% 星，未定義是否算完成——行為屬實，但「是否應算完成」是產品決策，建議至少提供補做路徑或把 partial 排除在「還剩」之外。

### 10. 徽章定義與判定不一致：「早起鳥」沒有任何授予邏輯、「愛乾淨」描述說連續 14 天但實作是累計 14 次
**嚴重度**：low　**驗證信心**：high

harness 重現（testF9 通過）：14 個衛生類 approved 實例每隔 3 天一個（明顯非連續）呼叫 checkAchievements → clean_star 被授予（AchievementService.swift:67-75 只數 approvedInstances 的 hygiene 總數 >= 14）；同一小孩所有實例 07:00 提交、streak=30，early_bird 仍未授予——AchievementService 14-92 沒有 early_bird 分支，只有 DataSeeder.swift:438 demo 會塞。BadgeDefinition.all（Achievement.swift:27,30）列出「連續 5 天在早上 8 點前」「連續 14 天完成衛生類任務」且 MyProfileView.swift:383 全部渲染為可解鎖格子。

### 11. 家長端 sheet 工具列「取消」按鈕文字被截成「取」
**嚴重度**：low　**驗證信心**：high

模擬器 95E6FE68（iPhone 17 Pro, iOS 26, zh-Hant）重現兩處：任務管理「+」→ 新增任務 sheet 左上角只見被裁切的「取」（截圖裁切 scratchpad/f10_cancel_crop.png，膠囊被壓成近圓形、第二字整個被剪掉）；審核頁「退回」→ 退回任務 sheet 左上角同樣只剩「取」。右側 confirmationAction 的「建立」「確定退回」與系統 EditButton「編輯」正常。元件 ParentDoodleComponents.swift:105-145 DoodleToolbarTextButton 對 Text 未加 lineLimit/fixedSize，放在 .cancellationAction（ApprovalQueueView.swift:163-167、TaskManagementView.swift:238-240,647-649,870-872）時被 iOS 26 工具列的緊湊槽位壓縮。

### 12. （同步領域備註）星星群組整組 newer-wins：兩台裝置在同步窗內各自變動星星時，其中一方的核可/兌換增減會被覆蓋
**嚴重度**：low（需兩裝置在同一同步窗內各自改星才會發生）　**驗證信心**：high

harness 對純函數 SnapshotMergeService.merge 重現（testF11 通過）：基底 40/100，remote（家長核可 +3 @t1）=43/103、local（小孩兌換 −10 @t2，尚未拉到 +3）=30/100 → merged currentStars=30、totalStarsEarned=100，家長的 +3 與 totalStarsEarned +3 一併消失（正確收斂應為 33/103）。SnapshotMergeService.swift:534-536 starsWinner 整組取代、:612-613 寫入；:61-67 註解明示刻意不做 max()。核可端 ApprovalQueueView.swift:225→PointsService.awardPoints(:45-48) 與兌換端 RewardShopView.swift:424→redeemReward(:66-68) 各自本機 ± 後 bump starsUpdatedAt。實例本身已 approved（pointsAwarded=3）且不會再補發，故是真實的星星流失；屬同步領域已知 trade-off（B1/B2），建議交同步審查一併處理。

## 身高體重（11 項）

### 1. 身高/體重 0、負數、inf 只跳「不尋常」確認即可存入，存後摘要與圖表全毀
**嚴重度**：medium（0/負數路徑：使用者已被明確警告且可刪除復原，屬 medium；inf 路徑衝擊高（同步上傳全斷）但只能靠貼上文字，機率極低）　**驗證信心**：high

程式碼確認：GrowthTrackingView.swift:1052-1056 canSave 只檢查 Double 可解析；1059-1063 valuesLookUnusual 只是彈 alert；1104-1106 的「仍要儲存」直接呼叫 save()（1192-1214 無條件寫入）。GrowthStandardsService.swift:160 的 guard value > 0 擋不住 inf。模擬器（UDID FD2E92EF，乾淨 demo 資料）實際重現三次：(a) 貼上「0」到身高→alert→仍要儲存→摘要卡顯示「0.0 cm／與上月相比 身高 -127.2 cm／近半年成長 身高 -125.0 cm／身高 —」，圖表 Y 軸被拉到 0–150、曲線垂直墜落；sqlite ZGROWTHRECORD ZHEIGHTCM=0.0 已入庫。(b) 貼上「inf」→同樣可存，摘要卡「inf cm／身高 +inf cm／身高 P>99／贏過約 99%」，圖表整張空白（連參考帶與軸標都消失），sqlite ZHEIGHTCM=Inf（real）。(c) 貼上「nan」→可存但 SQLite 把 NaN 轉成 NULL，變成一筆身高體重皆空的紀錄，無崩潰。獨立 harness（真實 GrowthStandardsService.swift）：percentile(inf)=100、percentile(nan)=nil；Double("inf")/Double("1e400")/Double("nan") 皆可解析。補充一點審查者沒說的：模擬器的 decimalPad／注音硬體鍵盤打不出 inf/nan（我實測硬體鍵盤輸入被注音 IME 轉成 ㄙㄋㄙ、0 變 ㄢ），只能靠剪貼簿貼上，所以 inf/nan 觸發機率極低；「0」則是任何鍵盤都能打出。另見 [新發現] inf 會讓家庭快照 JSON 編碼失敗、癱瘓同步上傳。

### 2. [新發現] 身高/體重存入 inf（貼上 inf／1e400）後，家庭快照 JSON 編碼會 throw，整個家庭的同步上傳從此全部失敗直到該筆被修掉
**嚴重度**：medium（衝擊：全家同步上傳中斷且錯誤訊息看不出原因；觸發：只能靠貼上文字或實體鍵盤輸入，一般 decimalPad 使用者不會遇到）　**驗證信心**：high

Family.swift:251-255 的 JSONEncoder.snapshotEncoder 只設 dateEncodingStrategy = .iso8601，沒設 nonConformingFloatEncodingStrategy（預設 .throw）；SnapshotSchema.swift:395-399 把 heightCm/weightKg 原樣塞進 GrowthSnap；CloudKitSyncService.swift:209 的 try JSONEncoder.snapshotEncoder.encode(mergedSnapshot) 位在 performSync 的 do 區塊內，會落到 239-241 的泛用 catch 變成 syncError「同步失敗：…」，而且是在步驟 1-3（fetch＋merge 遠端）之後、步驟 4 上傳之前失敗——所以遠端變更仍會落地本機，但本機的任何變更永遠上傳不出去，每次 sync 都重演。harness 用完全相同的 encoder 設定實跑：heightCm=inf → EncodingError.invalidValue "Unable to encode Double.inf directly in JSON"；nan 同樣 throw；0 與 -5 可正常編碼。模擬器已證實 inf 會以 real 型別持久化在 sqlite（ZHEIGHTCM=Inf），所以此狀態會一直存在；NaN 則被 SQLite 轉 NULL 而自癒。未能對真正的 CloudKit 執行（模擬器無 iCloud，-screenshotMode 下 sync 直接 return），結論建立在程式碼路徑＋同設定 harness 上。建議修法：在 canSave 硬擋 !isFinite（同第 1 項），並在 FamilySnapshotData 建構時把非有限值視為 nil 作為第二道防線；不建議改 encoder 的 nonConformingFloatEncodingStrategy（舊版 client 解不開字串形式的 inf）。

### 3. 「與上月相比／近半年成長」無容忍區間：基準可能是 3 天前、同日另一筆或 3 年前，兩行常顯示同一數字且不標示基準日
**嚴重度**：low～medium（顯示語意誤導，無資料損壞；新用戶前兩筆與長期未量的情境會直接誤導）　**驗證信心**：high

程式碼確認：GrowthTrackingView.swift:1228-1246 GrowthMath.delta 對 records.dropLast() 取與 target 絕對時間差最小者，無距離上限；577-586 deltaLine 只印 title 與數值，Delta.baselineDate 從未顯示。以逐字複製的 GrowthMath.delta 跑 harness（scratchpad/harness/main.swift）：兩筆相隔 3 天（8/29、9/1）→ monthsBack=1 與 6 的 baseline 都是 8/29、dh 皆 +0.5；兩筆相隔 3 年 → 「與上月相比」dh=+30.0、dw=+9.0；同日兩筆 → dh=+0.4、baseline=同一天。模擬器也觀察到一個相關現象：demo 資料加上 9/2 128.5 cm 後，「與上月相比 +1.3 cm」的基準是 7/14（距目標日 8/2 為 19 天）而非 8/23（21 天），演算法沒錯但使用者無從得知比較對象。GrowthMath.delta 確無單元測試（KidHabitTrackerTests/ 沒有任何 GrowthMath 測試）。

### 4. 「最新狀態」卡日期與數值來源不一致（Dashboard 成長列同樣）；最新一筆缺身高時差值列直接消失
**嚴重度**：low～medium（純顯示問題，但「舊身高掛在新日期下」確實會誤導家長）　**驗證信心**：high

程式碼確認：GrowthTrackingView.swift:523-527 header 用 records.last.date，508-514 latestHeight/latestWeight 用 last(where: != nil)，1229 delta 的 latest 固定是 records.last，因此 latest 缺身高時 dh=nil（1237-1240）該列就消失；DashboardView.swift:651-660 measurementSummary 同樣是 latestHeight 值配 latestRecord.date。模擬器實測：存入一筆 9/2 的空值紀錄（NaN 轉 NULL）後，摘要卡 header「2026年9月2日」但 badge 仍是 8/23 的「127.9 cm・26.5 kg」，兩行差值都變成「—」。harness 以 demo 9 筆＋9/2 只填體重 27 kg：monthsBack=1 → dh=nil、dw=+0.9；header 日期 2026-09-02 而 badge 身高來自 2026-08-23。三處口徑（header 日期、badge 值、百分位 chip 用舊身高）不一致屬實。

### 5. 同日多筆紀錄排序沒有 tie-breaker，且 UI 不偵測同日重複；同步進來的同日紀錄會被視為「最新」
**嚴重度**：low（需同一天在兩台裝置各量一次或同日重複輸入才觸發，且僅影響「最新」的挑選）　**驗證信心**：medium

程式碼確認：UserProfile.swift:147-149 sortedGrowthRecords 只以 date 排序；GrowthRecordFormSheet.save（GrowthTrackingView.swift:1192-1214）不檢查同日；SnapshotMergeService.swift:581-583 只以 id 配對（fallbackKeyOf 回 nil）、1061-1069 遠端新紀錄一律 localGrowth.append。另外補充：SnapshotSchema.swift:279-286 的 GrowthSnap 沒有 createdAt 欄位，apply 時 GrowthRecord(child:date:) 會在接收端重新產生 createdAt，所以審查者建議的「以 createdAt 當 tie-breaker」在跨裝置上也不會一致，得先把 createdAt 加進快照。模擬器實測：同日 9/2 兩筆（Z_PK 19＝0.0 cm、Z_PK 20＝128.5 cm）並存，UI 無任何提示；「最新狀態」取 128.5（後插入者），app 重啟後仍相同，即實務上順序跟隨插入（Z_PK）順序——套用到 merge 情境時，接收端 append 的遠端紀錄必成「最新」，兩台裝置會各自認為對方那筆是最新，與審查者描述一致。未能實際用兩台裝置驗證（模擬器無 iCloud，CloudKitSyncService.swift:128-131 在 -screenshotMode 直接 return），故信心 medium。

### 6. 編輯紀錄「未改值」就儲存會把身高/體重四捨五入到 0.1 寫回，並 bump updatedAt 觸發同步覆蓋
**嚴重度**：low（0.1 cm 本來就是 app 的顯示精度；按儲存就 bump updatedAt 也算合理行為，只是會吞掉另一台裝置的備註編輯）　**驗證信心**：high

程式碼確認：GrowthTrackingView.swift:1188-1190 trimmed 用 %.1f 回填，1110-1116 onAppear 用它預填欄位，1195-1200 save 對編輯路徑無條件寫回 parsedHeight/parsedWeight 並設 updatedAt = Date()。模擬器實測：貼上 128.456 新增 → sqlite ZHEIGHTCM=128.456（Z_PK 20，ZUPDATEDAT 19:41:00.222）；點該列開編輯（欄位預填 128.5）不改任何值按儲存 → sqlite 變 128.5、ZUPDATEDAT 變 19:41:45.498。merge 規則（SnapshotMergeService.swift:587 newer updatedAt wins）確會讓這個「沒改」的儲存覆蓋另一台裝置較早的編輯。

### 7. 量測日期可早於生日：百分位略過該筆，但圖表把它畫在 0 歲並把 X 軸拉到 0
**嚴重度**：low（需選錯年份；只影響圖表可讀性，資料可刪除復原）　**驗證信心**：high

程式碼確認：GrowthTrackingView.swift:1132-1137 DatePicker 只限 in: ...Date()，沒有用 child.birthDate 當下限；719-731 measurements 對 ageDays 為 nil 的紀錄設 age=0 而非過濾；739-744 xDomain 取 min 因此含 0。GrowthRecord.swift:55-63 早於生日回 nil（harness 確認 2016-05-01 對 2018-03-01 生日回 nil）。模擬器實測：對 2018-07-02 出生的阿倢，日期選到 2017年9月2日（DatePicker 允許）、貼上 128.456 儲存成功（sqlite Z_PK 21，2017-09-02）；成長頁圖表 X 軸從 0 歲畫起，該點被畫在 0 歲、128 cm，WHO 參考帶從出生畫到 8 歲，其餘 9 筆真實量測全擠在右緣一小段；摘要卡百分位不受影響（跳過該筆）。再加一筆 2014 年紀錄行為相同。

### 8. [新發現] 貼上「nan」可繞過「至少填一項」規則，產生一筆身高體重皆空的幽靈紀錄（未觀察到崩潰）
**嚴重度**：low（需貼上文字才能觸發；後果只是多一筆空紀錄，可刪除）　**驗證信心**：high

GrowthTrackingView.swift:1043-1056：Double("nan") 解析成功，canSave 為 true；(30...220).contains(.nan) 為 false 所以只彈 alert；「仍要儲存」後 record.heightCm = NaN，而 SQLite 在 sqlite3_bind_double 遇到 NaN 會存成 NULL。模擬器實測兩次（9/2 日期一次、2014 年日期一次）：sqlite 皆為 ZHEIGHTCM NULL、ZWEIGHTKG NULL 的空紀錄，紀錄列表出現只有日期沒有數值的一列，摘要卡兩行差值顯示「—」。harness 曾預測 NaN 若是最早一筆會讓 GrowthChartCard.yDomain（763-769）組出 0...nan 觸發 ClosedRange precondition 崩潰（獨立程序 exit 133），但實機把 NaN 紀錄放在最早日期（2014）儲存後 app 仍存活、圖表未畫該點——SwiftData 儲存後值已回讀成 nil，圖表看不到 NaN，因此崩潰路徑實際不可達。修法同第 1 項（isFinite 守門）即可一併解決。

### 9. 百分位標籤邊界不一致與負零顯示
**嚴重度**：info～low（純顯示瑕疵）　**驗證信心**：high

程式碼確認：GrowthTrackingView.swift:1248-1257 percentileLabel 以 p > 99 判 P>99、p < 1 判 P<1，但 percentileInt 用 rounded 後 clamp 到 1–99；588-597 deltaText 用 %+.1f。harness 實跑：percentileLabel(99.4)="P>99" 而 percentileInt(99.4)=99（chip「P>99」配「贏過約 99%」）；percentileLabel(0.6)="P<1" 配 percentileInt=1；String(format:"%+.1f", -0.04)="-0.0"，26.50-26.54 也印出 "-0.0"。屬實，純文案層級。

### 10. WHO 表接縫（2 歲、5 歲 1 個月）同身高隔一天百分位跳動——資料源特性，非程式錯誤
**嚴重度**：info（可接受；若要美化只需在 UI 註腳說明換表）　**驗證信心**：high

讀取 who_lms_boys.json / who_lms_girls.json 確認：0–1856 天逐日、之後每 30.43 天一列；男童 ht M 在 1856.0=110.4969 → 1856.23=110.2647，730=87.8018 → 731=87.1303（WHO 2 歲 length→height 官方 −0.7 cm）。以真實 GrowthStandardsService 跑 harness：男童 110.4 cm 在 1856 天 P49.17、1857 天 P51.06；87.5 cm 在 730 天 P46.06、731 天 P54.81；女童 109.9 cm 在 1856/1857 天 P49.71/P52.38。與審查者數字完全一致，GrowthStandardsService.swift:127-152 的線性內插沒有錯，屬 WHO 官方資料特性，同意列為 info。

### 11. 同步：同日兩台各新增 → 兩筆並存（設計如此）；apply 時 date 不做本地 startOfDay，跨時區可能顯示前一天
**嚴重度**：info（跨時區家庭極少見，且不影響資料本身）　**驗證信心**：high

程式碼確認：SnapshotMergeService.swift:1066 用 GrowthRecord(child:date:) 建立時雖會 startOfDay，但 1071 立刻以 record.date = gSnap.date 覆寫成遠端原始時刻；Family.swift:251-255 snapshotEncoder 用 .iso8601 編成絕對時刻。harness 實跑：台灣 2026-09-02 00:00 編碼為 "2026-09-01T16:00:00Z"，在 America/Los_Angeles 顯示為 2026年9月1日 上午9:00；GrowthRecord.ageDays 以本地 startOfDay 計算也會少一天。同日兩筆並存部分同「同日多筆」項，pairEntities 的 fallbackKeyOf 回 nil 屬設計。同意 info。

## 日記（12 項）

### 1. 照片壓縮實際輸出 3 倍尺寸（4800px、2.4–4MB/張），違反 1600px/0.7 規格，本機、iCloud、匯出、記憶體全部放大 9 倍
**嚴重度**：high　**驗證信心**：high

重現（單元測試，scratchpad DiaryVerifyProbeTests.testPhotoCompressionOutputPixelSize，在 iPhone 17 Pro Max 模擬器 test host 跑）：UIScreen.main.scale=3.0；餵 4032x3024 JPEG 給 DiaryComposeView.compressedPhotoData(from:)（KidHabitTracker/Views/Child/DiaryComposeView.swift:223-233，第 228 行 UIGraphicsImageRenderer(size:) 未指定 format.scale）→ 以 CGImageSource 讀回輸出像素為 4800x3600、2,214,376 bytes；對照組同流程但 format.scale=1 → 1600x1200、643,783 bytes（同素材大 3.4 倍）。審查者留在 scratchpad/blobs 的實機（模擬器）入庫 blob 也是 4800x3600（4,027,740 bytes）與 4800x3204（2,454,936 bytes），與程式邏輯一致。UIImage(data: raw) 的 scale 為 1、size 即像素，故 target 算對了，但 renderer 用主螢幕 scale 3 畫出 3 倍像素的 CGImage，jpegData 依實際像素編碼。DiaryEntry 三個 photo 欄位皆 .externalStorage 並鏡射到 CloudKit 私有庫（Models/DiaryEntry.swift:31-33），所以本機、iCloud 上傳、匯出 zip、清單記憶體確實同步放大。

### 2. 錄音頁未關閉自動鎖定且無 audio 背景模式：小孩講話不碰螢幕 → 自動鎖屏 → 錄音中斷、鎖定後說的話遺失、時長以牆鐘計算失真
**嚴重度**：high　**驗證信心**：medium

程式事實全部核對成立：全專案無 isIdleTimerDisabled；project.yml:87-88 UIBackgroundModes 只有 remote-notification；Services/DiaryRecorderService.swift:460-468 tick 以 Date().timeIntervalSince(startDate) 算 elapsed，506 行 stopRecording 直接把 elapsed 當 duration 入庫，470-475 任何 interruption 都 stopRecording。SDK 標頭（AVAudioSessionTypes.h 626-628）證實「app 被系統暫停時音訊 session 會被中斷」，且 iOS 16 起連 wasSuspended 通知都不再送——沒有 audio 背景模式的 app 鎖屏後進程被凍結、麥克風擷取必然停止，這部分無可反駁。但要指出審查者的模擬器證據不成立：模擬器不會暫停 app——我在 -AppleLanguages (en) 下錄音、LOCK 鎖 40 秒、解鎖後停止存檔，log 顯示鎖定期間 app 持續跑（每 2 秒一次 localspeechrecognition XPC 連線），入庫 audioDuration=98.70s，用 ffprobe 量實際 m4a（去掉 SwiftData inline 1-byte tag）=98.75s，兩者一致；審查者的 1:01 案例經 ffprobe 也是 60.864s。所以「時長失真」只在真機（進程凍結、引擎在鎖定期間沒有 render 而 elapsed 照牆鐘走）才會發生，模擬器無法重現；「鎖定後語音遺失」則由 iOS 背景模式規則確定。iPhone 預設自動鎖定 30 秒，設計卡示範的日記就是 41 秒，故維持 high；confidence 標 medium 是因為真機暫停後究竟是收到中斷即停、還是引擎靜默恢復造成時長差，本環境無法實測。

### 3. [新發現] 小於 1600px 的照片反而被放大 3 倍（800x600 → 2400x1800，檔案變 2.7 倍）
**嚴重度**：medium　**驗證信心**：high

同一探針：餵 800x600 JPEG（114,874 bytes）→ 輸出 2400x1800、309,231 bytes。DiaryComposeView.swift:226 對長邊 ≤1600 的照片 scale=1（不縮），但 228 行的 renderer 仍以螢幕 scale 3 上採樣，等於把訊息量沒有增加的小圖存成 3 倍像素、近 3 倍大小。與上一項同根因，修 format.scale=1 即一併解決；單獨列出是因為「壓縮」對小圖竟是放大，規格文件（34-36 行註解）完全沒料到。

### 4. 「再說一次」重錄硬塞 speechAuthorized: true：語音辨識被拒者重錄後字幕卡誤顯「星寶在聽…」且辨識任務反覆失敗重開
**嚴重度**：medium　**驗證信心**：high

模擬器實際重現（審查者說無法重現是因為只試 zh_TW；en_US 在模擬器支援 on-device）：TCC 設麥克風允許、語音辨識拒絕，以 -AppleLanguages (en) -screenshotMode -screenshotDiary=list 啟動，第一次錄音字幕卡正確顯示「You can still listen later! / Twinkle is listening closely」；停止 → 「Say it again」→「Start over」後第二段錄音字幕卡變成「Twinkle is listening... ▍」且整段 1:26 都不出字。系統 log 佐證背景空轉：重錄後每 2.05 秒新建一條 com.apple.speech.localspeechrecognition XPC 連線（19:33:51.8、53.8、55.9…直到停止），正是 rotateRecognition→pendingRecognitionRestart→tick 2 秒逾時重開（DiaryRecorderService.swift:423-458）的節奏。單元測試 testSpeechRecognizerOnDeviceSupportAndUnauthorizedTask：authorizationStatus=denied 時 recognitionTask 0.01 秒內回 kLSRErrorDomain code=300「Failed to initialize recognizer」→ handleRecognition(failed:true) 必然換手重開。根因確認在 Views/Child/DiaryRecordView.swift:136 retake() 寫死 true，而 startRecording 只看 isAvailable/supportsOnDeviceRecognition（329-336 行）不看授權狀態。

### 5. 匯出把全部媒體同時放在記憶體三份（items＋zip entries＋zip 輸出），日記量大時必被 jetsam；備份頁 onAppear 也在主執行緒讀完所有 blob
**嚴重度**：medium　**驗證信心**：high

獨立重測（testExportPeakMemoryAndTmpLeftovers，100 篇 × 2MB 不可壓縮資料）：items 已在 baseline 511MB 內，export 期間 RSS 峰值 914MB，Δ=402MB ≈ 媒體量的 2 倍，即 Services/DiaryExportService.swift:422-441 archive(directory:) 用 Data(contentsOf:) 讀回全部檔案成 entries、443-502 archive(entries:) 再組整份 zip Data，與 items 三份並存，數字與審查者一致。Views/Parent/DiaryExportView.swift:275 在 MainActor 同步 makeItems（78-92 行讀全部 audioData/photos）、315-334 recomputeStats 在 onAppear 讀全部 blob 只為算 byte 數，均為主執行緒同步工作，SwiftUI 要等這一輪 run loop 結束才會畫出 spinner，凍結先於進度顯示。嚴重度維持 medium：以正確壓縮（每篇 ≈0.3MB 音檔＋0.4MB 照片）一年 300 篇約 200MB → 峰值 600MB 仍可能在 4GB 機型被殺；搭配照片 3 倍 bug 則接近必崩。

### 6. 日記清單非 lazy，切到日記分頁即一次載入所有日記的音檔與第一張照片 blob 並解碼
**嚴重度**：medium　**驗證信心**：high

程式碼核對：Views/Child/DiaryListView.swift:140-156 是 ScrollView{VStack{ForEach}}（非 LazyVStack，全部卡片同時建構）；DiaryEntryCard 222 行讀 entry.photo1Data 解成 UIImage、240 行 entry.audioData != nil；18 行 @Query 抓全部 DiaryEntry 再於 33-36 行過濾小孩。關鍵疑點「判 nil 是否真的載入整份 blob」以探針實測（testExternalStorageNilCheckFaultsWholeBlob：磁碟 ModelContainer、6 篇 × 8MB 音檔，確認落在 _EXTERNAL_DATA 6 個檔）：新 context fetch 後 RSS 514MB，只跑 `entry.audioData != nil` 迴圈後 562MB（Δ48MB＝全部 blob），之後再讀 .count 不再增加——.externalStorage 屬性一經存取即整份載入並常駐於 model 物件。搭配照片 3 倍 bug，100 篇約 300-400MB 常駐，維持 medium。

### 7. 匯出暫存資料夾永不清理：成功留 zip、失敗留半成品、重複匯出疊加，每次佔用一份完整備份的磁碟空間
**嚴重度**：low　**驗證信心**：high

重現：模擬器 app 容器 tmp/ 現存 2 個 DiaryExport-* 目錄各含一份 阿倢的日記_20260902.zip（審查者連按兩次留下的）；探針連續 export 兩次 → tmp 新增 2 個目錄、殘留 400MB；失敗路徑（text 帶 NUL 使 media 檔名非法，audioData.write 於 DiaryExportService.swift:118 拋錯）→ 留下 DiaryExport-…/失敗的日記_20260902/media 半成品目錄。程式碼確認 166 行只 removeItem(stagingDir)，workRoot 與 zip 永遠留下，Views/Parent/DiaryExportView.swift:267-273 重新匯出只把 exportedZipURL 設 nil。降為 low 的理由：iOS 會在 app 未執行且空間吃緊時清 tmp，實際影響是佔空間與「設定→儲存空間」數字難看，不會造成資料損失；修法一行 defer/removeItem 即可。

### 8. 字幕累積器把短 partial 的首字修訂誤判為新句，日記文字出現殘字與重複片段
**嚴重度**：low　**驗證信心**：medium

邏輯重現（testAccumulatorShortPartialRewriteVsRegression）：進→今天→今天去公園 得「進，今天去公園」；他→它們→他們去游泳 得「他，它們，他們去游泳」；我畫了→我話了一隻 得「我畫了，我話了一隻」，與 Services/DiaryRecorderService.swift:92-97（共同前綴/previous 長度 <0.6 即新句）一致。但要補一個關鍵反面事實：同一測試顯示 isNewUtterance(有→欺負)=true 與 isNewUtterance(進→今天)=true 在此判準下是同一種形狀，而「有→欺負」是既有回歸測試 DiaryRecorderServiceTests.testIsNewUtterance 依實機錄影要求必須判為新句的案例；審查者建議的「previous ≤3 字一律視為修訂」會直接打破該回歸測試（前句被蓋掉，正是 1.11 修過的 bug）。所以這是啟發式的先天兩難而非單純 bug，需要時間維度或 SFTranscriptionSegment 的 timestamp 才能分辨；on-device zh_TW 是否真會改寫 1 字 partial 在模擬器（zh_TW 無 on-device）無法觀察，confidence 標 medium，嚴重度 low。

### 9. 麥克風被拒後仍緊接著彈出語音辨識授權對話框
**嚴重度**：low　**驗證信心**：high

模擬器重現：simctl privacy reset microphone 並清掉 TCC.db 的 kTCCServiceSpeechRecognition 列後啟動，點錄音 FAB → 出現麥克風對話框 → 按「不允許」→ 立刻出現「『點點任務』想要取用『語音辨識』」第二個系統對話框 → 再按「不允許」才顯示「星寶聽不到你的聲音」卡。程式碼 Services/DiaryRecorderService.swift:191-199 requestPermissions 先 await requestRecordPermission，不論結果無條件 SFSpeechRecognizer.requestAuthorization。附帶觀察（非程式 bug）：系統對話框固定文案寫「語音資料會傳送給 Apple」，與 app 的用途說明「辨識只在這台裝置上進行」並列顯得矛盾，家長端觀感不佳。

### 10. 刪除小孩（本機操作或另一位家長裝置的 tombstone 合併）會 cascade 清掉只存在本機/私有庫的日記，警語未提及且無先備份引導
**嚴重度**：low　**驗證信心**：high

程式碼核對：Models/UserProfile.swift:64-65 diaryEntries 為 .cascade；Views/Parent/SettingsView.swift:1240-1249 deleteChild 直接 modelContext.delete(child)，207 行確認文案只寫「所有任務和記錄」；Services/SnapshotMergeService.swift:995-1000 對 resolution.deleteProfileIds 的本機小孩 context.delete(victim)。既有測試 DiaryEntryTests.testDeletingChildCascadesDiaryEntries 已證明本機刪除路徑會清光日記（這是設計意圖）；我另寫 testApplyTombstoneDeletesChildWithDiaries 直接呼叫 SnapshotMergeService.apply（merged 帶 profile tombstone、deleteProfileIds=[child.id]）→ profiles=[]、diaries=0，證明遠端 tombstone 路徑同樣靜默 cascade，且日記依 DiaryEntry.swift 鐵則不進家庭快照、另一台家長裝置沒有副本，無法復原。維持 low：需要先有人刪小孩 profile（本身已是明示的破壞性操作），但遠端刪除在本機零提示這點是真的 UX 缺口。

### 11. [新發現] 錄音引擎不監聽 AVAudioEngineConfigurationChange：錄音中輸入硬體取樣率/聲道數改變時引擎自行停止，UI 計時照走、檔案截斷且 audioDuration 仍取 elapsed
**嚴重度**：low　**驗證信心**：medium

未實測（模擬器無法切換音訊路由），依 SDK 標頭 AVAudioEngine.h:884-887 明文：「When the engine's I/O unit observes a change to the audio input or output hardware's channel count or sample rate, the engine stops itself and issues this notification」。Services/DiaryRecorderService.swift 全文只註冊 AVAudioSession.interruptionNotification（386-389 行），沒有 AVAudioEngineConfigurationChange 觀察者也不檢查 engine.isRunning；tick（460-468）只看 state 與牆鐘，引擎停了 UI 仍顯示錄音中，停止後 validator 只驗檔案結構，會把截斷檔配上偏大的 elapsed 入庫。觸發面偏窄（category 未帶 allowBluetooth，AirPods 不會成為輸入；主要是插拔有線耳麥且取樣率不同的情況），故 low。

### 12. [新發現] 照片壓縮在主執行緒同步執行：選 3 張 12MP 照片時每張解碼＋以 3 倍尺寸重繪都卡住 UI
**嚴重度**：low　**驗證信心**：medium

Views/Child/DiaryComposeView.swift:205-220 loadPickedPhotos 在 View（Swift 6 下 View 為 @MainActor）內用 Task{} 啟動，繼承 MainActor；loadTransferable 是 async 但 compressedPhotoData(from:)（223-233）的 UIImage 解碼、4800x3600 CGContext 重繪、JPEG 編碼全部同步在主執行緒完成，每張數百毫秒級（未量測時間，僅依 isolation 推導，故 confidence medium）。搭配 3 倍尺寸 bug 時工作量再放大 9 倍。修 format.scale 後影響縮小，但仍建議丟到 Task.detached 或 ImageIO 縮圖。

## 家長管理（14 項）

### 1. 家長 PIN 輸錯 5 次後永久鎖定且無任何解鎖路徑，提示文字與實際行為相反
**嚴重度**：critical（維持）　**驗證信心**：high

已在模擬器 3279B4B3 以 1.12.1 (3) 現行原始碼建置（scratchpad/dd，diff 與工作樹一致）親自重現：-screenshotMode 啟動→家長管理→輸錯 3 次（prefs plist 出現 pinAttempts=3、pinLockedUntilEpoch）→等 30 秒→第 4 次錯（pinAttempts=4，再冷卻 30 秒）→第 5 次錯→畫面「PIN 已鎖定／請關閉後重新開啟以解鎖」、鍵盤停用，plist 出現 pinPermanentLock=true→xcrun simctl terminate 再 launch→再點家長管理仍是同一鎖定畫面。程式碼證據：PINEntryView.swift:14-16 三個 @AppStorage key；:161-165 attempts>=5 設 isPermanentlyLocked=true；:25-27 isInputDisabled 停用整個數字鍵盤，因此 :151-153 的成功重設永遠不可能到達；全專案 grep 只有 SettingsView.swift:1310-1312 deleteLocalData（家長模式內）會清這三個 key，KidHabitTrackerApp.swift:422-438 wipeAllLocalDataDueToRemoteDelete 不清；:163 註解提到的「Reset PIN Lockout」設定項不存在。唯一出路是刪除 App 重裝（未開 iCloud 鏡像的家庭本機資料全失）。

### 2. 刪除所有家庭資料：雲端刪除失敗後家庭代碼已被清空並重新生成，家庭悄悄分裂
**嚴重度**：high（維持；實際比描述更容易觸發——不必殺 App，切一次 tab 就換碼）　**驗證信心**：high

模擬器親自重現（未登入 iCloud → markRemoteAsDeleted 於 CloudKitSyncService.swift:293 直接回 false）：以 -screenshotRole=parent 進設定，prefs 記錄 familyCode=8FCT3SJANN→刪除所有家庭資料→輸 0000→全部刪除→出現「雲端資料刪除失敗」alert（重試／仍要刪除本機／取消，SwiftUI 對無 cancel role 的 alert 自動補了取消）→此時 plist 已無 familyCode key→按取消→切到總覽再切回設定→plist 變成 familyCode=SGBC4GRRU5，本機資料全在。程式碼：SettingsView.swift:1256-1263 在雲端階段前就清 familyCode；:1274-1293 失敗只 showCloudDeleteFailedAlert 不還原；:218-223 alert 無還原路徑；:363-368 handleOnAppear 見空代碼就 generateFamilyCode()。補充審查者沒寫到的後果：因為 pendingCloudDeleteCode 是 @State（:89）且 deleteAllData 每次都以當前 familyCode 覆寫它（:1256），代碼一旦被重生後，之後再按一次「全部刪除」成功也只會 tombstone 新代碼，原家庭的雲端紀錄永遠不會被刪除／通知另一台裝置。

### 3. 成長等級門檻可設成非遞增（無驗證），等級判定與進度條隨之失真
**嚴重度**：medium（維持）　**驗證信心**：high

以 scratchpad 探針測試（ParentMgmtVerifyProbeTests.testNonMonotonicLevelThresholdsSkipTier，in-memory SwiftData，5/5 通過）重現：門檻 0/50/40/400/1000 時，30★ 的 currentLevelIndex=0、nextLevelTier.required=50、levelProgress=0.6（進度條說往小幼苗 50），但 45★ 就直接 currentLevelIndex=2「Tree2」，小幼苗永遠到不了；58★/127★ 皆為 Tree2，與上一階段截圖 13/14 一致。程式碼：SettingsView.swift:1770-1785 save() 只做 max(1, requiredStars)，不與前後階比較；UserProfile.swift:95-103 取「最高 order 且門檻已達」；:1693 order 0 仍可編輯星數但 :1776 存檔時靜默鎖 0，屬實。

### 4. [新發現] PIN 錯誤計數永不衰減：冷卻結束後 attempts 不歸零，只有輸對才重設，放大永久鎖定的觸發機率
**嚴重度**：medium（放大 #1：家長今天打錯一次、小孩下週亂按兩次即累計）　**驗證信心**：high

模擬器實測 prefs 演進：第 3 次錯 pinAttempts=3＋30 秒冷卻→冷卻到期後 PINEntryView.swift:117-127 只把 lockedUntilEpoch 歸 0，attempts 仍為 3→下一次錯立刻 attempts=4 再冷卻 30 秒→再一次錯 attempts=5 永久鎖。程式碼 :151-153 只有 verifyAndMigratePIN 成功才 attempts=0，且 @AppStorage 跨天跨重啟累積。一般鎖定設計會在冷卻期滿或成功後歸零；這裡等於「兩次成功登入之間的所有錯誤」都計入 5 次上限，讓 #1 極易被日常誤觸達成。

### 5. 設定頁 iCloud 診斷把 CloudKit .none 誤報成「已啟用 (.automatic)」
**嚴重度**：low（只影響診斷文字，但排查同步問題時會誤導）　**驗證信心**：high

兩種方式驗證：(1) macOS swiftc 與 (2) iOS 模擬器內探針測試 testCloudKitDatabaseNoneDescriptionContainsAutomatic 都得到 String(describing: .none) = "CloudKitDatabase(_automatic: false, _none: true, _privateDBName: nil)"，含 "automatic" 子字串；KidHabitTrackerApp.swift:128-136 先判 contains("automatic") 所以 .none 永遠落在第一分支寫入「CloudKit 已啟用 (.automatic)」。上一階段截圖 09_up1.png 在硬編 .none 的模擬器（:107-109）確實顯示該字串，SettingsView.swift:980,1015-1020 原樣呈現。實機關閉 iCloud 同步（:111 走 .none）會同樣誤報。

### 6. 週／月摘要小孩端漏掉補救任務，且總覽「本週概況」與明細頁的口徑、時間窗不一致
**嚴重度**：low–medium（顯示口徑不一致，不影響星星入帳）　**驗證信心**：high

探針測試 testMakeupInstanceCountedDifferentlyByThreeFilters 以同一個孩子的 1 筆一般已通過任務＋1 筆已通過補救任務重現三種口徑：Dashboard 口徑=1、家長端 WeeklySummary（childFilter nil）=2、小孩端 WeeklySummary（childFilter child）=1、若改用 owningChild=2。程式碼：DashboardView.swift:500-505 只走 child.assignments→instances（補救任務掛在 UserProfile.makeupInstances，TaskInstance.swift:37,59）；WeeklySummaryView.swift:28,40-43 與 MonthlySummaryView.swift:36,50-53 用 assignment?.assignedTo（補救任務為 nil→小孩端被排除、家長端全收）；ApprovalQueueView.swift:200-204 補救通過時 status=.approved、reviewedAt=now 所以確實會進摘要。時間窗差異屬實：Dashboard :501 用 Date()-7 天，WeeklySummary :16-22 用 startOfDay-7 天。

### 7. ParentPINGateSheet 鎖定只存在記憶體，關閉重開即重置——對同一組家長 PIN 開了無限次嘗試的側門
**嚴重度**：low（維持；註解明示為刻意設計，但確實削弱主閘門的持久鎖定）　**驗證信心**：high

ParentPINGateSheet.swift:20-25 attempts/lockedUntil/isPermanentlyLocked 全為 @State，:11-13 註解明說 deliberately NOT persisted；:146 驗證的卻是與 PINEntryView.swift:149 相同的 family.verifyAndMigratePIN，即同一組家長 PIN。每次開啟 sheet 可連猜 3 組（第 3 次才進 30 秒冷卻，:153-158），取消重開即歸零，MyProfileView.swift:91-104、503 的生日／相片閘門都能反覆觸發；猜中後同一 PIN 即可過 PINEntryView 進家長模式。VerifyDeletePINView（SettingsView.swift:2200-2205）同樣是記憶體鎖但已在家長模式內，影響不同。屬設計取捨而非誤讀，但審查者的結論成立。

### 8. 設定頁 notificationsEnabled 的 onChange 對程式性狀態刷新也會重排每日提醒，可能取消當天的抑制
**嚴重度**：low（觸發條件窄：通知列必須在狀態非同步回寫的當下已被 List 建立）　**驗證信心**：medium

程式碼層面確認：SettingsView.swift:54 初值 false；:1439-1446 checkNotificationStatus 非同步以 pending 是否含 "daily-reminder" 回寫；:847-857 onChange 不分來源一律 requestPermission()+scheduleDailyReminder；NotificationService.swift:45-59 先 removePending 再加回 repeats:true，若當時 pending 的是 :71-91 suppressDailyReminderForToday 換上的「明天單次」，就被換回今天也會響的重複提醒。未做執行期重現：模擬器無法授權通知（requestPermission 在 :17 被 #if !simulator 排除，center.add 無授權不會進 pending），且 List 列惰性建立使 iPhone 上首次進設定時通知列通常不在畫面內，審查者自己也註明機率有限。

### 9. 家長端編輯小孩／家長／等級、新增小孩後不會立即推送同步，與頁尾「任何資料變更都會自動推送」不符
**嚴重度**：low（維持）　**驗證信心**：high

逐一核對：EditLevelView.save（SettingsView.swift:1770-1785）只 modelContext.save()；EditParentView（:1826-1833）與 EditChildView（:1897-1906）只改欄位＋updatedAt＋dismiss，兩者連 @Environment(\.modelContext) 都沒有，全靠 autosave；AddChildView.addChild（:2091-2098）save 後直接 dismiss；四處皆無 sync。對照同檔 deleteChild :1246-1248、bonus toggle :722、restoreDefaultItems :1431 都有 sync。grep 全專案 sync 觸發點確認沒有其他機制補上；.sheet 關閉不會重跑 NavigationStack 的 onAppear。審查者略漏一點：切回設定 tab 會再跑 handleOnAppear（:384）觸發 sync，所以延遲上限是「下次進設定頁／其他 mutation／60 秒節流的回前景」，結論仍成立。

### 10. 檔案匯入沒有 snapshot 版本閘門（雲端與加入路徑都有）
**嚴重度**：low（影響被高估：雲端上的 v5 紀錄有 performSync 版本閘門保護，不會被覆蓋）　**驗證信心**：high

探針測試 testFutureVersionSnapshotDecodesSilently：version=5 且帶未知欄位的 JSON 以 JSONDecoder.snapshotDecoder 解 FamilySnapshotData 成功（synthesized Codable 忽略未知 key），currentVersion=4；SettingsView.swift:1336-1346 importFamilyData 解碼後直接進 pendingImportSnapshot→applyImport→mergeRemote（:1352-1358），確實沒有 CloudKitSyncService.swift:186-193、263-266 那種 SnapshotVersionProbe 閘門。但「以 v4 格式上傳覆蓋雲端紀錄」只在雲端紀錄本身 ≤v4 時發生（performSync :188-193 會擋 v5 雲端紀錄不讀不寫），此時雲端並無 v5 資料可被毀；真正影響是匯入檔的 v5 專屬欄位被靜默丟棄且無提示。

### 11. 多個 sheet 的「取消」工具列按鈕被裁切成一個殘缺字（iOS 26 工具列）
**嚴重度**：low（維持；僅在 iOS 26.4 模擬器驗證，iOS 17/18 未驗）　**驗證信心**：high

本次以 1.12.1 (3) 在 iOS 26.4 模擬器打開「刪除所有家庭資料」的 VerifyDeletePINView（SettingsView.swift:2295-2296 使用 DoodleToolbarTextButton）親眼看到左上角膠囊只剩半個「取」字；上一階段截圖 11_edit_level.png、f10_cancel_crop.png 在編輯等級／新增任務 sheet 相同。ParentDoodleComponents.swift:124-142 的 doodle 分支用 .buttonStyle(.plain)＋自畫 Capsule，Text 無 fixedSize/lineLimit，在 iOS 26 玻璃工具列的 cancellationAction 位置被壓縮；同元件在 confirmationAction（儲存）位置正常，PINEntryView 用系統 Button("取消") 也正常，佐證問題在自訂元件與 cancellationAction 的組合。

### 12. PIN 輸入頁在 PIN 已變更後仍顯示「預設 PIN：0000」
**嚴重度**：low（維持）　**驗證信心**：high

PINEntryView.swift:105-107 為固定 Text("預設 PIN：0000")，不看 Family.swift:122-129 的 isUsingDefaultPIN；本次模擬器每張 PIN 閘門截圖底部都有該字樣，上一階段在改 PIN 為 1234 後的截圖 22_pin_entry.png 亦然。屬實。

### 13. 強制改 PIN 依賴 autosave 且立即清旗標；非強制流程可再把 PIN 設回 0000
**嚴重度**：low（維持；autosave 視窗極短，但儲存失敗時完全無提示）　**驗證信心**：medium

SettingsView.swift:1620-1634：confirmPIN 相符後只 family.setPIN(newPIN)→onCompleted?()（:326-330 立即 removeObject("needsPINSetupAfterJoin")）→dismiss，ChangePINView 沒有 modelContext、沒有 try save，也不像同檔其他路徑有「儲存失敗」alert；:1622 只有 isForcedSetup 才擋 0000。探針測試 testSetPINBackToDefaultIsAccepted 確認 setPIN("0000") 被接受且 isUsingDefaultPIN 隨即為 true，因此下次任何 join 又會被強制改 PIN。autosave 通常在同一 run loop 內完成，「設好瞬間被殺」的視窗很窄，未做執行期重現。

### 14. [新發現] SettingsView 通知 toggle 的程式性 true→false 也會走 cancelAllNotifications，順手把 dailyReminderEnabled 設成 false，之後 restore 永不再排程
**嚴重度**：low（觸發條件窄，但一旦發生是每日提醒靜默永久停用）　**驗證信心**：medium

與 #7 同一個 onChange（SettingsView.swift:847-857）的另一半：newValue 為 false 時呼叫 NotificationService.cancelAllNotifications（NotificationService.swift:159-164 會 set(false, forKey: reminderEnabledKey)），而 :1439-1446 checkNotificationStatus 在每次 onAppear 以「pending 是否含 daily-reminder」回寫。可能序列：抑制後的「明天單次」提醒在 App 仍在前景、設定 tab 曾捲到通知列（列已建立、@State 為 true）時觸發並被消耗（無 scenePhase 變化，KidHabitTrackerApp.swift:247 的 restore 不會跑）→使用者切回設定 tab→onAppear→pending 為空→notificationsEnabled=false→onChange→reminderEnabledKey=false→此後 restoreDailyReminderIfNeeded（:96-98）永遠 guard 掉。純程式碼推導，未執行期重現（模擬器無法授權通知）。
