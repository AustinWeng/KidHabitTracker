# KidHabitTracker 1.7 — 點點任務手繪塗鴉風

> 1.7 以 [../UX/design_handoff_dotdot_tasks](../../UX/design_handoff_dotdot_tasks) 的網頁原型為視覺方向書,在 SwiftUI 中原生重繪。**所有資料層、Services、Models 保留 1.6 不變**;UI 全面改為手繪塗鴉童趣風格。

---

## 關鍵視覺決策

| 項目 | 1.6 | 1.7 |
|---|---|---|
| 主色 | 淡紫 `#A78BFA` | 隨主題(四選一):Pastel / Rainbow / Neon / Night |
| 卡片邊框 | 陰影,無邊框 | **3pt ink 描邊 + 硬陰影 3×5**(`DoodleCard`) |
| 卡片圓角 | 12–16pt | 18–22pt |
| 卡片角度 | 全部 0° | 關鍵卡 ±2.5° 微旋轉 |
| 按鈕 | 實心 Capsule | 描邊 + 硬陰影,按下位移(`DoodleButton`) |
| 字體 | SF / 系統 | Fredoka / Gaegu / Caveat / Zen Maru(未登錄時 fallback 至 SF Rounded) |
| 背景 | 純色 `#FFF7ED` | 三個放射漸層球點綴 paper 底(`DoodleBackground`) |
| 進度環 | `ProgressRingView` 細線 | `DoodleProgressRing` 厚實,完成時發光 |
| 星星徽章 | 純黃星 | 黃星 + ink 描邊 + capsule 陰影 |
| 吉祥物 | 無 | `MascotView`(圓身、雙點眼、微笑,可切換 happy/cheer/wink/sleep) |

---

## 四組主題

| 主題 | 底色 | Ink | 代表色 | 氛圍 |
|---|---|---|---|---|
| **Pastel**(預設) | 奶油 `#FDF6F0` | 淡紫 `#4A3F5C` | 柔和粉 / 薄荷 / 天藍 | 日常 |
| **Rainbow** | 杏色 `#FFF4E3` | 深紫 `#2A2040` | 飽和紅 / 橙 / 綠 | 生日派對 |
| **Neon** | 乳黃 `#FFF8DC` | 深紫 `#1A0033` | 熒光粉 / 電藍 / 黃 | 舞台 |
| **Night** | 深紫 `#1A1333` | 奶油 `#FFF4E3` | 柔黃 / 薰衣草 | 夜晚模式 |

使用者可於「小孩→我的」或「家長→設定→外觀」切換,資料持久化於 `@AppStorage("doodlePalette")`。

---

## 新增檔案

### Utilities
- [KidHabitTracker/Utilities/DoodleTheme.swift](KidHabitTracker/Utilities/DoodleTheme.swift) — 四主題 tokens + `DoodleThemeHost` 根容器 + `ActiveDoodleTheme` 單例
- [KidHabitTracker/Utilities/FontTheme.swift](KidHabitTracker/Utilities/FontTheme.swift) — `Font.doodleDisplay/Title/Headline/Handwrite/Body/Scribble` 封裝 + 自動 fallback

### Doodle Components (`KidHabitTracker/Views/Doodle/`)
- `DoodleCard.swift` — 主容器(圓角 + ink 描邊 + 硬陰影 + 可選旋轉)
- `DoodleButton.swift` — 按鈕樣式(.primary/.secondary/.accent/.danger/.ghost)
- `DoodleBackground.swift` — 三色放射漸層底
- `DoodleProgressRing.swift` — 塗鴉感進度環
- `StarBadge.swift` — 星星膠囊徽章
- `WigglyText.swift` — 每字微旋轉
- `ScribbleUnderline.swift` — 黃色手繪底線(用於標題)
- `MascotView.swift` — SwiftUI 原生手繪吉祥物
- `DoodlePaletteSwitcher.swift` — 四主題切換 tiles

### 其他
- `KidHabitTracker/Resources/Fonts/` — **字體檔放置處(目前未放,使用系統 fallback)**

---

## 修改的檔案

- `KidHabitTracker/Utilities/ColorTheme.swift` — 重寫成 **ActiveDoodleTheme 代理層**。`Color.appPrimary` 等 API 保持不變,所有 View 自動吃主題
- `KidHabitTracker/App/KidHabitTrackerApp.swift` — 根部包上 `DoodleThemeHost { }`
- `KidHabitTracker/Views/Launch/ProfilePickerView.swift` — 身份選擇頁完整塗鴉風重繪(mascot / 塗鴉底線 / 旋轉卡片 / DoodleButton)。`OnboardingView` 暫保留 1.6 外觀
- `KidHabitTracker/Views/Child/TodayView.swift` — headerSection / progressSection / TaskCardView / CelebrationView 全部套 doodle 元件
- `KidHabitTracker/Views/Child/RewardShopView.swift` — balanceHeader / RewardCardView 重繪
- `KidHabitTracker/Views/Child/MyProfileView.swift` — 套 DoodleBackground,新增「主題配色」區塊
- `KidHabitTracker/Views/Child/ChildTabView.swift` — tint 改為 ink,新增 `DoodleTabBarStyler`
- `KidHabitTracker/Views/Parent/ParentTabView.swift` — 同上套用 DoodleTabBarStyler
- `KidHabitTracker/Views/Parent/SettingsView.swift` — 最上方新增「外觀」Section 放 palette switcher
- `project.yml` — `MARKETING_VERSION` 升至 `1.7.0`

---

## 未動的檔案(意圖保留)

- 所有 `Models/*.swift`(Family / UserProfile / TaskTemplate / TaskAssignment / TaskInstance / Reward / RewardRedemption / StreakRecord / Achievement / LevelDefinition / Enums)
- 所有 `Services/*.swift`(PointsService / TaskSchedulerService / AchievementService / CloudKitSyncService / CloudKitSharingService / NotificationService / DataSeeder)
- `DateExtensions.swift`
- `AppState.swift`
- 多數 Parent 子頁(DashboardView / ApprovalQueueView / TaskManagementView / RewardManagementView):**自動吃到新配色+字體** 但結構未動。如後續要更深度改造,可逐步把 `RoundedRectangle(..)` + `.background(..)` 換成 `DoodleCard { }`

---

## 字體

理想的字體組合(未放入):
- **Fredoka** (Medium/Bold) — 英文/數字 Display
- **Gaegu** (Regular/Bold) — 英文手寫感
- **Caveat** (Regular) — 塗鴉 accent
- **Zen Maru Gothic** (Medium/Bold) — 中文 Display
- **Noto Sans TC** (Regular) — 中文內文

以上皆為 Google Fonts OFL(可商用)。如要啟用:

1. 下載 .ttf 至 `KidHabitTracker/Resources/Fonts/`
2. 在 `Info.plist` 加:
   ```xml
   <key>UIAppFonts</key>
   <array>
     <string>Fredoka-Medium.ttf</string>
     <string>Fredoka-Bold.ttf</string>
     <string>Gaegu-Regular.ttf</string>
     <string>Gaegu-Bold.ttf</string>
     <string>Caveat-Regular.ttf</string>
     <string>ZenMaruGothic-Medium.ttf</string>
     <string>ZenMaruGothic-Bold.ttf</string>
     <string>NotoSansTC-Regular.ttf</string>
   </array>
   ```

不放也能運行:`FontTheme.swift` 會自動 fallback 到 **SF Pro Rounded**,依然是圓體童趣感。

---

## 驗證

```bash
cd "1.7(1)"
xcodegen generate
xcodebuild -scheme KidHabitTracker \
  -destination 'platform=iOS Simulator,name=iPhone 15' \
  build
```

執行後逐一對照 [../UX/design_handoff_dotdot_tasks/screenshots/](../../UX/design_handoff_dotdot_tasks/screenshots) 九張 PNG。
