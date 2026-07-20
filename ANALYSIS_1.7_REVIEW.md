# 點點任務 1.7 全面體檢報告（2026-07-20）

> 分析方式：56 個獨立 AI agent 分工——六區平行讀碼、雙線獨立根因深挖（結論互相印證）、
> 正確性／UX／架構／App Store 四視角審查，44 項發現逐項由獨立驗證者讀碼對抗驗證，全數屬實存活。
> 本報告伴隨 branch `fix/template-delete-and-wishlist`（1.7.1 候選）一起提交。

## 一、執行摘要

1. **使用者回報的「範本刪不掉」已找到根因並修復**——不是同步問題，是刪除語意從未接到任務生成層：
   刪範本只把 `isActive` 翻 false，底下的指派（assignment）沒停用，排程器每次啟動只看指派、
   照樣為「已刪」範本生成當日任務。**重開 app 不但無效，反而正是觸發再生成的動作。**
2. **使用者許願的三項功能全數落地**：拖曳排序、就地編輯（任務＋獎勵，改難度不用再刪掉重建）、指定一週哪幾天。
3. 體檢另外挖出 **7 項 critical、18 項 high** 的問題。其中資料毀損類的止血修復已納入本版；
   同步架構的根本問題（LWW 整包覆蓋、公開資料庫隱私）需要 1.8 專版處理，見第四節路線圖。

## 二、回報 bug 完整解剖

症狀：家長端刪除內建範本任務後，小孩端範本任務依然存在，重開 app、重開機都無效。

根因鏈（兩條獨立深挖路線結論一致）：

| 站點 | 檔案 | 問題 |
|---|---|---|
| 刪除入口 | TaskManagementView.swift:188-195 | `deleteTemplates` 只設 `template.isActive = false`，不停用該範本的 assignments、不清當日任務、也不呼叫 `syncNow`（全 app 唯一漏掉同步的刪除動作） |
| 任務生成 | TaskSchedulerService.swift:13 | `generateTodaysTasks` 只過濾 `assignment.isActive`，完全不看 `template.isActive`——每次 app 啟動都重新生成「已刪」範本的今日任務 |
| 小孩端顯示 | TaskSchedulerService.swift:105-111 | `todaysTasks` 只按日期過濾，連 assignment 狀態都不看 |

註：1.6 的 commit 訊息寫「add soft-delete」，但模型從未有 `isDeleted` 欄位，實際只是在 Views 層把 `isActive` 翻 false——flag 在整條資料流上沒有任何消費者。

修復（1.7.1，四道防線）：
1. `deleteTemplates` 連動停用 assignments、刪除今日尚未動工的任務、補 `syncNow`（已提交待審與歷史紀錄保留）。
2. 排程器加守門：範本已停用（或斷鏈）就不生成。
3. 顯示層過濾已刪範本的未完成任務。
4. **啟動自癒（`reconcileAssignments`）**：已中招的使用者升級後自動清掉殘留指派與當日殘卡，不需重裝。

## 三、1.7.1 交付內容

### 3.1 使用者許願三功能
| 許願 | 實作 |
|---|---|
| 變更排列順序 | `TaskTemplate`／`Reward` 新增 `sortOrder` 欄位；家長端範本與獎勵清單支援拖曳排序（EditButton），小孩端任務卡與獎勵商店同步照此順序顯示 |
| 任務／獎勵內容編輯 | 範本編輯 sheet（名稱／說明／圖示／類別／難度／拍照證明），難度改了點數自動重算——**不用再刪掉重建，順序也不會跑掉**；獎勵編輯 sheet（名稱／圖示／星星數／等級） |
| 指定一週哪幾天 | 新元件 `WeekdayPickerView`：每天／平日／週末快捷＋七天自選 chip。資料層 `RecurrenceRule.custom` 本來就支援、只差 UI。順手修掉「開編輯視窗會把平日／週末排程靜默改成每天」的舊 bug；排程改動當天即生效 |

### 3.2 同步止血（資料毀損路徑）
- **join 家庭不再上傳「零小孩」快照**：原本加入者一進來就用空名單覆蓋雲端，原家長裝置套用後全部小孩（含星星、歷史）會被連鎖刪除——這是比回報 bug 更危險的路徑。
- 套用快照對「零小孩快照」加防呆，不再刪光本機小孩。
- `performJoin` 輸入別人家代碼後按「取消」，不再污染本機 `familyCode`（原本會導致把自家資料覆蓋到**對方家庭**的雲端）。
- 小孩提交任務、家長新增獎勵、刪除獎勵、兌換審批全部補上 `syncNow`（原本這些變更永遠不會主動上雲）。
- 兌換審批加冪等守門，快速連點「拒絕」不再重複退星。

### 3.3 快照格式 v3（編輯功能的安全前提）
原快照以「名稱」當身分：小孩改名＝整個小孩連紀錄被刪、範本同名互蓋、改名斷鏈。
v3 全部改帶穩定 UUID（先按 id 匹配、舊快照 fallback 名稱），並補上原本會遺失的任務說明與排序。新舊版互讀皆相容。

### 3.4 UX 保護與正確性
- 刪除（範本／指派／獎勵）加確認對話框，標明影響範圍。
- 設定頁新增「恢復預設任務範本與獎勵」——內建 17 範本＋9 獎勵誤刪後終於有後悔藥（原本無任何補救管道）。
- 單次任務日期時區修正：原以 GMT 序列化，台灣早上 8 點前建立的單次任務會提早一天出現。
- `ITSAppUsesNonExemptEncryption` 入 Info.plist（上傳不再手動回答出口合規）；Privacy manifest 補申報 Device ID。

## 四、1.8 路線圖（本次未動、按優先序）

### P0 —— 同步架構（多數剩餘問題的共同根源）
現況是三軌並行、互不協調：SwiftData 私有庫自動鏡射＋公有庫整包 JSON 快照（last-writer-wins）＋一個只做診斷的 CloudKitSharingService（**產品所稱的 CloudKit Sharing 實際不存在**）。後果：
- 任何舊資料裝置開一次設定頁，就用舊快照整包覆蓋雲端（復活已刪項目、回捲星星數）。
- 接收端只在冷啟動查一次更新、還要手動按「套用」並被強制登出；按「套用」＝全刪重建，小孩當日進度與完成歷史蒸發。
- 衝突判定只比裝置名不比時間戳；同 Apple ID 兩台裝置會複製出多個 Family 而 UI 寫死取第一個。
- 快照不含 TaskInstance：跨 Apple ID 家庭的「小孩交任務→家長審核」核心閉環結構性斷裂；「通知家長」只是小孩裝置上的本機通知。

建議方向：改 CKShare 私有庫共享（原生受邀模型）或至少改為欄位級 upsert＋時間戳仲裁＋CKQuerySubscription 推播；把「save+syncNow」收斂成單一資料層 API 杜絕遺漏。

### P1 —— 隱私與送審（上架風險）
- **兒童個資與家長 PIN hash 存於 CloudKit 公開資料庫**，僅憑 6 碼代碼即可拉走整包（小孩姓名、行為紀錄），4 位 PIN 可離線暴破。短期：加長代碼、PIN hash 移出快照；中期：併入 P0 的 CKShare 改造。
- JSON 匯出檔同樣內含 PIN hash+salt，且 UI 鼓勵 AirDrop／訊息傳送。
- 帳號刪除不完整：未啟用家庭代碼時跳過 iCloud 私有區清除（App Store 5.1.1(v) 風險）。
- 迴避 Kids Category 的定位下，小孩端仍可直接改生日／頭像照片，建議加家長 PIN 守門（5.1.4）。
- 通知權限每次冷啟動無情境直接彈（小孩也會看到），應移到家長端有情境時請求。

### P2 —— 品質累積項
- CloudKit 容器初始化失敗靜默退本機模式，使用者無感失去同步（家長端應有顯著提示＋自動重試）。
- `syncDeviceId` 存 UserDefaults，備份還原會撞號導致永遠跳過對方更新（應改 Keychain ThisDeviceOnly）。
- 快照 version 欄位無檢查機制：舊版 client 會靜默抹掉新版欄位（本次 v3 靠 optional 相容，長期要版本仲裁）。
- 刪單一指派後當日殘卡（1.7.1 已修）以外的「封存清單／還原」UI；小孩兌換失敗靜默無回饋；每日提醒不看完成狀態照發。
- 審核文件過期（標題停 1.5、宣稱的相簿權限說明實際不存在、Support URL 是 mailto）。
- 雙套等級系統並存（`LevelInfo` enum 疑為遺留物）；平日／週末集合在兩處 hardcode。

## 五、驗證紀錄
- Round 1（bug 修復＋三功能）：兩位獨立 reviewer（規格符合性／惡意找碴）皆判 PASS，模擬器 build 綠燈；發現的 7 個 low 項全數在 Round 2 修復。
- Round 2（止血批次）：獨立 reviewer 逐項驗收 PASS——A4 join 路徑逐步核對、C1 時區以 +8 推演確認舊資料同日、B2 恢復預設三分支 idempotent、Round 1 核心未被改壞；Info.plist 與 privacy manifest 經 plutil 驗證。
- Round 2 驗收發現的 4 個 low 項中 2 個已修（刪除範本 index 邊界防護、DataSeeder 註解修正）；其餘 2 個（confirmationDialog 期間 offsets 時間窗——既有 pattern、負 UTC offset 時區的舊單次任務位移——不影響台灣用戶）記入 P2。
- 最終 build：模擬器 BUILD SUCCEEDED。
