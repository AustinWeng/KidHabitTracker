# App Store Connect — App Review Notes (點點任務 v1.5)

> 把下面「Review Notes」區塊的內容整段貼到 App Store Connect →
> 此版本 → **App Review Information → Notes** 欄位。
> 「Demo Account」欄位不需要填（本 App 沒有帳號登入系統）。

---

## Review Notes（貼到 App Store Connect）

這是一個家庭內部使用的兒童任務 / 星星獎勵 App，沒有伺服器端帳號系統，
所有資料存在使用者自己的 iCloud 與本機 SwiftData。沒有需要 demo 帳號。

### 初始設定（Onboarding）

第一次打開 App 會進入身份設定流程：
1. 點「新增家庭」→ 輸入家長名稱（任意字串皆可）
2. 設定 4 位數家長 PIN 碼（請輸入 **0000** 以方便審核）
3. 新增小孩名稱（任意字串，例如 Alice）

完成後即可進入主畫面。

### 進入家長管理區

主畫面右上 / 小孩 tab bar 切換到家長身份時，會要求輸入 4 位家長 PIN。
請使用 Onboarding 時設定的 PIN（建議審核時設為 **0000**）。

### 主要功能測試流程

1. **小孩視角**：
   - 打開「今天」tab → 點任務卡片 → 送出審核
   - 點「獎勵」tab → 選獎勵 → 送出兌換申請
2. **家長視角**（需 PIN）：
   - 「審核」tab → 通過 / 拒絕任務與兌換
   - 小孩視角下重整即可看到星星變動
3. **設定頁**：
   - 新增 / 編輯小孩、自訂成長等級、自訂獎勵
   - 「刪除所有家庭資料」按鈕會同時清除本機與雲端共享資料（5.1.1(v)）

### CloudKit 同步（可選）

- 「設定 → iCloud 同步 → 啟用 iCloud 同步」會將資料透過 **private** CloudKit
  database 在同一 Apple ID 的不同裝置之間同步。
- 「設定 → 家長帳號共享」下的 6 位家庭代碼會把 family snapshot 上傳到
  **public** CloudKit database，讓另一位家長用同一代碼在他自己的裝置上匯入。
  代碼由裝置產生、可隨時重新生成。

### 權限 / 系統 API 用途

- **相簿**（`NSPhotoLibraryUsageDescription`）：讓家長為小孩選擇頭像照片。
- **通知**：家長可在設定頁開啟「每日任務提醒」，僅做本機排程。
- **iCloud / CloudKit**：裝置間同步與家長共享；資料僅存在使用者自己的 iCloud
  與 App 的 Public CloudKit container。
- 無第三方 SDK、無廣告、無分析、無追蹤。

### 資料刪除（App Store Review Guideline 5.1.1(v)）

「設定 → 關於與隱私 → 刪除所有家庭資料」需再次輸入家長 PIN 驗證後，會：
- 清空本機 SwiftData 所有 Family / UserProfile / 任務 / 星星 / 獎勵紀錄
- 清除本機家庭代碼與 UserDefaults 中相關欄位
- 刪除 CloudKit public DB 的 `family-<code>` 資料 record
- 另寫入 `family-<code>-tombstone` 作為跨裝置刪除傳遞標記
- 取消所有本機通知排程
- 讓 App 回到初始 onboarding 狀態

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
| Uses Encryption | Yes → Qualifies for 15 CFR 740.17(b)(3)(i) exemption |
| Privacy Policy URL | https://www.privacypolicies.com/live/1362d73e-1319-4a7c-88e8-ca1e6eb9fdb0 |
| Support URL | mailto:mchiao.weng@gmail.com |
| Marketing URL | 可留空 |

## App Privacy — 資料收集類型（對應 PrivacyInfo.xcprivacy）

App Store Connect 的 **App Privacy** 問卷請填：

- **Name**（家庭成員姓名）
  - Linked to User: **No**（我們不收集任何使用者身份識別）
  - Used for Tracking: **No**
  - Purpose: **App Functionality**
- **Other User Content**（任務、星星、獎勵內容）
  - Linked to User: **No**
  - Used for Tracking: **No**
  - Purpose: **App Functionality**
- **Photos or Videos**（小孩頭像照片）
  - Linked to User: **No**
  - Used for Tracking: **No**
  - Purpose: **App Functionality**
