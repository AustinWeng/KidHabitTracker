# 小星星養成 Little Star Growth

## 產品設計書 v1.0

---

## 1. 產品概述

### 1.1 背景與動機

家中有兩個小孩（阿倢 8 歲、沛沛 4.5 歲），每天需要完成各種任務（寫作業、洗碗、倒垃圾、刷牙等），但缺乏一個系統化的追蹤與激勵機制。透過「小星星養成」App，家長可以：

- 為孩子安排每日任務並設定排程
- 審核任務完成狀況
- 透過星星獎勵機制激勵孩子養成好習慣
- 在管理後台快速掌握孩子的每日進度

### 1.2 產品定位

一款面向家庭使用的 iPhone 原生 App，採用「本地優先」架構，單機即可運作，不需要網路連線。

### 1.3 目標使用者

| 角色 | 描述 | 使用場景 | 互動方式 |
|------|------|---------|---------|
| 家長 (爸爸/媽媽) | 指派任務、審核完成、管理獎勵 | 每天晚上審核，隨時查看進度 | 4 Tab 管理台 |
| 大孩子 (阿倢, 8 歲) | 查看每日任務、標記完成、兌換獎勵 | 放學後自主操作 | 圖示 + 文字標籤 |
| 小孩子 (沛沛, 4.5 歲) | 完成簡單任務 | 家長協助操作 | 大圖示為主、最少文字 |

### 1.4 成功指標

- 每日任務完成率 > 70%
- 連續使用 > 5 天/週
- 每週至少兌換 1 次獎勵

---

## 2. 核心功能設計

### 2.1 任務系統

#### 任務範本庫 (17 個預建範本)

| 類別 | 圖示 | 顏色 | 任務範本 |
|------|------|------|---------|
| 課業 | `book.fill` | 藍色 #60A5FA | 寫作業、閱讀 30 分鐘、練習注音、練習英文 |
| 家事 | `house.fill` | 橘色 #FB923C | 洗碗、倒垃圾、擦桌子、整理房間、摺衣服、掃地拖地 |
| 衛生 | `sparkles` | 綠色 #34D399 | 刷牙、洗澡、整理書包 |
| 運動 | `figure.run` | 粉色 #F472B6 | 戶外運動 30 分鐘、跳繩 |
| 品格 | `heart.fill` | 紫色 #A78BFA | 幫助弟弟妹妹、主動打招呼 |

#### 任務屬性

- **難度**: 簡單 / 普通 / 困難，分別對應 1 / 2 / 3 顆星
- **排程規則**: 每天 / 平日 / 週末 / 自訂週幾
- **指派對象**: 指定給哪個小孩
- **拍照證明**: 是否需要拍照 (Phase 2)

#### 預設指派

| 小孩 | 指派任務 | 排程 |
|------|---------|------|
| 阿倢 (8 歲) | 寫作業、閱讀 30 分鐘、整理書包、洗碗、倒垃圾、刷牙 | 洗碗為平日，其餘每天 |
| 沛沛 (4.5 歲) | 刷牙、整理房間、主動打招呼 | 全部每天 |

### 2.2 星星點數經濟

#### 獲取規則

| 來源 | 星星數 | 說明 |
|------|-------|------|
| 簡單任務 | 1 星 | 基礎點數 |
| 普通任務 | 2 星 | 基礎點數 |
| 困難任務 | 3 星 | 基礎點數 |
| 連續 3 天 | +1 星/任務 | Streak 加成 |
| 連續 7 天 | +2 星/任務 | Streak 加成 |
| 連續 30 天 | +3 星/任務 | Streak 加成 |
| 當日全部完成 | +2 星 | 每日全勤獎勵 |
| 部分完成 (家長判定) | 50% 點數 | 最低 1 星 |

#### 獎勵商店 (9 個預建獎勵)

| 等級 | 花費範圍 | 預建獎勵 |
|------|---------|---------|
| 小獎勵 | 10~20 星 | 多看 15 分鐘電視 (10)、選晚餐菜色 (15)、晚睡 15 分鐘 (15) |
| 中獎勵 | 30~50 星 | 買一本新書 (30)、選週末活動 (40)、小玩具 (50) |
| 大獎勵 | 80~150 星 | 遊樂園一日遊 (100)、新遊戲 (120) |
| 超級大獎 | 200+ 星 | 許願清單大獎 (250) |

家長可自由新增、編輯、刪除獎勵項目。

### 2.3 審核流程

```
小孩標記完成 ──> 狀態變為「已提交」──> 送入家長審核佇列
                                          │
                            ┌──────────────┼──────────────┐
                            ▼              ▼              ▼
                         通過           部分完成         退回
                     (全額點數)       (50% 點數)    (附退回理由)
                            │              │              │
                            ▼              ▼              ▼
                      星星入帳        星星入帳       小孩可重做
```

- **退回** 可附文字理由（如：「碗還沒擦乾喔」）
- **部分完成** 給予 50% 點數，最低保底 1 星
- **通過** 觸發點數入帳 + 檢查當日全勤獎勵 + 更新連續天數

### 2.4 遊戲化元素

#### 等級系統

| 等級 | 名稱 | 圖示 | 累計星星門檻 |
|------|------|------|-----------|
| Lv.1 | 小種子 | `leaf.fill` | 0 |
| Lv.2 | 小幼苗 | `leaf.arrow.triangle.circlepath` | 50 |
| Lv.3 | 小樹 | `tree.fill` | 150 |
| Lv.4 | 大樹 | `tree` | 400 |
| Lv.5 | 大森林 | `tree.circle.fill` | 1000 |

等級依據 `totalStarsEarned`（累計獲得總星星）計算，不會因兌換獎勵而降級。

#### 成就徽章 (10 個)

| 徽章 | 名稱 | 條件 |
|------|------|------|
| `bird.fill` | 早起鳥 | 連續 5 天在早上 8 點前完成任務 |
| `ant.fill` | 勤勞蜜蜂 | 累計完成 50 個任務 |
| `star.circle.fill` | 好習慣大師 | 連續 7 天完成所有任務 |
| `sparkles` | 愛乾淨 | 連續 14 天完成衛生類任務 |
| `book.fill` | 小書蟲 | 累計完成 20 次閱讀任務 |
| `heart.fill` | 助人為樂 | 累計完成 10 個品格類任務 |
| `flame.fill` | 三連勝 | 連續 3 天完成所有任務 |
| `flame.circle.fill` | 兩週達人 | 連續 14 天完成所有任務 |
| `gift.fill` | 第一次兌換 | 第一次成功兌換獎勵 |
| `crown.fill` | 全能王 | 所有類別各完成至少 5 個任務 |

#### 其他

- **連續天數火焰**: 視覺化 streak 計數，顯示在任務頁及管理台
- **慶祝動畫**: 當日全部任務完成時觸發全螢幕慶祝畫面 + 觸覺回饋

---

## 3. 畫面結構與導航

### 3.1 導航架構

```
App 啟動
│
├── 首次啟動 ──> 初始化畫面 ──> 點擊「開始使用」──> 建立預設資料
│
└── 正常啟動 ──> 身份選擇畫面「誰在使用？」
                  │
                  ├── [小孩頭像] 直接進入 ──> 小孩首頁 (3 Tab)
                  │   ├── 今天: 任務卡片列表、進度環、streak 火焰
                  │   ├── 獎勵: 星星餘額、獎品瀏覽、兌換確認
                  │   └── 我的: 等級進度條、統計數字、徽章收藏
                  │
                  └── [家長管理] 按鈕 ──> 家長管理台 (4 Tab)
                      ├── 總覽: 待審核提示、每個孩子進度卡、本週概況
                      ├── 審核: 待審任務列表、退回/部分/通過
                      ├── 任務: 各孩子任務指派、範本庫、新增任務
                      └── 獎勵: 獎勵目錄、待處理兌換請求、新增獎勵
```

### 3.2 小孩介面

#### 今天 Tab

- **頂部**: 問候語（「早安，阿倢！」）+ 今日任務數提示 + 星星餘額
- **進度環**: 圓環顯示完成比例（已通過/總數）
- **任務卡片列表**: 每張卡片顯示類別圖示、任務名稱、星星數、狀態
  - 待完成: 綠色打勾按鈕，點擊送出
  - 已提交: 橘色時鐘圖示（等待審核）
  - 已通過: 綠色勾勾 + 文字劃線
  - 已退回: 紅色叉叉 + 退回理由
- **全部完成**: 觸發慶祝全螢幕覆蓋動畫

#### 獎勵 Tab

- **頂部**: 星星餘額顯示
- **獎勵網格**: 2 欄顯示，每格含圖示、名稱、所需星星數
- **兌換流程**: 點擊 -> 確認對話框 -> 扣除星星 -> 送出家長審核

#### 我的 Tab

- **頭像 + 等級**: 大頭像、等級名稱（如「小種子」）
- **等級進度條**: 往下一等級的進度
- **統計卡片**: 累計星星、目前星星、完成任務數、最長連續天數
- **徽章收藏**: 3 欄網格，已獲得徽章高亮，未獲得灰色鎖定

### 3.3 家長介面

#### 總覽 Tab

- **待審核提示**: 橘色背景橫幅，顯示待審數量
- **孩子進度卡**: 每個孩子一張卡片
  - 頭像 + 名稱 + 等級 + 星星數 + streak 火焰
  - 進度環 + 已通過/待審核/總數
- **本週概況**: 總完成數 + 總兌換數

#### 審核 Tab

- **空狀態**: 「沒有待審核的任務」+ 提示文字
- **待審列表**: 每項顯示小孩頭像、任務名、提交時間、星星數
- **操作按鈕**: 退回（紅）/ 部分（橘）/ 通過（綠）
- **退回 Sheet**: 文字輸入退回理由

#### 任務管理 Tab

- **按孩子分組**: 顯示每個孩子的已指派任務（含排程、星星數）
- **範本庫**: 按類別折疊顯示所有範本
- **新增任務**: Sheet 表單
  - 選用現有範本 / 自訂新任務
  - 選擇指派孩子、排程規則

#### 獎勵管理 Tab

- **待處理兌換**: 顯示孩子的兌換請求 + 同意/拒絕按鈕
- **獎勵目錄**: 列表顯示所有獎勵 + 星星花費
- **新增獎勵**: Sheet 表單 + 圖示選擇器

---

## 4. UI 設計規範

### 4.1 色彩系統

| 用途 | 色碼 | 說明 |
|------|------|------|
| 主色 (Primary) | `#A78BFA` | 柔紫色，用於按鈕、選中狀態、Tab 色調 |
| 輔色 (Secondary) | `#FB923C` | 暖橘色，用於待審核狀態、提醒 |
| 成功色 (Success) | `#34D399` | 綠色，用於通過、完成 |
| 危險色 (Danger) | `#F87171` | 柔紅色，用於退回、錯誤 |
| 背景色 | `#FFF7ED` | 溫暖奶油色 |
| 星星金 | `#FBBF24` | 金色，用於所有星星圖示 |

### 4.2 類別色彩

| 類別 | 色碼 | 用途 |
|------|------|------|
| 課業 | `#60A5FA` | 藍色系 |
| 家事 | `#FB923C` | 橘色系 |
| 衛生 | `#34D399` | 綠色系 |
| 運動 | `#F472B6` | 粉色系 |
| 品格 | `#A78BFA` | 紫色系 |

### 4.3 設計原則

- **大觸控目標**: 所有可點擊元素最小 44pt，適合兒童操作
- **年齡適應**: 沛沛 (4 歲) 以大圖示為主、阿倢 (8 歲) 圖示 + 文字
- **即時回饋**: 完成任務觸發觸覺回饋 (`UIImpactFeedbackGenerator`)
- **全繁體中文**: 所有 UI 文字使用繁體中文

---

## 5. 資料模型

### 5.1 實體關係圖

```
Family (1)
  ├── (*) UserProfile
  │     ├── role: .parent / .child
  │     ├── (*) TaskAssignment ──> TaskTemplate
  │     │     └── (*) TaskInstance (每日實例)
  │     ├── (1) StreakRecord
  │     ├── (*) Achievement
  │     └── (*) RewardRedemption
  ├── (*) TaskTemplate
  └── (*) Reward
```

### 5.2 模型定義

#### Family (家庭)
| 欄位 | 型別 | 說明 |
|------|------|------|
| id | UUID | 主鍵 |
| name | String | 家庭名稱 |
| parentPIN | String | 家長 PIN 碼 (預設 "0000") |
| createdAt | Date | 建立時間 |
| profiles | [UserProfile] | cascade 刪除 |
| taskTemplates | [TaskTemplate] | cascade 刪除 |
| rewards | [Reward] | cascade 刪除 |

#### UserProfile (使用者)
| 欄位 | 型別 | 說明 |
|------|------|------|
| id | UUID | 主鍵 |
| family | Family? | 所屬家庭 |
| name | String | 名稱 |
| role | UserRole | .parent / .child |
| avatarName | String | SF Symbol 名稱 |
| birthDate | Date? | 生日 |
| totalStarsEarned | Int | 累計獲得星星 (用於等級) |
| currentStars | Int | 目前可用星星 (可消費) |
| assignments | [TaskAssignment] | 指派的任務 |
| streakRecord | StreakRecord? | 連續記錄 |
| achievements | [Achievement] | 已獲得徽章 |
| redemptions | [RewardRedemption] | 兌換記錄 |

#### TaskTemplate (任務範本)
| 欄位 | 型別 | 說明 |
|------|------|------|
| id | UUID | 主鍵 |
| family | Family? | 所屬家庭 |
| title | String | 任務名稱 |
| iconName | String | SF Symbol 名稱 |
| category | TaskCategory | 課業/家事/衛生/運動/品格 |
| difficulty | Difficulty | 簡單/普通/困難 |
| pointValue | Int | 基礎點數 (由 difficulty 決定) |
| requiresProof | Bool | 是否需要拍照 |
| isActive | Bool | 是否啟用 |

#### TaskAssignment (任務指派)
| 欄位 | 型別 | 說明 |
|------|------|------|
| id | UUID | 主鍵 |
| template | TaskTemplate? | 對應範本 |
| assignedTo | UserProfile? | 指派給誰 |
| recurrenceRule | RecurrenceRule | 每天/平日/週末/自訂 |
| startDate | Date | 開始日期 |
| endDate | Date? | 結束日期 (可選) |
| isActive | Bool | 是否啟用 |
| instances | [TaskInstance] | 每日產生的實例 |

#### TaskInstance (任務實例 — 每日一筆)
| 欄位 | 型別 | 說明 |
|------|------|------|
| id | UUID | 主鍵 |
| assignment | TaskAssignment? | 對應指派 |
| date | Date | 日期 |
| status | TaskStatus | pending/submitted/approved/rejected/partial |
| submittedAt | Date? | 提交時間 |
| reviewedAt | Date? | 審核時間 |
| rejectionReason | String? | 退回理由 |
| proofPhotoPath | String? | 照片路徑 (Phase 2) |
| pointsAwarded | Int | 實際獲得點數 |

#### Reward (獎勵)
| 欄位 | 型別 | 說明 |
|------|------|------|
| id | UUID | 主鍵 |
| family | Family? | 所屬家庭 |
| title | String | 獎勵名稱 |
| iconName | String | SF Symbol 名稱 |
| cost | Int | 所需星星 |
| tier | RewardTier | 小/中/大/超級 |
| isActive | Bool | 是否啟用 |

#### RewardRedemption (兌換記錄)
| 欄位 | 型別 | 說明 |
|------|------|------|
| id | UUID | 主鍵 |
| reward | Reward? | 對應獎勵 |
| redeemedBy | UserProfile? | 兌換者 |
| status | RedemptionStatus | requested/approved/denied |
| pointsSpent | Int | 花費星星 |
| requestedAt | Date | 請求時間 |
| resolvedAt | Date? | 處理時間 |

#### StreakRecord (連續記錄)
| 欄位 | 型別 | 說明 |
|------|------|------|
| id | UUID | 主鍵 |
| child | UserProfile? | 對應小孩 |
| currentStreak | Int | 目前連續天數 |
| longestStreak | Int | 歷史最長天數 |
| lastCompletedDate | Date? | 最後完成日 |

#### Achievement (成就)
| 欄位 | 型別 | 說明 |
|------|------|------|
| id | UUID | 主鍵 |
| child | UserProfile? | 對應小孩 |
| badgeId | String | 徽章 ID |
| earnedAt | Date | 獲得時間 |

### 5.3 列舉定義

```swift
enum UserRole       { parent, child }
enum TaskCategory   { academics, chores, hygiene, exercise, character }
enum Difficulty      { easy(1星), medium(2星), hard(3星) }
enum TaskStatus     { pending, submitted, approved, rejected, partial }
enum RewardTier     { small, medium, large, epic }
enum RedemptionStatus { requested, approved, denied }
enum RecurrenceRule { daily, weekdays, weekends, custom([Int]) }
```

---

## 6. 技術架構

### 6.1 Tech Stack

| 層級 | 選擇 | 原因 |
|------|------|------|
| UI Framework | SwiftUI (iOS 17+) | 原生動畫效果、Charts 支援、最佳單平台選擇 |
| 資料持久化 | SwiftData | Apple 官方 ORM，與 SwiftUI 深度整合 |
| 狀態管理 | @Observable (AppState) | Swift 5.9 Observation 框架 |
| 專案產生 | xcodegen | CLI 管理專案設定，避免 .xcodeproj 衝突 |
| 最低支援 | iOS 17.0 / Swift 6.0 | SwiftData 需要 iOS 17+ |

### 6.2 為什麼選擇原生開發

- 目標僅 iPhone，無需跨平台
- SwiftUI 動畫（慶祝特效、等級提升）表現更流暢
- SwiftData + SwiftUI `@Query` 深度整合更簡潔
- 觸覺回饋 (`UIImpactFeedbackGenerator`) 需要原生 API

### 6.3 架構模式

```
View (SwiftUI)
  │
  ├── @Environment(AppState.self)    ── 全域狀態 (當前使用者、模式)
  ├── @Environment(\.modelContext)    ── SwiftData 上下文
  ├── @Query                         ── 自動查詢 + UI 綁定
  │
  └── Services (靜態方法)
        ├── TaskSchedulerService      ── 每日任務產生引擎
        ├── PointsService             ── 點數計算 + Streak 加成
        ├── AchievementService        ── 徽章條件判定
        └── DataSeeder                ── 首次啟動預設資料
```

### 6.4 已知技術限制與解法

| 問題 | 原因 | 解法 |
|------|------|------|
| `#Predicate` 搭配 `.rawValue` 運行時 crash | SwiftData macro 展開無法正確處理 enum rawValue 比較 | 移除 `#Predicate`，改用 `@Query` 全量查詢 + computed property 記憶體過濾 |
| `@Query(sort:)` 使用 `.rawValue` key path crash | 同上 | 改用其他非 enum 欄位排序 (如 `.title`) |
| `#Predicate` 不支援 enum shorthand | 「Member access without an explicit base is not supported」 | 不使用 `#Predicate`，改用記憶體過濾 |
| SwiftUI body 過於複雜導致型別檢查逾時 | 編譯器無法在合理時間內推斷型別 | 將 body 拆分為多個 computed property / 子 View |

---

## 7. 專案目錄結構

```
KidHabitTracker/
├── project.yml                      # xcodegen 專案設定
├── KidHabitTracker/
│   ├── App/
│   │   ├── KidHabitTrackerApp.swift # @main 入口 + ContentView 路由
│   │   └── AppState.swift           # @Observable 全域狀態管理
│   │
│   ├── Models/                      # 9 個 SwiftData @Model
│   │   ├── Enums.swift              # 所有列舉定義
│   │   ├── Family.swift
│   │   ├── UserProfile.swift
│   │   ├── TaskTemplate.swift
│   │   ├── TaskAssignment.swift
│   │   ├── TaskInstance.swift
│   │   ├── Reward.swift
│   │   ├── RewardRedemption.swift
│   │   ├── StreakRecord.swift
│   │   └── Achievement.swift
│   │
│   ├── Views/
│   │   ├── Launch/
│   │   │   ├── ProfilePickerView.swift   # 身份選擇 + 初始化畫面
│   │   │   └── PINEntryView.swift        # PIN 鎖 (Phase 2)
│   │   │
│   │   ├── Child/
│   │   │   ├── ChildTabView.swift        # 小孩 3 Tab 容器
│   │   │   ├── TodayView.swift           # 今天任務 + 進度環
│   │   │   ├── RewardShopView.swift      # 獎勵商店 + 兌換
│   │   │   └── MyProfileView.swift       # 我的檔案 + 徽章
│   │   │
│   │   ├── Parent/
│   │   │   ├── ParentTabView.swift       # 家長 4 Tab 容器
│   │   │   ├── DashboardView.swift       # 總覽儀表板
│   │   │   ├── ApprovalQueueView.swift   # 審核佇列
│   │   │   ├── TaskManagementView.swift  # 任務管理 + 新增
│   │   │   └── RewardManagementView.swift # 獎勵管理 + 新增
│   │   │
│   │   └── Shared/
│   │       └── AvatarView.swift          # 通用元件 (頭像、星星、進度環、streak)
│   │
│   ├── Services/
│   │   ├── TaskSchedulerService.swift    # 每日任務產生引擎
│   │   ├── PointsService.swift           # 點數計算 + Streak 加成
│   │   ├── AchievementService.swift      # 徽章判定引擎
│   │   └── DataSeeder.swift              # 首次啟動預設資料 (17 範本 + 9 獎勵)
│   │
│   ├── Utilities/
│   │   ├── ColorTheme.swift              # 色彩系統 + Color extension
│   │   └── DateExtensions.swift          # 日期工具方法
│   │
│   └── Resources/
│       └── Assets.xcassets               # 圖片資源
```

---

## 8. 開發分期

### Phase 1 — MVP (已完成)

- [x] SwiftData 資料模型 (9 個 Model)
- [x] 身份選擇畫面 (家長/小孩切換)
- [x] 小孩「今天」任務列表 + 完成標記 + 慶祝動畫
- [x] 小孩獎勵商店 + 兌換流程
- [x] 小孩個人檔案 + 等級 + 徽章收藏
- [x] 家長總覽儀表板
- [x] 家長審核流程 (通過/退回/部分完成)
- [x] 家長任務建立 + 指派 + 排程
- [x] 家長獎勵目錄管理 + 兌換請求處理
- [x] 星星點數計算 + Streak 加成
- [x] 17 個預建任務範本
- [x] 9 個預建獎勵
- [x] 基本 streak 追蹤
- [x] 全繁體中文 UI

### Phase 2 — 遊戲化強化 (預計 4~6 週)

- [ ] PIN 鎖家長入口
- [ ] 拍照證明功能
- [ ] 10 個成就徽章判定邏輯 + 動畫解鎖
- [ ] Streak 加成視覺提示
- [ ] 兄妹週排行榜（友善比較）
- [ ] 慶祝動畫強化 (confetti, level up)
- [ ] iOS Widget (今日進度)
- [ ] 本地推播提醒（該做任務了！）

### Phase 3 — 雲端與智慧 (預計 6~8 週)

- [ ] Firebase 多裝置同步
- [ ] 遠端推播通知
- [ ] 邀請第二位家長
- [ ] AI 任務建議（根據完成率推薦難度調整）
- [ ] 週/月趨勢分析圖表 (Swift Charts)
- [ ] PDF 成績報告匯出
- [ ] iPad 支援

---

## 9. 驗證方式

| 方法 | 範圍 | 說明 |
|------|------|------|
| 單元測試 | Services | TaskSchedulerService (每日產生)、PointsService (點數+加成)、Streak 計算 |
| UI 測試 | 完整流程 | 小孩完成 -> 家長審核 -> 點數入帳 -> 兌換獎勵 |
| Xcode Preview | 個別 View | 每個 View 提供預覽資料，即時檢視 |
| 模擬器測試 | 完整 App | iPhone 17 Pro (iOS 26.4) 模擬器驗證 |
| 真機測試 | 使用者體驗 | 讓阿倢和沛沛在真實 iPhone 上試用 |

---

## 10. 附錄

### A. 排程規則 (RecurrenceRule)

| 規則 | 說明 | 適用星期 |
|------|------|---------|
| daily | 每天 | 1~7 |
| weekdays | 平日 | 2~6 (週一~五) |
| weekends | 週末 | 1, 7 (週日, 週六) |
| custom([Int]) | 自訂 | 1=週日, 2=週一, ..., 7=週六 |

### B. 每日任務產生流程

```
App 啟動 / 進入首頁
  │
  └─> TaskSchedulerService.generateTodaysTasks(in:for:)
        │
        ├── 取得今天星期幾
        ├── 遍歷 Family 下所有 child 的 active assignments
        ├── 檢查 recurrenceRule.includesDay(today)
        ├── 檢查今天是否已有此 assignment 的 instance
        └── 若無 → 建立 TaskInstance(status: .pending, date: today)
```

### C. Bundle ID 與專案設定

| 項目 | 值 |
|------|---|
| Bundle ID | `com.austinweng.KidHabitTracker` |
| Deployment Target | iOS 17.0 |
| Swift Version | 6.0 |
| Xcode | 26.4+ |
