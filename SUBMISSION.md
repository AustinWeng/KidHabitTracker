# 點點任務 — App Store 上架進度

> 上次更新：2026-09-28（compiled source `d196dbb`／r4 不變、不重包；限定測試與精確 scope 清理已完成，Gibbs final clean A／B PASS；使用者表示自行按送審，主上輪 GUI 已見 1.17.0 build 11 Waiting for Review、Manually release checked，已送審未正式發布；Kant 本輪 GET 已確認 WAITING_FOR_REVIEW／build11／MANUAL；測控程序全部停止，B83805 最後退出碼未取得、不宣稱 exit0，不杜撰送審時間／主 agent 提交）
> 目前版本：**1.16.0 (2) 已上架（2026-09-19 13:31 手動發布，READY_FOR_SALE）**，兩機實測紀錄見 TWO_PHONE_TEST_1.16.md｜前一版 1.13.0（2026-09-03）｜**1.15.0 (1)(2)** 只留 TestFlight，不單獨上 App Store｜**1.16.0 (2)** 已於 2026-09-19 07:33 送審，**同日中午審核通過（PENDING_DEVELOPER_RELEASE）**（發布方式 MANUAL：兩支實機測試後才由 Austin 手動發布；1.14 iOS 27 修正＋1.15 旅行回憶＋1.16 旅行回憶全家共享＋家庭刪除與同步安全修正同車），見下方「1.16.0」節｜**1.17.0 build 11 r4 已上傳成功／VALID，兩台 TestFlight 已更新 11；使用者自行送審，主 GUI 已見 Waiting for Review，MANUAL，未正式發布**；9/25 的 build 4（5bff3e2，當日 21:43 VALID）保留為歷史基準，開著雙向送審的策略不變。最新門檻見下方「1.17.0」節。
> 下次打開時請說：「**繼續上架點點任務**」

---

## 1.17.6 (16) code review 七條阻擋級修正（2026-11-10 **已送審 WAITING_FOR_REVIEW**，審核通過後自動發布；PR #21 已合併 main 1b55abf、出貨 PR #22 已合併 main 5e9635f，自 release/1.17.6-b16 6add94a 出 build 16）

### 內容
- 起因：1.17.5 (15) 上架後做了一次整體 code review（報告 `docs/1.17.5/REVIEW_1.17.5_fable.md`，PR #20），找到七條阻擋級。這一版照報告 §5 第 1～7 列修完（分支 `fix/1.17.6-review-blockers`，十個 commit）。
- 修了什麼：
  - C-P1-1：合併工具的內建範本配對只配封存狀態相同的兩列，封存的不再和有效的配成一對。
  - A-P1-2：星星時鐘比較改成一致的排序；一側有星星時鐘、另一側沒有時，有時鐘的贏，不再退回比個人資料的修改時間；`.distantPast` 哨兵視同沒有時鐘。
  - A-P1-1：被自己墓碑判死的小孩列不再進同名配對，刪掉再建同名小孩不會把舊資料接到新小孩。
  - E-P1-1：排程日索引與今日清單排除被撤銷的補救任務；一般任務過期仍算漏做。
  - C-P1-2＋橫向主題：同步確認卡等處選小孩列改用 `liveRow`／`liveChildren`，不會選到合併後脫離家庭的孤兒列。
  - D-P1-1：刪除確認改用共用的家長 PIN 閘，錯誤次數與鎖定時間寫進 UserDefaults，關掉重開不會重置。
  - B1-P1-1：建立者發布遇到衝突重試時重新判斷總開關，已被關掉就整輪停手。
- 不動線上格式：CloudKit schema、資料模型、`FamilySnapshotData`、Production `appconfig-v1`（維持 {memberSyncEnabled 1, generation 1, minBuild 4, heldChildDeletionHours 24}）都沒改；字串檔沒有新增鍵。
- 驗證：全量 1,921 支、2 支跳過、0 失敗（iPhone Air，HEAD 5851dba，與 main 1b55abf 內容相同）；刪除確認畫面在模擬器手動驗過；合併後由兩個沒參與實作的審查 agent 複驗十個 commit，兩條線都通過。iPad 上的 PIN 閘版面沒有實機看過。
- 沒有修的：報告 §5 第 8 列第二級四條（B1-Q-1、B2-Q-1、B2-Q-2、E-Q-1），以及複驗提出的建議（「更改 PIN」畫面驗目前 PIN 沒有鎖定、刪除後復活的同名小孩仍會按名字合併、`liveRow` 不限主家庭、發布停手後不一定補一輪）。

### 版本與出貨
- `MARKETING_VERSION` **1.17.6**（ASC 上 1.17.5 已 READY_FOR_SALE，不能再收 1.17.5 的 build）、`CURRENT_PROJECT_VERSION` **16**（> ASC 所有版本最大的 build 15，≥ Production appconfig-v1 minBuild 4）。
- 出貨：`release/1.17.6-b16` 自 main 1b55abf 開出、6add94a 改版號（xcodegen 重生 pbxproj）；2026-11-10 13:55 archive（Xcode 27.2 27B52，Info.plist 1.17.6 / 16，entitlements 與 build 15 相同），`xcodebuild -exportArchive`＋`build/UploadOptions.plist` 直接上傳 **13:57 Upload succeeded／EXPORT SUCCEEDED**（`upload_b16.log`，~/Library/Caches/claude-kht/kht-1176-rel/build/）；14:07 ASC build 16 VALID。
- 送審：2026-11-10 18:44 在 ASC 網頁建 1.17.6 版本、三語 What's New（zh-Hant 289、en-US 932、ja 468 字元；草稿 `whatsnew_1.17.6_*.txt`，~/Library/Caches/claude-kht/）、綁 build 16、Automatically release、全量立即發布、Submit for Review；API 核對 **WAITING_FOR_REVIEW／build 16／AFTER_APPROVAL**。描述、關鍵字、截圖與審查備註沿用 1.17.5（審查備註仍以「New in 1.17」開頭，沒改）。What's New 第二條只涵蓋「刪掉再新建同名小孩」，「刪除後復活的同名小孩仍按名字合併」這版沒修；日文沒有另外找人校過。

---

## 1.17.5 (15) 合併工具的範本／獎勵去重＋整理卡（2026-11-06 **已送審 WAITING_FOR_REVIEW**，審核通過後自動發布；PR #17 b9f6c53、PR #19 ed250fc 已合併 main，自 release/1.17.5-b15 6064af3 出 build 15）

### 內容
- 起因：同事案例（1.7 手機是建立者、同 Apple ID 的 iPad 用代碼加入＋私有庫鏡射）在 1.17.1 (14) 按「合併」之後，「新增任務 → 選擇範本」每個範本出現兩次、小孩今天同一項兩張卡。1.7 的快照不一定帶範本 id，iPad 加入時照標題新建、id 不同；合併只用 id 去重，同 id 的輸家也還掛在家庭裡。
- 修了什麼（分支 `fix/1.17.5-template-dedupe`，報告 `docs/1.17.5/IMPL_REPORT_1.17.5.md`，規格 §9 F35、F36）：合併的範本／獎勵先在各家庭內同 id 收斂，再跨來源家庭三層配對（id → builtinKey → 標題且 isActive 相同），輸家脫離家庭，範本／獎勵id 不同的輸家加墓碑；快照合併時墓碑只殺自己的 id、不順著標題配對殺活著的列（整理卡審查補修 P1，取代先前的不加墓碑）；同小孩同範本、排程完全相等的重複指派收成一筆（同 id 的副本先收斂、不加墓碑；id 不同的多的停用並加指派墓碑；實例逐筆搬，不讓已審核紀錄被排程器刪掉）；範本／獎勵清單只列還在家庭裡的列；第二階段收脫離家庭的空列。
- 不動線上格式：CloudKit schema、`FamilySnapshotData`、Production `appconfig-v1` 都沒改；沒改 `SnapshotSchema`、`CloudKitSyncService`；`SnapshotMergeService` 只在範本／獎勵段加墓碑守門（整理卡審查補修 P1，不改格式）；第一段沒有新字串。
- **第二段：整理卡**（分支 `fix/1.17.5-catalog-tidy`）：上面的修正只在按合併卡時跑，已經在 1.17.1 (14) 按過合併的家庭不會再出合併卡（輸家變空殼），主家庭裡的重複範本／獎勵／指派留著。新增「有重複的範本或獎勵」整理卡（設定 → 小孩管理，接在合併卡後）與總覽橫幅：偵測只看主家庭、和合併用同一套三層規則；家長按「整理」輸入 PIN 後在主家庭內去重（範本／獎勵每組留最早建立的、指派與兌換搬到留下的那份、多的指派停用），日誌寫同一份，第二階段照舊處理；整理前先在家庭內同 id 收斂（審查補修 P2）。線上格式不動；`Localizable.xcstrings` 新增 8 個鍵（三語）。
- **給同事的處置**：更新到 1.17.5 後，到「設定 → 小孩管理」按「整理」、輸入家長 PIN。

### 版本與出貨
- `MARKETING_VERSION` **1.17.5**（ASC 上 1.17.1 已 READY_FOR_SALE，不能再收 1.17.1 的 build）、`CURRENT_PROJECT_VERSION` **15**（> ASC 所有版本最大的 build 14，≥ Production appconfig-v1 minBuild 4）。
- 出貨：`release/1.17.5-b15` 自 main b9f6c53 開出、83222f9 改版號，PR #19 合併後把 main ed250fc 併進來（6064af3，xcodegen 重生無差異）；2026-11-06 07:2x archive（Info.plist 1.17.5 / 15，entitlements 同 build 14），`xcodebuild -exportArchive`＋`build/UploadOptions.plist` 直接上傳 **07:36 EXPORT SUCCEEDED**（`upload_b15.log`，~/Library/Caches/claude-kht/kht-1175/build/）；07:56 ASC build 15 VALID。
- 送審：2026-11-06 在 ASC 網頁建 1.17.5 版本、三語 What's New（zh-Hant 290、en-US 920、ja 446 字元；草稿 `whatsnew_1.17.5_*.txt`）、綁 build 15、Automatically release、Submit to App Review；API 核對 **WAITING_FOR_REVIEW／build 15／AFTER_APPROVAL**。ASC 登入中途過期一次，Austin 重新登入後完成。
- 給同事：更新到 1.17.5 → 總覽橫幅「有重複的範本或獎勵」→ 設定 → 小孩管理 → 「整理」→ 家長 PIN；上架前不要在「編輯」刪重複範本（會連帶停用指派）。

---

## 1.17.4（進行中，2026-11-01 起；未合併、未上傳）

### 內容
- 起因：同一個 Apple ID 的 iPad 用家庭代碼加入後，iCloud 又把手機原本的家庭帶過來，iPad 上同一位小孩出現好幾份、家長清單多一個名字，星星被舊副本蓋掉；手機停在 1.7，還會跳「收到同步資料」。設計見暫存資料夾的 `DESIGN_dup_children_guard.md`（Opus 唯讀分析、Fable 審定，基準 43ca818）。
- 三組平行實作（各自 worktree，合併順序：低風險組 → A 的 D0/D1 → B → A 的 D2/D3）：
  - **低風險組**（分支 `fix/1.17.4-low-risk`）：設定 → iCloud 同步 → 同步診斷與同步實驗室加一行「這台有 N 份家庭資料；M 位小孩有重複（id 相同 K 份、名字相同 J 位）」，只讀不寫，先上 TestFlight 請兩台各截一張，確認「多份同一個小孩是同一個 id」（設計假設 1）再做 A 的 D2；`WHATS_NEW_1.17.1.md` 第四輪三語草稿。
  - **A：重複小孩**。D0 同一個小孩 id 在快照裡只取一筆（匯出、合併配對、星星基準、`apply` 都用同一條規則）；D1「目前的家庭」改成決定性的主家庭，取代 `families.first`；D2＋D3 家長確認的合併工具（總覽橫幅＋設定 → 小孩管理的合併卡，家長 PIN、動手前自動備份，兩階段：先搬關係，等這台匯出成功後才刪空列；同 id 合併不寫小孩刪除標記）。同名不同 id 只提醒、不合併。
  - **B：同 Apple ID 加入守門＋殘留 1.7 裝置**。同一個 Apple ID 用代碼加入且這台 iCloud 同步開著時，不建新家庭，改成等 iCloud 帶來原本的家庭後自動接上；學到同 Apple ID 的 1.7 裝置識別碼後，寫家庭記錄時沿用它的 `deviceName`，讓 1.7 不再跳「收到同步資料」。**待 Austin 決定**：雙向開關關閉（1.16 路線）時要不要也這樣寫（會打破「關閉時一個位元都不多寫」的慣例）。

### 不改線上格式
- 不改 CloudKit schema、Production `appconfig-v1`（維持 {memberSyncEnabled 1, generation 1, minBuild 4, heldChildDeletionHours 24}）、`FamilySnapshotData`／`SnapshotSchema` 的欄位、成員記錄 JSON。
- 新增的只有本機狀態（合併日誌、等待中的同 Apple ID 加入、學到的舊版識別碼）與既有欄位 `deviceName` 的內容。同步路徑不靜默刪小孩。

### 版本
- **下一個 build 是 14**（ASC 已收過 1.17.1 (13)；≥ minBuild 4）。`MARKETING_VERSION` 要不要從 1.17.1 往上調，等 1.17.0／1.17.1 的審核與發布狀態再決定；改 `project.yml` 後用 xcodegen 重產 `.xcodeproj` 一起提交。
- 實機驗證必做：兩台同 Apple ID、一台開飛航，另一台做完合併兩階段後再恢復網路，看日記與任務紀錄還在不在（設計假設 2：第二階段刪空列的安全性）。
- What's New：`WHATS_NEW_1.17.1.md`「第四輪草稿（1.17.4）」三語；**en-US 四輪合計 5,053 字元超過 4,000 上限**，定稿時要精簡（附了精簡版，但仍需刪第二輪）。

---

## 1.17.1 (14) 另案三（2026-11-01 **已上傳 TestFlight**；未送審）

### 現況
- 內容：build 13 的全部＋ **1.17.4 另案三**（PR #14，main 70fb0f5）：同 Apple ID 重複小孩的防擴散（快照同 id 只取一筆、決定性主家庭）與家長確認的合併工具（第二階段刪空列**預設關閉**，同步實驗室可開）、同 Apple ID 用代碼加入改為等 iCloud 鏡射、建立者沿用同 Apple ID 上 ≤1.7 裝置的 `deviceName` 讓 1.7 不再跳「收到同步資料」（1.16 路線也做，待 Austin 確認）、設定頁同步診斷顯示重複份數。設計、三份實作報告、fresh Opus 審查在 `docs/1.17.4/`；規格 §9 F32–F34。
- 版本：`MARKETING_VERSION` 維持 **1.17.1**（ASC 上 1.17.1 沒有 App Store 版本），`CURRENT_PROJECT_VERSION` **14**（> ASC 最大 build 13，≥ minBuild 4）。
- 相容性：沒改 Production appconfig-v1、CloudKit schema、`FamilySnapshotData`；新增的只有本機狀態（合併日誌與備份 `merge-*`、`duplicateMerge.phaseTwoEnabled`、`PendingSameAppleIDJoin`、`LegacyAlertMimic.<code>`）。
- 全量（PR #14 合併前 31ce375 程式碼，iPhone Air，排除 `DiaryRecorderServiceTests` 另跑）：**1,845 通過、0 失敗、2 略過、0 次重啟**；Diary 類別單跑 33 通過、0 失敗，但測試程序崩潰重啟 3 次（AVAudio 環境問題）。
- 出貨：`release/1.17.1-b14` 自 70fb0f5 開出，6d93f0c 改 build 號；archive 2026-11-01 16:3x（Xcode 27.2 27B52），Info.plist 1.17.1 / 14，entitlements 與 build 12 相同；`xcodebuild -exportArchive`＋`build/UploadOptions.plist` 直接上傳 **16:38 Upload succeeded／EXPORT SUCCEEDED**（`upload_1.17.1_b14.log`，暫存資料夾）。
- 給同事的處置順序：兩台先「匯出家庭資料」留檔 → 兩台更新到 (14) → 設定頁同步診斷看重複份數與 id → 按合併卡 → 「校正星星」補回正確數字。歷史紀錄被 1.7「套用」清掉的部分救不回來。
- What's New：2026-11-01 定稿，`WHATS_NEW_1.17.1.md` 頂部，三語各 13 條（zh-Hant 1,013、en-US 2,759、ja 1,436 字元，上限 4,000）；送審時直接貼。同事已確認重複的三份是同一個 id（2026-11-01），走 App Store 正式版路線，不加 TestFlight。

---

## 1.17.1 (13) 同步另案一＋二（2026-11-01 **已上傳 TestFlight**；未送審）

### 現況
- 內容：build 12 的全部（PR #9）＋ **1.17.2 同步另案**（PR #10，已在 main e981ca1：閒置重複套用、記錄與 outbox 成長上限、鏡射刪除、假刪除紀錄）＋ **1.17.3 同步另案二**（PR #12，2026-11-01 合併 main 8fb15a1，分支 HEAD 9b0ff52：兄弟裝置離開只摘自己代號、§6 啟用開上傳視窗、永無結局事件結案、`.suspend` 輪流讀與記憶、四個低風險小項）。設計、實作報告、fresh Opus 審查在 `docs/1.17.2/`、`docs/1.17.3/`；處置表 `SYNC_REVIEW_2026-10-30.md` 第五、六節。
- 版本：`MARKETING_VERSION` 維持 **1.17.1**（ASC 上 1.17.1 沒有 App Store 版本，只有 TestFlight build 12 VALID），`CURRENT_PROJECT_VERSION` **13**（> ASC 所有版本最大的 build 12，≥ Production appconfig-v1 minBuild 4）。
- 相容性：沒改 Production appconfig-v1、CloudKit schema、`FamilySnapshotData`、成員記錄 JSON；新增的只有本機狀態（清理佇列 `mode`、`<code>.creator.json` 的 `pins`、outbox 的 `up`），降版後果見兩案設計第 6 節。
- 全量測試（PR #12 HEAD，iPhone Air iOS 27.0，序列模式）：**1,783 支、1,778 通過、5 略過、0 失敗**。略過＝4 支 Diary 錄音（AVAudio，在 iPhone Air 自行略過）＋1 支基準。**Diary 錄音四支在 iPhone 17 模擬器會讓測試程序「RPC timeout. Apparently deadlocked」重啟、跑不完整，全量改用 iPhone Air。**
- 出貨分支 `release/1.17.1-b13`（PR #13）：自 9b0ff52 開出，6723a65 改 build 號（project.yml＋xcodegen 重生的 pbxproj）、980efd4 cherry-pick PR #11 的 SUBMISSION 更正；#11（23da3de）、#12 合併後把 main 合進來（6bc5a20），與 main 的差異只剩版本號與本節文件、What's New。
- Archive：2026-10-31 23:5x 以 Xcode 27.2 (27B52) `xcodebuild archive`（Release、generic/platform=iOS）成功，`build/KidHabitTracker_v1.17.1_b13.xcarchive`，Info.plist 1.17.1 / 13，entitlements 與 build 12 逐位元相同。
- 上傳：2026-11-01 10:31（台北）`xcodebuild -exportArchive`＋`build/UploadOptions.plist`（同 build 12）直接上傳，**Upload succeeded／EXPORT SUCCEEDED**（`upload_1.17.1_b13.log`，暫存資料夾）。10:35 用 ASC API 查 build 清單還沒列出 13（處理中），之後在 ASC → TestFlight 看；首次出現若要 Compliance 資訊照舊勾免出口管制。
- 流程坑：`gh pr merge` 會被 Claude auto mode 的分類器擋（「Merge Without Review」），要 Austin 在對話放行；`git push` 不指明分支會被 guard hook 擋，一律 `git push origin <branch>`。
- What's New：`WHATS_NEW_1.17.1.md` 新增「第三輪追加」（1.17.2／1.17.3 使用者可見變更）三語草稿，en-US 三輪合計接近 4,000 上限，定稿時要精簡。

---

## 1.17.1 (12) 熱修＋同步第二輪（2026-10-31；**尚未上傳成功、未送審**）

### 現況
- 內容：1.17.1 (12) 第一輪熱修（PR #9，分支 `fix/1.17.1-keep-member-stars`：開始雙向同步前保留星星、備份一鍵還原星星、家長校正星星，根因與修法見 `HOTFIX_1.17.1_ANALYSIS.md`、`WHATS_NEW_1.17.1.md`）＋2026-10-30 同步完整審查（`SYNC_REVIEW_2026-10-30.md`，40 條）的第二輪修復（第一波 `fix/1.17.1-sync-round2`、第二波 `fix/1.17.1-sync-round2b`、第三波 `fix/1.17.1-sync-round2c`，已全部合進 `fix/1.17.1-keep-member-stars`；修了哪些、還剩哪些見 `SYNC_REVIEW_2026-10-30.md` 第一節處置欄與第四節的 fresh Opus 審查）。
- 上傳：2026-10-30 22:38 第一次上傳被 ASC 退，原因是 Xcode 版本（見下）。本節寫成時（2026-10-31）已知的上傳嘗試只有這一次；之後若重傳成功，請回來更新這裡與頂部現況段。
- 這一版**沒有改 Production appconfig-v1**（{memberSyncEnabled 1, generation 1, minBuild 4, heldChildDeletionHours 24} 維持不動）、沒有改 CloudKit schema、沒有改 `FamilySnapshotData` 欄位。

### build 號規則（延續上面「build 號與 minBuild」節）
- 1.17.1 的 build 號是 **12**（`project.yml` 的 `CURRENT_PROJECT_VERSION`，`MARKETING_VERSION` 是 1.17.1）。每次上傳前核對：**≥ Production appconfig-v1 的 minBuild（目前 4）**，且 **> ASC 上所有版本最大的 build 號（目前是 1.17.0 的 build 11）**。ASC 已經收過 12 的話就用 13，並同步改 `project.yml`（xcodegen 重產後 `.xcodeproj` 也要一起提交）。
- 不能歸 1：`AppConfigSwitch` 拿 CFBundleVersion 的整數和 minBuild 比（`AppConfigSwitch.swift:146-147`、`:249`），低於 minBuild 的 build 一律走 1.16 單向路線，雙向同步整個關掉。
- minBuild 目前不動：第二輪規格明列不動 Production appconfig。1.17.1 修的是同步造成的星星遺失，依上面「minBuild＝4；之後只有『這個 build 修了雙向的安全問題』才調高」的原則，要不要調高**待 Austin／指揮官決定**；要調的話照上面 Console 程序 E4（先讓兩台都更新到新 build 才調），**上架後禁止「開關開著、只調 minBuild」**。

### 上傳需用正式版或 RC 版 Xcode（2026-10-30 踩到）
- 症狀：`xcodebuild -exportArchive`（upload）在 ASC 分析階段失敗，錯誤是 **「Unsupported SDK or Xcode version」**；ASC 的說明是 beta 版 SDK／Xcode 可以建置並上傳，但要送審必須用最新的 Release Candidate（RC）。紀錄在 `upload_1.17.1.log`（暫存資料夾，不入 repo）。
- 原因：當時本機的 `/Applications/Xcode.app` 是 **Xcode 27.2 beta（build 27B52）**；同一時間可用的正式版是 **Xcode 27.1（27A9275）**，RC 是 **Xcode 27.2（27B48）**。本機 `/Applications` 只看到 `Xcode.app` 一個（2026-10-31 查），要先另外下載正式版或 RC。
- 做法：archive、export、upload **都用正式版或 RC**（`DEVELOPER_DIR=/Applications/<正式版或RC>.app/Contents/Developer` 或 `xcode-select`）；上傳前先跑 `xcodebuild -version` 確認 build 號不是 `27B52`。beta 只拿來跑模擬器與單元測試。上傳指令的寫法與 API 金鑰照 testflight 上傳 skill。
> **2026-10-31 更正**：27B52 是 App Store 版的 Xcode 27.2（build 號為正式版型態，beta 會是 27B5xxx），不是 beta。10-30 的「Unsupported SDK or Xcode version」是 ASC 當時尚未開放收 27.2 建的 build；10-31 同一台 Xcode 從 main（含 PR #9、#10）重新 archive 1.17.1 (12) 後 `xcodebuild -exportArchive` 直接上傳成功（Upload succeeded）。之後遇到這個錯誤，先確認 Xcode 版本是否剛發布、隔天重試，再考慮換版本。

### 全量測試要用序列參數
- 指令加 `-parallel-testing-enabled NO -maximum-concurrent-test-simulator-destinations 1`。平行模式在機器高負載（同時開多個 worktree、build）時，模擬器分身（clone）會被殺掉，整批測試失敗，不是程式問題。模擬器壞掉時先 `killall -9 com.apple.CoreSimulator.CoreSimulatorService` 再試，不要下載 runtime。
- 基準（序列模式，iPhone 17 iOS 27.0）：main 1,513 個、1,512 通過、1 略過、0 失敗；第一輪熱修後 1,546／1,545／1／0；第二輪合併後（2026-10-31）**1,616 個、1,615 通過、1 略過、0 失敗**。唯一的略過是 `StarSimulatorTests/testStarProperty_exploreRange`（沒設 `STAR_PROPERTY_RANGE`，排查用）。

### 程式碼正本
- **正本是 GitHub `AustinWeng/KidHabitTracker` 的 `main`**（含合併後的 1.17.1）。Google Drive 上的副本停在 1.11.0，**不要拿 Drive 副本來 build 或當基準**。改程式一律走 branch＋PR；只改文件的提交不影響任何 build。

---

## 1.17.0 四種介面風格＋跨 Apple ID 雙向同步（**開關開啟送審**）（r4 build 11 已 VALID，Waiting for Review，已送審未正式發布）

### 2026-09-28 最新 r4 狀態與現況對照（優先於下方歷史）

- **凍結基準與上傳**：source `d196dbb`、docs 基準 `3f731d0`；1.17.0 build 11 r4 IPA 已於 **11:12:22 upload success**，ASC 已 VALID（main 回報 build id 前綴 `45ced0e9…`）。實際 IPA：`/Users/austinweng/DianDianTest117/release117b11/export_r4/KidHabitTracker.ipa`；本輪重算 SHA-256：`9fd044f52fe6de99e09a518716526d817248393472fee3e02580278ffdab00da`。上傳證據：`/Users/austinweng/DianDianTest117/release117b11/upload_r4.log:72`。 compiled source `d196dbb`／r4 未變、不重包；1512 passed／0 failed／1 optional skip 屬 r3 local tests，不是 CI。
- **雙機實際版本**：使用者已在兩台 TestFlight 更新 build 11；main 已實際核對兩台 TestFlight 版號及 A 的 App About 11。這是更新後實測結果，非預測版本。
- **限定新版 UI 驗收**：B 直向 PIN 96pt 集中、橫向左右布局；家長分類 122pt、小孩分類 134pt，均 ≥68pt，逐一 tap 全部 PASS，scroll 成功；Doodle 淺色 back 44pt。fresh Godel 直橫 5+3 screens PASS。**完整 VoiceOver／Split View 未做，不宣稱通過**。
- **政策發布與渲染**：GitHub Pages PR #1 merge `4910ca8`，https://austinweng.github.io/diandian/privacy/ 已 live HTTP 200，main browser 正式 render proof 完成。證據：`/Users/austinweng/DianDianTest117/shots/privacy117_live_20260928.png`。
- **ASC 現況（main 實際回報）**：三語 policy／supportURL 已 GUI Save；七項 privacy types 已 Publish（Linked Yes／App Functionality／Not Tracking），本機 manifest 同樣七項。三語完整新版 description 已 GUI 儲存；同步操作說明原已加入三語公開 What's New，使用者再次提醒保留，本輪不改正文。notes 仍 **3,951 字元／CRLF 3,986 < 4,000**。前輪 doc3 current status 與 SupportURL／腳本文字 patch 均已 fresh Faraday PASS（main 回報）；本次新狀態須另交 fresh 驗收。build 11 已 GUI 選定並 Save，MANUAL，使用者表示自行按送審；主上輪 GUI 已見 1.17.0 build 11 Waiting for Review、Manually release checked。**已送審、未正式發布**；不寫主 agent 按 Submit、不杜撰提交時間。Kant 本輪唯讀 API PASS：2026-09-28 16:51:38 台灣時間觀測 `WAITING_FOR_REVIEW`、selected build11 relation `45ced0e9-6fb3-41ce-b6d7-f1f54777f0b6`、releaseType `MANUAL`；1 GET／HTTP200。證據 `/private/tmp/asc-117-review-status.dS9nwP/review_status.json`；GUI `/Users/austinweng/DianDianTest117/shots/asc_117_b11_waiting_for_review.png`。此為核對時間，不是按鈕／送審時間。
- **商店素材最後驗收**：Kant 最後 GET 驗證 PASS；三語各 10 iPad／10 iPhone，共 60 張，六組均 01..10 順序正確、hash／size／COMPLETE／尺寸／RGB type2 各 10 通過。iPad 依 `final60_rgb_preserved`、30 iPhone 依原 1.16 baseline 核對，不將本機 PASS 代替 ASC 實際結果。
- **影片與 metadata 最後驗收**：review video COMPLETE、hash／size match；三語 What's New／description／promotional text exact，三語同步操作說明 exact，notes 3,951／CRLF 3,986 exact；MANUAL、build 11 relation／VALID 通過。Kant 證據 `/private/tmp/asc-117-final-readonly.aTNLUb/final_verification.json`：32 checks／0 failed，overall_pass=true、16 唯讀 GET；當時 App Store state=PREPARE_FOR_SUBMISSION。Kant 未查 CloudKit minBuild，該值以主 Console／Gibbs 本機 cache 證據分別為準，不能視為 ASC 驗證範圍。
- **Production Console（main 當場授權／實際保存回報）**：C5／C6／C7 各自明確當場分別授權、Save 成功；最終 {memberSyncEnabled 1, generation 1, minBuild 4, heldChildDeletionHours 24}。Gibbs preprod backup PASS、雙 SQLite OK，與 preinstall／resume 無新增差異；Godel B portrait／landscape fresh PASS。C8 optional 跳過。 清理後 Production 最後 readonly on1／gen1／min4／held24、changeTag `mue6kqzv`；截圖 `/Users/austinweng/DianDianTest117/shots/cloud_final_after_cleanup_b11.png`（main 證據）。
- **A 10-6 限定操作（main 實測）**：舊世代 confirm 1 卡、−3；拒絕 disabled 並有 warning；All Apply 輸入 PIN 後 A 7，deny 恢復 PASS。A 批准原17 redemption 後並行 restart A／B，UI 7／7；終態 stars／lifetime 已另由下方 Gibbs m5 fresh 核對，不由 UI 數字推定。
- **B 10-5／10-7 限定操作與對齊（main 實測）**：10-5 cache 仍 on=0，沒有 lab 快照，**不宣稱 full PASS**。normal 流程首次 loadcontext 失敗、retry 成功，經 PIN 後 report 只有 3 項：測試17c 與兩個 unexpected Task20260928，無 star section。main 先唯讀核對後確認兩項皆屬測試寶17 的任務17-5／17-9，preprod 已存在，核准時間僅 0.43／0.75 秒小數差，stars／delta 一致，才接受對齊 report。12:17 B reactivation 成功，自動備份 `PreActivationBackupFSXLS3UC5F-20260928-121702.json`。
- **清理前 Gibbs m5 fresh 終態 A／B PASS**：4 次 targeted copy exit 0、A／B verify exit 0，兩台 primary／Travel SQLite quick_check=ok。17 stars／lifetime 均 7／13、乙 3／3、真實孩子 0／0；兩個 redemption 均 approved。B17c 已消失，B preactivation 1→2，新增備份時間 12:17:02。兩台 MemberState activated=true／generation=1、同 E2=`616E96A7-6BDD-41A5-96A5-C87E4DAAD3B0`；本機 cache trusted／on=true／gen1／min4／held24。committed／pending／outbox events 均 0；B 沒有 outbox file，A 保留空 E1 outbox（不能寫成兩台都沒有檔案）。noLegacy／noOverride，受保護 preprod 資料與 roster 不變。證據：`/Users/austinweng/DianDianTest117/m5_b11_A_vx_t3l9n/evidence/SUMMARY.md` 與 `/Users/austinweng/DianDianTest117/m5_b11_B_bn6pqno4/evidence/audit.redacted.json`。這是 App 保持運行下各來源各複製一次的 targeted-copy 驗收，非原子全 container 備份；cache 是本機證據，非 fresh server read。
- **送審與發布現況**：使用者表示自行按送審，主上輪 GUI 已見 Waiting for Review、Manually release checked，**已送審、未正式發布**；Kant 本輪唯讀 API PASS：2026-09-28 16:51:38 台灣時間觀測 `WAITING_FOR_REVIEW`、selected build11 relation `45ced0e9-6fb3-41ce-b6d7-f1f54777f0b6`、releaseType `MANUAL`；1 GET／HTTP200。證據 `/private/tmp/asc-117-review-status.dS9nwP/review_status.json`；GUI `/Users/austinweng/DianDianTest117/shots/asc_117_b11_waiting_for_review.png`。此為核對時間，不是按鈕／送審時間。精確 scope 清理已完成、使用者當場授權，不再寫待確認。C8 optional 跳過、完整 VO／Split View 未做；B10-5 當時無 lab 快照限制不補稱 full PASS。
- **精確清理完成／Gibbs final clean A／B PASS**：使用者當場已同意精確刪除／封存 scope，清理已完成，Gibbs final clean A／B PASS／exit 0：測試孩子0、原19指派／54任務／2兌換／1成就／2連續紀錄均移除；14本輪17範本、測試獎勵17／17b／17c共3獎勵 inactive、可復原。真實孩子、roster、共用範本與舊 scope 排除項不變；held／pending／outbox events0、primary／Travel quick_check ok、activated=true／gen1／同E2，cache trusted on1／gen1／min4／held24、noOverride／noLegacy，B preactivation backup2。初版『兩筆本機刪除決策』額外門檻 FAIL 已保留，不宣稱完整雙孩子 tombstone 歷史 PASS。授權 scope：測試寶17／測試寶17乙及其相關資料永久移除；14範本＝任務17-1～任務17-10、B單向任務17、B新任務17、任務17乙-0／任務17乙-1，與測試獎勵17／17b／17c 封存 inactive、可復原。兩個有真實孩子指派的非測試共用範本、舊測試任務／測試任務2／已 inactive 舊測試獎勵均排除且未變。證據 `/Users/austinweng/DianDianTest117/finalcleanup_b11_A_luv24y9m/evidence/SUMMARY_FINAL.md`、`/Users/austinweng/DianDianTest117/finalcleanup_b11_B_y6bolbii/evidence/audit.final.redacted.json`。cache 為本機證據、targeted copies 非原子 whole-container 快照。
- **測控交還與程序狀態（main 最新回報）**：A4573 已 stop／exit 0，四次 copy exit 0、無 A 程序，iPhone 已交還正常使用，禁止再操作。此輪 B stop 為 connection refused；main 的 pgrep 核對兩機均無 xcodebuild／devicectl copy／DDRemote 測控程序。Gibbs 核對測控程序已全部停止（pgrep exit1）；B83805 session 已消失，最後退出碼未取得，不作 exit0 宣稱。這不是測試失敗，無需再重啟。
- **證據適用範圍**：`/Users/austinweng/DianDianTest117/shots/113411_B.jpg` 是 B 橫向 PIN；`/Users/austinweng/DianDianTest117/shots/113747_A.jpg` 是 A 同步實驗室（可見 on=true、gen=0、minBuild=4、heldHours=24）。兩台 TestFlight 版號與 A About 11 依 main 的實際核對回報；本輪不操作裝置、瀏覽器或 Production。

### 2026-09-28 r3 狀態（歷史；現況以最新 r4 對照為準）

- **程式基準 `53df57f`／1.17.0 build 11**：Parent／Child 的 TabletBottomNavigation 以 VStack 實際預留 bar 高度；TodayView 的 DEBUG fireworks 先核可今日任務，再依 allTasksDone 顯示。Fresh 三檔 code 驗收 PASS，iPhone 原 content、導航身分、大字級布局機制與 DEBUG guard 未見阻擋。
- **13 吋直橫地圖及親子清單底部 render PASS**：摘要、最末拒絕記錄及小孩徽章卡底緣均在 bar 上方，無遮擋；主 agent 已實點／捲到底，fresh 目視四張 r3 幾何圖確認。混語測試圖不是正式 marketing 素材；本輪未補做最大 AX／Split View。
- **Full r3：1512 passed／0 failed／1 skipped，total 1513，Passed／exit 0**。`/Users/austinweng/DianDianTest117/ui117_full_tests_r3.xcresult` 已唯讀 fresh 核對；唯一 skip 是 `StarSimulatorTests/testStarProperty_exploreRange()`：「沒有設 STAR_PROPERTY_RANGE（排查用，驗收只看 1…2000）」。
- **r3 archive／export 已成功，IPA fresh PASS（Schrodinger）**：1.17.0／11、`codesign --verify --deep --strict --all-architectures`、Distribution、Production iCloud 兩 container／APS、get-task-allow=false、六項 Linked=true／Tracking=false／AppFunctionality、binary 無 `-screenshot`、LC_MAIN stacksize=0。SHA-256：`dfcf2cdf5a778b7fe977fc43cc85922040142dccf626c398032a1159576f34e3`；已唯讀核對 `/Users/austinweng/DianDianTest117/release117b11/export_r3/verify-7Q47xPW2/verification.log`。
- **r3 mini ReleaseHooks 512 KB 四風格 stack：76/76 PASS、0 FAIL，主 agent session 20942 exit 0。** Fresh 唯讀核對 `/Users/austinweng/DianDianTest117/ui117_stack_release_r3/RESULT.md`、build.log（Release 加 DEBUG 掛鉤、`-stack_size 0x80000`、BUILD SUCCEEDED）及 candy／storybook／classic／doodle 各 19 張、共 76 張 PNG；執行數與 exit code 依主 agent session 紀錄，不由截圖數反推。此閘門僅驗 launch／render 與程序存活，不代替完整視覺、AX／Split View 或 Production 同步驗收。
- **新 iPad raw 素材：zh-Hant／en-US／ja 各 10 張，共 30 張已逐張 fresh 目視 PASS。** 批次 `/Users/austinweng/DianDianTest117/shots117/ipad_b11/runs/20260928-022246-457714/raw/` 下各語系 `ipad13` 的直接 10 張 PNG（忽略 attempts）：02 地圖摘要、08 可見約定列文字無遮擋，09 慶祝背景為 100%／6/6；三組均未見混語示範資料、截斷或白頁。**ja 08 僅取景到「あおい」列，不宣稱呈現整頁底部。原生 final60 已驗像素／來源／尺寸，保留為素材來源；RGBA 為未解提示，實際 ASC 接受待上傳確認，不能將警告視為必然拒絕。** r2 封裝雖曾通過，**不是最終候選，不得上傳 r2**。
- **原生 final60 像素／來源／尺寸 PASS（ASC 實際接受尚未確認）**：`/Users/austinweng/DianDianTest117/shots117/ipad_b11/runs/20260928-022246-457714/final60` 的 60 檔均與來源及同層 `final60_sources.json` 所列 SHA-256 一致；zh-Hant／en-US／ja 每語各 10 張 iPhone 1320×2868、10 張 iPad 2064×2752。PNG 原生模式實為 30 張 iPhone RGB、30 張 iPad RGBA；所有 RGBA 的 alpha min=max=255，未改圖或重編碼。**原生 final60 已驗像素／來源／尺寸，保留為素材來源；RGBA 為未解提示，實際 ASC 接受待上傳確認，不能將警告視為必然拒絕。** **格式副本均不採用，不再擴大轉碼**（依主 agent 回報）：pngcrush 首張 decompression failure、產物僅 186 bytes；ImageIO 首張雖為 color_type=2，但 profile chunks 由 sRGB 改成 gAMA／cHRM，未達本輪 metadata 完全一致要求。raw／原 final60 未變，程式 source `53df57f` 不變。
- **原 final60 dry-run：0 errors／31 warnings，主 agent 回報 exit 0**；已唯讀核對 `/Users/austinweng/DianDianTest117/asc117/preflight_b11_r3_final60.log`。30 項為原生 iPad RGBA alpha 通道，另 1 項為 review notes/en 的 U+201C／U+201D 彎引號（主 agent 人眼確認合法）。本次未帶 `--build`（11 尚未 upload），log 明載未掛 build、沒有送出任何寫入；31 項均為提示，不是已觀察到的 ASC 拒絕；尚未 upload，不能宣稱 ASC 實際接受，含 build 11 的後續檢查仍未完成。
- **審核影片本機已剪好**：`/Users/austinweng/DianDianTest117/shots/review_video_1.17.mp4`，93.5 秒；Maxwell fresh 抽幀驗收 PASS、未見真實孩子（依主 agent 回報）。本 context 唯讀核對時長與 SHA-256：`d13bc8e1fb5aa1e143c26443ea30d2c1536ea563407d413109eefa0e7e9655f7`。**尚未上傳 ASC「App 審查資訊」附件。**
- **privacy／Production 段 10 仍 pending；未 upload／未 submit；releaseType MANUAL**。使用者已授權門檻通過後直接 upload／metadata／submit，不重問一般流程授權；新增公開六項 Linked Yes、外部政策發布及 Production 每次寫入仍各自確認。詳見 IPAD_POLISH_1.17.md 最新段與下方 checklist。

### 2026-09-28 r2 收尾狀態（歷史；進行中事項以最新 r4 段為準）

- **1.17.0 build 11 是本機候選，尚未 upload、尚未 submit。** 主 agent 唯讀盤點 ASC 全歷史 54 個 build、最大號 10，故候選使用 11。**r2 archive／export 已成功、封裝驗證通過，包含六項 linked=true manifest，但不是最終 ready／可上傳候選**。歷史產物：`/Users/austinweng/DianDianTest117/release117b11/KidHabitTracker_v1.17.0_b11_r2.xcarchive` 與 `export_r2/`；新 UI 修正需 **r3 重驗／重包**。
- **新 UI／素材待驗**：fresh 商店圖驗收發現 iPad 自訂 bar 遮住旅行頁固定摘要及總覽底部文字。主 agent 已將 TabView 外 safeAreaInset 改為獨立 TabletBottomNavigation VStack 實際預留高度，正在 build／待 render；Schrodinger 另在修 DEBUG 慶祝 fixture，讓 allcomplete 與背景 2/6 一致。**不得上傳 r2 IPA，須新 render 驗收與 r3 封裝驗證通過。**
- **本機候選 manifest 已修正**：Name、Other User Content、Photos or Videos、Device ID、Health、User ID 六項均 **Linked Yes／App Functionality／Not Tracking**。固定 CloudKit userRecordName 能與家庭及資料關聯，未在收集前匿名化；9/26 的 User ID Linked No 決定已被技術證據指出不符，僅保留歷史，**不得再當操作指示**。證據見 APPSTORE_COPY_1.17.md §5.1。
- **一般送審流程已授權**：使用者已明確表示「跑完就直接進行送審流程，頁面我已經開好登入」；門檻通過後直接 upload／metadata／submit，**不重問一般上傳或送審授權**。新增的公開六項 Linked Yes 變更與外部政策發布仍待確認；Production 開關仍每次寫入另行確認。本機修正不等於 ASC 公開標籤已更新。
- **送審門檻仍未完成**：外部政策最新 curl 據主 agent 回報仍是 Last updated April 14、缺 Family Sync；「不服務 16 歲以下」模板與實際用途矛盾，pending。iPad 商店素材更新待驗；雙機實測**段 10 未做**。這些不阻止 UI 驗收／本機封存候選，但不可據此宣稱可送審。

### 2026-09-25 build 4 歷史基準（非目前送審 build）

> **送審 build**：**1.17.0 (4)**（提交 5bff3e2，2026-09-25 21:40 上傳、21:43 VALID，只在內部群組「測試」）＝雙向同步開啟版：F27 (e)(f)、F30 拒絕鈕、G1 總覽「有裝置想同步修改」橫幅、G5 狀態改了之後補一輪同步、G6 成員等待字樣、G2 時鐘偏快提示（F31）、雙向畫面的 512 KB 堆疊閘門；合併後全套 1,512 支 0 失敗、2,000 序列 0 紅、Release 0 警告、雙向閘門 104/104，獨立驗收 PASS。(1) 真機當機；(2)(3) 是開關關閉版的同步程式（沒有上述修正）——三個都不送審，也被 minBuild 4 擋在雙向之外。雙機實測後如果有修正出 build 5，送審就是 5（下面的 `--build` 都跟著改）。只動文件的提交不影響任何 build。
> **正式簽章**：Apple Distribution（team 4LBU4C8HPU）；entitlements aps-environment=production、icloud-container-environment=Production、兩個容器（`iCloud.com.austinweng.KidHabitTracker` 與 `iCloud.com.austinweng.KidHabitTracker.travel`）；Info.plist ITSAppUsesNonExemptEncryption=false。上傳一律帶 API 金鑰（Xcode 帳號登入失效時不帶會失敗；寫法見暫存資料夾 `build117b4/upload_b4.sh`）。

### 發布策略（Austin 2026-09-25 定案，取代 B 路線）
- **1.17.0 以雙向同步開啟的狀態送審**：送審時 Production appconfig-v1＝{memberSyncEnabled 1, generation 1（雙機實測做了 10-6b 是 2）, minBuild 4, heldChildDeletionHours 24}。審核期間與上架後都不動；出事照下面「緊急關閉」。原本的 B 路線（開關關閉送審＋「開放前先送一版開啟狀態」的承諾）從未送出，作廢。
- **雙機實測通過才送審**：`TWO_PHONE_TEST_1.17.md`（2026-09-25 改寫：B＝家裡的 iPad、登入太太的 Apple ID；太太的手機實測期間不開點點任務；正式遠端開關；段 10 預演緊急關閉之後維持開啟；段 9B 朋友情境＋錄審核影片），當天照 `RUNSHEET_1.17.md`。
- releaseType **MANUAL**；**一次全部發布，不分階段**（Austin 定案）；送審前不另做家庭試用（風險靠遠端開關；段 10 緊急關閉預演是既有門檻，9/28 尚未做，不可當已通過）。
- **審核備註**＝開啟版（`APPSTORE_REVIEW_NOTES.md` 的「ASC 貼上版」3,951 字元，CRLF 3,986，中文對照在同檔）；**附操作影片、不提供示範家庭**。
- **What's New**（三語以雙向同步開頭、寫明朋友的問題修好了、加隱私句）、**推廣文字**（以雙向同步開頭）、**描述**（完整新版含隱私更正，GUI 儲存後逐字 verify）、**隱私**（標籤加 User ID、政策補一段家庭同步說明）：`APPSTORE_COPY_1.17.md`。
- **商店截圖**：9/25 原定沿用 60 張（小孩糖果貼紙、家長清爽繪本）；9/28 iPad UI 更新後的拍攝／驗收結果及最終素材狀態，**以頂部「最新 r4 狀態」為準**，不可直接沿用舊目錄作最終素材。

### build 號與 minBuild（**1.17 起跨版本不歸 1**）
- 1.17.0 送審 build 從 **4** 起；之後每次上傳 +1，**換新版也不歸 1**（例如 1.17.1 從當時 ASC 上最大的 build 號 +1 起）。原因：遠端開關的 minBuild 只比 `CFBundleVersion` 的整數（`AppConfigSwitch.swift:42-50`、`:146-147`），1.17.1 如果照舊慣例歸 1，所有更新到 1.17.1 的人都會低於 minBuild 4、雙向靜默關閉（建立者裝置還會出假的舊版覆寫卡）。
- **每次上傳前核對三個數字**：ASC 上所有版本最大的 build 號 < 這次的 build；`project.yml` 的 `CURRENT_PROJECT_VERSION`；appconfig-v1 的 minBuild ≤ 這次的 build（不然送審 build 自己就被擋在雙向之外，審核員看不到功能）。
- **minBuild＝4**；之後只有「這個 build 修了雙向的安全問題」才調高。上架前（只有 Austin 的 A 與 iPad 是 1.17）可以開著調，條件是兩台都已經在新 build；**上架後一律照「緊急關閉」第 5 步三個一起改，禁止「開關開著、只調 minBuild」**（建立者裝置還在舊 build 時會出假的舊版覆寫卡，規格 §13 第 3 項）。
- testflight 上傳 skill 的版號步驟還寫著「換新版歸 1」：要改是持久設定，另開 PR、改之前先問 Austin（計畫 D10）。

### Console 開啟程序（Production `appconfig-v1`；每一次寫入都要 Austin 當場授權）

| 步 | 什麼時候 | 改什麼 | 之後的值 {開關, gen, minBuild, 時數} |
|---|---|---|---|
| E0 | 實測前一天 | 不改 Console：A、iPad 裝 build 4、TestFlight 自動更新關掉、同步實驗室的本機覆寫選回「跟隨遠端開關」（覆寫會蓋過 minBuild）；太太的手機如果是 TestFlight 1.17 也一樣 | {0, 0, 0, 24} |
| E1 | 實測前一天（腳本 P5、C1） | minBuild 0→4（沒有任何行為改變，先把 TestFlight (1)(2)(3) 擋在門外） | {0, 0, 4, 24} |
| E2 | 實測段 2（C2） | memberSyncEnabled 0→1（generation 維持 0）——全世界只有 FSXLS3UC5F 的建立者跑 build 4 | {1, 0, 4, 24} |
| — | 實測 6-0～段 9（C3、C4） | heldChildDeletionHours 24→1→24 | {1, 0, 4, 24} |
| E3 | 實測段 10（C5–C7；選做 C8） | 緊急關閉預演：memberSyncEnabled 1→0 → generation 0→1 → memberSyncEnabled 0→1（C8：再關一次、generation 1→2＋開） | {1, 1, 4, 24}（C8：{1, 2, 4, 24}） |
| E4 | 實測後有修正要出 build 5 | 先讓 A、iPad 都更新到 5 → 修的是雙向安全問題才把 minBuild 調成 5（上架前才可以開著調） | — |
| E5 | 送審前 | 不改：核對 {1, 1 或 2, minBuild ≤ 送審 build, 24}，截圖存證 | 同上 |
| E6 | 審核期間、上架後 | **不動**（除非照下面緊急關閉） | 同上 |

- 為什麼 E2 的 generation 用 0：第一次打開（記錄上沒有 extSyncState）直接寫當下的值，不需要加大；generation 只有「變大」才換世代，而且全世界一起換（每個開著的家庭的待套用事件都會變成舊世代卡、預設略過）。**上架後除了「關掉再重開」，不要動 generation。**
- 實測中途緊急停止而收在「關」：記錄上 offEpoch＝epoch，重開一定要先把 generation 加 1，否則建立者會被重開防護擋住、全家停在關（`AppConfigSwitch.swift:278-286`）。

### 緊急關閉（審核期間與上架後）
1. **誰改**：Austin 自己改；由 Claude 改的話要 Austin 當場授權（緊急時 Austin 直接改、改完告訴 Claude）。Console 開發者模式（**不按 Act as iCloud Account**）→ Production → Public → AppConfig → `appconfig-v1` → `memberSyncEnabled` 改 0 → Save → 重新抓取，確認其他三欄沒變、Modified By 是 `_1095e3d7…`。
2. 生效速度：任何 1.17 裝置**讀到**新鮮、可信的 0 就立刻走 1.16 路線（`AppConfigSwitch.swift:144`）；讀取時機是冷啟動與回前景，而且快取超過 1 小時才真的重讀，讀到的新值下一輪同步生效——**最長約 1 小時＋使用者下次開 App＋再一輪同步**。建立者下一輪把家庭記錄寫成關，之後讀不到 AppConfig 的裝置也照記錄停。
3. 關閉那一輪：建立者 outbox 裡效果已在上傳的事件同一次記進已套用；成員把星星還原成家庭資料、顯示「雙向同步暫停中，有 N 筆星星變動暫停傳回」；**不刪任何東西**。
4. 審核中被關：審核員看到的會和備註不同 → 到 Resolution Center 說明，或在 ASC 撤回送審（Developer Reject）修好再送。
5. 重開：修好 → 新 build（跨版本不歸 1）→ Austin 的裝置更新 → **同一次存檔把 minBuild＝新 build、generation 加 1、memberSyncEnabled 1 三個一起改**。沒加 generation，建立者不會重開。
6. 資料修正：「最近刪除」復原、延遲中按撤銷、兩段式卡片按保留；星星用確認卡（轉成調整事件）；匯入家庭資料救不回刪除。
7. 重開之後會出現的卡片：舊世代事件卡（預設略過）、F25／F27 的已知例外。

### 1.17.0 (1) 真機當機與 (2) 的修正
- **症狀**：TestFlight 1.17.0 (1) 在 Austin 的 iPhone 15 Pro（iOS 27.0）一進家長頁就當機：主執行緒堆疊溢位。
- **原因與修正（69c7da0）**：家長畫面的 SwiftUI 型別巢狀太深，撞到真機 1 MB 的主執行緒堆疊；七個家長畫面拆成 struct 子 View，並加 `MainThreadStackGuardTests`。細節見 `git show 5bff3e2:SUBMISSION.md`。
- **之後加畫面或加分支的 View**：要用 512 KB 堆疊的模擬器建置走一遍（build 4 已把 26 個雙向畫面加進閘門）；`MainThreadStackGuardTests` 的深度門檻不要隨手調高。

### 手繪塗鴉加回（Austin 2026-09-24 定案）
- 1.16 的「手繪塗鴉」加回來當第四種風格，所有人預設手繪塗鴉；1.16 家長選過經典簡約的升級後維持經典簡約。規格見 DESIGN_1.17_STYLES.md §4（升級規則 §4.5）；(3)（d59e97e）時已驗收，build 4 沿用。
- 裝過 (1)／(2) 而且進過家長頁的手機，家長風格已存成清爽繪本，升級照存值維持；App Store 使用者從 1.16 直接升，不受影響。

### CloudKit（主容器 Production，**部署在上傳前**）
- [x] **2026-09-23 22:04 部署到 Production**：FamilySync 加 11 個 ext 欄位；新增 FamilyMember（14 欄，只有 familyCode 是 QUERYABLE）、AppConfig（5 欄）。權限：FamilyMember `_icloud` Read＋Create、`_creator` Write、`_world` 無；AppConfig `_world`／`_icloud` Read、`_creator` Write；FamilySync 維持 `_world` Read、`_icloud` Create、`_creator` Write。**坑（Diff View 的假刪除）**：新型別依字母序排在舊型別前面時，文字 diff 會把舊型別顯示成「−」行，實際沒有刪除；要看 Changes 分頁的語意清單。
- [x] **2026-09-23 22:10 建立 appconfig-v1**（Console 開發者模式）：{0, 0, 0, 24}，Created By 與 Modified By 都是 `_1095e3d78c9d7b880c11aa725ed5f173`。之後照上面的 Console 開啟程序改。
- 報告在本機實測資料夾：`~/DianDianTest117/SCHEMA_AUDIT_1.17.md`、`~/DianDianTest117/DEPLOY_1.17_REPORT.md`。

### TestFlight
- [x] **2026-09-24 00:44 清理外部群組「Family」**（Austin 授權）：只剩 sunfly、公開連結關閉。內部群組「測試」（mchiao＝Austin、sunfly＝太太）照常自動拿到每個 build。**坑**：App Manager 金鑰寫群組會回 403，要改用 Admin 金鑰；唯讀盤點照樣可以用 App Manager 金鑰。
- [x] **build 4：2026-09-25 21:43 VALID**，只在內部群組「測試」（沒有加進 Family）。
- **iPad 裝 build 4**：TestFlight 用這台 App Store（媒體與購買項目）的帳號；家裡 iPad 的 App Store 帳號是 sunfly 或 mchiao 就直接裝；是別的帳號時建議暫時改登 sunfly，不建議為它在 ASC 加測試員（腳本 §1.6）。

### 送審 checklist（r4 當前現況）

- [x] r4 build 11 於 11:12 upload success，ASC VALID；兩台 TestFlight 更新 11，main 已確認實際版號與 A About 11。
- [x] 新版直橫 PIN／分類逐一 tap／scroll 與 Doodle back 限定實測 PASS；fresh Godel 5+3 screens PASS，完整 VoiceOver／Split View 未做。
- [x] 政策 Pages PR #1 merge `4910ca8`、live 200／正式 browser render proof 完成；ASC 三語 policy／supportURL Save、七項 Publish。
- [x] 三語完整新版 description 已 GUI 儲存；三語公開 What's New 原有同步操作說明保留；英文 notes 正文 3,951／CRLF 3,986。
- [x] main GUI 完成三語 iPad 各 10 張 01..10 上傳；30 張 iPhone 原 1.16 baseline checksum PASS。
- [x] review video COMPLETE、hash match（main 實際回報）。
- [x] C5／C6／C7 各自當場明確授權、Save 成功，最終 {1, 1, 4, 24}；B 12:17 reactivation 成功並自動備份；C8 optional 跳過。
- [x] 清理前 Gibbs m5 fresh A／B PASS：17 stars／lifetime 7／13、乙 3／3、真實孩子 0／0；MemberState activated=true／gen1／同 E2、committed／pending／outbox events 0，受保護資料與 roster 不變。B10-5 當時無 lab 快照限制不補稱 full PASS。
- [x] build 11 已 GUI 選定並 Save，MANUAL。
- [x] Kant 最後唯讀 GET／metadata 核對 PASS：final60、三語 public copy／同步操作說明、3951 notes exact、影片 COMPLETE hash match、MANUAL／build 11 relation VALID，32 checks／0 failed。
- [x] GUI 已見 1.17.0 build 11 Waiting for Review、Manually release checked；使用者表示自行按送審，非主 agent 提交、不杜撰時間；未正式發布。
- [x] Kant 本輪唯讀 API PASS：台灣 2026-09-28 16:51:38 觀測 WAITING_FOR_REVIEW／selected build11 relation `45ced0e9-6fb3-41ce-b6d7-f1f54777f0b6`／releaseType MANUAL；1 GET／HTTP200。僅為驗證時間，不是送審按鈕時間。
- [x] 使用者當場同意精確刪除／封存 scope，清理完成且 Gibbs final clean A／B PASS：測試孩子0，14範本／3獎勵 inactive可復原，真實孩子／roster／共用範本／舊 scope 項目不變；初版額外決策門檻 FAIL 保留，不宣稱完整雙孩子 tombstone 歷史 PASS。
- [x] A4573 stop／exit0、四次copy exit0；無 A 程序，iPhone 交還正常用、不再操作。main pgrep 核對兩機均無測控程序。
- [x] Gibbs pgrep exit1 確認測控程序已全部停止；B83805 session 消失、最後退出碼未取得，不作 B exit0 宣稱；不是測試失敗，無需重啟。C8 skip、完整 VO／Split View 未做。

### 送審 checklist（r3 當時紀錄；現況以最新 r4 對照為準）

**目前候選 build 11 未 upload、1.17 未 submit。使用者已授權門檻通過後直接執行 upload／metadata／submit，不重問一般流程授權。待確認僅新增的公開六項 Linked Yes／外部政策發布，以及既有 Production 每次寫入；驗收、素材與段 10 等既有門檻仍須完成。以下是待辦，不是已完成紀錄。**

- [ ] 雙機實測（TWO_PHONE_TEST_1.17.md）通過；**段 10 尚未做**；收尾後核對 Console＝{1, 1（或 2）, minBuild ≤ 送審 build, 24}，不得將預期值當已觀測狀態；太太的手機照腳本 §1.5 處理。
- [x] r3 `53df57f` 三檔 fresh code 與 13 吋直橫地圖／親子清單底部幾何 render PASS；DEBUG 慶祝 fixture 程式已改為先核可再依全完成狀態呈現。
- [x] Full tests r3：1512 passed／0 failed／1 skipped；唯一 skip 為未設定 STAR_PROPERTY_RANGE 的 `testStarProperty_exploreRange()`。
- [x] 新 iPad raw 素材三語各 10 張，共 30 張逐張 fresh 目視 PASS（02／08 無可見文字遮擋，09 為 100%／6/6，無混語、截斷或白頁）；ja 08 只到「あおい」列，不宣稱頁底。
- [x] 原生 final60 像素／來源／尺寸驗證：60 檔 source／manifest／final SHA 一致，三語各 10 iPhone／10 iPad，檔案逐位元一致（像素未變）且尺寸正確；30 RGB＋30 RGBA（alpha 全 255），證據與目錄見頂部。
- [ ] 上傳原生 final60 後確認 ASC 實際接受；RGBA 提示尚未解決，不等於必然拒絕。pngcrush／ImageIO 格式副本均不採用，不再轉碼；本機素材已完成查核，未上傳不勾此項。
- [x] r3 archive／export 成功，實際 IPA fresh PASS；版本、簽章、Production entitlements、六項 linked=true manifest 與正式 binary 等實值及 SHA-256 已記於最新段。
- [x] r3 mini ReleaseHooks 512 KB 四風格 stack：76/76 PASS、0 FAIL；主 agent session 20942 exit 0。Fresh 已核對 RESULT.md、build.log 與四風格各 19 張 PNG；執行數依主 agent session 紀錄。
- [ ] 候選驗收及適用門檻通過後依既有授權直接 upload r3 並確認 VALID，**不重問上傳授權，目前尚未上傳**；r2 是舊候選，不得 upload。
- [x] 審核影片剪好：本機 93.5 秒，Maxwell fresh 抽幀 PASS、未見真實孩子（主 agent 回報）；本 context 已核對時長與 SHA-256，檔案及雜湊見頂部最新段。僅本機完成，未上傳 ASC 附件。
- [ ] 重跑一次唯讀的 `asc_state_117.py`（`ASC_STATE_1.17.md` 是 9/23 的盤點）。
- [ ] `asc_push_117.py push --build 11 --with-promo --shots-dir <已驗收的最終素材目錄>` 先 dry-run 看過（腳本 2026-09-25 已改：預設讀 repo 的 `APPSTORE_COPY_1.17.md` 與 `APPSTORE_REVIEW_NOTES.md`；What's New 沒有「雙向同步」、備註不是開啟版就擋；`--with-description` 會中止）→ 門檻通過後依既有 metadata 授權加 `--notes-file <repo>/APPSTORE_REVIEW_NOTES.md --apply`，不重問。核對執行 repo 含 claude/1.17-twoway 與最新候選文案，避免讀到舊內容。
- [ ] 門檻通過後依既有 metadata 授權在 ASC 網頁手改描述（APPSTORE_COPY_1.17.md 第三節），不重問 → `asc_push_117.py verify --build 11` 全部 PASS（含三語描述、推廣文字、備註、build 11）。
- [ ] 取得使用者公開變更同意後，App 隱私標籤六項均設 **Linked Yes／App Functionality／Not Tracking**（含新增 User ID，APPSTORE_COPY_1.17.md §5.1），核對後才發布；**目前待確認、未發布**。9/26 No 不可沿用。
- [ ] 隱私權政策補 Family Sync、公有庫風險、成員名單與旅行共享，並處理 **under-16 模板矛盾**；本機替換草稿見 PRIVACY_POLICY_1.17_DRAFT.md，尚待產品持有人／法律確認。取得發布授權後由 Austin 發布，再唯讀核對線上內容與更新日期（目前 pending；APPSTORE_COPY_1.17.md §5.2）。
- [ ] 審核影片上傳到「App 審查資訊」的附件（腳本不處理附件）。
- [ ] Console 最後核對：minBuild ≤ 送審 build、開關是 1。
- [ ] 上述門檻全部完成後，`asc_push_117.py submit --build 11` 先 dry-run → 依使用者既有授權直接 `--apply`，**不重問一般 submit 授權；目前未送審**。新增隱私公開變更與 Production 寫入的獨立門檻不能略過。
- [ ] 審核通過 → Austin 手動發布（一次全部）→ 上架後每天看 Crash 與 Console 的 Usage；回覆朋友的步驟草稿在本機實測資料夾 `~/DianDianTest117/NEXT_TWOWAY_PLAN.md` 附錄。

### 上架時的已知限制（規格 §9）
- **F31（G2）**：加入的裝置時鐘比伺服器快 5 分鐘以上時，建立者的「退回」會跑回待審核；1.17.0 在那台的設定頁提示打開「自動設定」，正式修法排 1.17.1。
- **F27**：(e)(f) 已修；(a)–(d) 與排查種子 3028（(e) 的殘留，模擬器「半鏡射」比實際寬鬆才走得到）記為已知限制，都要開關關掉再重開或建立者 Apple ID 有兩台才碰得到。
- **假舊版卡**：只在「開著時調高 minBuild、建立者還在舊 build」出現；runbook 禁止這種做法（程式修正排 1.17.1）。
- **G3**：加入的裝置第一次啟用時，單向期間沒傳出去的修改不補送（畫面照實寫、先自動備份）。**G4**：不是即時。
- 同一個 Apple ID 新舊版並存（例如 iPhone 更新了、iPad 還是 1.16）會陸續出「舊版覆寫」「無法解釋差異」卡；What's New 已請大家更新所有裝置。
- 家裡有 1.13 裝置而成員刪了小孩：延遲 24 小時才發布、刪除確認頁有警語，1.13 收到後仍會硬刪。

---

## 🗺️ 1.15.0 旅行回憶（TestFlight 1.15.0 (1)(2)；App Store 不單獨出，併入 1.16.0）

- 功能：家長總覽新增「旅行回憶」入口卡＋獨立頁（地圖／時間軸／旅程詳情／地點卡／新增旅行／手動選地點）。設計稿：Claude Design 畫布 https://claude.ai/artifact/VZCCZ4JRcggJteUKFPGEsw。
- 資料：三個新 model **TravelTrip／TravelPlace／TravelPhoto**（Family.trips 關係），只走本機＋自己 iCloud 私有庫鏡像，**不進家庭共享快照**（同 DiaryEntry 鐵則，SnapshotSchema 未動、版本仍 v4）。
  - **1.16 PR1 起改為獨立 Travel store**（`ModelConfiguration("Travel", cloudKitDatabase: .none)`，ModelStoreLayout）：Family.trips 關係移除、TravelTrip 改存 `familyId: UUID?`，不再走私有庫鏡像（1.16 的雲端路徑是 CKShare 共享區域，TRAVEL_SHARE_1.16_SPEC）；Family／快照多 4 個 optional 共享欄位（版本仍 v4）。1.15 主 store 的舊旅行列由首次啟動的 `LegacyTravelMigration` 搬進 Travel.store 後刪除（搬遷 PR 已完成，設計見 spec 四）；上 TestFlight 前的實機升級腳本見 spec 五。
- 隱私：不需要相簿或定位權限（PhotosPicker 回傳原檔含 EXIF GPS，壓縮前讀取，壓縮後照片本身不含位置）；座標只存私有庫 → App Privacy 維持「不收集資料」，PrivacyInfo.xcprivacy 不需新增。

### 送審 checklist
> 2026-09-18 起發布策略改為 App Store 直接出 1.16（1.15 只留 TestFlight），本節 checklist 由下方「1.16.0」節接手；以下保留作紀錄。

- [ ] ~~**CloudKit production schema 部署**~~（**作廢**：1.16 PR1 起旅行資料改存獨立 Travel store、不鏡射，CD_TravelTrip／Place／Photo 不需部署；雲端路徑改為 travel 容器，見 1.16 節 CloudKit checklist）原文：（上 TestFlight 前必做，否則私有庫鏡像靜默失效退回本機）：照 1.8 的做法備忘（下方）跑 `-initializeCloudKitSchema`，Console Development 應出現 **CD_TravelTrip、CD_TravelPlace、CD_TravelPhoto**（含 imageData_ckAsset）與 CD_Family 新增 trips 關係欄位 → Deploy Schema Changes to Production（diff 全為 Create/Modify 無刪除）→ 記錄日期與欄位數。
- [x] 版本號 bump 到 1.15.0（project.yml MARKETING_VERSION）＋ CURRENT_PROJECT_VERSION 歸 1。（1.15.0 (1)(2) 已上 TestFlight；2026-09-18 再 bump 為 1.16.0 (1)）
- [ ] What's New 三語（WHATS_NEW_1.15.md 草稿 → en／ja）。
- [ ] 審核備註（APPSTORE_REVIEW_NOTES.md）加一段：旅行回憶只讀使用者選取照片的 EXIF，不用定位權限；資料只在裝置與使用者 iCloud。
- [ ] App Store 行銷截圖：新增地圖頁＋旅程詳情兩張（三語 × iPhone 6.9"／iPad 13"）；截圖鉤子 `-screenshotMode -screenshotRole=parent -screenshotTab=travel [-screenshotTravel=timeline|trip|place|add|pick|empty] [-screenshotParentStyle=classic]`。
- [ ] ASC 1.14.0 版本記錄已存在（Prepare for Submission，年齡分級「社群媒體」問卷已答否）；~~若 1.14 與 1.15 同車送審，把該版本記錄的 versionString 改成 1.15.0 後掛 build~~ → 改成 **1.16.0**（見 1.16 節）。
- [ ] 實機驗證：真機用自己相簿的旅行照片走一次匯入（含一張截圖驗手動選地點）、iCloud 未下載的照片、關掉選擇器「位置」選項的照片。

---

## 🧭 1.16.0 旅行回憶全家共享（2026-09-19 已 Submit，build 2）

> **送審紀錄（2026-09-19）**：1.16.0 (2)（commit 153891d，含 family-delete-fix）上傳 → VALID → asc_push_116.py 推版號、三語文案、審核備註（3,943 字元）、60 張截圖、releaseType MANUAL、掛 build → 獨立唯讀驗收全數一致 → 07:33 送審，reviewSubmission `8d990eae-0363-4039-8bef-4b6ed2893c32`（WAITING_FOR_REVIEW）→ 同日中午 reviewSubmission COMPLETE、版本 **PENDING_DEVELOPER_RELEASE**，等 Austin 兩機實測後手動發布 → 兩機實測主線 1a–3e 全數通過（TWO_PHONE_TEST_1.16.md）→ **13:31 經 API 發布（appStoreVersionReleaseRequests），READY_FOR_SALE**。build 1 只留 TestFlight（它有「加入的家長能刪整個家庭」的問題，不要再裝）。
> **同日 12:2x–12:3x（Austin 授權，經 Console／ASC 網頁）**：CloudKit FamilySync `_icloud` 退回 Create 並部署 Production；App Privacy 標籤改為 5 種資料（Device ID、Photos or Videos、Health、Name、Other User Content，全部 Not Linked／App Functionality／非追蹤）並發布。

### 發布策略（Austin 2026-09-18 決定）
- **App Store 直接出 1.16.0**，1.15 只留 TestFlight（1.15.0 (1)(2)），不單獨送審。1.16.0 一車帶三件事：**1.14** iOS 27／Xcode 27 修正（錄音取消還原鎖屏、拔耳機／音訊重置收尾、播放後釋放音訊、前景通知）、**1.15** 旅行回憶、**1.16** 旅行回憶全家共享（CKShare 共享區域，TRAVEL_SHARE_1.16_SPEC.md）。
- ASC：既有 **1.14.0** 版本記錄（Prepare for Submission、尚無 build、年齡分級問卷已答否）**不另建版本**，把 versionString 改成 **1.16.0** → 掛 build → 填三語 What's New（WHATS_NEW_1.16.md）。同 1.12.2→1.13.0 的做法（hotfix 與批次修正併成一次送審，沿用既有版本記錄改名）。
- 版號（已改，2026-09-18）：project.yml `MARKETING_VERSION` **1.16.0**、`CURRENT_PROJECT_VERSION` **1**（1.15.0 用掉 (1)(2)，1.16.0 從 (1) 重新起算）。
- 程式（已改，2026-09-18）：`KidHabitTracker.entitlements` 列兩個容器（主容器＋`iCloud.com.austinweng.KidHabitTracker.travel`）；app target `SWIFT_ACTIVE_COMPILATION_CONDITIONS: "$(inherited) TRAVEL_SHARE_CONTAINER_READY"`（Debug＝`DEBUG TRAVEL_SHARE_CONTAINER_READY`、Release＝`TRAVEL_SHARE_CONTAINER_READY`），引擎從此會建 travel 容器的 CKContainer。真機建置若報「Provisioning profile doesn't include the iCloud container」＝Portal 那邊還沒掛好，不是程式問題。

### CloudKit checklist（TestFlight 走 Production，**部署一律在上傳前**）
- [x] **主容器** `iCloud.com.austinweng.KidHabitTracker`：CD_Family 4 個新欄位（travelShareURL／travelShareUpdatedAt／travelShareGeneration／travelOwnerRecordName）**已於 2026-09-18 部署 Production** ✅（Austin 確認）。
- [x] **travel 容器** `iCloud.com.austinweng.KidHabitTracker.travel`：**2026-09-18 六步全部完成** ✅（Austin 同意建容器與部署）。Portal 建容器（描述 KidHabitTracker Travel）→ App ID 顯示 Enabled iCloud Containers (2) → Austin 的 iPhone 15 Pro 跑 `-seedTravelShareSchema` 印 `wrote 3 record types` → Development 逐欄核對（TravelTrip 10 欄、TravelPlace 16 欄、TravelPhoto 10 欄，與 TravelShareCodec 一字不差；title／note／name／adminArea／locality／firstTags／quote 為 ENCRYPTED STRING，latitude／longitude 為 ENCRYPTED DOUBLE，takenAt 為 ENCRYPTED TIMESTAMP）→ Deploy to Production（diff：Create 4 record types 含 cloudkit.share、Create 49 indexes、_world／_icloud／_creator 預設授權，無刪除）→ Production 再開確認 TravelPhoto 10 欄在。下面是原始步驟（之後 Codec 加欄位時照做）：
  1. Developer Portal → Certificates, Identifiers & Profiles → Identifiers → **iCloud Containers** 建 `iCloud.com.austinweng.KidHabitTracker.travel`。
  2. App ID `com.austinweng.KidHabitTracker` → iCloud capability → 勾上新容器（自動簽章的 development／distribution profile 會重新產生）。
  3. **實機 Debug build 帶 `-seedTravelShareSchema`**：Xcode → Product → Scheme → Edit Scheme → Run → Arguments Passed On Launch 加 `-seedTravelShareSchema`，裝到已登入 iCloud 的真機執行（設定頁「啟用 iCloud 同步」開著）。App 啟動時會在 travel 容器 **Development** 私有庫寫入 **TravelTrip／TravelPlace／TravelPhoto** 三種 record type 各一筆「所有欄位非 nil」的記錄（含 CKAsset 與 encryptedValues 欄位，欄位清單以 `TravelShareCodec.schemaSeedRecords`／`encryptedKeys` 為準）再整個 zone 刪掉；Xcode console 應印 `[TravelShare] schema seed wrote 3 record types`。印 `wrote 0`＝gateway 沒建起來（真機未登入 iCloud／主開關關／跑在模擬器）；印 `failed: containerUnavailable`＝第 1／2 步沒完成或 profile 沒更新。
  4. CloudKit Console → travel 容器 → **Development** → Schema → Record Types：核對三種 record type 都在、欄位齊（encrypted 欄位在 Console 只看得到名字看不到值，正常）。
  5. **Deploy Schema Changes to Production**：diff 應全為 Create、無刪除 → 部署 → 在這裡記日期。
  6. 上傳 TestFlight 前再開一次 **Production** 確認三種 record type 都在。之後每次 Codec 加欄位：改程式 → 重跑第 3 步 → 再部署（Production 欄位型別不能改、只能加；`TravelShareSchema.version` 同步 bump）。

### 實機驗證（上 TestFlight 前必跑）
- **兩台不同 Apple ID 的手機**：照 TRAVEL_SHARE_1.16_SPEC.md **§五** 逐項跑（owner 選舉／participant 自動接受／照片分批補抓中途殺 App 續傳／同時編輯不同欄位／刪除永遠贏＋封面重算／encryptedValues 在 Console 不可讀／owner 刪除所有資料／配額不足文案／owner 消失接手／換家庭代碼／開關／行動網路政策／版本閘門／300 張效能與記憶體），TestFlight＋Production 再重跑核心項。
- **1.15 → 1.16 升級**（spec §五「1.15 → 1.16 升級腳本」，三步）：Austin 的手機裝著 1.15 TestFlight build 且有旅行資料，是唯一的升級樣本。覆蓋安裝 1.16 後：主 store 就地輕量遷移（TravelTrip 換 ZFAMILYID、Family 加 4 欄）；**舊旅行列由 `LegacyTravelMigration`**（搬遷 PR，已在分支上）在第一次啟動從主 store 讀進 Travel.store、再刪主 store 舊列（Xcode console：`[LegacyTravelMigration] staged 4 trips / 8 places / N photos …` 接著 `inserted 4/8/N, skipped 0 trips, deleted 4/8/N legacy rows`）；私有庫既有的 CD_TravelTrip／Place／Photo 不在 1.16 鏡射的 configuration 裡，鏡射會不會順手刪掉沒證據、不刪也無妨。驗證點：正常啟動、同步診斷卡無「錯誤詳情」、家庭／小孩／任務／日記完好、旅行頁看得到舊旅行**含照片**、`-com.apple.CoreData.CloudKitDebug 1` 下鏡射匯入不反覆報錯、升級後新增旅行只落在 Travel.store、（可選）「刪除所有資料」後 Application Support 的 KidHabitTracker.store 與 Travel.store 三張旅行表都是 0 列。

### 送審 checklist
- [x] 搬遷 PR（`LegacyTravelMigration`：主 store 舊旅行列 → Travel.store，含 externalStorage 照片 blob；7 題單元測試含真實 1.15 fixture）——分支上已完成，隨 PR3 一起 merge。
- [x] travel 容器 Production 部署（上方 CloudKit checklist 第 1～6 步）——2026-09-18 完成。
- [x] 搬遷反駁式審查兩條 must 修正（commit 63212b0）：Travel.store 退到記憶體模式時不搬不刪；啟動路徑只偵測、不讀照片 bytes（背景推播喚醒不再吃記憶體）；逐趟讀寫；刪除失敗寫進設定頁診斷卡＋重試上限。另有獨立驗證員的 IndependentMustVerificationTests（純 sqlite 讀取、不依賴修正員斷言）。
- [x] 1.15→1.16 升級實機（部分）：Austin 的 iPhone 已實跑搬遷，`staged 3 trips / 3 places / 3 photos` → `inserted 3/3/3 … deleted 3/3/3`；拉 App 容器檔案清單確認 `.Travel_SUPPORT/_EXTERNAL_DATA` 有三張照片（405／529／657 KB）；第二次正常啟動搬遷不再跑、CoreData 與鏡射錯誤 0 筆（首次搬遷後有兩行鏡射 clone 已刪外部檔的一次性錯誤，已自癒）。雙機項目仍待第二支手機。
- [ ] 兩台實機腳本＋1.15→1.16 升級腳本跑過、結果記在這裡。
- [x] What's New 三語：WHATS_NEW_1.16.md（zh-Hant／en／ja 已寫，2026-09-18；送審前 Austin 過目定稿）。
- [ ] 審核備註（APPSTORE_REVIEW_NOTES.md）補兩段：1.15 旅行回憶只讀使用者選取照片的 EXIF、不用定位權限；1.16 共享走第二個 iCloud 容器的 CKShare，資料只在使用者之間的 iCloud，開發者不存取；App Privacy 維持「不收集資料」。
- [ ] 行銷截圖：旅行地圖＋旅程詳情（1.15 鉤子 `-screenshotTab=travel`）＋共享狀態（`-screenshotTravelShare=waiting|syncing|error|intro`），三語 × iPhone 6.9"／iPad 13"。
- [ ] ASC：1.14.0 版本記錄改名 1.16.0 → 掛 build → 三語 What's New → 送審。
- [x] TestFlight 上傳：**1.16.0 (1) 已於 2026-09-19 00:08 上傳成功**（archive 內含兩個 iCloud 容器；正式簽章 aps-environment=production、icloud-container-environment=Production、beta-reports-active=1）。
  ⚠️ **坑**：entitlements 新增 iCloud 容器後，第一次 export 用 App Manager 金鑰 `CW4SRXXJ36` 會失敗——「Cloud signing permission error」＋本機快取的「iOS Team Store Provisioning Profile」不含新容器。App Manager 沒有重新產生描述檔的權限，要改用 **Admin 金鑰 `AX4U24N8CU`** 跑 `-exportArchive -allowProvisioningUpdates`，Xcode 才會產生含新容器的 App Store 描述檔。之後同一組 capability 不變時，App Manager 金鑰又能照常上傳。

---

## 🎙️ 1.11.0 語音日記（2026-08-01 已 Submit）

- **狀態：Waiting for Review**（2026-08-01 23:22 送出，「1 Item Submitted」確認畫面已見；過審自動上架）
- 送審內容：build 1.11.0 (5)＋三語描述/關鍵字/What's New/宣傳文字＋三語副標換新
  （任務、獎勵、日記，陪孩子長大／Chores, stars & kids' diary／おてつだい・ごほうび・にっき）
  ＋審核備註 1.11 段＋六組截圖各 10/10（繁中兩尺寸換掉 1.9 的約定兩張，en/ja 直接補位）

- **build 1.11.0 (5)**：核心（1）→ 錄音檔 finalize 修復（2）→ 停頓字幕連續聽寫（3）
  → **字幕真兇：辨識器每句歸零**（4）→ 匯出手機動線改善（5）
- **CloudKit production schema 已部署**（2026-08-01）：Create CD_DiaryEntry（27 欄，
  含 audioData/photo1~3Data 及各自 _ckAsset）＋33 索引＋3 個 security role Modify，
  **零刪除**；Production 環境已驗證。日記＝本機＋自己 iCloud 私有庫，不進家庭共享快照。
- ASC 1.11.0：三語描述／關鍵字／What's New／宣傳文字全部更新（繁中補上先前漏寫的
  約定機制與成長追蹤）、審核備註加語音日記段、綁 build 5、12 張日記行銷截圖
  （中英日 × iPhone 6.9"/iPad 13" × 列表＋錄音頁；繁中位置已滿故換掉 1.9 的兩張約定截圖）

### 1.11 開發期間的三個關鍵教訓（下次照抄）

1. **媒體管線一定要驗「親手錄的檔」**，不能只驗 demo 種子——1.10 的壞檔 bug 就是
   demo 走另一條路所以沒抓到（tap closure strong capture AVAudioFile → moov 永不落盤
   → 入庫壞檔且原檔已刪＝原聲永久遺失）。修法＝box 間接持有＋removeTap→stop→釋放
   順序＋入庫前 DiaryAudioValidator 三道閘門，驗不過絕不刪原檔。
2. **行為型 bug 第一時間要實機錄影，不要靠 API 心智模型推理**。「停頓後字幕消失」
   連兩次診斷錯誤（先猜任務結束要重啟、再猜是自己加的降級防護），都是 Austin 給的
   17 秒錄影一次定案：**on-device 辨識停頓後任務不會結束，而是把 transcript 歸零
   從下一句重算**；照單覆蓋顯示＝前句被刪。真修＝isNewUtterance 自行比對前後文字
   判句子邊界（延長／共同前綴≥60% 視為同句修訂；分岔或大幅變短＝新句先收舊句）。
3. **「保護機制」可能比它要防的問題更糟**。build 2 我加的「連續失敗就降級」把靜默
   時的正常「沒聽到語音」誤判成故障，1.5 秒就關掉字幕、把畫面上的字整段換成提示語。
   現在的原則：UI 永遠優先顯示已經取得的內容，降級路徑不得抹掉既有資料。

### 匯出備份在 iPhone 上的限制（實測）
iOS「檔案」App 預覽 HTML **不播放媒體**（QuickLook 限制；改成 data URI 內嵌也一樣），
但**照片會顯示**、直接點 media 裡的 .m4a 也能正常播。故 1.11 的作法：錄音檔名帶上
日期＋日記開頭 12 字（手機上一眼可辨、點了就聽），HTML 頂端加提示卡說明
「電腦上可直接播放；iPhone/iPad 請進 media 資料夾」。電腦上開 index.html 一切正常。

---

## 🌏 1.10.0 多語系版送審（2026-07-31 已 Submit）

- **狀態：Waiting for Review**（2026-07-31 20:36 送出，「1 Item Submitted」確認畫面已見；過審自動上架）
- 綁定 build **1.10.0 (1)**（ASC 曾提示「Newer Build Available」＝1.11.0(1)，刻意不選——1.11 尚未真機驗證與部署 schema）
- **首次美日雙市場**：Pricing and Availability 已加開 **Japan**（原：台灣／美國／中國大陸；「Processing to Available」24 小時內生效）
- ASC 三語商店頁（全部網頁自動化完成）：
  - App 名稱／副標：zh 點點任務・讓孩子養成好習慣的星星獎勵 App／en **DotDot Tasks**・Kids' chores & star rewards／ja **ポチポチクエスト**・おてつだい×ほし×ごほうび
  - en-US：描述 1190 字元、關鍵字 82、What's New、Promotional Text
  - ja：描述 527 字元、關鍵字 43、What's New、Promotional Text（丁寧語）
  - zh What's New：「點點任務會說英文和日文了！」
  - 審核備註：前置補「1.10 多語言」段
  - 行銷截圖：en/ja × (iPhone 6.9" 8 張＋iPad 13" 8 張)＝**32 張**（用 1.10.0(1) 的碼拍，無日記 tab；zh 原 20 張未動）
- **ASC 加語言的坑**：新增 localization 時 ASC 會把主語言（zh）內容**預填**進新語言欄位，不是空的——必須逐欄覆蓋，否則會把中文送上美日商店。
- **en/ja 截圖上傳實戰**（Media Manager）：新語言初始為「Using Chinese (Traditional)」fallback，要先點該尺寸區的 **Edit** 建立自己的截圖集才會出現 Choose File；原生 picker 對合成鍵盤事件完全無效（Cmd+Shift+G 手法失效），改「把檔案複製到 picker 當前資料夾的子目錄→純滑鼠雙擊選檔」＋用名稱欄排序切換讓目標檔都在可視範圍。

---

## 🆕 1.9.0 正式送審（2026-07-29 已 Submit）

- **狀態：Waiting for Review**（2026-07-29 00:39 送出，「1 Item Submitted」確認畫面已見；過審自動上架）
- 前情：1.8.0 已由 Austin 送審並過審上架（ASC 顯示 Ready for Distribution），故 1.9.0 為全新版本（非改草稿）。
- ASC 1.9.0 版本內容（全部網頁自動化完成）：
  - What's New＝1.9 聚焦版（約定機制六點＋配色/雙風格一句＋收尾）
  - Build 綁 **1.9.0 (1)**（TestFlight processing 完成後由 Add Build 選入）
  - 審核備註全文更新：新增【1.9 版新增：約定機制】段（含建議測試流程：記約定→小孩端提示→補救→審核通過星星加回）
  - 截圖：繼承 1.8 的 16 張＋**補 4 張約定機制**（iPhone 6.9" 與 iPad 13" 各 2 張，位置 9=家長記約定 sheet、10=小孩全螢幕提示；一張一張傳保順序）
  - Release 設定＝過審自動釋出（沿用）
- 截圖上傳實戰補充（Media Manager 版，2026-07-29）：
  1. 版本頁的截圖區在「沿用 6.9"」狀態下 Choose File 是 **disabled**，別點 Edit（那是 6.5" 專屬編輯、規格不合）——走「**View All Sizes in Media Manager**」，6.9"/13" 區的 Choose File 才可用。
  2. 開原生 picker 仍要**實體點擊**（cliclick）；Chrome 偵錯橫幅會自己出現/消失造成座標上移下移 ~34pt，**每次點擊前重拍全螢幕讀當下座標**，並把「activate Chrome→點擊→後續鍵鼠」塞進同一條指令避免 Claude 視窗搶前景。
  3. picker 的 Go to（Cmd+Shift+G）在 picker 沒開時會變成 Chrome 頁內搜尋（find bar）——先確認 picker 真的開了；Go to 面板按 Enter 不可靠，**雙擊建議列**再點「打開」最穩；picker 會記住上次資料夾，第二張起直接雙擊檔名即可。
- 送審後待辦：過審信件後確認上架；Austin 的 iPhone 從 TestFlight/App Store 更新掉 debug build。

## 🆕 1.8.0 正式上架準備（2026-07-21）

### 版本內容
完整功能清單與消費者文案見 [WHATS_NEW_1.8.md](WHATS_NEW_1.8.md)；審核備註見 [APPSTORE_REVIEW_NOTES.md](APPSTORE_REVIEW_NOTES.md)。
**有 schema 變更**（新 model GrowthRecord＋新欄位），上架前必部署 CloudKit production schema。

### TestFlight 歷程（1.8.0）
- Build 1–5：開發疊代（同步 v4 → 隱私 → 成長追蹤 → 慶祝動畫/成長頁 Doodle → 家長雙風格＋新 icon）
- **Build 6（送審候選）**：煙火改家長審核完 100% 才觸發＋移除切換卡頓動畫；iPhone＋iPad 全面驗證 PASS（32 unit tests 綠）
- Build 6 上傳記錄：2026-07-21 18:59 `xcodebuild -exportArchive` 直傳 **Upload succeeded**（archive：`build/KidHabitTracker_v1.8.0_b6.xcarchive`）

### 正式送審 checklist
- [x] What's New 文案（WHATS_NEW_1.8.md，<400 字純文字可直貼）
- [x] 審核備註更新（PIN 0000 流程、1.8 功能摘要）
- [x] iPad 全頁面驗證（13"＋mini、直＋橫、兩種家長風格、煙火）
- [x] **CloudKit production schema 已部署**（2026-07-21）：Create CD_GrowthRecord/CD_Achievement/CD_RewardRedemption＋8 個既有 type 補欄位＋11 組索引，Console 顯示「Changes Deployed」、Production 環境已驗證 CD_GrowthRecord (18 fields) 存在。
  做法備忘（下次改 schema 照抄）：模擬器鎖 CloudKit `.none`＋真機 just-in-time 導致新 model 上不了 development schema——用 DEBUG 鉤子 `-initializeCloudKitSchema`（KidHabitTrackerApp.swift，官方 initializeCloudKitSchema API 一次推齊）：
  1. `xcodebuild -configuration Debug -destination 'platform=iOS,id=<device-udid>' -allowProvisioningUpdates build`（真機需登入 iCloud）
  2. `xcrun devicectl device install app --device <udid> <path>/KidHabitTracker.app`
  3. `xcrun devicectl device process launch --device <udid> com.austinweng.KidHabitTracker -- -initializeCloudKitSchema`（注意 `--` 分隔）
  4. CloudKit Console → Development → 確認新 record types/欄位 → Deploy Schema Changes to Production → 檢查 diff（應全為 Create/Modify 無刪除）→ Deploy
  5. 跑完把手機上的 debug build 換回 TestFlight 版
- [x] App Store 行銷截圖重拍：16 張（iPhone 6.9" 1320×2868×8＋iPad 13" 2064×2752×8），存 `build/appstore_screenshots_1.8/`
- [x] **ASC 1.8.0 版本已建好草稿**（2026-07-21）：What's New 貼上、16 張截圖換新（順序 01→08）、build 6 綁定、審核備註更新（PIN 0000/1.8 功能/權限說明）、Release 設定＝過審自動釋出——**只剩「Add for Review」由 Austin 按**
- [x] Austin 已送審且過審上架（ASC 顯示 1.8.0 Ready for Distribution，2026-07-29 確認）

備忘（ASC 網頁自動化三坑，下次照抄）：
1. API key CW4SRXXJ36 是 Developer 角色——能傳 build 不能建版本/編 metadata（fastlane deliver 會 403 forbidden），版本操作走網頁。
2. 截圖上傳：CDP/JS 合成點擊開不了原生 file picker——用 CDP `cf.focus()` ＋ osascript 實體 `keystroke return` 開 picker（picker 屬 openAndSavePanelService 獨立行程，偵測不到 Chrome sheet 是正常的）；選檔用 Cmd+Shift+G 貼**檔案完整路徑**（pbcopy＋Cmd+V）→ return 選中 → return 打開；多檔全選上傳順序不可控，**要順序就逐張傳**。
3. 座標點擊陷阱：javascript_tool 使用時 Chrome 頂部會出現「已開始偵錯」橫幅，把頁面推移 ~45pt——座標換算是移動靶，一律用 focus＋鍵盤或 CDP ref 點擊。

---

## 1.7.0 發布準備(2026-04-22)

### 改動範圍
**純 UI 改版,資料層零改動。** 從 1.6 升級到 1.7 的用戶**不會遺失任何資料**。

- ✅ Models/ 完全未動(Family / UserProfile / TaskTemplate / TaskInstance / Reward / RewardRedemption / StreakRecord / Achievement / LevelDefinition)
- ✅ Services/ 完全未動(PointsService / TaskSchedulerService / CloudKitSyncService 等)
- ✅ SwiftData schema 相容
- ✅ CloudKit schema 相容
- ✅ 既有 UserDefaults keys 全部保留

詳見:[WHATS_NEW_1.7.md](WHATS_NEW_1.7.md)

### 1.7 新增功能
- [x] 手繪塗鴉風視覺系統(DoodleTheme / DoodleCard / DoodleButton / 星寶吉祥物 等)
- [x] 四組主題配色:粉紅 / 粉藍 / 粉綠 / 粉紫
- [x] **每個小孩獨立主題偏好**(寫入 `doodlePalette.<childUUID>` UserDefaults key)
- [x] 手寫風字體:Fredoka / Gaegu / Caveat / Zen Maru Gothic(Google Fonts OFL 商用)
- [x] 深度重繪 ProfilePicker(星寶氣泡、太陽/雲/彩虹裝飾、雙色漸層小孩卡、深紫家長按鈕)
- [x] 全畫面風格一致化(Today / Rewards / MyProfile / Dashboard / Settings)

### 上傳紀錄
- [x] `xcodegen generate` + `xcodebuild archive` — ARCHIVE SUCCEEDED
- [x] `xcodebuild -exportArchive` → IPA 10 MB
- [x] 簽章驗證:Apple Distribution / aps-environment=production / beta-reports-active=true / icloud-container-environment=Production
- [x] `xcrun altool --upload-app` — **UPLOAD SUCCEEDED**
  - **Delivery UUID: `fca9989b-c856-4be5-90c6-d0256eefeddc`**
  - 10–30 分鐘後在 ASC → TestFlight 會從 Processing → Ready to Test

### 待辦(手動在 ASC 網頁做)
- [ ] **Export Compliance**(首次 1.7 build 需回答加密聲明)
  - ASC → App → TestFlight → 1.7.0 Build 1 → Missing Compliance
  - 點點任務沒用自訂加密,可勾「Uses encryption that is exempt from export regulations」
- [ ] **填 TestFlight What to Test** — 複製 [WHATS_NEW_1.7.md 的消費者版](WHATS_NEW_1.7.md) 貼上
- [ ] **加測試員** — Internal Testing 先驗證實機
- [ ] (待決)App Store 截圖更新 — 1.7 UI 大改,若要送 App Store Review 建議重拍
- [x] 字體授權 `FONTS_LICENSE.md`(1.7.0(2),App 內亦可檢視)

### Release Notes(ASC 用)
見 [WHATS_NEW_1.7.md 的「消費者版」](WHATS_NEW_1.7.md)

---

## 📜 歷史版本

## ✅ 已完成

### 環境與憑證
- [x] Apple Developer Portal capability：iCloud CloudKit、Associated Domains、Push Notifications
- [x] Apple Distribution 憑證 `8682C7D67FD795157E78C4FAE7CFEB8B9E1B98FC`
- [x] Provisioning Profile 已下載並內嵌到 IPA
- [x] App Store Connect App 記錄（Bundle ID `com.austinweng.KidHabitTracker`）
- [x] ASC API Key `~/.appstoreconnect/private_keys/AuthKey_CW4SRXXJ36.p8`
  - Key ID：`CW4SRXXJ36`
  - Issuer ID：`69a6de82-ed2e-47e3-e053-5b8c7c11a4d1`
  - Team ID：`4LBU4C8HPU`

### 1.5 版新增功能 & 修正
- [x] **刪除所有家庭資料**（App Store Review Guideline 5.1.1(v)）
  - 需再次輸入家長 PIN（3 次錯誤 30 秒冷卻、5 次鎖定）
  - 二次確認 alert
  - 清除本機 SwiftData + familyCode + 通知排程
  - CloudKit public DB tombstone（`family-<code>-tombstone`）+ 刪除資料 record
  - 另一台裝置下次啟動時自動偵測 tombstone → 自動清本機 + 跳 alert
- [x] **PrivacyInfo.xcprivacy** 補 `NSPrivacyCollectedDataTypes`：Name、Other User Content、Photos or Videos（皆未連結、未追蹤、App Functionality）
- [x] **Info.plist 加 `CFBundleIconName: AppIcon`** — 修 ASC 網頁 icon 線框問題

### TestFlight
- [x] Build 1.5 (1) — 初版（已被 (3) 覆蓋）
- [x] Build 1.5 (2) — 加刪除功能 + PIN 驗證
- [x] Build 1.5 (3) — tombstone 跨裝置刪除 + 修 icon（**要送審這版**）
  - Delivery UUID：`cd3f1f44-62a5-4c3e-a74c-4824c19ab4a0`
  - TestFlight External Group「Family」：Waiting for Review（~24–48h）

### CloudKit
- [x] Production schema 已 deploy
- [x] 兩台真機實測 tombstone 跨裝置刪除傳遞驗證通過
  - Device A 刪除 → Device B 下次回前景 → 自動清本機 + 顯示「家庭已被刪除」alert ✓
  - Production Public DB 查到 `family-B69JNL-tombstone` record，原資料 record 已消失 ✓

### App Store 素材
- [x] 截圖 7 張 × 2 sizes：`AppStoreScreenshots/v1.5/`
  - `6.9_iPhone_17_Pro_Max/` — 1206×2622
  - `13_iPad_Pro_M5/` — 2064×2752
- [x] 用 `-screenshotMode` 啟動參數配合 `DataSeeder.seedScreenshotDemoData` seed 資料
- [x] SettingsView + `CloudKitSyncService.syncNow` 在 screenshot mode 略過 CloudKit 寫入（避免 sim 上紅色 sync error）
- [x] App Review Notes：`APPSTORE_REVIEW_NOTES.md`（含 PIN `0000`、測試流程、App Privacy 問卷對照）

---

## ⏳ 剩下要做的

### 1. 等 TestFlight Beta App Review 過（可並行）
External Group「Family」的 2 位測試者要等 Apple Beta Review 通過（~24–48h）才能裝。過了之後同版本後續 build 自動 approve。

### 2. App Store Connect 填完欄位並送審

- [ ] **App Information**
  - Subtitle：`讓孩子養成好習慣的星星獎勵 App`
  - Primary Category：**Lifestyle**（刻意不進 Kids Category，避免外部連結 Parental Gate）
  - Secondary Category：空
  - Content Rights：No（不含第三方內容）
  - Age Rating：4+
- [ ] **Version Information（1.5）**
  - Promotional Text（170 字內）
  - Description（純文字，無 emoji — ASC 對 Description 的字元驗證嚴格）
  - Keywords：`任務,習慣,獎勵,兒童,星星,集點,家長,家庭,育兒,小孩`
  - Support URL（1.5 歷史值）：`mailto:mchiao.weng@gmail.com`；1.17 三語 GUI 現行值為 `https://austinweng.github.io/diandian/privacy/`（頁面含聯絡 email，核對時不再預期 mailto）
  - Marketing URL：空
  - Privacy Policy URL：`https://www.privacypolicies.com/live/1362d73e-1319-4a7c-88e8-ca1e6eb9fdb0`
- [ ] **截圖上傳**
  - 6.9" iPhone：拖 `AppStoreScreenshots/v1.5/6.9_iPhone_17_Pro_Max/` 的 7 張按編號順序
  - 13" iPad：拖 `AppStoreScreenshots/v1.5/13_iPad_Pro_M5/` 的 7 張
- [ ] **App Privacy** 問卷：依 `APPSTORE_REVIEW_NOTES.md` 最後一節
  - 勾 Contact Info → Name
  - 勾 User Content → Photos or Videos + Other User Content
  - 三項都：Linked=No、Tracking=No、Purpose=App Functionality
- [ ] **App Review Information → Notes**：整段貼 `APPSTORE_REVIEW_NOTES.md` 的「Review Notes」段（含 PIN `0000` 提示）
- [ ] **Export Compliance**：Uses Encryption=Yes、15 CFR 740.17(b)(3)(i) exemption=Yes
- [ ] **Build** 選 1.5 (3)
- [ ] 右上 Save → Add for Review → **Submit for Review**

### 3. 等 App Store Review 結果
通常 24–48 小時有結果，會 email 通知。

---

## 🛠️ CLI 備忘

### 新 Build 完整流程

```bash
cd "/Users/austinweng/Library/CloudStorage/GoogleDrive-mchiao.weng@gmail.com/我的雲端硬碟/Claude/獎勵app"

# 1. Bump CURRENT_PROJECT_VERSION in project.yml（1.17 起跨版本不歸 1、永遠比 ASC 上最大的 build 大；見 1.17.0 節「build 號與 minBuild」）
# 2. 重新生成 xcodeproj
xcodegen generate

# 3. Archive
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild archive \
  -project KidHabitTracker.xcodeproj \
  -scheme KidHabitTracker \
  -configuration Release \
  -destination "generic/platform=iOS" \
  -archivePath "build/KidHabitTracker_v1.5_bN.xcarchive" \
  -allowProvisioningUpdates

# 4. Export signed IPA
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -exportArchive \
  -archivePath "build/KidHabitTracker_v1.5_bN.xcarchive" \
  -exportPath "build/KidHabitTrackerExport_v1.5_bN" \
  -exportOptionsPlist "build/ExportOptions.plist" \
  -allowProvisioningUpdates

# 5. Upload
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun altool --upload-app \
  --type ios \
  --file "build/KidHabitTrackerExport_v1.5_bN/KidHabitTracker.ipa" \
  --apiKey CW4SRXXJ36 \
  --apiIssuer 69a6de82-ed2e-47e3-e053-5b8c7c11a4d1
```

### 重拍 App Store 截圖

```bash
# Boot 目標 simulator
xcrun simctl boot 1BE96EE4-A88D-4500-852B-E05FEAA5B08B  # iPhone 17 Pro Max
xcrun simctl boot 89A2C1E4-D9EB-48B7-BB39-3D145E319EDC  # iPad Pro 13 M5

# 先用 Debug build 裝 app
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild \
  -project KidHabitTracker.xcodeproj -scheme KidHabitTracker \
  -configuration Debug \
  -destination "generic/platform=iOS Simulator" \
  -derivedDataPath /tmp/kht-sim build

# 跑自動化截圖
/tmp/take_screenshots.sh
# 輸出：AppStoreScreenshots/v1.5/{6.9_iPhone_17_Pro_Max,13_iPad_Pro_M5}/
```

### 裝 Debug build 到實機

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun devicectl list devices

DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild \
  -project KidHabitTracker.xcodeproj -scheme KidHabitTracker \
  -configuration Debug \
  -destination "id=<UUID>" \
  -derivedDataPath build/DeviceBuild \
  -allowProvisioningUpdates build

DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun devicectl device install app \
  --device <UUID> \
  "build/DeviceBuild/Build/Products/Debug-iphoneos/KidHabitTracker.app"
```

---

## 📦 關鍵檔案位置

| 項目 | 路徑 |
|---|---|
| 專案根目錄 | `/Users/austinweng/Library/CloudStorage/GoogleDrive-.../Claude/獎勵app/` |
| `project.yml`（版本號、Info.plist 都在這） | 同上 `/project.yml` |
| `DESIGN.md`（規格文件） | 同上 `/DESIGN.md` |
| `APPSTORE_REVIEW_NOTES.md`（要貼進 ASC Review Notes） | 同上 |
| 最新 Archive | `build/KidHabitTracker_v1.5_b3.xcarchive` |
| 最新 IPA | `build/KidHabitTrackerExport_v1.5_b3/KidHabitTracker.ipa` |
| 最新截圖 | `AppStoreScreenshots/v1.5/` |
| ASC API Key | `~/.appstoreconnect/private_keys/AuthKey_CW4SRXXJ36.p8` |

---

## 🚨 常見雷 & 解法

| 症狀 | 原因 | 解法 |
|---|---|---|
| ASC 網頁 icon 顯示線框 | 缺少 top-level `CFBundleIconName`（`GENERATE_INFOPLIST_FILE=false` 時 actool 不會自動塞） | project.yml 的 Info.plist properties 加 `CFBundleIconName: AppIcon` |
| ASC Description 「invalid characters」 | emoji / 全形標點 / en-dash | 改純文字、半形括號、emoji 改用文字 bullet |
| altool 回 "Invalid bundle version" | 同 build number 重複上傳 | 在 project.yml bump `CURRENT_PROJECT_VERSION` |
| 「ITMS-90683 Missing Purpose String」 | 新用到系統功能但沒加 usage description | Info.plist 加對應 `NS{Feature}UsageDescription` |
| CloudKit `serverRejectedRequest` | Production schema 沒 deploy 或欄位不存在 | CloudKit Console 檢查 schema 並從 Dev deploy 到 Production |
| 設定頁紅色 sync error 出現在 screenshot | Simulator 沒有 iCloud | `syncNow` 與 SettingsView.onAppear 已加 `-screenshotMode` guard |
| TestFlight external testers 看到 Waiting for Review | 每個版本首次開放給 external 都要 Beta App Review | 等 24–48h；或改加到 Internal Testing 群組立刻用 |
| CloudKit Console「Field 'recordName' is not marked queryable」 | Production 預設 recordName 無 queryable index | 改用 `familyCode EQUALS <code>` 當 filter，或在 Schema → Indexes 加 recordName queryable |

---

## 🧪 CloudKit Console 驗證刪除流程

```
Production → Public Database → _defaultZone → FamilySync
Filter: familyCode EQUALS <code>
```

- 刪除前：看到 `family-<code>` 有 dataJSON
- 刪除後：該 record 消失，多出 `family-<code>-tombstone`（只有 familyCode/updatedAt/deviceName，無 dataJSON）
