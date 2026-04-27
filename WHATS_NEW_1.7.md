# 點點任務 1.7 — What's New

> 從 1.6 升級到 1.7,**零資料遷移**。所有任務、獎勵、星星、家庭資料完全保留。

---

## 消費者版(App Store / TestFlight Release Notes)

> App Store Connect 不接受 emoji,這版為純文字。TestFlight「What to Test」欄位可用稍微活潑的格式,但為求一致這裡也給純文字版。

### 中文(< 400 字,可直接複製貼上 ASC)

```
全新手繪塗鴉風

點點任務 1.7 換上更可愛、更童趣的視覺!

新功能:

- 四組主題配色:粉紅、粉藍、粉綠、粉紫
  每個小孩獨立偏好 — 阿倢可以選粉藍、沛沛選粉紅,App 會自動記住!

- 星寶吉祥物 — 全新的黃色星星小夥伴陪你完成任務

- 手寫風字體 — 採用 Fredoka、Gaegu、Caveat、Zen Maru Gothic 等手寫字體

- 活潑的裝飾 — 太陽、雲朵、彩虹、散落的小星星,像在塗鴉本上玩遊戲

- 家長管理按鈕改為卡通風,更符合整體風格

資料保留承諾:

- 所有家庭、小孩、任務、獎勵、星數完全保留
- iCloud 同步不受影響,多裝置資料一致
- 家長 PIN 碼不變
- 歷史紀錄、成就徽章、等級、連續打卡全部沿用

適用版本:iOS 17.0 以上
```

---

## 開發者版(內部 Changelog)

### 新增檔案

**主題系統**
- `KidHabitTracker/Utilities/DoodleTheme.swift` — 四主題 token 定義 (`Pink` / `Blue` / `Green` / `Purple`)、`DoodleTokens`(卡片圓角/陰影/旋轉角度)、`ThemeManager` 每小孩 singleton、`DoodleThemeHost` 根容器、`ActiveDoodleTheme` 全域快取
- `KidHabitTracker/Utilities/FontTheme.swift` — `Font.doodle*` 語意封裝,自動 fallback(字體未註冊時退回 SF Rounded)

**手繪元件庫 (`KidHabitTracker/Views/Doodle/`)**
- `DoodleCard.swift` — ink 描邊 + 硬陰影卡片(支援 View 與 ViewModifier 兩種用法)
- `DoodleButton.swift` — 六種 variant:primary/secondary/accent/danger/ghost/**darkInk**(深紫底黃字的家長按鈕)
- `DoodleBackground.swift` + `DoodleAtmosphere` — 三色放射漸層底
- `DoodleProgressRing.swift` — 厚線進度環,完成發光
- `MascotView.swift` — 星寶(五角星 + 表情六種)+ `StarShape`
- `StarBadge.swift` — 星數膠囊徽章
- `WigglyText.swift` — 每字微旋轉
- `ScribbleUnderline.swift` — 黃色塗鴉底線 ViewModifier
- `FloatingDoodles.swift` — 飄浮裝飾組合
- `DoodleDecor.swift` — `DoodleCloud`(蓬鬆雲)、`DoodleRainbow`(粉彩彩虹)、`DoodleSun`(帶臉太陽)、`DoodleSpeechBubble`、`DoodlePill`、`RuledPaperBackground`、`ScatteredStars`、`DashedStarRing`(自轉)
- `DoodlePaletteSwitcher.swift` — 四主題切換器,綁 `ThemeManager.choose()`

**資源**
- `KidHabitTracker/Resources/Fonts/` — 7 支 OFL 字體
  - `Fredoka-Medium.ttf` / `Fredoka-Bold.ttf`
  - `Gaegu-Regular.ttf` / `Gaegu-Bold.ttf`
  - `Caveat-Bold.ttf`
  - `ZenMaruGothic-Medium.ttf` / `ZenMaruGothic-Bold.ttf`

### 修改的檔案

- `KidHabitTracker/App/KidHabitTrackerApp.swift` — 掛 `DoodleThemeHost`(注意:`.environment(appState)` 必須套在 Host 上,不能套在 ContentView 上,否則 Host 讀不到 AppState)
- `KidHabitTracker/Utilities/ColorTheme.swift` — 改為 `ActiveDoodleTheme` 代理層,`Color.appPrimary` 等既有 API 全部保留但自動吃當前主題
- `KidHabitTracker/Info.plist` — 新增 `UIAppFonts` 字體註冊
- `KidHabitTracker/Views/Launch/ProfilePickerView.swift` — 深度重繪:星寶氣泡、黃色斜貼便條、小孩卡片雙色漸層、虛線星環、家長深紫按鈕。`OnboardingView` 保留 1.6 樣式
- `KidHabitTracker/Views/Child/TodayView.swift` — 套 DoodleAtmosphere、進度環、任務卡 56pt 圓圈 + 彩色狀態按鈕、慶祝彈窗改手繪風
- `KidHabitTracker/Views/Child/RewardShopView.swift` — balance 標頭、RewardCardView 傾斜
- `KidHabitTracker/Views/Child/MyProfileView.swift` — 套 DoodleAtmosphere、新增主題切換區塊
- `KidHabitTracker/Views/Child/ChildTabView.swift` — `DoodleTabBarStyler` 全域 TabBar 風格
- `KidHabitTracker/Views/Parent/ParentTabView.swift` — 同上 TabBar
- `KidHabitTracker/Views/Parent/SettingsView.swift` — 最上方新增「外觀」Section
- `project.yml` — `MARKETING_VERSION` → `1.7.0`、`UIAppFonts` 清單

### 資料層(完全未動)✅

- **Models/** — `Family`、`UserProfile`、`TaskTemplate`、`TaskAssignment`、`TaskInstance`、`Reward`、`RewardRedemption`、`StreakRecord`、`Achievement`、`LevelDefinition`、`Enums`
- **Services/** — `PointsService`、`TaskSchedulerService`、`AchievementService`、`CloudKitSyncService`、`CloudKitSharingService`、`NotificationService`、`DataSeeder`
- **SwiftData schema** — 完全相容
- **CloudKit schema** — 完全相容
- **既有 UserDefaults keys** — 全部保留

### 新增 UserDefaults keys(不衝突 1.6)

- `doodlePalette.default` — 預設/家長/未登入狀態的主題
- `doodlePalette.<UUID>` — 每個小孩的獨立主題偏好(寫在 `UserProfile.id.uuidString` 為 key 尾)

### 字體授權

全部 Google Fonts,SIL Open Font License 1.1 可商用。下載自:
- Fredoka: `https://fonts.gstatic.com/s/fredoka/v17/...`
- Gaegu: `github.com/google/fonts/raw/main/ofl/gaegu/`
- Caveat: `https://fonts.gstatic.com/s/caveat/v23/...`
- Zen Maru Gothic: `github.com/google/fonts/raw/main/ofl/zenmarugothic/`

### 已知待辦

- [x] 字體授權條款檔 `FONTS_LICENSE.md`(已補,1.7.0(2);App 內由「設定 → 關於與隱私 → 字型授權」可檢視)
- [ ] App Store 截圖(1.7 UI 大改,舊截圖不符)
- [ ] Onboarding 畫面尚未套用 1.7 風格(只改了 ProfilePicker)
- [ ] 家長區若干輔助頁(Avatar picker、PhotoCrop、WeeklySummary 等)仍保留 1.6 樣式,靠主題繼承自動換色

### 升級驗證指引(實機跑)

1. 安裝 1.6 建立家庭 + 建立任務 + 完成幾項 + 兌換獎勵
2. Over-install 1.7
3. 開啟檢查:
   - [ ] 家庭 / 小孩 / 家長資料都在
   - [ ] 任務列表完整,星數正確
   - [ ] 審核中、已完成、已兌換紀錄完整
   - [ ] 等級、連續打卡、成就徽章還在
   - [ ] iCloud 同步另一台裝置正常
   - [ ] 家長 PIN 可正常解鎖
