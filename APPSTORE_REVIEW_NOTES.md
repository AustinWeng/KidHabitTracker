# App Store Connect — App Review Notes (點點任務 v1.9)

> 1.9.0 已於 2026-07-29 送審；ASC 實際貼入的 Notes 為下述內容的重排版，
> 並在「主要功能測試流程」前新增了下面這段 1.9 專屬說明。

## 1.9 版新增：約定機制（溫和的行為管教）

- 家長在「總覽」tab 的小孩卡片點「記約定」：選理由、扣星星數，可同時指派一個「補救任務」讓孩子把星星賺回來。
- 星星最多扣到 0；可設每日扣星上限（預設 5）；孩子的等級與累積成就不受扣星影響（設計上避免懲罰感過重）。
- 小孩視角打開 App 會看到當日約定的全螢幕溫和提示（星寶吉祥物＋鼓勵文案）與今天頁的「今日約定」卡；完成補救任務並經家長審核通過後，扣掉的星星會加回來、記錄蓋上「已賺回」章。
- 建議測試流程：家長 PIN → 總覽 → 小孩卡片「記約定」→ 選理由與星數（保留「補救任務」開關開啟）→ 確認 → 切回小孩視角看全螢幕提示 → 完成補救任務送審 → 家長審核通過 → 星星加回。

---

> 把下面「Review Notes」區塊的內容整段貼到 App Store Connect →
> 此版本 → **App Review Information → Notes** 欄位。
> 「Demo Account」欄位不需要填（本 App 沒有帳號登入系統）。

---

## Review Notes（貼到 App Store Connect）

這是一個家庭內部使用的兒童任務 / 星星獎勵 App，沒有伺服器端帳號系統，
所有資料存在使用者自己的 iCloud 與本機 SwiftData。沒有需要 demo 帳號。

### 初始設定（Onboarding）

第一次打開 App 會進入身份設定流程：
1. 點「建立新家庭」→ 輸入家長名稱（任意字串皆可）
2. 新增小孩名稱（任意字串，例如 Alice）
3. 預設家長 PIN 為 **0000**（可在設定頁變更；審核時直接使用 0000 即可）

完成後即可進入主畫面。
（若改走「加入現有家庭」流程，加入成功後 App 會強制要求設定
這台裝置自己的家長 PIN——這是 1.8 的隱私強化，家長 PIN 不再跟著
家庭資料在裝置間傳遞。）

### 進入家長管理區

主畫面切換到家長身份時，會要求輸入 4 位家長 PIN。
請使用預設 **0000**（或你在強制設定步驟中輸入的 PIN）。

### 主要功能測試流程

1. **小孩視角**：
   - 打開「今天」tab → 點任務卡片 → 送出審核
   - 點「獎勵」tab → 選獎勵 → 送出兌換申請（星星不足時會顯示
     「再存 N 顆」的提示，不會執行兌換）
   - 「我的」tab 可自由更換內建塗鴉頭像；改生日或改用相簿照片當頭像
     需輸入家長 PIN（兒童資料保護）
2. **家長視角**（需 PIN）：
   - 「審核」tab → 通過 / 拒絕任務與兌換
   - 「總覽」tab → 各小孩今日進度
   - 小孩視角下重整即可看到星星變動
3. **設定頁**：
   - 新增 / 編輯小孩、自訂成長等級、自訂獎勵
   - 「已封存的任務與獎勵」可將刪除過的項目重新上架
   - 「刪除所有家庭資料」按鈕會同時清除本機與雲端共享資料（5.1.1(v)）

### 1.8 版新增功能摘要

- **同步合併引擎**：跨裝置同步從「整份覆蓋」改為逐筆合併
  （updatedAt 仲裁＋刪除標記），兩位家長同時操作不再互相蓋資料。
- **成長追蹤**：家長端可記錄小孩身高體重，對照 WHO 生長標準
  顯示百分位曲線（資料同樣只存在使用者自己的裝置與 iCloud）。
- **隱私強化**：家長 PIN 不出裝置（不進雲端快照、不進匯出檔）；
  家庭代碼加長為 10 碼；小孩端修改生日／相簿頭像需家長 PIN。
- **任務管理**：長按拖曳排序、就地編輯內容與難度、指定一週哪幾天。
- **慶祝動畫**：小孩提交任務有星星噴泉；家長全部審核通過後小孩端
  放煙火（每天自動一次，點 100% 進度卡可重播）。純視覺回饋，
  可透過系統「減少動態效果」自動降級為淡入。
- **家長介面雙風格**：設定 → 外觀可切換「手繪塗鴉」／「經典簡約」，
  只影響家長管理區外觀，功能相同。

### 通知權限請求時機

通知權限**不會**在 App 冷啟動時彈出——只在家長第一次進入
家長管理區時請求一次，或在設定頁開啟「每日任務提醒」時請求。

### CloudKit 同步（可選）

- 「設定 → iCloud 同步 → 啟用 iCloud 同步」會將資料透過 **private** CloudKit
  database 在同一 Apple ID 的不同裝置之間同步。
- 「設定 → 家長帳號共享」下的家庭代碼會把 family snapshot 上傳到
  **public** CloudKit database，讓另一位家長用同一代碼在他自己的裝置上加入。
  1.8 起新家庭代碼為 10 碼（舊版 6 碼代碼仍可加入）；代碼由裝置產生。
  快照內容**不含**家長 PIN 與頭像照片。

### 權限 / 系統 API 用途

- **相簿**：使用系統 `PhotosPicker`（獨立程序的系統選擇器），
  App 本身**無需**相簿權限，Info.plist 亦無 `NSPhotoLibraryUsageDescription`。
- **通知**：家長可開啟「每日任務提醒」，僅做本機排程；當天任務全部
  完成時會自動撤掉當日提醒。
- **iCloud / CloudKit**：裝置間同步與家長共享；資料僅存在使用者自己的 iCloud
  與 App 的 Public CloudKit container。
- 無第三方 SDK、無廣告、無分析、無追蹤。

### 資料刪除（App Store Review Guideline 5.1.1(v)）

「設定 → 關於與隱私 → 刪除所有家庭資料」需再次輸入家長 PIN 驗證後，會：
- 刪除 CloudKit public DB 的 `family-<code>` 資料 record
- 另寫入 `family-<code>-tombstone` 作為跨裝置刪除傳遞標記
- 無條件清除 private CloudKit database 的 SwiftData 鏡像 zone
  （照片、PIN 雜湊等個人資料不殘留雲端）
- 清空本機 SwiftData 所有 Family / UserProfile / 任務 / 星星 / 獎勵紀錄
- 清除本機家庭代碼與 UserDefaults 中相關欄位
- 取消所有本機通知排程
- 讓 App 回到初始 onboarding 狀態

雲端刪除失敗時會明確告知使用者，並提供「重試」或「仍要刪除本機」
的選擇，不會靜默略過。

若同一家庭代碼已在其他裝置使用，該裝置下次啟動（或回到前景）時
會自動檢測 tombstone → 本機一併清除 → 顯示「家庭已被刪除」通知。

---

## 其他上架欄位快速參考

| 欄位 | 值 |
|---|---|
| Default Language | Traditional Chinese |
| Primary Category | Lifestyle（不進 Kids Category，避免外部連結 Parental Gate 額外規範） |
| Secondary Category | 留空 |
| Age Rating | 4+ |
| Content Rights | Does not contain third-party content |
| Uses Encryption | Yes → Qualifies for 15 CFR 740.17(b)(3)(i) exemption（`ITSAppUsesNonExemptEncryption = false` 已寫入 Info.plist，上傳時不會再被問） |
| Privacy Policy URL | https://www.privacypolicies.com/live/1362d73e-1319-4a7c-88e8-ca1e6eb9fdb0 |
| Support URL | mailto:mchiao.weng@gmail.com |
| Marketing URL | 可留空 |

## App Privacy — 資料收集類型（對應 PrivacyInfo.xcprivacy）

App Store Connect 的 **App Privacy** 問卷請填：

- **Name**（家庭成員姓名）
  - Linked to User: **No**（我們不收集任何使用者身份識別）
  - Used for Tracking: **No**
  - Purpose: **App Functionality**
- **Other User Content**（任務、星星、獎勵、身高體重紀錄）
  - Linked to User: **No**
  - Used for Tracking: **No**
  - Purpose: **App Functionality**
- **Photos or Videos**（小孩頭像照片，僅存本機與使用者自己的 iCloud）
  - Linked to User: **No**
  - Used for Tracking: **No**
  - Purpose: **App Functionality**
- **Health**（身高體重成長紀錄——若問卷歸類為 Health & Fitness）
  - Linked to User: **No**
  - Used for Tracking: **No**
  - Purpose: **App Functionality**
