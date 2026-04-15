# 點點任務 — App Store 上架進度 & 明天 TODO

> 上次更新:2026-04-16 01:10
> 目前版本:**1.2 (Build 3)** 已上 TestFlight
> 下次打開時請說:「**繼續上架點點任務**」

---

## ✅ 已完成(本 session)

### 環境與憑證
- [x] Apple Developer Portal 已啟用 capability(Sign in with Apple、iCloud CloudKit、Associated Domains、Push Notifications)
- [x] Apple Distribution 憑證 `8682C7D67FD795157E78C4FAE7CFEB8B9E1B98FC` 可用
- [x] Provisioning Profile 已下載並內嵌到 IPA
- [x] App Store Connect App 記錄已建立(Bundle ID `com.austinweng.KidHabitTracker`)
- [x] App Store Connect API Key 已設定在 `~/.appstoreconnect/private_keys/AuthKey_CW4SRXXJ36.p8`
  - Key ID:`CW4SRXXJ36`
  - Issuer ID:`69a6de82-ed2e-47e3-e053-5b8c7c11a4d1`
  - Team ID:`4LBU4C8HPU`

### 程式碼修正(給 CloudKit 用的)
- [x] 所有 `@Model` 非 Optional 屬性加 default value
- [x] 所有 toMany 關係改為 Optional array `[T]? = nil`
- [x] `RecurrenceRule.custom([Int])` 改用 String raw + `@Transient` computed property
- [x] `Info.plist` 加 `UIBackgroundModes: [remote-notification]`
- [x] ModelContainer 初始化改成 `do/try/catch`,錯誤寫進 UserDefaults 讓診斷 UI 可讀
- [x] 家長設定頁加「立即同步並檢查狀態」按鈕(3 段式診斷:account → zone → schema)

### TestFlight
- [x] Build 1.2 (1) 上傳 — 原始版本
- [x] Build 1.2 (2) 上傳 — 加入 iCloud 同步 UI
- [x] Build 1.2 (3) 上傳 — **修正所有 CloudKit schema 問題(要用這版)**

### CloudKit
- [x] Development schema 已建立 10 個 CD_* entity(debug build 實測觸發)
- [x] **Schema 已 Deploy 到 Production**
- [x] iPhone Debug build 實測:診斷顯示「iCloud 已連線,同步區域已建立」✓

---

## ⏳ 明天要做的事(依順序)

### Step 1:確認 Build 3 可同步(約 10 分鐘)

在 App Store Connect → 點點任務 → TestFlight → 確認 **Build 1.2 (3) 狀態是 Ready to Test**

然後:

```bash
# 在 Mac 上,iPhone 插著
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun devicectl list devices
# 記下 iPhone 的 UUID
```

驗證流程:
1. **iPhone**:打開 TestFlight App → 點點任務 → 更新到 Build 3 → 打開
2. 完成 onboarding + 按完成一個任務
3. 進家長管理(PIN 0000)→ 設定 → iCloud 同步 → 按「立即同步並檢查狀態」
4. **確認顯示「iCloud 已連線,同步區域已建立 ✓」和「本機儲存:CloudKit 已啟用 (.automatic)」**

5. **iPad**:從 TestFlight 裝 Build 3(用同一個 Apple ID 登入)
6. 等 1–2 分鐘資料自動飄進來(會看到 iPhone 上建立的 Family、小孩、任務)

### Step 2:準備 App Store 上架資料(約 60–90 分鐘,大部分是準備截圖)

#### 2.1 螢幕截圖(必要,要 3 種尺寸)

目前 `AppStoreScreenshots/` 裡有 7 張舊版本的,**需要重拍**因為介面大改過。

**需要的尺寸**:
| 裝置 | 螢幕 | 至少幾張 |
|---|---|---|
| iPhone 17 Pro Max 模擬器 | 6.9" | 3–10 |
| iPhone 11 Pro Max 模擬器(如果沒有 6.5" 裝置可跳過,但 6.9" 幾乎必要) | 6.5" | 3–10 |
| iPad Pro 13" M4 模擬器 | 13" | 3–10 |

**建議畫面**:
1. 身份選擇畫面(點點任務標題 + 兩個小孩頭像)
2. 小孩今天頁(任務卡片 + 進度環 + 右上星星按鈕)
3. 小孩獎勵頁(本週獲得的星星 + 本週已兌換 + 獎勵網格)
4. 小孩我的頁(大頭貼 + 等級進度 + 6 格星星統計)
5. 家長總覽(雙 banner + 本週概況 + 月曆紀錄 + 兌換紀錄)
6. 家長審核頁(待審核 + 本週已審核膠囊)
7. 家長設定頁(成長等級自訂區塊)

**用 `-screenshotMode` 啟動參數切到 demo 資料狀態**:
```bash
# 模擬器裡用這個 Scheme argument 啟動
-screenshotMode -screenshotRole=parent -screenshotTab=0
```

#### 2.2 App 描述文案(已備好,直接用)

**Subtitle(30 字內)**
```
讓孩子養成好習慣的星星獎勵 App
```

**Promotional Text(170 字內)**
```
用星星獎勵取代碎念。家長指派每日任務,孩子完成後提交審核,通過就能獲得星星兌換獎勵。支援 iCloud 多家長共享、每週/每月紀錄回顧、自訂成長等級。
```

**Description(4000 字內)**
```
點點任務是一款專為家庭設計的兒童習慣養成 App。

📝 家長指派任務、孩子自主完成
⭐ 依難度給星、連續完成額外加成
🎁 家長自訂獎勵清單,兌換需家長確認
🌱 五階成長樹 (小種子 → 大森林),名稱與星數都可自訂
📊 本週總覽、月曆紀錄、兌換紀錄完整可查
☁️ iCloud 同步雙家長共管(可選)
🔒 家長管理需 PIN 碼

適合 4–12 歲兒童使用。介面全繁體中文,觸控目標夠大,適合小朋友自主操作。
```

**Keywords(100 字內,逗號分隔,不要空格)**
```
任務,習慣,獎勵,兒童,星星,集點,家長,家庭,育兒,小孩
```

**What's New in 1.2**
```
全新 1.2 版本:
• 全家 iCloud 同步,多裝置無縫銜接
• 家長可自訂成長等級名稱與升級星數
• 月曆紀錄頁,任選年月檢視全家活動
• 小孩可從相簿選照片當頭像,支援手動縮放裁切
• 今天頁星星可一鍵跳至獎勵頁
• 獎勵頁新增本週獲得/兌換清單
• 我的頁顯示目前/累積獲得/累積兌換三欄星星統計
```

**Support URL** — 還沒建,明天要處理。建議放 GitHub Pages 或簡單 HTML:
```
https://austinweng.github.io/kidhabittracker-support/
```
內容至少要有:App 介紹、聯絡信箱、FAQ(可先極簡)。

**Marketing URL**:可留空。

#### 2.3 隱私政策 URL(已有)
```
https://www.privacypolicies.com/live/1362d73e-1319-4a7c-88e8-ca1e6eb9fdb0
```

#### 2.4 App Store Connect 問卷

- **Content Rights**:No, it does not contain third-party content
- **Age Rating**:**4+**
  - 所有問題選 "None"
- **Export Compliance**:
  - Uses encryption? **Yes**
  - Qualifies for exemption under 15 CFR 740.17(b)(3)(i)? **Yes**(只用 Apple 標準 HTTPS/iCloud,沒有自訂加密)
- **Content Descriptions**:None
- **App Privacy**:
  - Data NOT Collected(因為所有資料存在使用者自己的 iCloud,不是我們的伺服器)
  - 例外:Sign in with Apple 若提供 Name 給 App,要勾 **Contact Info → Name**,用途選 **App Functionality**,不連結到使用者、不追蹤

### Step 3:填完 App Store Connect 所有欄位並送審

1. App Store Connect → 點點任務 → App Store → **iOS App** tab → 1.2 Prepare for Submission
2. 填完上面所有欄位
3. 上傳三種尺寸截圖(拖進去即可)
4. Build 選 **1.2 (3)**
5. 底部 **Submit for Review**
6. 通常 24–48 小時有結果

### Step 4(可選):正式上架前 TestFlight 多跑一輪

建議在送審前自己跑完以下測試:
- [ ] iPhone 和 iPad 雙裝置同步無誤
- [ ] Sign in with Apple 可以填家長名字
- [ ] PIN 驗證可進家長管理
- [ ] 完成任務 → 家長審核 → 星星入帳
- [ ] 兌換獎勵 → 家長審核 → 星星扣除
- [ ] 從相簿選頭像 → 縮放裁切 → 儲存後兩端都能看到

---

## 🛠️ 有用的 CLI 備忘

### 快速上傳新 Build

```bash
# 在專案根目錄
/Users/austinweng/Library/CloudStorage/GoogleDrive-mchiao.weng@gmail.com/我的雲端硬碟/Claude/獎勵app

# Bump build number in project.yml (CURRENT_PROJECT_VERSION)
# 然後:

xcodegen generate

DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild archive \
  -project KidHabitTracker.xcodeproj \
  -scheme KidHabitTracker \
  -configuration Release \
  -destination "generic/platform=iOS" \
  -archivePath "build/KidHabitTracker_v1.2_bN.xcarchive" \
  -allowProvisioningUpdates

DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -exportArchive \
  -archivePath "build/KidHabitTracker_v1.2_bN.xcarchive" \
  -exportPath "build/KidHabitTrackerExport_v1.2_bN" \
  -exportOptionsPlist "build/ExportOptions.plist" \
  -allowProvisioningUpdates

DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun altool --upload-app \
  --type ios \
  --file "build/KidHabitTrackerExport_v1.2_bN/KidHabitTracker.ipa" \
  --apiKey CW4SRXXJ36 \
  --apiIssuer 69a6de82-ed2e-47e3-e053-5b8c7c11a4d1
```

### 裝 Debug build 到 iPhone(不經 TestFlight)

iPhone 插 Mac 後:

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun devicectl list devices
# 記下 UUID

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

### 監看 CloudKit / SwiftData log(Debug)

```bash
brew install libimobiledevice   # 首次
idevicesyslog --no-colors > /tmp/syslog.txt &
# 啟動 App 後
grep -E "KidHabitTracker.*(CoreData|CloudKit|SwiftData)|Store failed|CloudKit integration|Successfully set up CloudKit" /tmp/syslog.txt
```

---

## 📦 關鍵檔案位置

| 項目 | 路徑 |
|---|---|
| 專案根目錄 | `/Users/austinweng/Library/CloudStorage/GoogleDrive-.../Claude/獎勵app/` |
| `project.yml`(版本號、Info.plist 都在這) | 同上 `/project.yml` |
| `DESIGN.md`(v1.2 完整文件) | 同上 `/DESIGN.md` |
| Archive 成品 | `build/KidHabitTracker_v1.2_b3.xcarchive` |
| IPA 成品 | `build/KidHabitTrackerExport_v1.2_b3/KidHabitTracker.ipa` |
| 舊截圖(要重拍) | `AppStoreScreenshots/` |
| 上傳 skill | `~/.claude/skills/testflight-上傳/SKILL.md` |
| ASC API Key | `~/.appstoreconnect/private_keys/AuthKey_CW4SRXXJ36.p8` |

---

## 🚨 常見雷 & 解法

| 症狀 | 原因 | 解法 |
|---|---|---|
| 診斷顯示「zone 不存在」 | 裝的是舊版 Build 或 schema 沒 deploy | 確認版本 + CloudKit Console 有 CD_* entities |
| altool 回 "Invalid bundle version" | 同 build number 重複上傳 | 在 project.yml bump `CURRENT_PROJECT_VERSION` |
| 「ITMS-90683 Missing Purpose String」 | 新用到系統功能但沒加 usage description | 在 Info.plist 加 `NS{Feature}UsageDescription` |
| iPad 裝 TestFlight 資料不同步 | 兩邊 App 版本不一致 | 都更新到最新 Build 後等 1–2 分鐘 |
| CloudKit push 警告 "BUG IN CLIENT" | Info.plist 少 remote-notification background mode | 確認 `UIBackgroundModes: [remote-notification]` 有進去 |
