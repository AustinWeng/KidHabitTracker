# App Store Connect — App Review Notes（點點任務 v1.17.0：跨 Apple ID 雙向同步開啟送審）

> **2026-09-28 最新 release 現況（優先於下方歷史規劃）**：source freeze `d196dbb`、docs 基準 `3f731d0`；r4 IPA SHA-256 前綴 `9fd044…`，build 11 已於 11:12 upload success 並為 VALID（ASC build id 前綴 `45ced0e9…`）。兩台 TestFlight 已更新 11；main 已實際核對兩台 TestFlight 版號及 A 的 App About 11。**使用者表示自行按送審；主上輪 GUI 已見 Waiting for Review，Manually release checked，已送審但未正式發布**。compiled source `d196dbb`／r4 未變，不重包。
> **限定實機結果**：B 直向 PIN 96pt 集中／橫向左右布局；家長 122pt、小孩 134pt 分類均 ≥68pt，逐一 tap 與 scroll PASS，Doodle 淺色 back 44pt；fresh Godel 直橫 5+3 screens PASS。完整 VoiceOver／Split View 未做。
> **已完成公開設定**：政策 Pages PR #1 已 merge `4910ca8`，live HTTP 200 與 main browser 正式 render proof 已完成；三語 policy／supportURL GUI 已 Save，七項 privacy types 已 Publish；完整新版 description 已在 GUI 儲存。同步操作說明原已加入三語公開 What's New，使用者再次提醒保留；英文 notes 正文保持 3,951 字元（CRLF 3,986），本輪不改公開正文。
> **素材與送審現況**：Kant 最後唯讀驗收 PASS（32 checks／0 failed）：final60 商店素材、三語 public copy 與同步操作說明、3,951 notes exact／CRLF 3,986、video COMPLETE hash match、MANUAL／build 11 relation VALID。build 11 已 GUI 選定並 Save；使用者表示是自己按送審，主上輪 GUI 已見 1.17.0 build 11 Waiting for Review、Manually release checked。**已送審、未正式發布**；不歸功主 agent、不杜撰送審時間。Kant 本輪唯讀 API PASS：2026-09-28 16:51:38 台灣時間觀測 `WAITING_FOR_REVIEW`、selected build11 relation `45ced0e9-6fb3-41ce-b6d7-f1f54777f0b6`、releaseType `MANUAL`；1 GET／HTTP200。證據 `/private/tmp/asc-117-review-status.dS9nwP/review_status.json`；GUI `/Users/austinweng/DianDianTest117/shots/asc_117_b11_waiting_for_review.png`。此為核對時間，不是按鈕／送審時間。
> **精確清理完成與測控交還（main／Gibbs 最新證據）**：使用者當場已同意精確刪除／封存 scope，清理已完成，Gibbs final clean A／B PASS／exit 0：測試孩子0、原19指派／54任務／2兌換／1成就／2連續紀錄均移除；14本輪17範本、測試獎勵17／17b／17c共3獎勵 inactive、可復原。真實孩子、roster、共用範本與舊 scope 排除項不變；held／pending／outbox events0、primary／Travel quick_check ok、activated=true／gen1／同E2，cache trusted on1／gen1／min4／held24、noOverride／noLegacy，B preactivation backup2。初版『兩筆本機刪除決策』額外門檻 FAIL 已保留，不宣稱完整雙孩子 tombstone 歷史 PASS。final clean 證據與精確範圍見 SUBMISSION.md 最新 r4 段。A4573 已 stop／exit 0，四次 copy exit 0、無 A 程序，iPhone 已交還正常使用，禁止再操作。此輪 B stop 為 connection refused；main 的 pgrep 核對兩機均無 xcodebuild／devicectl copy／DDRemote 測控程序。Gibbs 核對測控程序已全部停止（pgrep exit1）；B83805 session 已消失，最後退出碼未取得，不作 exit0 宣稱。這不是測試失敗，無需再重啟。
> **Production 已執行項目與清理前 m5 證據**：C5／C6／C7 各自當場明確授權、Save 成功，最終 {memberSyncEnabled 1, generation 1, minBuild 4, heldChildDeletionHours 24}。A 舊世代卡／All Apply PIN／deny 恢復限定操作 PASS；B retry loadcontext 後經 PIN、3 項報告（測試17c 與兩個既有測試任務，無 star section），12:17 啟用成功並自動 `PreActivationBackupFSXLS3UC5F-20260928-121702.json`。main 先核對兩項 preprod 既存、核准時間僅 0.43／0.75 秒差、stars／delta 一致才接受對齊。A 批准原17 redemption、並行 restart 後 **Gibbs m5 fresh A／B PASS**：17 stars／lifetime 7／13、乙 3／3、真實孩子 0／0，兩 approved redemptions；B17c 消失、preactivation 1→2。兩 MemberState activated=true／gen1／同 E2，trusted cache on／gen1／min4／held24，committed／pending／outbox events 均 0，受保護資料與 roster 不變。B10-5 當時 cache on=0／無 lab 快照，不補稱該步 full PASS；C8 跳過，清理已完成（見上方 final clean），完整 VO／Split View 未做。細節、完整 E2 與 m5／Kant 證據見 SUBMISSION.md 最新 r4 段；**目前 GUI 已見 Waiting for Review，Kant 本輪 GET 已確認 WAITING_FOR_REVIEW／build11／MANUAL，尚未正式發布**。 Production 清理後 readonly：on1／gen1／min4／held24，changeTag `mue6kqzv`；證據 `/Users/austinweng/DianDianTest117/shots/cloud_final_after_cleanup_b11.png`。1512 passed／0 failed／1 optional skip 是 r3 local tests，不是 CI；完整 VO／Split View 未做，C8 skip。

> **版本脈絡**：App Store 現在是 **1.16.0 (2)**（2026-09-19 上架）；**1.17.0 從未上架**。送審 build 以主代理完成本次隱私修正後的 build／驗證結果為準，舊 build 4／5 指示不再適用。**Austin 2026-09-25 定案：1.17.0 以「跨 Apple ID 雙向同步已開啟」的狀態送審**——送審時 Production 的 appconfig-v1＝{memberSyncEnabled 1, generation 1（實測做了 10-6b 是 2）, minBuild 4, heldChildDeletionHours 24}，審核期間與上架後都不動（出事照 SUBMISSION.md 1.17.0 節的緊急關閉）。
> **貼到 ASC 的是英文純文字版**（本檔「ASC 貼上版」）：**3,951 字元**（換行以 CRLF 計 3,986），低於 ASC 4,000 字元上限（python 驗證；非 ASCII 字元只有按鈕原文裡的「—」「“”」與「…」）。`asc_push_117.py` 預設就讀這一節。**中文對照**在最後一節，只給 Austin 核對，不貼。
> **作廢**：B 版（開關關閉＋「開放前先送一版開啟狀態」的承諾，暫存資料夾 `asc117/REVIEW_NOTES_1.17_B.md`、`_B_zh.md`）從未送出，改寫成本檔的開啟版；2026-09-23 的草稿（APPSTORE_COPY_1.17.md 舊第四節）也作廢。1.16.0 的貼上版與舊文紀錄在 `git show 5bff3e2:APPSTORE_REVIEW_NOTES.md`。
> 「Demo Account」維持不需要（`demoAccountRequired = false`）；聯絡人欄位沿用 1.16.0。**附操作影片、不提供示範家庭代碼**（Austin 2026-09-25 照計畫 D7 定案）：影片在雙機實測段 9B 用測試小孩「測試寶17」錄（TWO_PHONE_TEST_1.17.md），送審時由 Austin 在 ASC「App 審查資訊」（App Review Information）的附件上傳。不給真實家庭代碼（孩子的名字、生日、成長紀錄都看得到，成員身分還能刪資料，代碼換不了）；也不準備專用示範家庭（核准要有人即時在建立者裝置按「允許」，審核員的 memberId 事先不知道）。審核員要求時再約時段。
> 本檔所有按鈕文字都在 2026-09-25 對照 build 4 的 `Localizable.xcstrings` en 譯文確認過（「字串對照」一節）。

> **送審前現況對照（1.17.0，2026-09-28）**
> 1. 已完成：七項隱私類型（Name、Other User Content、Photos or Videos、Device ID、Health、User ID、Precise Location）已在 ASC Publish；全部 Linked Yes／App Functionality／Not Tracking，本機 manifest 同樣七項。
> 2. 已完成：新政策已在 https://austinweng.github.io/diandian/privacy/ 發布並取得 live 200／browser render proof，三語 policy／supportURL GUI 已 Save。PR #1 merge `4910ca8`；政策正文與限定查核文件本輪不修改。
> 3. 已驗收：Kant 最後 GET 驗證 PASS；三語 iPad 各 10 張 01..10、30 張 iPhone 原 1.16 baseline checksum、影片 COMPLETE／hash match 均通過，三語公開正文與 notes exact 通過。
> 4. 已儲存：三語完整新版 description（含隱私更正）已 GUI Save；三語公開 What's New 原已包含同步操作說明，不移除；build 11 已 GUI 選定並 Save、MANUAL，使用者自行按送審，主上輪 GUI 已見 Waiting for Review／Manually release checked；已送審、未正式發布，Kant 本輪 GET 已確認 WAITING_FOR_REVIEW／build11／MANUAL。
> 5. 清理前 m5 與清理後 final clean 分別 PASS；精確 scope 已當場授權且清理完成，初版額外『兩筆本機刪除決策』FAIL 保留、不宣稱完整雙孩子 tombstone 歷史 PASS。Production 清理後 readonly {1, 1, 4, 24}、changeTag `mue6kqzv`。B10-5 原 lab 快照缺口、C8 skip、完整 VO／Split View 未做均保留；目前 Waiting for Review、未正式發布。

---

## 1.17 家長雙向同步（送審時遠端開關已開啟）— 審核路徑

- **是什麼**：不同 Apple ID 的家長（或孩子用自己 Apple ID 的 iPad）用家庭代碼加入之後，在那台做的修改（任務、獎勵、孩子送出的任務、加扣的星星、刪除）會寫進公開資料庫裡**自己的成員記錄**（record type `FamilyMember`，`_world` 讀不到、`_icloud` 可讀可建、只有自己改得動）；建立家庭的那台回到前景時讀取、合併、套用星星事件、再發布到家庭記錄。成員從不寫家庭記錄。1.16 只有單向（加入的那台的修改只留在那台），這正是 Austin 朋友回報的問題（小孩在另一個 Apple ID 的 iPad 交任務，建立家庭的手機收不到星星），1.17 修好了。
- **遠端開關**：公開資料庫的 `AppConfig` 記錄 `appconfig-v1`，只有開發者帳號（`_1095e3d7…`）改得動，App 讀取時驗證建立者與最後修改者。只有 build ≥ minBuild 的 1.17 會照它打開；1.16 以前完全不讀。**審核期間一直是開的。**緊急關閉之後所有 1.17 回到 1.16 的單向同步，不刪任何東西。
- **單一裝置**看得到的：建立家庭之後的頭一兩輪同步，建立者就會寫出開關、改走建立者路線（寫開之後同一次同步會補跑一輪；沒看到就關掉 App 再打開一次），設定 →「家長帳號共享」多出「家庭成員」「這台裝置的名稱」兩列（有刪除紀錄時另有「最近刪除（30 天）」）。一台裝置時名單是空的，其他行為和 1.16 相同。
- **兩台裝置**（不同 Apple ID）：步驟見貼上版 1–6。第 2 步 B 進「家長管理」會自動跳出全螢幕「開始雙向同步之前」（全新安裝的 B 沒有單向期間的修改，直接顯示「這台已經開始雙向同步了。」→「好」）；第 3 步 A 的「總覽」最上方也會出現「「…」想同步修改」橫幅，點了直接到「家庭成員」。新成員查詢在自動同步時有 10 分鐘節流，手動「立即同步並檢查狀態」或打開「家庭成員」頁不受限制。
- **不是即時**：沒有推播；App 打開或回到前景時才同步（回前景有 60 秒節流）。審核員看不到立刻的變化時，關掉 App 再打開，或按「立即同步並檢查狀態」。
- **審核員可能看到的其他畫面**（都是照實的提示，不是錯誤）：加入的裝置時鐘比實際快 5 分鐘以上時，設定頁的雲端共享卡會提示打開「自動設定」（已知限制：這時家長退回的任務可能跑回待審核，1.17.1 正式修）；另一位家長刪了東西時，建立者的總覽有「…刪除了 N 項」橫幅與「最近刪除（30 天）」；另一位家長刪了小孩時，延後 24 小時才發布（總覽橫幅「「…」將在 N 小時後從全家刪除」，最後一小時改成分鐘）。
- **程式與測試依據**：`TwoAppleIDFriendScenarioTests`（兩個 Apple ID 的端到端，17 支）；Production 上的實機證據是雙機實測（TWO_PHONE_TEST_1.17.md 段 2、段 9B）。

---

## 初始設定（Onboarding）

第一次打開 App：
1. 「建立新家庭」（**Create a Family**，預設就在這個分頁）
2. 「家長名稱」欄位選填；「請輸入小孩的名字」（**Enter your children's names**）填任意字串，最多 4 位
3. 「開始使用」（**Get Started**）

已登入 iCloud 的裝置第一次開啟時，可能先顯示「正在從 iCloud 載入你的資料…」（**Loading your data from iCloud…**，最多 45 秒；12 秒後出現「先不等了，直接開始」／**Don't Wait, Start Now**），用來避免同一個 Apple ID 的資料稍後匯入時變成兩個家庭。未登入 iCloud 也能建立家庭（畫面會說明資料先存在本機）。改走「加入現有家庭」（**Join a Family**）需要 iCloud：輸入家庭代碼 →「查詢」（**Search**）→「加入家庭」（**Join a Family**）；加入後強制設定這台裝置自己的家長 PIN（**Set Parent PIN**），且不能設 0000（「請設定 0000 以外的 PIN」／**Choose a PIN other than 0000**）。家長 PIN 不跟著家庭資料在裝置間傳遞。

## 進入家長管理區與 PIN

- 選人畫面「誰在使用？」下方的「🔐 家長管理 →」（**Parent Zone**）→ 輸入 4 位 PIN。
- 新家庭預設 PIN **0000**；還在用預設值時 PIN 畫面底部會顯示「預設 PIN：0000」（**Default PIN: 0000**）。
- 輸錯規則（`PINLockoutPolicy`，1.13 起）：前 3 次顯示剩餘次數；第 3 次錯起**暫時冷卻** 30 秒，之後每錯一次加倍，上限 10 分鐘；超過 1 小時沒再嘗試就歸零。**沒有永久鎖定**（1.12.2 以前的永久鎖會在第一次開 1.13+ 時轉成 10 分鐘冷卻）。「刪除整個家庭」與「清除這台裝置」也會清掉冷卻狀態。
- 設定 →「家長 PIN 碼」→「變更 PIN 碼」（**Change PIN**）；一般變更也不准設回 0000。

## 1.15 旅行回憶（Travel Memories）— 審核路徑

**單一裝置、單一 Apple ID、乾淨裝置即可完成全部步驟**，不需要任何權限：

1. 家長管理區 →「總覽」tab（**Overview**，頁標題「家長管理台」／**Parent Dashboard**）→ 往下捲，在「成長紀錄」卡之後有「旅行回憶」卡（**Travel Memories**；沒有旅行時寫「還沒有旅行回憶，來加第一趟吧」）→ 點它。
2. **第一次進旅行頁**（「啟用 iCloud 同步」與「旅行回憶家庭共享」兩個開關預設都開）會先跳出一次性說明卡「旅行回憶全家共享」（**Share Travel Memories**），不能下滑關閉，必須選一個：「開始共享」（**Start sharing**）或「先不要」（**Not now**，同時把共享開關關掉）。兩個選項都能繼續使用旅行回憶。
3. 空狀態有「新增旅行」（**Add Trip**）按鈕，右上角「＋」也是同一個動作 → 新增旅行 sheet：
   - 「旅行名稱」（**Trip Name**）、「日期」（**Start Date／End Date**）、「誰一起去」（**Who Went Along**，預設全選小孩）
   - 「照片」卡右側「選照片」（**Add Photos**）＝系統 `PhotosPicker`（`photoLibrary: .shared()`、`matching: .images`、一次最多 40 張、每趟上限 100 張）。**不需要相簿權限、不需要定位權限**：照片由系統選擇器以 `loadTransferable(type: Data.self)` 交給 App，位置來自使用者選取的照片本身的 EXIF GPS；地名用 Apple 的 `CLGeocoder` 反向地理編碼（不需權限、不經我們）。
   - 匯入中顯示「星寶正在看照片裡去了哪裡…」、完成後「找到 N 個地點」（**Found N places**）。
4. **沒有 GPS 的照片**（模擬器內建照片、截圖、轉傳圖片）會出現橘色卡「N 張照片沒有位置資訊」（**N photos have no location info**）→「手動選地點」（**Pick a Place Manually**）→ 搜尋框「搜尋地點」（**Search places**，MapKit 搜尋）或「在地圖上選」（**Pick on the Map**）→ 點地圖放圖釘 →「用這個位置」（**Use This Location**）。**新旅行至少要有一個地點才能「儲存」（Save）**；還有沒位置的照片時按儲存會問「還有 N 張沒有位置的照片會被略過」→「仍要儲存」（**Save Anyway**）。
5. 儲存後回到旅行頁：「地圖」（**Map**）上每個地點是一枚照片貼紙圖釘（`TravelPhotoPin`；回憶章在地點卡裡），點圖釘打開地點卡（多個地點合成的黃色數字釘，點一下會先拉近）；或「時間軸」（**Timeline**）→ 旅行 → 地點列。
6. 地點卡：「當時」（**Back Then**，小孩有設生日才出現：設定 →「小孩管理」**Children** → 小孩 →「生日」）、「第一次」（**Firsts**）→「加一個第一次」（**Add a First**）、「照片」、「一句話回憶」（**One-Line Memory**，欄位提示「寫一句那天的回憶…」／*Write a line about that day…*；按 Return 或關卡時存檔）、「刪除這個地點」（**Delete This Place**）。
7. 既有隱私 UI 文案（新增旅行 sheet 與地點卡底部）：「照片與地點只會存在這台裝置和你的 iCloud，不會上傳給我們。」這段引文不代表開發者技術上無法經公有分享連結存取；本輪不修改 UI。

提醒審核員：模擬器或沒有 GPS 資訊的照片一定走第 4 步的手動選地點。

## 1.16 旅行回憶全家共享（Share Travel Memories with Family）

- **選擇性功能**。完整測試需要**兩台登入不同 Apple ID 的裝置**；單一裝置下旅行回憶功能完整可用，共享只是多一條雲端路徑。
- **同意閘門**：首次說明卡按「開始共享」之前，引擎不做任何雲端動作（`TravelShareSettings.hasConfirmedIntro`，含手動「重新同步」）。既有說明卡文案包含「只與輸入相同家庭代碼的家長共享」及「我們不會存取你的照片」；實際持分享 URL 的 iCloud 使用者可加入 readWrite，不能把這些 UI 引文當作限定成員／開發者無法存取的保證。本機已有照片時另列「首次啟用會上傳 N 張照片（約 X MB）」。
- **開關位置**：設定 →「iCloud 同步」區（**iCloud Sync**）→「旅行回憶家庭共享」（**Share Travel Memories with Family**）、「使用行動網路下載照片」（**Download Photos over Cellular**，預設關）、「共享狀態」（**Sharing Status** → 詳情頁「旅行回憶共享」／**Travel Sharing**：角色、參與者、「重新同步」**Sync Now**、建立者可移除參與者）。
- **沒登入 iCloud／模擬器／截圖模式**：`TravelShareEnvironment.canUseCloudKit` 為 false，共享維持停用、不碰雲端，旅行回憶照常本機使用。
- **兩台測試步驟**：A 機建立家庭時就產生 10 碼家庭代碼（設定 →「家長帳號共享」**Family Sharing** →「家庭代碼」**Family Code**）→ B 機（另一個 Apple ID，**全新安裝**）在首次開啟的「加入現有家庭」輸入代碼（已經有家庭的裝置要先離開目前的家庭，才能加入別的家庭；設定頁只會顯示「要先離開目前的家庭」）、設定自己的 PIN → 先在 **A 機**（建立家庭的 Apple ID）進旅行回憶按「開始共享」，A 成為共享的建立者（「我是建立者」／**I created the share**），照片存在 A 的 iCloud；再在 B 機按「開始共享」，B 透過家庭快照裡的分享連結自動 `accept`，不需要點連結（「已加入」／**Joined**）。1.16 起只有建立家庭的 Apple ID 能建立共享區域（公開庫權限怎麼設都一樣）；B 若先按，會顯示「等待建立家庭的家長在「旅行回憶」按「開始共享」」（**Waiting for the parent who created the family to tap Start sharing in Travel Memories**），到 A 按「開始共享」即可。
- **資料路徑**：第二個 iCloud 容器 `iCloud.com.austinweng.KidHabitTracker.travel`，建立者私有庫的 zone `TravelShare-<家庭代碼>` 以 zone-wide `CKShare`（`publicPermission = .readWrite`）共享；另一位家長從 shared database 讀寫。**資料存在建立共享那位家長的 iCloud**（佔他的空間，空間不足有專用提示）。旅行名稱、筆記、一句話回憶、第一次、地名、行政區、經緯度、拍攝時間走 CloudKit `encryptedValues`。公開庫的家庭快照只多存分享連結與選舉欄位（`travelShareURL` 等 4 個 optional 欄位），不含旅行內容。
- **開發者存取範圍**：沒有自有伺服器，但開發者可從公有 family record 取得分享 URL，再以 iCloud 帳號加入 shared zone 讀取資料；encryptedValues 會對有權限的參與者解密，不能據此宣稱開發者無法存取。
- **網路**：照片上傳與下載批次預設只走 Wi-Fi（`allowsCellular` 預設 false；關閉時等 Wi-Fi，狀態列顯示「等待 Wi-Fi 再繼續傳照片」）。文字記錄不受限。
- **App Privacy（2026-09-28 更正）**：旅行精確座標需申報 Precise Location；目前七類全部 Linked Yes／App Functionality／Not Tracking。公有分享 URL 與 readWrite 形成開發者可存取路徑，舊「不新增類型」判定不再適用。日記音訊僅本機／同 Apple ID 私有庫，Audio Data 不另申報。
- **明講的限制**（TRAVEL_SHARE_1.16_SPEC §七）：照片存在建立者的 iCloud，他的空間滿了另一位就存不進去；同一地點同時編輯以較新者為準、刪除永遠贏；拿到家庭代碼的人就能看到旅行回憶（與其他家庭資料一致）。

## 既有功能（1.9–1.11，內容已對照程式碼修正）

- **語音日記（1.11）**：小孩端第 3 個分頁「日記」（**Diary**）→「說今天的日記」（**Talk about my day**）→ 說話（畫面即時顯示辨識文字，上限 5 分鐘）→「說完了就按一下」（**Tap when you're done**）→ 可加最多 3 張照片與 1 個心情 →「收進日記本」（**Put it in my diary**）。麥克風與語音辨識只在第一次進錄音畫面時請求；辨識**只用裝置端**，裝置／語言不支援時照常錄音、不辨識；拒絕語音辨識仍可純錄音。日記只在本機與該使用者自己的 iCloud 私有庫，不進家庭快照、不傳給另一位家長。家長端「設定 → 日記備份」（**Diary Backup**）可匯出 zip。模擬器需開 I/O → Audio Input。
- **多語言（1.10）**：介面跟隨系統語言（繁中／英文／日文）；新家庭的內建任務／獎勵／等級依系統語言建立。
- **約定（1.9）**：總覽頁「約定」卡（**Promises**）→ 點小孩列 →「記約定」分頁（**New Promise**）：選理由（必選）、「扣幾顆星星」（**Stars to Deduct**），「🌱 給一個賺回來的機會」可指派補救任務 →「記錄這個約定」（**Record This Promise**）。星星最多扣到 0、每日扣星上限預設 5、等級與累積成就不受影響；小孩完成補救任務並經家長審核通過後星星加回、記錄蓋「已賺回」章。

## 其他主要功能測試流程

1. **小孩視角**：「今天」（**Today**）點任務卡送出審核；「獎勵」（**Rewards**）選獎勵送出兌換（星星不足只顯示提示、不執行）；「我的」（**Me**）可換內建塗鴉頭像，改生日或改用相簿照片需家長 PIN。
2. **家長視角**（需 PIN）：「審核」（**Review**）通過／拒絕任務與兌換；「總覽」看各小孩今日進度、「成長紀錄」（**Growth Tracking**，WHO 生長曲線百分位，「新增紀錄」**Add Record**）、旅行回憶、約定。
3. **設定**：新增／編輯小孩、自訂成長等級與獎勵；「已封存的任務與獎勵」（**Archived Tasks & Rewards**）可重新上架；「刪除整個家庭」與「清除這台裝置」見下。

## 通知權限請求時機

冷啟動**不會**請求。只在家長第一次進入家長管理區時請求一次（`ParentTabView.requestNotificationPermissionOnce`），或在設定開「每日任務提醒」（**Daily Task Reminder**）時請求。截圖模式不請求。

## CloudKit 同步（兩個容器）

- 主容器 `iCloud.com.austinweng.KidHabitTracker`：
  - private database：SwiftData 鏡射（家庭、小孩、任務、星星、獎勵、成長紀錄、日記），同一 Apple ID 的裝置之間同步；「設定 → iCloud 同步 →『啟用 iCloud 同步』」（**Enable iCloud Sync**）可關。
  - public database：家庭代碼（10 碼，舊 6 碼仍可加入）對應的 family snapshot，讓另一位家長加入；**不含**家長 PIN、頭像照片、任務佐證照片、日記、旅行內容；**含**家庭成員名字、任務／星星／獎勵、小孩生日與成長紀錄、同步裝置識別碼（見 App Privacy 一節）。1.16 起多 4 個 optional 共享欄位（分享連結、更新時間、世代、建立者 record name）。
  - **1.17 起公開資料庫另外有**：`FamilySync` 家庭記錄多 11 個 `ext` 開頭的欄位（開關狀態 extSyncState、世代 extEpoch、星星事件帳本、延遲中的刪除、**成員名單 extRosterJSON**：每一位加入者的 CloudKit userRecordName、家長自己取的暱稱與狀態）；新 record type `FamilyMember`（每個加入者 Apple ID 一筆 `family-<代碼>-m-<userRecordName>`：還沒被合併的修改是一份 v4 家庭快照、星星事件、捨棄清單、啟用紀錄、暱稱；`_world` 無、`_icloud` Read＋Create、`_creator` Write；合併之後縮成極小的 idle 狀態）；新 record type `AppConfig`（遠端開關，只有開發者帳號寫得動）。2026-09-23 22:04 已部署到 Production。
- 旅行容器 `iCloud.com.austinweng.KidHabitTracker.travel`（1.16 新增）：只放旅行回憶的共享 zone（見上）。旅行資料在本機是獨立的 Travel store（`cloudKitDatabase: .none`），**不走**私有庫鏡射。
- 兩個容器都已寫進 entitlement（`com.apple.developer.icloud-container-identifiers`），1.16.0 (1) 的 archive 以 Production 環境簽章。

## 權限／系統 API 用途（1.16、1.17 都沒有新增權限）

Info.plist 只有兩個 usage description：
- **麥克風**（`NSMicrophoneUsageDescription`）與**語音辨識**（`NSSpeechRecognitionUsageDescription`）：語音日記，辨識只在裝置端。
- **通知**：每日任務提醒（本機排程，當天全部完成自動撤掉）與前景通知。
- **相簿**：頭像、日記照片、旅行照片都用系統 `PhotosPicker`，App 本身不需要相簿權限，**沒有** `NSPhotoLibraryUsageDescription`，程式碼沒有 `PHPhotoLibrary`／`PHAsset`。
- **定位**：**沒有**任何 `NSLocation*` key，程式碼沒有 `CLLocationManager`、地圖不顯示使用者位置。旅行回憶的位置只來自照片 EXIF 或手動選取；地名用 `CLGeocoder`／`MKLocalSearch`（不需授權）。不請求定位權限不等於不收集定位；旅行分享仍申報 Precise Location。
- **相機**：不使用。
- `UIBackgroundModes: remote-notification`：CloudKit 鏡射的靜音推播（既有）。
- 無第三方 SDK、無廣告、無分析、無追蹤（`NSPrivacyTracking = false`）。

## 資料刪除（Guideline 5.1.1(v)）

**1.17 補充**（1.17.3 更新）：用家庭代碼加入的家長按「離開家庭並清除這台裝置」（或只清除這台）時，會刪除自己留在公開資料庫的成員記錄；同一個 Apple ID 還有其他裝置在同步時，只移除這台的紀錄並清掉家庭資料內容（記錄上的家庭快照），記錄留給那幾台繼續使用，最後一台離開時才整筆刪除。當下離線刪不掉的，之後每次開啟或回到 App 都會再試，最多 180 天。App 內「關於家庭同步資料」頁照實寫明：「離開家庭或清除這台裝置時，會刪除自己留在雲端的同步資料；同一個 Apple ID 還有其他裝置在同步時，只移除這台的紀錄並清掉家庭資料內容，記錄留給那幾台繼續使用。當下離線刪不掉的，之後每次開啟或回到 App 都會再試，最多 180 天（需要登入 iCloud）。」／“Leaving the family or clearing this device deletes your sync data in the cloud. If other devices on the same Apple ID are still syncing, only this device is removed from the record and the family data in it is cleared; the record stays for those devices to keep using. If that fails because you’re offline, the app tries again each time you open it or return to it, for up to 180 days (requires iCloud sign-in).”建立者移除某位成員時，對方的裝置顯示「你已被移出這個家庭」，由對方決定保留離線副本或清除。


**1.16 起依裝置角色分開兩個動作**（FAMILY_DELETE_1.16_SPEC；審核機乾淨安裝後「建立新家庭」＝建立者，看到的是第一種）：

「設定 →『關於與隱私』（**About & Privacy**）→『刪除整個家庭』（**Delete Entire Family**）」——只有建立家庭的裝置有這個入口。需再輸入家長 PIN，再輸入家庭代碼確認（文案說明雲端與這台裝置的資料會清除、無法復原；其他家長的裝置會看到「這個家庭已被刪除」，由各自決定）。依序：
- 寫 `family-<code>-tombstone`（dataJSON 帶 v2 標記：issuer＝creator）→ 刪除 public DB 的 `family-<code>`；刪除失敗就回滾標記。成功後同一代碼的其他裝置下次啟動或回前景時顯示「這個家庭已被刪除」頁（**This Family Was Deleted**；App 不自動清除任何資料。「匯出家庭資料」「日記備份」「保留這台的資料並離開這個家庭」「清除這台裝置的資料」都要先輸入家長 PIN——這一頁擋在選身分之前，孩子的裝置也看得到；另有不需要 PIN、不動任何資料的「稍後再說」／**Later**，下次開啟再顯示。刪除若是同一個 Apple ID 的裝置發出的，這台的資料可能經 iCloud 鏡射被清除，頁面會先提醒匯出，保留選項改為「關閉 iCloud 同步並保留這台的資料」／**Turn Off iCloud Sync and Keep This Device's Data**，需重新開啟 App）
- 公開庫刪除成功後，清除主容器 private database 的 SwiftData 鏡射 zone（照片、PIN 雜湊不殘留雲端）
- 若本機是旅行共享的建立者，刪除整個 `TravelShare-<code>` 共享 zone（zoneNotFound 視為成功；失敗會阻止本機刪除並提示）；參與者只清本機 state
- 清空本機 SwiftData（含獨立的 Travel store）、日記／旅行縮圖與地圖快照快取、本機家庭代碼、通知排程、PIN 冷卻狀態，回到 onboarding

雲端刪除失敗會明確告知並依雲端狀態給選項，不會靜默略過：雲端沒有變動時「重試」（**Try Again**）／「只清除這台裝置」（**Clear Only This Device**）／「取消刪除」（**Cancel Deletion**）；無法確認雲端狀態時「重試」／「取消刪除」／「稍後再說」（**Later**）；公開庫已刪、後續沒清完時「重試」／「仍要刪除本機」（**Delete Local Anyway**）。App 在刪除途中被關閉，下次開設定頁會出現「上次的『刪除整個家庭』沒有完成」，可「繼續刪除」（**Continue Deleting**）或「取消刪除」。取消時若雲端上的家庭其實已經刪除，提示框給「保留這台的資料」（**Keep This Device's Data**，離開這個家庭、本機資料留著）與「刪除這台的資料」（**Delete This Device's Data**）兩個選項，**不會自動刪本機**；若查到是別的裝置刪的，建立家庭的裝置改用本機資料把家庭恢復。

建立者另有「只清除這台裝置」（**Clear Only This Device**）；用家庭代碼加入的家長只有「離開家庭並清除這台裝置」（**Leave Family and Clear This Device**）：只清除這台裝置的本機資料，不動家庭的雲端資料與其他家人的裝置。兩者都會先關閉這台的 iCloud 同步並請使用者重新開啟 App，在下次啟動、開資料庫之前刪除本機檔案，避免刪除經 iCloud 鏡射傳到使用同一個 Apple ID 的其他裝置（例如建立者的手機或孩子的 iPad）。這個 Apple ID 在 iCloud 裡的本 App 資料不會被這個動作刪除；確認文案說明可到 iOS 設定的 iCloud 儲存空間刪除（僅在與建立者不同 Apple ID 時才提示）。清除後再加入或建立家庭，家庭代碼的同步照常（不需要打開「啟用 iCloud 同步」）；要打開這個開關會先跳「打開 iCloud 同步？」（**Turn On iCloud Sync?**），說明可能把這個 Apple ID 在 iCloud 上原本的家庭資料帶回來。

---

## 其他上架欄位快速參考

| 欄位 | 值 |
|---|---|
| Default Language | Traditional Chinese |
| Primary Category | Education（2026-09-19 ASC 唯讀 GET 實查；刻意不進 Kids Category，避免外部連結 Parental Gate 額外規範） |
| Secondary Category | Lifestyle |
| Age Rating | 4+（1.14.0 版本記錄的「社群媒體」問卷已答否） |
| Content Rights | Does not contain third-party content |
| Uses Encryption | `ITSAppUsesNonExemptEncryption = false` 已寫入 Info.plist |
| Privacy Policy URL | https://austinweng.github.io/diandian/privacy/（2026-09-28 Pages PR #1 merge `4910ca8`、live 200／正式 render proof 完成；三語 GUI 已 Save） |
| Support URL | https://austinweng.github.io/diandian/privacy/（1.17 三語 GUI 現行值；頁面含聯絡 email，舊 mailto 不再是預期值） |
| Marketing URL | 可留空 |

## App Privacy — 本機候選與歷史對照（2026-09-28 更新）

**1.17 七項宣告**：Identifiers → User ID 與 Location → Precise Location 均需列入，加上 Device ID、Photos or Videos、Health、Name、Other User Content，共七類。原六項的 Linked Yes 更正已獲使用者批准；2026-09-28 使用者接受 Precise Location 查核並指示補 manifest。家庭記錄的成員名單與 record name 包含 CloudKit userRecordName，分享 URL 又可讓 iCloud 使用者加入旅行共享，資料仍關聯家庭／帳號。本機 manifest 必須與重新封裝結果一致，由主代理負責 build／驗證。


**2026-09-19 查核時的舊公開標籤**（apps.apple.com/us/app/id6762136582，1.13.0；歷史紀錄，不是本輪 ASC 現況）：**Data Not Linked to You**（不是「Data Not Collected」）
- Analytics：User Content → **Photos or Videos**
- App Functionality：Contact Info → **Name**；User Content → **Other User Content**

**PrivacyInfo.xcprivacy 宣告**（2026-09-28 本機候選；全部 Linked = Yes、Tracking = No、Purpose = App Functionality）：Name、Other User Content、Photos or Videos、Device ID、Health、User ID、Precise Location，共七類；Audio Data 不另列。原始 CloudKit 帳號代號與家庭代碼、家庭快照仍可關聯，不符合收集前匿名化；Apple 的身分定義包含帳號與裝置。下方 Not Linked 均為歷史狀態，不是本次送審指示。使用者已授權政策發布與新公開網址；本輪未操作 ASC／網站，沒有把授權記為已發布。

**2026-09-19 12:3x 已處理並發布**（ASC 網頁；App Privacy 的資料類型變更立即生效，不需新版本）：現在是 Data Not Linked to You → Identifiers（Device ID）、User Content（Photos or Videos、Other User Content）、Health & Fitness（Health）、Contact Info（Name），全部 Used for App Functionality、不用於追蹤。以下是處理前的對照紀錄：

**對照結果（處理前）**：
1. **Photos or Videos 的用途勾成 Analytics，應改成 App Functionality**。App 沒有任何分析，這個勾選和審核備註「No analytics」互相矛盾。
2. xcprivacy 有 Device ID，公開標籤沒有 Identifiers。程式碼確認：`CloudKitSyncService` 把 `syncDeviceId`（identifierForVendor 衍生值）寫進 public DB family record 與 tombstone 的 `deviceName` 欄位（CloudKitSyncService.swift:279、:360，1.16 的行號；build 4 是 :774、:2854），開發者從 Console 讀得到，所以 xcprivacy 是對的、標籤少了。建議標籤補 **Identifiers → Device ID**（Not Linked、App Functionality）。
3. 舊版本檔曾列 Health（身高體重），xcprivacy 與公開標籤都沒有。程式碼確認：public DB 的家庭快照**包含**小孩生日與成長紀錄（`SnapshotSchema` 的 `birthDate`、`growthRecords`），不是只在私有庫。現行標籤只能靠「Other User Content」涵蓋；是否另列 **Health**（Not Linked、App Functionality）由 Austin 決定，建議列上，與「成長紀錄」的行銷主打一致、也避免被認定漏報。

**2026-09-28 定位與音訊查核**：Precise Location = Yes。公有 family snapshot 含 travelShareURL，CKShare.publicPermission = readWrite；開發者可取得 URL、加入共享並讀取原始精確座標，加密欄位不消除這條存取路徑。Audio Data = No：日記音訊只在本機與同 Apple ID private CloudKit，未進公有 snapshot／旅行 share，辨識強制 on-device。依 [Apple App Privacy 定義](https://developer.apple.com/app-store/app-privacy-details/)、[分享 URL 權限](https://developer.apple.com/documentation/cloudkit/ckshare/publicpermission) 與[私有庫範圍](https://developer.apple.com/documentation/cloudkit/ckdatabase/scope/private) 作限定技術判定；完整資料流與官方來源見 PRIVACY_POLICY_1.17_DRAFT.md。這不是法律合規認證。

## 字串對照（zh-Hant → en，來源檔）

| zh-Hant | en | 來源 |
|---|---|---|
| 建立新家庭／加入現有家庭 | Create a Family／Join a Family | Views/Launch/ProfilePickerView.swift |
| 請輸入小孩的名字／開始使用 | Enter your children's names／Get Started | ProfilePickerView |
| 家長管理 | Parent Zone | ProfilePickerView |
| 預設 PIN：0000 | Default PIN: 0000 | Views/Launch/PINEntryView.swift |
| 總覽／審核／任務／獎勵／設定 | Overview／Review／Tasks／Rewards／Settings | Views/Parent/ParentTabView.swift |
| 家長管理台 | Parent Dashboard | Views/Parent/DashboardView.swift |
| 旅行回憶 | Travel Memories | DashboardView、Travel/TravelMemoryView.swift |
| 新增旅行 | Add Trip | TravelMemoryView、Travel/TravelTripFormSheet.swift |
| 地圖／時間軸 | Map／Timeline | TravelMemoryView |
| 旅行名稱／誰一起去 | Trip Name／Who Went Along | TravelTripFormSheet |
| 選照片 | Add Photos | TravelTripFormSheet（PhotosPicker） |
| 找到 N 個地點 | Found N places | TravelTripFormSheet |
| N 張照片沒有位置資訊 | N photos have no location info | TravelTripFormSheet |
| 手動選地點 | Pick a Place Manually | TravelTripFormSheet、Travel/TravelPickPlaceSheet.swift |
| 搜尋地點／在地圖上選／用這個位置 | Search places／Pick on the Map／Use This Location | TravelPickPlaceSheet |
| 儲存／仍要儲存 | Save／Save Anyway | TravelTripFormSheet |
| 當時／第一次／加一個第一次 | Back Then／Firsts／Add a First | Travel/TravelPlaceCardView.swift |
| 一句話回憶／寫一句那天的回憶… | One-Line Memory／Write a line about that day… | TravelPlaceCardView |
| 旅行回憶全家共享 | Share Travel Memories | TravelShare/TravelShareIntroSheet.swift |
| 開始共享／先不要 | Start sharing／Not now | TravelShareIntroSheet |
| iCloud 同步／啟用 iCloud 同步 | iCloud Sync／Enable iCloud Sync | Views/Parent/SettingsView.swift |
| 旅行回憶家庭共享 | Share Travel Memories with Family | SettingsView |
| 使用行動網路下載照片 | Download Photos over Cellular | SettingsView |
| 共享狀態 | Sharing Status | SettingsView |
| 家長帳號共享／家庭代碼／加入其他家庭代碼 | Family Sharing／Family Code／Join with a Family Code | SettingsView |
| 日記／說今天的日記 | Diary／Talk about my day | Views/Child/ChildTabView.swift、DiaryListView.swift |
| 說完了就按一下／收進日記本 | Tap when you're done／Put it in my diary | DiaryRecordView.swift、DiaryComposeView |
| 成長紀錄／約定／記約定 | Growth Tracking／Promises／New Promise | DashboardView、AgreementSheetView.swift |
| 關於與隱私／刪除整個家庭／只清除這台裝置 | About & Privacy／Delete Entire Family／Clear Only This Device | SettingsView、DeleteWholeFamilySheet |
| 離開家庭並清除這台裝置（加入的家長） | Leave Family and Clear This Device | SettingsView |
| 重試／仍要刪除本機／取消刪除／繼續刪除／稍後再說 | Try Again／Delete Local Anyway／Cancel Deletion／Continue Deleting／Later | FamilyMembership.swift（WholeFamilyDeletionFailure）、SettingsView |
| 保留這台的資料／刪除這台的資料（取消刪除時雲端已刪） | Keep This Device's Data／Delete This Device's Data | SettingsView |
| 這個家庭已被刪除／稍後再說／清除這台裝置的資料 | This Family Was Deleted／Later／Clear This Device's Data | Views/Launch/FamilyDeletedView.swift、FamilyMembership.swift（FamilyDeletedNotice） |
| 關閉 iCloud 同步並保留這台的資料 | Turn Off iCloud Sync and Keep This Device's Data | FamilyMembership.swift（FamilyDeletedNotice，同一個 Apple ID 發出的刪除） |
| 正在從 iCloud 載入你的資料…／先不等了，直接開始 | Loading your data from iCloud…／Don't Wait, Start Now | Views/Launch/ICloudImportWaitingView.swift |
| 打開 iCloud 同步？ | Turn On iCloud Sync? | SettingsView |
| 立即同步並檢查狀態 | Sync Now & Check Status | SettingsView（1.17：只在雙向路線上順帶跑家庭同步） |
| 家庭成員／允許 | Family Members／Allow | SettingsView、FamilyMembersView（1.17） |
| 這台裝置的名稱／這台的暱稱 | This Device's Name／This Device's Nickname | TwoWaySyncSettingsViews（1.17：前者只在建立者、後者只在成員） |
| 「%@」想同步修改 | “%@” wants to sync changes | DashboardView（1.17 總覽橫幅）、FamilyMembersView（核准卡） |
| 開始雙向同步之前／我知道了，開始雙向同步／暫時不要，維持單向／先匯出備份 | Before Two-Way Sync Starts／I Understand — Start Two-Way Sync／Not Now — Stay One-Way／Export Backup First | MemberActivationView（1.17） |
| 這台已經開始雙向同步了。／好 | Two-way sync is now on for this device.／OK | MemberActivationView（1.17） |
| 畫面風格／外觀 | Look & Feel／Appearance | MyProfileView、SettingsView（1.17） |
| 審核／通過／退回 | Review／Approve／Return | ParentTabView、ApprovalQueueView |
| 請設定 0000 以外的 PIN | Choose a PIN other than 0000 | SettingsView（加入後強制設定 PIN） |

已知字串問題（不影響審核路徑，備忘）：地點卡「加一個第一次」alert 的確認鈕用了 key「加入」，en 顯示 **Join**、ja 顯示「参加」（該 key 是「加入家庭」alert 的譯文）；應拆成獨立 key（例如 en「Add」）。審核備註刻意不提這顆按鈕。

---

## ASC 貼上版（英文，App Review Information → Notes）

3,951 字元（換行以 CRLF 計 3,986）。`asc_push_117.py push --notes-file <本檔>` 讀的就是下面這個區塊（標題含「ASC 貼上版」的第一個程式碼區塊）。

```
DotDot Tasks is a family chore and star-reward app using on-device storage and CloudKit. No demo account, ads, analytics, tracking or third-party SDKs.

New in 1.17: two-way family sync between parents on different Apple IDs (ON for review, below), two more interface styles, and a "Who's playing?" layout fix for 3+ children. Builds on 1.14-1.16.

TWO-WAY FAMILY SYNC (1.17, new; ON for review)
Parents on different Apple IDs (or a child's iPad on its own Apple ID) can now all edit shared family data: each device that joined with the family code uploads its changes; the creator's device merges and publishes them. The creator first allows each joined device. Sync is not real-time: it runs when the app opens or returns to the foreground (at most once a minute), so each step takes seconds to minutes.
Kill switch: a config record in our CloudKit public database that only our developer account can modify (the app checks its creator and last modifier). It is ON and stays ON during review; we would turn it off only in an emergency (falls back to 1.16 one-way sync; nothing is deleted).
One device: after a sync or two, Settings > "Family Sharing" shows "Family Members" and "This Device's Name" (if not, close and reopen the app once).
Two devices, different Apple IDs, both signed in to iCloud (B freshly installed):
1. B: "Join a Family" > A's code (A: Settings > "Family Sharing" > "Family Code"); B then sets its own parent PIN (not 0000).
2. B: "Parent Zone" > PIN. The two-way sync screen opens by itself (if not, reopen the app): with nothing to review it says "Two-way sync is now on for this device." > "OK"; otherwise enter the PIN, review the list > "I Understand — Start Two-Way Sync".
3. A: Settings > "Family Sharing" > "Family Members" > "Allow" > PIN 0000. (The Overview also shows "“…” wants to sync changes".)
4. B: "Who's playing?" > a child > "Today" > tap a task's check circle.
5. A: Settings > "Sync Now & Check Status", then "Review" > "Approve".
6. B: reopen the app after a minute: the task is approved and the child's stars went up. Parent edits on B reach A the same way.
A short screen recording of steps 4-6 (joined iPad and creator iPhone) is attached.

LOOK & FEEL (1.17)
Child "Me" tab > "Look & Feel": "Doodle" (default), "Candy Stickers" or "Storybook"; parent Settings > "Appearance" adds "Classic". Each choice changes only that person's screen.

SETUP
1. First launch: "Create a Family" > enter a child's name > "Get Started". If signed in to iCloud, "Loading your data from iCloud…" may show first (tap "Don't Wait, Start Now" to skip).
2. Tap "Parent Zone" > PIN 0000 (default, shown on screen). 3 wrong PINs trigger a short cooldown, never a permanent lock.

UNCHANGED SINCE 1.16
Travel Memories (Overview > "Travel Memories" > "Add Trip"; no photo library or location permission), optional travel sharing between two Apple IDs, Voice Diary (on-device recognition). Notifications are requested on the first parent-area visit, never at launch.

ICLOUD
Private CloudKit sync uses the same Apple ID; diary audio is private with on-device recognition. Public family snapshots and pending member edits contain profiles, growth data and member IDs/nicknames (no PIN or photos). The public snapshot exposes a travel link: any signed-in iCloud user with it can join and read/write photos and precise coordinates. Public records and linked shares are developer-accessible. 7 types: linked, App Functionality, no tracking.
Policy: https://austinweng.github.io/diandian/privacy/

PERMISSIONS (none new)
Microphone and speech recognition (voice diary), notifications. No location, photo library or camera.

DATA DELETION (5.1.1(v))
Creator's device: Settings > About & Privacy > "Delete Entire Family" (PIN + family code). Joined parents: "Leave Family and Clear This Device", which also deletes that device's public sync record. Other devices show "This Family Was Deleted" and clear nothing without the parent PIN.
```

## 審核備註中文對照（不貼到 ASC）

逐段對照上面的英文，給 Austin 核對內容用；按鈕名稱用 App 的繁中字樣。

```
點點任務是家庭任務與星星獎勵的 App，使用本機儲存與 CloudKit。不需要示範帳號，沒有廣告、分析、追蹤或第三方 SDK。

1.17 的新內容：不同 Apple ID 的家長之間的雙向家庭同步（送審時已開啟，見下）、多兩種介面風格、「誰在使用？」在 3 個以上小孩時的排版修正。其他沿用 1.14–1.16。

雙向家庭同步（1.17 新功能；送審時已開啟）
不同 Apple ID 的家長（或孩子用自己 Apple ID 的 iPad）現在都能修改家庭共用資料：每一台用家庭代碼加入的裝置上傳自己的修改；建立家庭的那台合併後發布。建立家庭的那台要先允許每一台加入的裝置。同步不是即時的：App 打開或回到前景時才同步（最多一分鐘一次），所以每一步要幾秒到幾分鐘。
遠端開關（kill switch）：我們 CloudKit 公開資料庫裡的一筆設定記錄，只有我們的開發者帳號改得動（App 會檢查它的建立者與最後修改者）。審核期間是開的、也會一直開著；只有緊急時我們才會關掉（關掉之後回到 1.16 的單向同步，不刪任何東西）。
一台裝置：一兩輪同步之後，「設定 > 家長帳號共享」會出現「家庭成員」與「這台裝置的名稱」（沒有的話，關掉 App 再打開一次）。
兩台裝置、不同 Apple ID、都登入 iCloud（B 全新安裝）：
1. B：「加入現有家庭」> 輸入 A 的代碼（A：設定 >「家長帳號共享」>「家庭代碼」）；B 接著設定自己的家長 PIN（不能是 0000）。
2. B：「家長管理」> PIN。雙向同步的畫面會自己跳出來（沒有的話重新打開 App）：沒有要檢視的東西時顯示「這台已經開始雙向同步了。」>「好」；有的話輸入 PIN、看過清單 >「我知道了，開始雙向同步」。
3. A：設定 >「家長帳號共享」>「家庭成員」>「允許」> PIN 0000。（總覽也會出現「「…」想同步修改」。）
4. B：「誰在使用？」> 選一位小孩 >「今天」> 點一個任務的圓形勾勾。
5. A：設定 >「立即同步並檢查狀態」，再到「審核」>「通過」。
6. B：過一分鐘後重新打開 App：任務已通過、小孩的星星增加了。家長在 B 上的修改也用同樣的方式傳到 A。
附上第 4–6 步的簡短螢幕錄影（加入的 iPad 與建立家庭的 iPhone）。

介面風格（1.17）
小孩「我的」分頁 >「畫面風格」：「手繪塗鴉」（預設）、「糖果貼紙」或「清爽繪本」；家長「設定」>「外觀」多一個「經典簡約」。每個人的選擇只改變自己的畫面。

初始設定
1. 第一次打開：「建立新家庭」> 輸入一位小孩的名字 >「開始使用」。有登入 iCloud 時可能先顯示「正在從 iCloud 載入你的資料…」（按「先不等了，直接開始」可以略過）。
2. 按「家長管理」> PIN 0000（預設值，畫面上有寫）。PIN 錯 3 次會短暫冷卻，不會永久鎖住。

1.16 之後沒有變的
旅行回憶（總覽 >「旅行回憶」>「新增旅行」；不需要相簿或定位權限）、兩個 Apple ID 之間選擇性的旅行共享、語音日記（語音辨識在裝置上）。通知只在第一次進家長區時請求，不會在啟動時請求。

ICLOUD
私有 CloudKit 同步限同 Apple ID；日記音訊走私有庫，辨識在裝置上。公有家庭快照與待合併的成員修改包含個人資料、成長資料及成員 ID／暱稱（不含 PIN 或照片）。公有快照含旅行分享連結：持連結並登入 iCloud 者可加入，讀寫照片與精確座標。公有記錄與連結共享存在開發者可存取的路徑。七類均 Linked Yes、App Functionality、不追蹤。
政策：https://austinweng.github.io/diandian/privacy/

權限（沒有新增）
麥克風與語音辨識（語音日記）、通知。沒有定位、相簿或相機。

資料刪除（5.1.1(v)）
建立家庭的裝置：設定 >「關於與隱私」>「刪除整個家庭」（PIN＋家庭代碼）。加入的家長：「離開家庭並清除這台裝置」，這也會刪掉那台在公開資料庫的同步記錄。其他裝置會顯示「這個家庭已被刪除」，沒有家長 PIN 不會清除任何東西。
```
