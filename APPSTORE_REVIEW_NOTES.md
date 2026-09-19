# App Store Connect — App Review Notes（點點任務 v1.16.0）

> **版本脈絡**：App Store 從 **1.13.0** 直接跳到 **1.16.0**，一次帶上 1.14（iOS 27 相容：錄音取消還原鎖屏、拔耳機／音訊重置收尾、播放後釋放音訊、前景通知）、1.15「旅行回憶」、1.16「旅行回憶全家共享」。1.15 只上過 TestFlight。
> ASC 版本記錄沿用既有的 1.14.0（id `7d4c8458-3127-4f0a-8449-baa89de79dcc`，Prepare for Submission），送審前把 versionString 改成 1.16.0（見 SUBMISSION.md 1.16 節）。
>
> **貼到 ASC 的是英文純文字版**（本檔最後一節「ASC 貼上版」）：3,943 字元（換行以 CRLF 計為 3,978），低於 ASC 4,000 字元上限（python 驗證；2026-09-19 合併行銷 QA 修正後重算：開頭改寫成「data stays on the device and in CloudKit (see ICLOUD)」（家庭快照在 App 的公開資料庫，不只使用者自己的 iCloud）、地圖上點的是照片圖釘；第四輪審查：補上 iCloud 載入頁、B 機要全新安裝、其他裝置的「這個家庭已被刪除」頁要家長 PIN；為了字數把 1.14／1.15 那句與旅行說明縮短，意思不變）。**以本檔為準**：session scratchpad 的 `mkt/review_notes_1.16.txt` 仍是改版前的舊文字（寫的是已經不存在的 "Delete All Family Data"），送審前不要貼那份。
> 「Demo Account」維持不需要（`demoAccountRequired = false`）；聯絡人欄位（Austin Weng、電話、Email）已在 ASC、不動。
> 本檔所有按鈕文字都在 2026-09-19 對照程式碼與 `Localizable.xcstrings` 的 en 譯文確認過（對照表見「字串對照」一節）。

> **送審前待辦（2026-09-19 驗證後補）**
> 1. ~~ASC 網頁 App Privacy 頁把 Photos or Videos 的用途從 Analytics 改成 App Functionality，並補 Identifiers → Device ID~~ → **2026-09-19 12:3x 已發布**（Austin 授權，經 ASC 網頁）：5 種資料全部 Not Linked、App Functionality、非追蹤——Device ID、Photos or Videos、Health（Austin 決定加上）、Name、Other User Content。見最後一節。
> 2. **Austin 決定**：「For Kids」類字眼保留給 Kids 類別（Guideline 2.3.8），App 在 Education＋Lifestyle，所以 1.16 文案已拿掉 en「Made for kids aged 4 to 12」、ja「4〜12歳のお子さま向け」與 FOR KIDS／こども向け 小標。
> 3. **下一個 build**：成長紀錄頁「身高贏過約 N% 的同齡孩子」（`GrowthTrackingView.swift` percentileBlock）是同齡比較的輸贏說法；1.16 截圖 04 改拍曲線卡避開它，App 字串建議下一版改成中性的 WHO 百分位描述。另外地點卡隱私句「…你的 iCloud，不會上傳給我們」建議改成「…你們家的 iCloud，我們不會存取」。

---

## ASC 目前的 Notes（2026-09-19 唯讀 GET，改寫前）

- 端點：`/v1/appStoreVersions/7d4c8458-…/appStoreReviewDetail`；原文備份在 scratchpad `mkt/asc_review_detail_before.json`。
- **中文**、2,323 字元，停在 1.11：依序是【1.11 語音日記】【1.10 多語言】App 定位、【初始設定】【進入家長管理區】【1.9 約定機制】【其他主要功能測試流程】【通知權限請求時機】【CloudKit 同步】【權限／系統 API 用途】【資料刪除】。
- 其他欄位：contactFirstName Austin、contactLastName Weng、contactPhone／contactEmail 已填、demoAccountName／Password 空、demoAccountRequired false。
- 舊文的錯誤（新版已修）：
  - 語音日記寫「小孩端第 4 個分頁」→ 實際是第 3 個（今天／獎勵／**日記**／我的，`ChildTabView` tag 2）。
  - 語音辨識寫「優先使用裝置端」→ 實際是**只用裝置端**（`requiresOnDeviceRecognition = true`；不支援就只錄音、不辨識）。
  - 約定寫「總覽 tab 的小孩卡片點記約定」→ 實際入口是總覽頁下方獨立的「約定」卡（en **Promises**），點小孩列開 sheet，第一個分頁「記約定」（en **New Promise**）。
  - 沒提 PIN 輸錯的行為；1.12.2／1.13 起是**暫時冷卻**（見下）。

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
7. 隱私文案（新增旅行 sheet 與地點卡底部）：「照片與地點只會存在這台裝置和你的 iCloud，不會上傳給我們。」

提醒審核員：模擬器或沒有 GPS 資訊的照片一定走第 4 步的手動選地點。

## 1.16 旅行回憶全家共享（Share Travel Memories with Family）

- **選擇性功能**。完整測試需要**兩台登入不同 Apple ID 的裝置**；單一裝置下旅行回憶功能完整可用，共享只是多一條雲端路徑。
- **同意閘門**：首次說明卡按「開始共享」之前，引擎不做任何雲端動作（`TravelShareSettings.hasConfirmedIntro`，含手動「重新同步」）。說明卡文案：旅行回憶存在建立共享那位家長的 iCloud、只與輸入相同家庭代碼的家長共享、「我們不會存取你的照片」，本機已有照片時另列「首次啟用會上傳 N 張照片（約 X MB）」。
- **開關位置**：設定 →「iCloud 同步」區（**iCloud Sync**）→「旅行回憶家庭共享」（**Share Travel Memories with Family**）、「使用行動網路下載照片」（**Download Photos over Cellular**，預設關）、「共享狀態」（**Sharing Status** → 詳情頁「旅行回憶共享」／**Travel Sharing**：角色、參與者、「重新同步」**Sync Now**、建立者可移除參與者）。
- **沒登入 iCloud／模擬器／截圖模式**：`TravelShareEnvironment.canUseCloudKit` 為 false，共享維持停用、不碰雲端，旅行回憶照常本機使用。
- **兩台測試步驟**：A 機建立家庭時就產生 10 碼家庭代碼（設定 →「家長帳號共享」**Family Sharing** →「家庭代碼」**Family Code**）→ B 機（另一個 Apple ID，**全新安裝**）在首次開啟的「加入現有家庭」輸入代碼（已經有家庭的裝置要先離開目前的家庭，才能加入別的家庭；設定頁只會顯示「要先離開目前的家庭」）、設定自己的 PIN → 先在 **A 機**（建立家庭的 Apple ID）進旅行回憶按「開始共享」，A 成為共享的建立者（「我是建立者」／**I created the share**），照片存在 A 的 iCloud；再在 B 機按「開始共享」，B 透過家庭快照裡的分享連結自動 `accept`，不需要點連結（「已加入」／**Joined**）。1.16 起只有建立家庭的 Apple ID 能建立共享區域（公開庫權限怎麼設都一樣）；B 若先按，會顯示「等待建立家庭的家長在「旅行回憶」按「開始共享」」（**Waiting for the parent who created the family to tap Start sharing in Travel Memories**），到 A 按「開始共享」即可。
- **資料路徑**：第二個 iCloud 容器 `iCloud.com.austinweng.KidHabitTracker.travel`，建立者私有庫的 zone `TravelShare-<家庭代碼>` 以 zone-wide `CKShare`（`publicPermission = .readWrite`）共享；另一位家長從 shared database 讀寫。**資料存在建立共享那位家長的 iCloud**（佔他的空間，空間不足有專用提示）。旅行名稱、筆記、一句話回憶、第一次、地名、行政區、經緯度、拍攝時間走 CloudKit `encryptedValues`。公開庫的家庭快照只多存分享連結與選舉欄位（`travelShareURL` 等 4 個 optional 欄位），不含旅行內容。
- **開發者不經手、不存取**：沒有自有伺服器，旅行資料只在家庭成員自己的 iCloud 之間傳遞；對外文案一律用「我們不會存取」。
- **網路**：照片上傳與下載批次預設只走 Wi-Fi（`allowsCellular` 預設 false；關閉時等 Wi-Fi，狀態列顯示「等待 Wi-Fi 再繼續傳照片」）。文字記錄不受限。
- **App Privacy**：旅行資料不經開發者，不構成 Apple 定義的「收集」，1.16 **不新增**任何資料類型（現況與待修問題見最後一節）。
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
- 旅行容器 `iCloud.com.austinweng.KidHabitTracker.travel`（1.16 新增）：只放旅行回憶的共享 zone（見上）。旅行資料在本機是獨立的 Travel store（`cloudKitDatabase: .none`），**不走**私有庫鏡射。
- 兩個容器都已寫進 entitlement（`com.apple.developer.icloud-container-identifiers`），1.16.0 (1) 的 archive 以 Production 環境簽章。

## 權限／系統 API 用途（1.16 無新增權限）

Info.plist 只有兩個 usage description：
- **麥克風**（`NSMicrophoneUsageDescription`）與**語音辨識**（`NSSpeechRecognitionUsageDescription`）：語音日記，辨識只在裝置端。
- **通知**：每日任務提醒（本機排程，當天全部完成自動撤掉）與前景通知。
- **相簿**：頭像、日記照片、旅行照片都用系統 `PhotosPicker`，App 本身不需要相簿權限，**沒有** `NSPhotoLibraryUsageDescription`，程式碼沒有 `PHPhotoLibrary`／`PHAsset`。
- **定位**：**沒有**任何 `NSLocation*` key，程式碼沒有 `CLLocationManager`、地圖不顯示使用者位置。旅行回憶的位置只來自照片 EXIF 或手動選取；地名用 `CLGeocoder`／`MKLocalSearch`（不需授權）。
- **相機**：不使用。
- `UIBackgroundModes: remote-notification`：CloudKit 鏡射的靜音推播（既有）。
- 無第三方 SDK、無廣告、無分析、無追蹤（`NSPrivacyTracking = false`）。

## 資料刪除（Guideline 5.1.1(v)）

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
| Privacy Policy URL | https://www.privacypolicies.com/live/1362d73e-1319-4a7c-88e8-ca1e6eb9fdb0 |
| Support URL | mailto:mchiao.weng@gmail.com |
| Marketing URL | 可留空 |

## App Privacy — 現況與對照（2026-09-19 查公開頁）

**ASC 現在公開的標籤**（apps.apple.com/us/app/id6762136582，1.13.0）：**Data Not Linked to You**（不是「Data Not Collected」）
- Analytics：User Content → **Photos or Videos**
- App Functionality：Contact Info → **Name**；User Content → **Other User Content**

**PrivacyInfo.xcprivacy 宣告**（全部 Linked = No、Tracking = No、Purpose = App Functionality）：Name、Other User Content、Photos or Videos、**Device ID**。

**2026-09-19 12:3x 已處理並發布**（ASC 網頁；App Privacy 的資料類型變更立即生效，不需新版本）：現在是 Data Not Linked to You → Identifiers（Device ID）、User Content（Photos or Videos、Other User Content）、Health & Fitness（Health）、Contact Info（Name），全部 Used for App Functionality、不用於追蹤。以下是處理前的對照紀錄：

**對照結果（處理前）**：
1. **Photos or Videos 的用途勾成 Analytics，應改成 App Functionality**。App 沒有任何分析，這個勾選和審核備註「No analytics」互相矛盾。
2. xcprivacy 有 Device ID，公開標籤沒有 Identifiers。程式碼確認：`CloudKitSyncService` 把 `syncDeviceId`（identifierForVendor 衍生值）寫進 public DB family record 與 tombstone 的 `deviceName` 欄位（CloudKitSyncService.swift:279、:360），開發者從 Console 讀得到，所以 xcprivacy 是對的、標籤少了。建議標籤補 **Identifiers → Device ID**（Not Linked、App Functionality）。
3. 舊版本檔曾列 Health（身高體重），xcprivacy 與公開標籤都沒有。程式碼確認：public DB 的家庭快照**包含**小孩生日與成長紀錄（`SnapshotSchema` 的 `birthDate`、`growthRecords`），不是只在私有庫。現行標籤只能靠「Other User Content」涵蓋；是否另列 **Health**（Not Linked、App Functionality）由 Austin 決定，建議列上，與「成長紀錄」的行銷主打一致、也避免被認定漏報。

**1.16 對 App Privacy 的影響：無新增類型**。旅行照片、地點、座標、一句話回憶只存在本機與家庭成員自己的 iCloud（建立者私有庫的共享 zone），開發者無法存取，不構成 Apple 定義的「收集」；公開庫快照只多一個分享連結。SUBMISSION.md 與 TRAVEL_SHARE_1.16_SPEC 說的「維持不收集資料」，實際意思是「沒有新增收集」，公開標籤本來就不是「Data Not Collected」。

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

已知字串問題（不影響審核路徑，備忘）：地點卡「加一個第一次」alert 的確認鈕用了 key「加入」，en 顯示 **Join**、ja 顯示「参加」（該 key 是「加入家庭」alert 的譯文）；應拆成獨立 key（例如 en「Add」）。審核備註刻意不提這顆按鈕。

---

## ASC 貼上版（英文，App Review Information → Notes）

```
DotDot Tasks is a family chore and star-reward app with no account system and no server of ours: data stays on the device and in CloudKit (see ICLOUD). No demo account is needed. No ads, analytics, tracking or third-party SDKs.

Includes 1.14 and 1.15 (not released separately).

SETUP
1. First launch: "Create a Family" > enter a child's name > "Get Started". If signed in to iCloud, "Loading your data from iCloud…" may show first (up to 45 s, or tap "Don't Wait, Start Now").
2. Tap "Parent Zone" > PIN 0000 (default, shown on the PIN screen). After 3 wrong PINs there is a short cooldown (from 30 s), never a permanent lock.

TRAVEL MEMORIES (1.15) - one device, one Apple ID
1. Parent Zone > "Overview" tab > scroll to the "Travel Memories" card > tap it.
2. First visit only: a "Share Travel Memories" card appears. Tap "Not now" (stay on this device) or "Start sharing" (see below).
3. "Add Trip" > enter a Trip Name > "Add Photos". System PhotosPicker: no photo library or location permission. Places come only from the GPS metadata (EXIF) of the photos the user picks; names come from Apple's geocoder.
4. Simulator photos and photos without GPS data show "N photos have no location info" > "Pick a Place Manually" > search, or "Pick on the Map" > tap > "Use This Location". A trip needs one place before "Save".
5. Tap a photo pin on the Map (or Timeline > trip > place) to open the place card: write a "One-Line Memory" and "Add a First" under "Firsts". "Back Then" shows the child's age if a birthday is set.

SHARING TRAVEL MEMORIES (1.16) - optional
- Needs two devices with different Apple IDs; one device works fully without it. Nothing is uploaded before "Start sharing". Switch: Settings > iCloud Sync > "Share Travel Memories with Family". Without iCloud sign-in, sharing stays off.
- Test: Device A's Family Code is under Settings > "Family Sharing". Device B (other Apple ID, fresh install): "Join a Family" with that code, set its own PIN. Travel Memories > "Start sharing" on A (the family's creator hosts the share), then on B, which joins automatically, no link to tap. Status: Settings > iCloud Sync > "Sharing Status".
- Storage: a CKShare-shared zone in a second container, iCloud.com.austinweng.KidHabitTracker.travel, in the iCloud of the parent who started the share. Text and coordinates use CloudKit encrypted values. Photos move over Wi-Fi only unless "Download Photos over Cellular" is on. We never access it (it stays in the family's own iCloud), so no new data types.

VOICE DIARY (1.11)
Child "Diary" tab > "Talk about my day" > speak > "Tap when you're done" > "Put it in my diary". Microphone and speech recognition are requested on first use only; recognition is on-device only (if unavailable, audio is still saved). Diaries are never shared with the other parent. Simulator: enable I/O > Audio Input.

OTHER FLOWS
- Child: "Today" tab > submit a task; "Rewards" tab > request a reward.
- Parent: "Review" tab approves; Overview has "Growth Tracking" (WHO percentiles) and "Promises" (star deduction with a make-up task).
- Notifications are requested on the first parent-area visit or when "Daily Task Reminder" is turned on, never at launch.

ICLOUD
Other data syncs via the user's private CloudKit database. The Family Code keeps a snapshot (no PIN, no photos) in the app's public database so a second parent can join; 1.16 only adds the share link.

PERMISSIONS (none new)
Microphone and speech recognition (voice diary), notifications. No location, photo library or camera.

DATA DELETION (5.1.1(v))
Creator's device: Settings > About & Privacy > "Delete Entire Family" (PIN + family code) deletes the public family record, private CloudKit copy, shared travel zone and local data; cloud failures offer "Try Again" or "Cancel Deletion". Joined parents: "Leave Family and Clear This Device" (this device only). Other devices show "This Family Was Deleted" and clear nothing without the parent PIN.
```
