# 點點任務

## 產品設計書 v1.5(4)

---

## 1. 產品概述

### 1.1 背景與動機

家中有兩個小孩（阿倢 8 歲、沛沛 4.5 歲），每天需要完成各種任務（寫作業、洗碗、倒垃圾、刷牙等），但缺乏一個系統化的追蹤與激勵機制。透過「點點任務」App，家長可以：

- 為孩子安排每日任務並設定排程
- 審核任務完成狀況
- 透過星星獎勵機制激勵孩子養成好習慣
- 在管理後台快速掌握孩子的每日進度

### 1.2 產品定位

一款面向家庭使用的 iPhone / iPad 原生 App，採用「本地優先」架構，單機即可運作。支援 iCloud 多裝置同步（需啟用）。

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
| 課業 | `book.fill` | 藍色 #60A5FA | 寫作業 (`list.bullet.clipboard.fill`)、閱讀 30 分鐘、練習注音、練習英文 |
| 家事 | `house.fill` | 橘色 #FB923C | 洗碗、倒垃圾、擦桌子、整理房間、摺衣服、掃地拖地 (`sparkles`) |
| 衛生 | `sparkles` | 綠色 #34D399 | 刷牙、洗澡、整理書包 |
| 運動 | `figure.run` | 粉色 #F472B6 | 戶外運動 30 分鐘、跳繩 |
| 品格 | `heart.fill` | 紫色 #A78BFA | 幫助弟弟妹妹、主動打招呼 |

> 部分 iOS 26 不存在的 SF Symbol 已替換：`pencil.and.list.clipboard` → `list.bullet.clipboard.fill`、`humidifier.fill` → `sparkles`、`ferriswheel.fill` → `ferriswheel`（1.17：`ferriswheel` 也已不在 iOS 26 起的符號目錄，預設獎勵改 `ticket.fill`；舊資料存的名稱顯示時經 `StoredSymbol` 對應，不改已存資料）、`birthday.cake.fill` → `birthday.cake`、`leaf.arrow.triangle.circlepath` → `leaf.fill`。避免 `figure.child.circle` 等複合圖示的 `child1` 內部子層警告。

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

#### 等級系統 (家長可自訂)

| 等級 | 預設名稱 | 預設圖示 | 預設累計星星門檻 |
|------|------|------|-----------|
| Lv.1 | 小種子 | `leaf` | 0 |
| Lv.2 | 小幼苗 | `leaf.fill` | 50 |
| Lv.3 | 小樹 | `tree` | 150 |
| Lv.4 | 大樹 | `tree.fill` | 400 |
| Lv.5 | 大森林 | `tree.circle.fill` | 1000 |

等級依據 `totalStarsEarned`（累計獲得總星星）計算，不會因兌換獎勵而降級。

**自訂化**：家長可在設定頁「成長等級」區塊修改每個等級的名稱、升級星數、圖示。等級資料以 `LevelDefinition` @Model 儲存於家庭 scope，隨 iCloud 同步。最低等級 (order 0) 的星數固定為 0 以避免現有小孩掉階。家庭首次建立或既有安裝首次啟動會自動 seed 預設五階梯 (`DataSeeder.ensureLevelDefinitions`)。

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
                  ├── [小孩頭像] 直接進入 ──> 小孩首頁 (3 Tab，可用大頭貼或 SF Symbol)
                  │   ├── 今天: 親切問候 + 任務卡片列表、進度環、streak 火焰；右上星星可跳至獎勵
                  │   ├── 獎勵: 本週獲得星星、本週已兌換獎勵、商品網格、兌換紀錄
                  │   └── 我的: 頭像編輯 (圖庫+縮放裁切/SF Symbol)、生日年齡、本週總覽連結、
                  │            三欄星星統計 (目前/累積獲得/累積兌換)、等級進度、連續天數、徽章
                  │
                  └── [家長管理] 按鈕 ──> PIN 驗證 ──> 家長管理台 (5 Tab)
                      ├── 總覽: 待審核 banner + 待處理兌換 banner (均可點擊切 Tab)、
                      │         每個孩子進度卡、本週總覽連結、月曆紀錄連結 (年月選擇)、近期兌換
                      ├── 審核: 待審任務 (退回/部分/通過)、本週已審核任務（含狀態膠囊）
                      ├── 任務: 各孩子任務指派、範本庫、新增任務
                      ├── 獎勵: 獎勵目錄 (1 星步進、可自由輸入花費)、待處理兌換請求、新增獎勵
                      └── 設定: PIN、家長 (可改名)、小孩 (改名/頭像/生日/刪除)、
                               成長等級自訂、通知、iCloud 同步、資料匯出

                  （審核/任務/獎勵/設定四頁左上角 `house.fill` 按鈕回到總覽 Tab；總覽的
                  `arrow.left.circle` 才是登出回身份選擇畫面）
```

### 3.2 小孩介面

#### 今天 Tab

- **頂部**: 親切問候「哈囉，{name}！」(全天候，不分時段) + 今日任務數提示
- **右上角星星**: 顯示目前星星餘額，點擊跳至獎勵 Tab (透過 `AppState.selectedChildTab`)
- **進度環**: 圓環顯示完成比例（已通過/總數）
- **任務卡片列表**: 每張卡片顯示類別圖示、任務名稱、星星數、狀態
  - 待完成: 綠色打勾按鈕，點擊送出
  - 已提交: 橘色時鐘圖示（等待審核）
  - 已通過: 綠色勾勾 + 文字劃線
  - 已退回: 紅色叉叉 + 退回理由
- **全部完成**: 觸發慶祝全螢幕覆蓋動畫

#### 獎勵 Tab

- **頂部**: 星星餘額顯示、左上 `house.fill` 登出、右上時鐘圖示查看兌換紀錄
- **本週獲得的星星** (若本週有通過任務): 列出過去 7 天 `.approved` 任務、
  類別色圖示、相對日期、+X 星數，表頭顯示本週總和
- **本週已兌換的獎勵** (若本週有兌換): 列出過去 7 天 `.approved` 兌換紀錄，
  紫色 -X 星數，表頭顯示本週總花費
- **獎勵網格**: 2 欄顯示，每格含圖示、名稱、所需星星數
- **兌換流程**: 點擊 -> 確認對話框 -> 扣除星星 -> 送出家長審核

#### 我的 Tab

- **頭像編輯**: 大頭像右下角鉛筆 icon，可點擊開啟 `ChildAvatarPickerSheet`
  - 相簿照片: 自動開啟 `PhotoCropSheet` 手動雙指縮放、拖曳、Slider 調 1–4×，
    確定後以 `UIGraphicsImageRenderer` 輸出 512×512 JPEG 存至 `avatarImageData`
  - SF Symbol: 8 種預設圖示 (figure.child、face.smiling.inverse、star/heart/moon/sun.circle.fill、sparkles、pawprint.circle.fill)
- **姓名、等級名稱**: 依家長自訂的 `LevelDefinition`
- **生日膠囊**: 有生日顯示「X 歲 Y 個月」(不到 1 歲顯示月數)，沒設定顯示「設定生日」；
  點擊開 wheel DatePicker，即時預覽年齡
- **本週總覽卡片**: 連結至 `WeeklySummaryView` (僅自己的資料)
- **統計區**: 兩排六卡
  - 第一排: 目前星星 / 累積已獲得 / 累積已兌換 (approved redemptions 花費加總)
  - 第二排: 連續天數 / 最長紀錄
- **等級進度條**: 依自訂 levels 計算；顯示「還差 X 星升級為「{next.name}」」
- **徽章收藏**: 4 欄網格，已獲得徽章高亮，未獲得灰色鎖定

### 3.3 家長介面

#### 總覽 Tab

- **左上**: `arrow.left.circle` 登出回身份選擇畫面
- **待審核 banner** (若 > 0): 橘色，點擊切至審核 Tab
- **待處理兌換 banner** (若 > 0): 紫色，點擊切至獎勵 Tab
- **孩子進度卡**: 每個孩子一張卡片
  - 頭像 (支援相簿照片或 SF Symbol) + 名稱 + 等級 + 星星數 + streak 火焰
  - 進度環 + 已通過/待審核/總數
- **本週概況卡**: 完成任務數 + 兌換數，點擊開啟 `WeeklySummaryView` (全家)
- **月曆紀錄卡**: 連結至 `MonthlySummaryView`，支援
  - 月份導航列 (`<` / 月份膠囊 / `>`)
  - 點膠囊跳出年月選擇 sheet (year wheel + month wheel)
  - 顯示該月 approved 任務列表 + approved 兌換列表
  - 下月按鈕在已是當月或未來時 disabled
- **兌換紀錄**: 最近 10 筆全家兌換摘要，右上「全部」連結至 `RedemptionHistoryView`

#### 審核 Tab

- **左上**: `house.fill` 按鈕回到總覽 Tab
- **空狀態**: 「沒有待審核的任務」+ 提示文字
- **待審核區塊**: 每項顯示小孩頭像、任務名、提交時間、星星數
- **操作按鈕**: 退回（紅）/ 部分（橘）/ 通過（綠）；所有 Button 套 `.buttonStyle(.borderless)`
  以避免 List row 共用 tap target 錯按
- **本週已審核區塊**: 過去 7 天內 `.approved`/`.rejected`/`.partial` 任務，
  依 `reviewedAt` 倒序，含狀態膠囊 (通過/退回/部分)
- **退回 Sheet**: 文字輸入退回理由

#### 任務管理 Tab

- **左上**: `house.fill` 按鈕回到總覽 Tab
- **按孩子分組**: 顯示每個孩子的已指派任務（含排程、星星數）
- **範本庫**: 按類別折疊顯示所有範本
- **新增任務**: Sheet 表單
  - 選用現有範本 / 自訂新任務
  - 選擇指派孩子、排程規則

#### 獎勵管理 Tab

- **左上**: `house.fill` 按鈕回到總覽 Tab
- **待處理兌換**: 顯示孩子的兌換請求 + 拒絕/同意按鈕 (套 `.borderless` 避免 row 誤按)
- **獎勵目錄**: 列表顯示所有獎勵 + 星星花費
- **新增獎勵**: Sheet 表單 + 圖示選擇器
  - 花費: TextField 可直接輸入數字 (numberPad) + Stepper 1 星步進微調
  - 範圍 1–9999 星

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
  │     ├── avatarImageData: Data? (外部儲存)
  │     ├── birthDate: Date?
  │     ├── (*) TaskAssignment ──> TaskTemplate
  │     │     └── (*) TaskInstance (每日實例)
  │     ├── (1) StreakRecord
  │     ├── (*) Achievement
  │     └── (*) RewardRedemption
  ├── (*) TaskTemplate
  ├── (*) Reward
  └── (*) LevelDefinition (家長可自訂等級階梯)
```

### 5.2 模型定義

#### Family (家庭)
| 欄位 | 型別 | 說明 |
|------|------|------|
| id | UUID | 主鍵 |
| name | String | 家庭名稱 |
| parentPIN | String | 家長 PIN 的 PBKDF2-SHA256 (100k rounds) 摘要 base64。預設 "0000" 經 hashing 後存入 |
| parentPINSalt | String | base64 16-byte 隨機 salt (1.5(4)+)。舊記錄 (legacy 未加鹽 SHA-256 或 v0.x 明文) 在驗證成功時透明升級 |
| dailyCompletionBonusEnabled | Bool | 是否啟用當日全部完成 bonus (預設 false) |
| dailyCompletionBonusStars | Int | 全部完成時額外加發的星數 (預設 1) |
| createdAt | Date | 建立時間 |
| profiles | [UserProfile] | cascade 刪除 |
| taskTemplates | [TaskTemplate] | cascade 刪除 |
| rewards | [Reward] | cascade 刪除 |
| levelDefinitions | [LevelDefinition] | cascade 刪除 |

#### UserProfile (使用者)
| 欄位 | 型別 | 說明 |
|------|------|------|
| id | UUID | 主鍵 |
| family | Family? | 所屬家庭 |
| name | String | 名稱 |
| role | UserRole | .parent / .child |
| avatarName | String | SF Symbol 名稱 (fallback 頭像) |
| avatarImageData | Data? | `@Attribute(.externalStorage)` 相簿照片 (裁切後 512×512 JPEG)，非 nil 時優先渲染為圓形 |
| birthDate | Date? | 生日；用於計算「X 歲 Y 個月」顯示 |
| totalStarsEarned | Int | 累計獲得星星 (用於等級) |
| currentStars | Int | 目前可用星星 (可消費) |
| assignments | [TaskAssignment] | 指派的任務 |
| streakRecord | StreakRecord? | 連續記錄 |
| achievements | [Achievement] | 已獲得徽章 |
| redemptions | [RewardRedemption] | 兌換記錄 |

**Computed 屬性** (依 `family.levelDefinitions` 動態計算):
- `currentLevelIndex: Int` — 符合當前星星數的最高等級 index
- `levelName: String` — 當前等級名稱
- `levelIcon: String` — 當前等級圖示
- `nextLevelTier: (name, required, icon)?` — 下一階等級資訊 (頂階時為 nil)
- `levelProgress: Double` — 0.0…1.0 當前進度
- `ageYearsMonthsString: String?` — 「X 歲 Y 個月」格式化字串

#### LevelDefinition (家長可自訂等級階梯)
| 欄位 | 型別 | 說明 |
|------|------|------|
| id | UUID | 主鍵 |
| family | Family? | 所屬家庭 |
| order | Int | 0-based 順序；order 0 固定 requiredStars=0 |
| name | String | 等級名稱 |
| requiredStars | Int | 升級所需累計星數 |
| iconName | String | SF Symbol 名稱 |

家庭首次建立時自動 seed 5 階預設值；既有安裝首次啟動透過 `DataSeeder.ensureLevelDefinitions` 補齊 (idempotent)。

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
  └── Services
        ├── TaskSchedulerService      ── 每日任務產生引擎；1.5(4) startOfDay dedup + status-ranked canonical 避免雙裝置產生同日重複 instance
        ├── PointsService             ── 點數計算 + Streak 加成；awardPoints 有 pointsAwarded == 0 guard 防止重複發放
        ├── AchievementService        ── 徽章條件判定
        ├── NotificationService       ── 推播通知 (每日提醒 + 即時通知)
        ├── CloudKitSyncService       ── @Observable @MainActor singleton；CloudKit Public DB FamilySync record 跨 AppleID 同步；tombstone 刪除；wipePrivateZone (private zone 清除)；identifierForVendor-based deviceIdentifier 取代 UIDevice.current.name
        ├── CloudKitSharingService    ── (legacy) SyncDiagnostics 診斷用；1.5(3) 大幅精簡為讀取工具
        └── DataSeeder                ── 首次啟動預設資料 + ensureLevelDefinitions (idempotent)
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
│   ├── Models/                      # 10 個 SwiftData @Model
│   │   ├── Enums.swift              # 所有列舉定義 (LevelInfo 保留作為 fallback)
│   │   ├── Family.swift
│   │   ├── UserProfile.swift        # 含 avatarImageData + level/age computed
│   │   ├── TaskTemplate.swift
│   │   ├── TaskAssignment.swift
│   │   ├── TaskInstance.swift
│   │   ├── Reward.swift
│   │   ├── RewardRedemption.swift
│   │   ├── StreakRecord.swift
│   │   ├── Achievement.swift
│   │   └── LevelDefinition.swift    # 家庭可自訂等級階梯
│   │
│   ├── Views/
│   │   ├── Launch/
│   │   │   ├── ProfilePickerView.swift   # 身份選擇 + 初始化畫面
│   │   │   └── PINEntryView.swift        # PIN 鎖家長入口
│   │   │
│   │   ├── Child/
│   │   │   ├── ChildTabView.swift        # 小孩 3 Tab 容器
│   │   │   ├── TodayView.swift           # 今天任務 + 進度環
│   │   │   ├── RewardShopView.swift      # 獎勵商店 + 兌換
│   │   │   └── MyProfileView.swift       # 我的檔案 + 徽章
│   │   │
│   │   ├── Parent/
│   │   │   ├── ParentTabView.swift       # 家長 5 Tab 容器
│   │   │   ├── DashboardView.swift       # 總覽儀表板
│   │   │   ├── ApprovalQueueView.swift   # 審核佇列
│   │   │   ├── TaskManagementView.swift  # 任務管理 + 新增
│   │   │   ├── RewardManagementView.swift # 獎勵管理 + 新增
│   │   │   └── SettingsView.swift        # 設定 (PIN/通知/小孩管理/家長管理/同步)
│   │   │
│   │   └── Shared/
│   │       ├── AvatarView.swift             # 頭像 (支援 imageData 或 SF Symbol)、星星、進度環、streak
│   │       ├── AvatarPickerGrid.swift       # 共用 SF Symbol 選擇器 + ChildAvatarCatalog
│   │       ├── PhotoCropSheet.swift         # 相簿照片縮放/拖曳/裁切全螢幕 sheet
│   │       ├── RedemptionHistoryView.swift  # 兌換紀錄 (家長看全家 / 小孩看自己)
│   │       ├── WeeklySummaryView.swift      # 本週總覽 (approved 任務 + approved 兌換)
│   │       ├── MonthlySummaryView.swift     # 月曆紀錄 + 年月選擇 sheet
│   │       └── CloudKitSharingView.swift    # UICloudSharingController wrapper
│   │
│   ├── Services/
│   │   ├── TaskSchedulerService.swift    # 每日任務產生引擎 + 雙裝置同日 dedup
│   │   ├── PointsService.swift           # 點數計算 + Streak 加成 + 重複發放 guard
│   │   ├── AchievementService.swift      # 徽章判定引擎
│   │   ├── NotificationService.swift     # 推播通知 (每日提醒 + 即時通知)
│   │   ├── CloudKitSyncService.swift     # Public DB FamilySync + tombstone + private zone wipe
│   │   ├── CloudKitSharingService.swift  # SyncDiagnostics 診斷工具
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

### Phase 2 — 安全與管理強化 (已完成)

- [x] PIN 鎖家長入口 — 進入家長管理需輸入 4 位 PIN 碼，支援變更 PIN
- [x] 推播通知 — 每日任務提醒、任務提交/審核/獎勵兌換即時通知
- [x] 邀請第二位家長 — 設定頁新增第二位家長，共享管理權限
- [x] iPad 支援 — supportedDestinations 包含 iPadOS，自適應佈局
- [x] 兒童改名及刪除 — 設定頁可編輯小孩名稱、頭像，或刪除小孩
- [x] iCloud 多裝置同步 — SwiftData + CloudKit 架構已就緒，開啟 iCloudSyncEnabled 即啟用
- [x] 家長設定頁 — 新增第 5 個 Tab「設定」，整合 PIN/通知/小孩/家長/同步管理

### Phase 3 — 個人化與歷史紀錄 (已完成)

- [x] **Sign in with Apple** 入口 — Onboarding 可用 Apple ID 填家長名稱 (需 `com.apple.developer.applesignin` 權限)
- [x] **相簿頭像** — `PhotosPicker` + 手動縮放 (1–4×) / 拖曳 / Slider 的 `PhotoCropSheet`，以 `UIGraphicsImageRenderer` 輸出 512×512 JPEG 存 `avatarImageData`；所有顯示點 (頭像、設定頁、審核 row) 皆自動優先使用照片
- [x] **小孩生日 + 年齡顯示** — 我的頁面可設定出生年月日，顯示「X 歲 Y 個月」(不到 1 歲顯示月數)
- [x] **家長名稱可修改** — 設定頁家長列點鉛筆進入 `EditParentView`
- [x] **成長等級可自訂** — `LevelDefinition` @Model，家長可在設定頁改名稱/星數/圖示；首次啟動 auto-seed 預設五階梯
- [x] **本週總覽頁** — `WeeklySummaryView` 列出 approved 任務 + approved 兌換 (家長看全家/小孩看自己)
- [x] **月曆紀錄頁** — `MonthlySummaryView` 含年月選擇 sheet、前/下月導航；家長總覽入口
- [x] **審核頁本週已審核區塊** — 通過/退回/部分任務以狀態膠囊呈現
- [x] **兌換紀錄頁** — `RedemptionHistoryView` 含狀態膠囊 (待處理/已兌換/已拒絕)；家長總覽顯示近 10 筆 + 「全部」連結
- [x] **儀表板雙 banner** — 待審核 (橘) 和待處理兌換 (紫) 均可點擊切至對應 Tab
- [x] **我的頁面統計擴充** — 目前/累積獲得/累積兌換 + 連續/最長紀錄
- [x] **今天頁面右上星星可點擊** 跳至獎勵頁
- [x] **獎勵頁本週獲得/兌換列表** — 讓小孩看到星星來源和花費
- [x] **獎勵花費可自由輸入** — TextField + 1 步進 Stepper
- [x] **設定/審核/任務/獎勵四頁左上角** — `house.fill` 切回總覽 (總覽保留登出按鈕)
- [x] **SF Symbol 健全性修正** — 移除 iOS 26 不存在的符號與觸發 `child1` 警告的複合圖示
- [x] **fullScreenCover / sheet race 修正** — PIN / EditParent / PhotoCrop 皆改用 `Identifiable` 包裝或 enum associated value
- [x] **App 名稱改為「點點任務」** — `INFOPLIST_KEY_CFBundleDisplayName` + 相關字串統一更新

### Phase 4 — App Store 上架與安全硬化 (1.5, 已送審)

**1.5(3)** — App Store 送審準備 (2026-04-16)
- [x] 刪除所有家庭資料流程 (App Store 5.1.1 compliance)
- [x] PrivacyInfo.xcprivacy 反映 PhotosPicker / NSUserDefaults / SwiftData file timestamp 使用
- [x] 補 CFBundleIconName top-level key (否則 ASC 顯示空白 icon)
- [x] 7 張 screenshot × iPhone 6.9" + iPad 13" Pro M5 尺寸

**1.5(4)** — Critical/High 修復 (2026-04-17 送 App Store Review)

資安與資料完整性：
- [x] `deleteAllData`: eager-clear `familyCode` → `await syncService.markRemoteAsDeleted` → `await wipePrivateZone` → local SwiftData 刪除 → logout。修掉「刪除後背景 `syncNow` 會把舊 snapshot 推回雲端」的 race
- [x] `CloudKitSyncService.wipePrivateZone()` 刪除 `com.apple.coredata.cloudkit.zone` 以清除跨裝置殘留的照片與 PIN hash
- [x] `upload()` 加 `familyCode == code` 反向守門，防止 teardown 過程中資料復活
- [x] Join 家庭流程不再硬寫 `parentPIN: "0000"`，改為繼承 snapshot 的 PIN hash + salt (`FamilySnapshotData.parentPINHash/parentPINSalt` 新增欄位)
- [x] PIN lockout 狀態 (`attempts` / `lockedUntilEpoch` / `isPermanentlyLocked`) 改用 `@AppStorage` 持久化，避免關掉 sheet 重開就重置的暴力破解窗口
- [x] PIN 雜湊改 PBKDF2-SHA256 100k rounds + 16-byte random salt；legacy 未加鹽 SHA-256 / 明文在驗證成功時透明升級

可靠性：
- [x] `CloudKitSyncService.deviceIdentifier` 改用 `UIDevice.current.identifierForVendor` 一次性寫入 `UserDefaults`，取代 iOS 16+ 回傳 generic "iPhone" 導致跨裝置同步失敗的 `UIDevice.current.name`
- [x] `EditAssignmentView`: 改難度前偵測 `template.assignments.count > 1`，共用時 clone 新 `TaskTemplate` 再改，避免污染其他孩子的點數設定
- [x] `PointsService.awardPoints`: `guard instance.pointsAwarded == 0` 防止重複發放
- [x] `ApprovalQueueView.rejectTask`: `guard task.status == .submitted` 與 approve/partial 對齊
- [x] `TaskSchedulerService.generateTodaysTasks`: 改用 `Calendar.current.isDate(_:, inSameDayAs:)` + status ranked canonical，跨裝置同時產生同日 instance 時只保留審核進度最高者，避免雙發放

上架相關：
- [x] 補 `aps-environment: development` entitlement (CloudKit silent push；Release Archive 時 Xcode 自動改為 production)
- [x] 移除無效的 `applinks:www.icloud.com` associated-domain (code 未使用)
- [x] `CURRENT_PROJECT_VERSION` 3 → 4
- [x] App Store Review 1.5(4) 已送出 (Waiting for Review, 預計 24-48h)
- [x] Age Ratings 全 NONE → 評級 4+
- [x] Pricing: Free, 175 countries/regions
- [ ] Distribution profile 在 Push Notifications 啟用後需重新抓 (已於 1.5(4) 打包時自動完成)

### Phase 5 — 遊戲化與智慧 (規劃中)

- [ ] 拍照證明功能 (TaskInstance.proofPhotoPath 欄位已保留)
- [ ] 10 個成就徽章判定邏輯 + 動畫解鎖
- [ ] Streak 加成視覺提示
- [ ] 兄妹週排行榜（友善比較）
- [ ] 慶祝動畫強化 (confetti, level up)
- [ ] iOS Widget (今日進度)
- [ ] AI 任務建議（根據完成率推薦難度調整）
- [ ] 週/月趨勢分析圖表 (Swift Charts)
- [ ] PDF 成績報告匯出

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
| App Name | 點點任務 |
| Bundle ID | `com.austinweng.KidHabitTracker` |
| Team ID | `4LBU4C8HPU` |
| Deployment Target | iOS 17.0 |
| Supported Platforms | iPhone, iPad |
| Swift Version | 6.0 |
| Xcode | 26.4+ |
| Version | 1.5 (Build 4); 已送 App Store Review (2026-04-17) |
| iCloud Container | `iCloud.com.austinweng.KidHabitTracker` |
| Entitlements | iCloud Services (CloudKit), iCloud Container, **aps-environment** (CloudKit silent push，1.5(4) 新增)。Associated Domains 與 Sign in with Apple 已於 1.5(4) 移除，未來若需要再加回 |
| External Dependencies | 無 (純原生 SDK) |

### D. App Store 上架前檢查 (Pre-submission Checklist)

1.5(4) 送審狀態：
- [x] App Icon 1024×1024 已就位 (`Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png`)
- [x] `CFBundleIconName = AppIcon` top-level key 已補上（否則 ASC 顯示空白 icon）
- [x] 螢幕截圖 (iPhone 6.9"、iPad 13" Pro M5) 各 7 張已上傳
- [x] 版本號 1.5 / Build 4 在 `project.yml` 已設定
- [x] 隱私權政策 URL 有效 (`SettingsView.privacyPolicyURL` → privacypolicies.com 託管)
- [x] `PrivacyInfo.xcprivacy` 反映實際資料使用 (PhotosPicker、UserDefaults、SwiftData file timestamp)
- [x] Apple Developer Portal 已啟用 CloudKit、Push Notifications capability
- [x] 刪除所有家庭資料 flow (App Store 5.1.1 compliance)
- [x] Age Ratings 問卷 (4+)
- [x] Pricing (Free) 175 國家/地區
- [x] App Store Connect 已送 Review (Waiting for Review, 2026-04-17)

仍有待辦：
- [ ] CloudKit Dashboard 把 Development schema deploy 到 Production
- [ ] TestFlight Beta App Review (1.5(3) 還在 Waiting for Review；通過後 1.5(4) 可直接用)
- [ ] Export Compliance 文件 (`ITSAppUsesNonExemptEncryption` = YES with exemption，需在 ASC 回答)
