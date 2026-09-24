# 點點任務 1.17 雙風格實作規格：B 糖果貼紙 × C 清爽繪本

> 版本：2026-09-19 初稿（Austin 決定兩種風格都支援，每個人各自切換）
> 設計稿：Claude Design 畫布 https://claude.ai/artifact/Jz1d8jVgpqaqNZHyiNA4go（B／C 各五張：誰在使用？、今天、獎勵商店、我的、家長總覽）。獎勵商店的星星數已對齊 App 規則：申請兌換當下扣星（PointsService.swift:66），家長拒絕時退回（RewardManagementView.swift:159）。
> 設計正本：`design_canvas/project/` 的 `B-{picker,today,rewards,me,parent}.dc.html` 與 `C-{picker,today,rewards,me,parent}.dc.html`（共 10 張，390×844）。
> 程式正本：`KidHabitTracker/Utilities/{DoodleTheme,ColorTheme,FontTheme,ParentUIStyle}.swift`、`Views/Doodle/*.swift`。
> 本文件的所有 hex 值都直接取自 10 張設計稿；標「推導」的是設計稿沒畫到、依同一規則補齊的值（主要是綠色與紫色主題在 B 的深色環、C 的淡描邊）。
> **2026-09-25 更新（Austin 2026-09-24 定案：1.16 的「手繪塗鴉」加回來當第四種風格）**：家長四選一（手繪塗鴉、糖果貼紙、清爽繪本、經典簡約），小孩三選一（手繪塗鴉、糖果貼紙、清爽繪本）。所有人沒選過時預設手繪塗鴉（升級與全新安裝都是，不做升級偵測）；1.16 家長選過經典簡約的升級後維持經典簡約。手繪塗鴉一律照 1.16 原樣（走 1.17 本來就保留的 1.16 手繪 A 畫法，元件用 `isLegacyLook` 判斷），唯一的文字例外是主題色名稱四種風格統一（「主題顏色」、粉紅／藍色／綠色／紫色）。§1–§3 仍是 B／C 兩種新風格的規格（§3 的「現行」欄就是手繪塗鴉的畫法）；結論摘要、§4、§5 已改成四種風格。實作在分支 `claude/1.17-doodle` 的 2324f83～30cb237。

## 結論摘要

1. **最省工的路線是「先換 token，再換元件，最後補手寫畫面」**：`theme.ink` 在 45 個檔案出現 310 次、`doodleCardStyle` 60 次、`parentFont/parentInk` 600 多次，只要讓 `DoodleTheme` 依「風格×顏色」回傳新色票，再改 `DoodleCard`／`DoodleButtonStyle` 等約 20 個共用元件的畫法，就能覆蓋八成畫面。
2. **四種風格並存，不是取代**：B／C 是新增的選項，1.8 的「經典簡約」保留（Austin 2026-09-20 確認，1.8 承諾給不愛可愛風的家長），1.16 的「手繪塗鴉 A」也保留、照 1.16 原樣（Austin 2026-09-24 定案；原本的規劃是用 B／C 取代它）。家長四選一：手繪塗鴉、糖果貼紙、清爽繪本、經典簡約；小孩三選一：手繪塗鴉、糖果貼紙、清爽繪本（經典簡約只給家長）。
3. **風格和顏色都存在每個人自己的 UserDefaults key**（沿用 `doodlePalette.<ownerID>` 的做法），新增 `visualStyle.<ownerID>`；沒存過值時**所有人預設手繪塗鴉**（小孩、家長、選人畫面都是，升級與全新安裝一樣，不做升級偵測）；1.16 家長選過經典簡約的升級後維持經典簡約。規則與升級對照表見 §4.1、§4.5。
4. **必須個別改的手寫樣式集中在 5 個畫面**（B／C 用；手繪塗鴉照 1.16 原樣，這些手寫樣式原封保留）：TodayView 的任務卡（含已完成的 0.65 半透明遮罩）、RewardShopView 的獎勵卡（買不起的 0.55 半透明）、MyProfileView 的 6 張系統白卡、ProfilePickerView 的選人卡、DashboardView 的小孩進度卡（要改用各小孩自己的顏色）。

```
                 ┌──────────── 每個人自己的設定（UserDefaults）────────────┐
                 │ doodlePalette.<id> = pink|blue|green|purple  （既有）    │
                 │ visualStyle.<id> = doodle|candy|storybook|classic（新增）│
                 └───────────────────────────┬──────────────────────────────┘
                                             │ ThemeManager.bind(ownerID, role)
                                             ▼
             DoodleThemeHost ── .environment(\.visualStyle, style)
                             ── .environment(\.doodleTheme, DoodleTheme.resolve(style, palette))
                             ── .environment(\.styleTokens, StyleTokens.resolve(style, palette))
                                             │
             ┌───────────────────────────────┼───────────────────────────────┐
             ▼                               ▼                               ▼
     共用元件（DoodleCard、           舊呼叫端讀 theme.ink /           家長端 ParentTabView
     DoodleButtonStyle、Pill…）      Color.doodleInk：自動拿到         style == .classic 時注入
     依 visualStyle 分支畫法          新墨色、新底色（第 0 批）          \.parentUIStyle = .classic
```

四種風格怎麼分到三種畫法（1.17 新畫法、1.16 手繪 A、1.8 原生）見 §4.5 的分支圖：手繪塗鴉走 1.16 手繪 A，`DoodleTheme` 回 1.16 色票，上圖「自動拿到新墨色」只發生在 B／C。

---

## 1. 色票 token 表

對比值一律以 WCAG 2.x 相對亮度計算（`scratchpad/cr2.py`）。判準：一般文字 ≥ 4.5；粗體 18.7px 以上或 24px 以上的大字 ≥ 3.0；圖示、描邊、進度環等非文字圖形 ≥ 3.0。App 固定淺色模式（`project.yml:67 UIUserInterfaceStyle: Light`），不需要暗色版。

### 1.1 B 糖果貼紙：共用中性色與語意色（不隨主題色變）

| token | hex | 用途 | 對比 |
|---|---|---|---|
| `bg` | `#EAF6FF` | 全頁淺天空藍底 | 墨色字 12.98 |
| `bgSparkles` | `#FFE066` `#FF9EC4` `#7FD8FF` `#9BE38F` `#C9B6FF`，白描邊 1.5–2 | 散落小星星（2 顆五角星）與小圓點（4 顆，半徑 3.5–5） | 裝飾，不計 |
| `surface` | `#FFFFFF` | 待完成任務卡、頂列圓鈕、分頁列、白色小膠囊 | — |
| `ink` | `#1F2A44` | 主要文字、圖示描線、星星外框 | 白底 14.26；天空藍底 12.98；所有糖果色底 ≥ 7.43 |
| `inkSoft` | `#4A5578` | 次要文字（副標、分頁未選） | 白底 7.34；天空藍底 6.68；**粉 `#FF9EC4` 底只有 3.82，糖果色卡片上一律改用 `ink`** |
| `inkOnYellow` | `#3A3F55` | 黃色卡片上的次要字 | 黃底 7.97 |
| `stickerBorder` | `#FFFFFF` | 所有糖果色卡片的 4px 白邊 | 和底色對比 1.10，靠柔影界定邊界，這是設計本意 |
| `inkButton` | 底 `#1F2A44`、字 `#FFFFFF`、圖示 `#FFE066` | 「家長管理」「去審核」等深色主按鈕 | 白字 14.26；黃圖示 10.93 |
| `yellow` | `#FFE066` | 星星數膠囊、區塊標題下的粗塗痕（7px）、家長端「待審核」橫幅、選人標題貼紙 | 墨色字 10.93 |
| `orange` | `#FFC98A` | 約定橫幅、「用掉」星星格、成長紀錄入口 | 墨色字 9.49 |
| `starFill` / `starStroke` | `#FFB800` / `#1F2A44` 1.6px | 星星圖示（黃膠囊上仍可辨識，靠墨色外框） | 外框對黃底 10.93 |
| `mascotFill` | `#FFE066`＋白色 7px 外描邊＋`drop-shadow(0 4–6 6–10 rgba(230,170,0,0.35))`，臉頰 `#FF9EC4` | 星寶 | — |
| `done` | 卡片底 `#9BE38F`、徽章白底、勾 `#1F7A3A` 3.6px、徽章旋轉 −8°／+6° 交錯 | 已完成任務 | 墨色字對綠底 9.35；勾對白底 5.38 |
| `review` | 卡片底 `#7FD8FF`、白色沙漏徽章（沙 `#FFE066`） | 審核中任務、已申請獎勵 | 墨色字 8.94 |
| `reviewPill` | 底 `#D4F1FF`、3px 白色虛線框 | 獎勵卡上的「等爸媽確認」 | 墨色字 12.10 |
| `danger` | 徽章 `#C4245B`＋白字；按鈕底 `#FFE0EC`＋字 `#A3173F` | 未讀數字徽章、刪除按鈕 | 白字 5.60；紅字 6.22 |
| `keep` | 底 `#9BE38F`＋墨色字 | 「保留」等正向次要按鈕 | 9.35 |

### 1.2 B 糖果貼紙：四個主題色

「糖果色」是卡片填色；「深環」是進度環與進度條的前景；「淡色」是進度環軌道與小膠囊底；「影色」是帶色柔影的 RGB（透明度見 2.3）。

| token | 粉 pink | 藍 blue | 綠 green | 紫 purple | 用途 |
|---|---|---|---|---|---|
| `candy` | `#FF9EC4` | `#7FD8FF` | `#9BE38F` | `#C9B6FF` | 進度卡、個人卡、選人卡、完成按鈕、分頁列選中底 |
| 墨色字對 `candy` | 7.43 | 8.94 | 9.35 | 7.89 | 全部通過 AA |
| `ringStrong` | `#E0337A` | `#1E88D0` | `#2E8B3E`（推導） | `#7A4FE0` | 進度環／進度條前景 |
| `ringTrack` | `#FFE0EC` | `#D6F1FF` | `#D6F5CF`（推導） | `#EDE6FF` | 進度環軌道、「賺回星星」小膠囊底、換頭像圓底 |
| `ringStrong` 對 `ringTrack` | 3.48 | 3.26 | 3.65 | 4.32 | 非文字 ≥ 3.0，全部通過 |
| `shadowRGB` | `255,100,160` | `30,150,220` | `70,170,60` | `120,90,220` | 糖果卡帶色柔影 |
| `categoryTint`（任務圖示圓） | 學業 `#D6F1FF`、家事 `#FFF1B8`、衛生 `#D6F5CF`、運動 `#FFE0EC`、品格 `#EDE6FF` | ← 不隨主題色變 | | | 待完成任務卡的 46pt 圖示圓；圖示用 `ink`（對比全 ≥ 11.6） |

B 的狀態色刻意固定（已完成＝萊姆綠、審核中＝天空藍），不跟主題色走。綠色主題的小孩「完成按鈕」和「已完成卡」同色、藍色主題的「進度卡」和「審核中卡」同色，所以**狀態一定要同時靠徽章圖形與文字區分**（白底勾勾徽章＋「完成了！」、沙漏徽章＋「審核中…」），不能只靠顏色。

### 1.3 C 清爽繪本：共用中性色與語意色

| token | hex | 用途 | 對比 |
|---|---|---|---|
| `bg` | `#FFFFFF` | 全頁白底 | — |
| `warmGray` | `#F6F3EE` | 選人頁與家長頁頂部色帶、年齡膠囊、「保留」按鈕、顏色選擇區底、分頁列選中（家長） | 次要字 5.23；墨色字 13.44 |
| `border` | `#ECE6DC` | 卡片、列、圓鈕、分頁列頂線的 1.5px 描邊 | 對白 1.24（裝飾性邊界，靠柔影補足） |
| `ink` | `#2B2438` | 主要文字、深色主按鈕底 | 白底 14.87 |
| `inkSoft` | `#6B6275` | 次要文字、分頁未選 | 白底 5.79；暖灰 5.23；四種主題淡底都 ≥ 4.95 |
| `inkButton` | 底 `#2B2438`、字 `#FFFFFF`、圖示 `#FFC83D` | 「家長管理」「去審核」 | 14.87 |
| `highlighter` | `#FFE08A` | 大標題後方的螢光筆塗痕（h1） | 裝飾 |
| `star` | 填色＝描邊＝`#FFB930`（2–2.4px 圓角） | 星星圖示 | 對白 1.72，**只能當裝飾，旁邊一定要有數字** |
| `starPill` | 底 `#FFFFFF`／`#FFF4D6`、邊 `#FBE2A6`、字 `#8A5A00` | 星星數膠囊、獎勵價格標 | 字對白 5.93；對淡黃 5.41 |
| `mascot` | 本體 `#FFC83D`，同色 14px 圓角粗描邊（無墨線），臉頰 `#FF8FA8` 70% | 星寶（C 唯一保留手繪感的角色） | — |
| `review` | 卡片白底＋1.5px **虛線** `#F2C766`；徽章底 `#FFF4D6`、沙漏 `#9A6700`；膠囊「審核中…」字 `#8A5A00` | 審核中任務、已申請獎勵 | 沙漏對淡黃 4.44；字 5.41 |
| `agreement` | 底 `#FFF7E3`、邊 `#FBE2A6`、主字 `#2B2438`、副字 `#6B5A3A`、扣星 `#A0421A` | 約定橫幅、家長「待審核」提醒、已申請獎勵橫幅 | 副字 6.25；扣星 5.98 |
| `streak` | 邊 `#FFD9C4`、火焰 `#FF7A3D`＋內焰 `#FFC83D`、數字與字 `#B4471A` | 連續天數方塊 | 字 5.44 |
| `earn` / `spend` | 賺到：底 `#E2F7F1`、字 `#0E7C66`；用掉：底 `#FFF1E3`、字 `#A0421A` | 本週星星收支 | 4.59／5.76 |
| `danger` | 徽章 `#C92F55`＋白字；按鈕底 `#FFEDF1`、邊 `#FFD0DA`、字 `#B0254A` | 未讀數字、刪除 | 白字 5.22；紅字 5.81 |

### 1.4 C 清爽繪本：四個主題色（每色三種深淺＋三種淡色）

| token | 粉 pink | 藍 blue | 綠 green | 紫 purple | 用途 |
|---|---|---|---|---|---|
| `vivid`（鮮明） | `#FF6B8B` | `#3D8BFF` | `#2EC4A0` | `#9B6BFF` | 進度環前景、標題波浪底線（3.5px）、分段進度條、小裝飾 |
| `vivid` 對白 | 2.72 | 3.31 | 2.21 | 3.53 | **粉與綠低於 3.0，只能用在旁邊有數字的圖形上（進度環中央一定寫百分比）** |
| `button`（按鈕） | `#E8486F` | `#2F6FD6` | `#12917A` | `#7A4FE0` | 已完成實心勾勾圓、外框按鈕的 2.5px 框、選中框、圖示 |
| `button` 上白字 | 3.76 | 4.81 | 3.92 | 5.22 | **粉與綠不可放白色小字**；白色勾勾圖示（非文字）可用 |
| `text`（文字） | `#C92F55` | `#1F63CC` | `#0E7C66` | `#6B3FD6` | 「完成了！」「我要換」按鈕字、分頁列選中字、強調數字 |
| `text` 對白／對 `tint` | 5.22／4.63 | 5.65／4.93 | 5.13／4.59 | 6.35／5.43 | 全部通過 AA |
| `tint`（淡底） | `#FFEDF1` | `#E7F0FF` | `#E2F7F1` | `#F1EAFF` | 已完成任務卡底、選人卡頭像框、獎勵圖示框、分頁列選中底 |
| `tintBorder`（淡描邊） | `#FFD0DA` | `#CFE0FF`（推導） | `#BDEBDD` | `#DCCCFF` | 已完成任務卡的 1.5px 邊 |
| `track`（軌道） | `#FFE1E8` | `#DCE8FF` | `#D3F2E8`（推導） | `#EDE6FF`（推導） | 進度環軌道、分段條未完成格 |
| `hero`（頂部色帶） | `#FFF3F5` | `#F2F7FF`（推導） | `#EFFAF6`（推導） | `#F7F3FF`（推導） | 小孩頁頂部 196–236pt 高、下緣圓角 36 的色帶；家長與選人頁固定用 `warmGray` |
| `shadowRGB` | `232,72,111` | `47,111,214` | `18,145,122` | `122,79,224` | 外框按鈕與實心勾勾的帶色柔影 |
| `categoryIcon`（任務圖示圓 底／線） | 學業 `#E7F0FF`/`#1F63CC`、家事 `#FFF1E3`/`#B4471A`、衛生 `#E2F7F1`/`#0E7C66`、運動 `#FFEDF1`/`#C92F55`、品格 `#F1EAFF`/`#6B3FD6` | ← 不隨主題色變 | | | 待完成任務卡的 46pt 圖示圓（對比 4.59–4.93） |

C 的已完成狀態跟主題色走（主題 `tint` 底＋`tintBorder` 邊＋`button` 色實心勾勾＋`text` 色「完成了！」），審核中固定暖黃虛線，待完成是白卡＋`button` 色外框勾勾鈕。三態靠「底色＋框線樣式（實線／虛線）＋徽章圖形」區分。

### 1.5 兩種風格的元件級 token 對照

| 元件 | B 糖果貼紙 | C 清爽繪本 |
|---|---|---|
| 背景 | `#EAF6FF`＋散落星點 | `#FFFFFF`＋頂部色帶（小孩 `hero`、家長與選人 `warmGray`） |
| 卡片 | 填 `candy` 或白，4px 白邊，帶色柔影 | 白底，1.5px `#ECE6DC`，中性柔影 |
| 主要文字／次要文字 | `#1F2A44`／`#4A5578` | `#2B2438`／`#6B6275` |
| 主要按鈕 | 深墨膠囊 `#1F2A44`＋白字＋3–4px 白邊；或白色膠囊＋墨色字放在糖果卡上 | 深墨 `#2B2438`＋白字；或白底＋2.5px `button` 框＋`text` 字 |
| 完成（打勾）按鈕 | 52pt 圓，`candy` 填色＋4px 白邊＋墨色勾 3.4px | 52pt 圓，白底＋2.5px `button` 框＋`button` 色勾 3.2px |
| 已完成 | 整張 `#9BE38F`＋白色勾勾徽章（綠勾） | 主題 `tint` 底＋`tintBorder` 邊＋`button` 實心圓白勾，右上角小星星 |
| 待完成 | 白卡＋類別淡色圖示圓 | 白卡＋類別淡色圖示圓 |
| 審核中 | 整張 `#7FD8FF`＋白色沙漏徽章 | 白卡＋暖黃虛線框＋淡黃沙漏徽章＋淡黃「審核中…」膠囊 |
| 星星 | `#FFB800` 填＋墨色 1.6px 外框 | `#FFB930` 同色圓角填描 |
| 進度環 | 白色圓盤（r36）上畫 9px 環：`ringTrack`＋`ringStrong` | 無圓盤，11px 環：`track`＋`vivid`；卡內再加一列 8px 分段條 |
| 膠囊 | 白底、無框、墨色字 14px/700 | 暖灰或淡色底、無框、次要字 13px/700 |
| 分頁列 | 浮動白色圓角條（左右 16、底 24、高 72、圓角 28），選中項 `candy` 底圓角 20 | 貼底白條（高 86 含安全區、頂線 1.5px `#ECE6DC`），選中項 `tint` 底圓角 18＋`button` 圖示＋`text` 字；家長端選中用 `warmGray`＋墨色 |
| 危險色 | `#C4245B`（徽章）、`#A3173F` on `#FFE0EC`（按鈕） | `#C92F55`（徽章）、`#B0254A` on `#FFEDF1`（按鈕） |

---

## 2. 形狀、描邊、陰影、間距、字型規格

### 2.1 圓角（pt）

| 元素 | B | C |
|---|---|---|
| 大卡（進度卡、個人卡、選人卡、家長進度卡） | 26–28 | 24（選人卡 26，內頭像框 20） |
| 任務列、獎勵卡 | 24／26 | 22／24 |
| 橫幅（約定、待審核、兌換狀態） | 22–24 | 20–22 |
| 小格（本週收支格、確認按鈕） | 18 | 16 |
| 圓鈕、膠囊、星星數 | 999（全圓） | 999 或高度一半 |
| 分頁列／分頁選中項 | 28／20 | 無外框／18 |
| 標題貼紙（選人「誰在使用？」） | 18，旋轉 −2° | 無貼紙，改螢光筆塗痕 |
| 頂部色帶下緣 | — | 36（選人頁 40） |

新 `DoodleTokens` 建議：`cardRadiusLg 28/24`、`cardRadius 24/22`、`bannerRadius 22/20`、`tileRadius 18/16`、`tabItemRadius 20/18`（斜線前 B、後 C）。

### 2.2 描邊

| 用途 | B | C |
|---|---|---|
| 卡片 | 4px `#FFFFFF`（實線） | 1.5px `#ECE6DC` |
| 小元件（星星膠囊、深色按鈕、確認按鈕） | 3px `#FFFFFF` | 無，或 1.5px 對應淡邊 |
| 選中狀態 | 4px `#1F2A44` 取代白邊；顏色圓點用 `0 0 0 3px #1F2A44` 外環 | 2.5px `button`；顏色圓點用 `0 0 0 3px 底色, 0 0 0 5.5px #2B2438` 雙環 |
| 審核中 | 3px 白色虛線（獎勵卡的等待膠囊） | 1.5px `#F2C766` 虛線（整張卡） |
| 外框按鈕 | — | 2.5px `button` |
| 圖示描線 | 2–2.4px `ink`；勾勾 3.4–3.6px | 2–2.2px `text` 或 `button`；勾勾 3.2–3.4px |

### 2.3 陰影（CSS `offset-x offset-y blur color`；SwiftUI `.shadow(color:radius:x:y:)` 的 radius 約等於 CSS blur 的一半）

| 用途 | B | C |
|---|---|---|
| 大糖果卡 | `0 10 20 rgba(shadowRGB,0.30)` → radius 10, y 10 | `0 8 20 rgba(43,36,56,0.06)` → radius 10, y 8（選人、獎勵卡 0.07） |
| 任務列／白卡 | 糖果列 `0 8 18 rgba(shadowRGB,0.26–0.28)`；白列 `0 8 18 rgba(40,120,200,0.14)` | `0 6 16 rgba(43,36,56,0.06)`；已完成與審核中列**不加陰影** |
| 圓鈕、頂列按鈕 | `0 6 14 rgba(40,120,200,0.16)` | `0 4 10 rgba(43,36,56,0.06)` |
| 星星數膠囊 | `0 6 14 rgba(230,170,0,0.30)` | `0 4 10 rgba(43,36,56,0.06)` |
| 完成（打勾）按鈕 | `0 6 12 rgba(shadowRGB,0.40)` | 外框：`0 4 10 rgba(shadowRGB,0.18)`；實心：`0.30` |
| 深色主按鈕 | `0 10 20 rgba(31,42,68,0.22)` | `0 8 18 rgba(43,36,56,0.22)` |
| 分頁列 | `0 10 24 rgba(40,120,200,0.20)` | 無陰影，只有頂線 |

兩種風格都**不再使用**現行的「墨色硬陰影（offset 3,5 實心複製形狀）」與卡片旋轉（`tilt`）。B 只保留三種小角度：星寶 −6°～−8°、已完成徽章 −8°／+6° 交錯、選人標題貼紙 −2°。C 完全不旋轉。

### 2.4 間距與尺寸（pt）

| 項目 | B | C |
|---|---|---|
| 頁面左右邊距 | 20 | 20 |
| 區塊垂直間距 | 12（選人頁 18） | 14（選人頁 18） |
| 格狀間距 | 12–14 | 12–14 |
| 卡片內距 | 10–16（進度卡 0 16 0 10） | 12–18（進度卡 14 18） |
| 任務列高度 | 70 | 72 |
| 任務圖示圓 | 46 | 46 |
| 完成按鈕／狀態徽章 | 52／44 | 52／44 |
| 頂列圓鈕 | 48 | 44 |
| 星星數膠囊高度 | 44 | 40 |
| 進度環 | 今天頁 76（viewBox 84，r31，線寬 9）；家長卡 64 | 今天頁 80（r33，線寬 11）；家長卡 64 |
| 分頁列 | 高 72，浮動，左右 16、底 24 | 高 86（含 22 安全區），貼底 |
| 最小點擊範圍 | 44×44（圖示選擇格、約定原因貼紙在第 2、5 批驗收後補齊，見 §3.1 末的驗收修正註） | 44×44 |

> 頂列圓鈕的實作註（第 2 批，2026-09-23 實測 iOS 26.5）：`DoodleNavCircleButton` 放在**內容區**（呼叫端傳 `hitSize`）時照上表 B 48、C 44。放在**導覽列**時兩種風格都是 44：iOS 26 起系統替每個導覽列按鈕墊一顆 44pt 的 Liquid Glass 圓，元件只畫墨色圖示、讓那顆玻璃圓當圓鈕本體——自己再畫白圓會變成「玻璃圓裡再一顆白圓」，畫到 44pt 以上玻璃又會被撐成橫向膠囊。iOS 17–25 沒有玻璃，元件自己畫 44pt 白圓（C 加 1.5pt 邊）。導覽列按鈕的容器會把柔影切成方角，所以導覽列版不加柔影。B 設計稿的 48pt 是自訂頂列（不是系統導覽列）的尺寸。

### 2.5 字型與字級

設計稿字型堆疊是 `Zen Maru Gothic`（中文標題與內文，字重 700／900）＋`Fredoka`（數字，600／700）。App 實際限制：

- Bundle 只有 `ZenMaruGothic-Medium`／`-Bold`，沒有 Black（900）；而且 `FontTheme.swift:34-38` 已記錄 Zen Maru **缺 35 個繁體中文專用字**，不能當繁中主字型。
- 建議：中文一律用 `.system(size:, weight: .heavy｜.bold, design: .rounded)`（繁中會落到 PingFang TC，粗細接近設計稿的 900／700）；數字與 `2 / 6`、`+23`、`42` 等一律用 `Fredoka-Bold`（fallback SF Rounded）；日文介面維持現行 `japaneseCounterpart` 規則。
- B／C 都**不再使用** Gaegu（手寫）與 Caveat（塗鴉）字型；手寫感在 C 只留給星寶、螢光筆塗痕與波浪底線。

| 角色 | B 字級／字重 | C 字級／字重 | 新 helper 建議 |
|---|---|---|---|
| 頁面大標 h1 | 24–28（選人 30）／900 | 26（家長 30、選人 34）／900 | `.styleDisplay(size)` |
| 區塊標題 h2 | 21／900＋黃色 7px 塗痕 | 20／900＋`vivid` 3.5px 波浪底線（家長端用墨色） | `.styleHeadline(size)` |
| 卡片標題（任務名） | 18／900 | 17／900 | `.styleTitle(size)` |
| 獎勵名、橫幅標題 | 17／900 | 15–16／900 | 同上 |
| 內文、副標 | 15／700 | 14／700 | `.styleBody(size)` |
| 次要說明 | 13–14／700 | 12.5–13／700 | `.styleCaption(size)` |
| 分頁列文字 | 13（選中 900） | 12（選中 900） | — |
| 數字 | Fredoka 17–24／700 | Fredoka 17–24／600–700 | `.styleNumber(size)` |

現行 `ParentFontSpec`（`ParentUIStyle.swift:90-160`）的 `doodleFont` 分支改為上表的 B／C 字型，`classicFont` 分支不動；這樣家長頁 316 個 `.parentFont(...)` 呼叫端不必逐一修改。（實作與 2026-09-24 定案後：`doodleFont` 保留給手繪塗鴉與 ParentTabView 之外的經典簡約，維持 1.16 手寫字；B／C 另走 `styleFont(_:)`，見 `Utilities/ParentUIStyle.swift:224-230`。）

---

## 3. 元件對照（現有元件在兩種風格下怎麼畫）

「現行」指 1.16 的手繪 A 風格（墨線＋硬陰影＋格線紙）。所有元件新增讀取 `@Environment(\.visualStyle)`；家長端 `parentUIStyle == .classic` 的分支原封不動保留。**2026-09-24 定案後，「現行」這一欄就是第四種風格「手繪塗鴉」的畫法**：照 1.16 原樣保留，元件用 `isLegacyLook`（手繪塗鴉，或 ParentTabView 之外的經典簡約）判斷要不要走它（§4.5）；下表的 B／C 兩欄只在糖果貼紙、清爽繪本生效。

| 元件（檔案:行號） | 現行 | B 糖果貼紙 | C 清爽繪本 |
|---|---|---|---|
| `DoodleCard`（`Views/Doodle/DoodleCard.swift:5-35`）與 `doodleCardStyle`（`:44-101`） | `paper` 底＋3px 墨框＋墨色硬陰影＋旋轉 | `background ?? surface`；4px 白邊（`strokeBorder`）；帶色柔影（色取自填色：糖果色用該色 `shadowRGB`，白卡用 `40,120,200`）；忽略 `tilt` | 白底（或呼叫端傳入的 `tint`）；1.5px `#ECE6DC`；中性柔影；忽略 `tilt` |
| `DoodleButtonStyle`（`Views/Doodle/DoodleButton.swift:12-104`） | 色塊＋墨框＋硬陰影、按下時位移 | `.primary`＝`candy` 膠囊＋3px 白邊＋墨字；`.darkInk`＝`#1F2A44` 膠囊＋白字＋黃圖示；`.ghost`＝白膠囊＋墨字；`.danger`＝`#FFE0EC`＋`#A3173F`；按下改縮放 0.96 | `.primary`＝白底＋2.5px `button` 框＋`text` 字；`.darkInk`＝`#2B2438`＋白字；`.ghost`＝`warmGray`＋1.5px 邊；`.danger`＝`#FFEDF1`＋`#FFD0DA` 邊＋`#B0254A`；按下改縮放 0.97 |
| `DoodleBackground`（`DoodleBackground.swift:5-34`）、`DoodleAtmosphere`（`:50-59`）、`FloatingDoodles`（`FloatingDoodles.swift:6-60`） | 三團放射漸層＋漂浮大星星、虛線圈、塗鴉線 | `#EAF6FF` 純色＋固定位置 6 個小星點（不旋轉動畫） | 白底＋頂部 `hero` 色帶（下緣圓角 36）＋最多 4 個小點；不要漂浮大星星 |
| `DoodlePaperBackground`（`ParentDoodleComponents.swift:25-40`）＋`RuledPaperBackground`（`DoodleDecor.swift:7`） | `paper`＋藍色格線 | `#EAF6FF`＋星點，**拿掉格線** | 白底＋頂部 `warmGray` 色帶（高 250、圓角 36），**拿掉格線** |
| `DoodleProgressRing`（`DoodleProgressRing.swift:5-44`） | 墨色 15% 軌道＋黃環＋墨色細線 | 白圓盤＋`ringTrack` 軌道＋`ringStrong` 環（線寬 = size×0.107），中央 Fredoka 百分比＋「今日」 | `track` 軌道＋`vivid` 環（線寬 = size×0.1375），無圓盤、無墨線；滿 100% 時保留光暈 |
| `StarBadge`（`StarBadge.swift:4-38`，目前 0 個呼叫端） | 黃膠囊＋墨框＋硬陰影 | 改寫成頂列「星星數膠囊」：`#FFE066` 底、3px 白邊、黃色柔影、Fredoka 20 | 白底、1.5px `#FBE2A6`、`#8A5A00` 數字、`#FFB930` 星星 |
| `DoodlePill`（`DoodleDecor.swift:314-352`） | `paper` 膠囊＋2px 墨框 | 白膠囊、無框、墨字 14/700 | `warmGray`（或傳入淡色）膠囊、無框、次要字 13/700 |
| `DoodleStickerChip`（`DoodleDecor.swift:356-400`） | 飽和色小貼紙＋墨框＋硬陰影＋旋轉 | 飽和色膠囊＋2px 白邊＋小柔影，白字改墨字（白字在糖果色上不及格） | `tint` 底＋`text` 字、無框 |
| `DoodleIconBadge`（`ParentDoodleComponents.swift:209-247`） | 白圓＋2px 墨框 | 白圓（或類別淡色）、無框、墨色圖示 | 類別／主題 `tint` 圓、無框、`text` 色圖示 |
| `DoodleActionLabel`（`:159-202`） | 粉彩＋墨框＋硬陰影 | 通過＝`#9BE38F`＋墨字＋3px 白邊；退回＝`#FFE0EC`＋`#A3173F` | 通過＝`#E2F7F1`＋`#0E7C66`；退回＝`#FFEDF1`＋`#B0254A`；1.5px 同色淡邊 |
| `DoodleToolbarTextButton`（`:105-149`） | 膠囊＋墨框＋硬陰影、手寫字 | 白膠囊＋柔影；強調版 `#1F2A44`＋白字 | 無底文字鈕（`text` 色）；強調版 `#2B2438` 膠囊 |
| `DoodleFormCard`（`:286-325`）、`doodleFieldBox`（`:333-368`） | `cream` 卡＋墨框；輸入框墨框 | 白卡＋4px 白邊＋藍柔影；輸入框 `#EAF6FF` 底無框 | 白卡＋1.5px 邊；輸入框 `warmGray` 底＋1.5px `#ECE6DC` |
| `DoodleSectionHeader`／`DoodleSectionFooter`（`:80-97`、`:404-420`） | 手寫字＋墨色 | 17/900 墨色（Footer 13/700 `inkSoft`） | 16/900 墨色（Footer 12.5/700 `inkSoft`） |
| `DoodleDashedLine`（`:254-279`） | 墨色 25% 虛線 | 1px `#D6E6F5` 實線 | 1px `#ECE6DC` 實線 |
| `DoodleSettingsRow`（`:428-478`）、`DoodleIconPickerCell`（`:486-523`）、`DoodlePINPadKey`（`:531-570`）、`DoodleMenuPickerRow`（`:374-397`）、`doodleListRow`（`:49-75`） | 墨框＋硬陰影系列 | 白圓／白卡＋柔影；選中＝`candy` 底＋4px 墨色外框；`doodleListRow` 去掉 `shadowOffset` 補位 padding | 白圓＋1.5px 邊；選中＝`tint` 底＋2.5px `button` 框；同樣去掉硬陰影補位 |
| `DoodleNavCircleButton`（`Views/Parent/GrowthTrackingView.swift:371-411`） | 金色圓＋墨框＋硬陰影 | 48pt 白圓＋藍柔影、墨色圖示 | 44pt 白圓＋1.5px 邊＋中性柔影 |
| `ScribbleUnderline`（`ScribbleUnderline.swift:5-49`） | 黃色二次曲線 5px 疊在字下 | 黃 `#FFE066` 7px 波浪塗痕，**畫在字後面**（z 序在下、左 −4、底 −4） | h2：`vivid` 3.5px 波浪，畫在字下方；h1 另用 `#FFE08A` 螢光筆塊（`.highlighterMark()`，新元件） |
| `MascotView`（`MascotView.swift:17-250`） | 黃星＋墨色描線＋高光 | `#FFE066`＋白色粗外描邊（size×0.07）＋暖黃柔影＋旋轉 −6°～−8°、墨色眼、粉臉頰 | `#FFC83D` 同色圓角粗描邊（size×0.12）、無墨線、臉頰 `#FF8FA8` 70% |
| `DoodleSpeechBubble`（`DoodleDecor.swift:254-310`） | 墨框＋硬陰影 | 白底圓角 20＋藍柔影，左側 45° 小尖角 | 白底圓角 18＋1.5px 邊＋左側尖角同邊 |
| `DashedStarRing`（`DoodleDecor.swift:404-430`） | 墨色虛線圈＋四色小星 | 拿掉（選人卡頭像直接放在糖果卡上） | 拿掉（頭像放在 108pt 高的 `tint` 圓角框中） |
| `DoodlePaletteSwitcher`（`DoodlePaletteSwitcher.swift:6-82`） | 漸層方塊＋勾勾 | 依 `B-me`：白底圓角 24 容器，4 個 56pt 糖果色圓（4px 白邊），選中＝墨色 3px 外環＋中央白色勾勾 | 依 `C-me`：`warmGray` 容器，4 個 50pt `button` 色圓，選中＝雙環（底色 3px＋墨色 5.5px）＋白勾 |
| `ParentStyleSwitcher`（`:91-216`） | 手繪 vs 經典兩張預覽 | 改成新的 `VisualStyleSwitcher`：小孩端三張卡（手繪塗鴉／糖果貼紙／清爽繪本，一列），家長端四張（多一張經典簡約，2×2）；選中卡 B＝4px 墨框＋「使用中」墨色膠囊，C＝`tint` 底＋2.5px `button` 框＋`text` 色「使用中」。手繪塗鴉與經典簡約家長端改畫 1.16 `ParentStyleSwitcher` 的卡（§4.4） | 同左 |
| `DoodleTabBarStyler`（`Views/Child/ChildTabView.swift:60-100`）、`ParentTabBarStyler`（`Utilities/ParentUIStyle.swift:249-278`） | UIKit 外觀：`paper` 底＋墨色頂線 | UIKit 可先做到：白底、無頂線、選中 `candy` 圓角底（`selectionIndicatorImage`）、墨色字；完整浮動分頁列要自訂 TabBar（見第 5 節第 4 批） | 白底、`#ECE6DC` 頂線、選中 `tint` 底＋`button` 圖示＋`text` 字；家長端選中 `warmGray`＋墨色 |
| `CelebrationView`（`Views/Child/TodayView.swift:755-803`） | 夜空遮罩＋`paper` 卡＋墨框＋旋轉 −2.5° | 夜空遮罩保留；卡片改白底＋4px 白邊＋黃柔影、不旋轉；按鈕 `.primary` | 卡片白底＋1.5px 邊；按鈕 `.darkInk` |
| `WigglyText`（`WigglyText.swift`）、`ScatteredStars`（`DoodleDecor.swift:35`）、`DoodleCloud`／`DoodleRainbow`／`DoodleSun`（`DoodleDecor.swift:144-250`） | 手繪裝飾 | 保留 `WigglyText`（慶祝用）；雲／彩虹／太陽不用 | 不用 |

> 分頁列的實作註（第 2 批，2026-09-23 實測 iOS 26.5）：上表 B／C 的外觀（含選中圓角底的 `selectionIndicatorImage`／`selectionIndicatorTintColor`）都已寫進兩個 Styler，切換風格時沿用 `restyleExistingTabBars` 即時換、不跳頁。但 iOS 26 起系統分頁列是 Liquid Glass：選中底固定是系統的玻璃鏡片，`selectionIndicatorImage`（外觀代理與直接設在 `UITabBar` 上都試過）、背景色、頂線與**未選中**圖示色都不生效；生效的只有選中項的圖示色與字色、兩種狀態的字型與未讀徽章色。iOS 17–25 全部生效。iOS 26 上要做到設計稿的選中色塊，只能走第 6 批的自訂分頁列。

### 3.1 需要個別改的手寫樣式（未經共用元件，逐一列出）

**TodayView（`Views/Child/TodayView.swift`）**

| 行號 | 現況 | 要改成 |
|---|---|---|
| 102 | `DoodleAtmosphere()` | 換成新背景元件（B 星點／C `hero` 色帶） |
| 330-346 `headerSection` | 星寶 56pt 旋轉 −3°、`doodleDisplay(26)` | B：星寶 52pt −8°、標題 24/900、副標 15/700 `inkSoft`；C：星寶 52pt 不轉、標題 26/900 |
| 344 → `Views/Shared/AvatarView.swift:77-97` `StreakBadgeView` | 系統字＋`appSecondary` 15% 膠囊 | 改成設計稿的「連續天數」方塊：B＝58pt 白底圓角 20＋橘柔影；C＝56×60 白底＋1.5px `#FFD9C4`＋`#B4471A` 字 |
| 375-397 `progressCard` | `DoodleCard(tilt: -1.5)`＋110pt 環 | B：`candy` 填色卡（高 96）＋76pt 環＋白色「2 / 6 完成」膠囊；C：白卡＋80pt 環＋6 格分段條（每格 8pt 高、圓角 4）＋`text` 色剩餘數字 |
| 388 | 全完成 `WigglyText` 用 `Color.appSuccess` | B 用 `#1F7A3A`；C 用主題 `text` |
| 434-441 任務區標題 | `doodleDisplay(22)`＋`scribbleUnderline()` | 依 2.5 節 h2 規格；C 右側加「完成就有星星」次要字 |
| 602 | 已完成卡底 `theme.lime.opacity(0.35)` | B：`#9BE38F`；C：主題 `tint`＋`tintBorder` |
| 604-614 | 56pt 類別圖示圓＋3px 墨框 | 46pt、無框；待完成用 `categoryTint`，已完成／審核中改白圓（B） |
| 620-622 | 任務名 `doodleDisplay(19)`＋已完成**刪除線** | 18/900（B）／17/900（C），**拿掉刪除線**（設計稿用顏色與徽章表示完成） |
| 626-631 | 星星 `theme.gold` SF Symbol | B：`#FFB800`＋墨色外框；C：`#FFB930` |
| 660 | **`.opacity(task.status == .approved ? 0.65 : 1.0)` 半透明灰遮罩** | **B／C 刪除**；已完成改由整張卡換色表示（B 萊姆綠、C 主題淡底）。手繪塗鴉照 1.16 保留 0.65（實作：`TodayView.swift:904` 只在 `isLegacyLook` 路） |
| 662-688 `statusBadge` | 手寫字、`theme.orange/green/red` 文字色 | B：「完成了！」13/900 墨色、「審核中…」13/900 墨色；C：「完成了！」主題 `text`、「審核中…」`#FFF4D6` 膠囊＋`#8A5A00` |
| 690-752 `statusView` 六種狀態 | 48pt 色圓＋3px 墨框＋硬陰影 | 依 1.5 節「完成按鈕／已完成／審核中」；`rejected`（重做）與 `partial`、`expired` 設計稿沒畫，建議：退回＝B `#FFE0EC` 底卡＋`#A3173F` 迴轉鈕，C 白卡＋1.5px `#FFD0DA`＋`#B0254A`；部分完成＝B `#FFC98A` 卡、C `#FFF1E3` 卡＋半顆星；過期＝B／C 皆白卡＋`inkSoft` 時鐘，**不可再用半透明** |

**TodayAgreementCard（`Views/Child/AgreementNoticeView.swift:330-398`）**：338-342 寫死暖橘五色、2.5px 框、硬陰影、旋轉 −0.4°。B 改 `#FFC98A` 填色＋4px 白邊＋橘柔影＋白色扣星膠囊；C 改 `agreement` 色組（`#FFF7E3`／`#FBE2A6`／`#6B5A3A`／`#A0421A`）＋白色圓形圖示。已補救（綠）狀態：B `#9BE38F`、C `#E2F7F1`＋`#0E7C66`。

**RewardShopView（`Views/Child/RewardShopView.swift`）**：下表是 B／C 的 `styledBody`；手繪塗鴉與經典簡約走 1.16 原樣的 `legacyBody`（塗鴉分支 WP-C，00ed38e），只接上 1.17 的行為修正、畫面不變（§4.5）。

| 行號 | 現況 | 要改成 |
|---|---|---|
| 98 | `DoodleAtmosphere()` | 新背景 |
| 188-281 `weeklyEarnedSection`、283-343 `weeklyRedeemedSection` | 系統字＋`Color(.systemBackground)` 白卡＋黑色 5% 陰影（277-279、339-341） | 設計稿改成一張「本週星星」卡＋兩格（賺到／用掉）；明細列可保留但用 `doodleCardStyle` 與新字型 |
| 345-367 `balanceHeader` | `DoodleCard(tilt:-1.5)`＋星寶＋大數字 | 設計稿把星星數移到頂列膠囊，標題列改「星寶＋獎勵商店＋用星星換好玩的！」 |
| 393-420 `insufficientStarsToast` | `DoodleCard(tilt:-1)` | 新卡片樣式，不旋轉 |
| 440-489 `RewardCardView` | 買得起 `theme.pink`、買不起 `creamDeep`、旋轉 ±1.5°、圖示 2.5px 墨框、價格膠囊 2px 墨框 | B：卡片依獎勵輪替糖果色（黃／粉／藍／紫），白色 52pt 圖示圓，白色價格膠囊，白色「我要換」膠囊鈕；C：白卡＋64pt 高圖示框，底色依清單順序輪替四色淡底（`#E7F0FF`／`#FFEDF1`／`#E2F7F1`／`#F1EAFF`）、圖示用對應深色（`#1F63CC`／`#C92F55`／`#0E7C66`／`#6B3FD6`），不吃主題色（實作：`VisualStyle.swift:407-427`）＋價格標疊右上角＋外框「我要換」鈕 |
| 487 | **買不起 `.opacity(0.55)`** | **B／C 刪除**；改成卡底部「還差 N 顆」＋進度條（B 白底＋主題 `ringStrong`；C `hero` 底＋`vivid`），卡片維持可點（沿用 S2.2.4 的提示 toast）。手繪塗鴉照 1.16 保留 0.55（`LegacyRewardCardView`，`RewardShopView.swift:1240`） |
| （新增） | 無「已申請」狀態卡 | 已申請的獎勵：B `#7FD8FF` 卡＋`reviewPill`；C 暖黃虛線卡＋`#FFF4D6` 等待膠囊。手繪塗鴉照 1.16 不畫標記，只擋重複申請（已申請的卡點了不轉發） |

**MyProfileView（`Views/Child/MyProfileView.swift`）**：這頁 6 處仍是系統白卡＋黑色陰影，和兩種新風格都不搭，需要整頁改寫成 `B-me`／`C-me` 結構。下表是 B／C 的 `styledBody`；手繪塗鴉與經典簡約走 1.16 原樣的 `legacyBody`（塗鴉分支 WP-B，670cd08），風格切換卡放在 1.16 主題配色卡的位置（約定之後、徽章之前）。

| 行號 | 現況 | 要改成 |
|---|---|---|
| 27 | `DoodleAtmosphere()` | 新背景 |
| 55 | `DoodlePaletteSwitcher()` | 上方新增「畫面風格」三卡選擇（`VisualStyleSwitcher`：手繪塗鴉／糖果貼紙／清爽繪本），下方「主題顏色」 |
| 121-187 `profileHeader` | 系統字、`pencil.circle.fill`、179-182 系統白膠囊＋灰框 | B：`candy` 個人卡（高 112）＋白色年齡／累積星膠囊；C：白卡＋88pt `tint` 頭像框＋暖灰年齡膠囊＋淡黃累積膠囊 |
| 189-214、216-259、261-331、333-373、375-402 | 本週總覽、等級、統計、約定、徽章五區都是 `Color(.systemBackground)` 圓角 14–16＋黑色 5% 陰影（210-212、255-257、369-371、398-400） | 全部換 `doodleCardStyle()`；等級進度條 233-240 改 `ringTrack`／`ringStrong`（B）或 `track`／`vivid`（C）；徽章未獲得 388 的 `.gray.opacity(0.3)` 改 `inkSoft` 40% 描線 |
| 674-699 `StatCard` | 系統字＋`systemBackground` 圓角 12 | 共用新卡樣式；數字用 Fredoka |
| （新增） | 無 | 「換頭像（要請爸媽輸入密碼）」列：B 白卡＋深墨鎖頭圓；C 白卡＋暖灰鎖頭圓 |

**ProfilePickerView（`Views/Launch/ProfilePickerView.swift`）**

| 行號 | 現況 | 要改成 |
|---|---|---|
| 75-101 | `DoodleBackground`＋格線＋`ScatteredStars`＋太陽／彩虹／雲 | B：`#EAF6FF`＋星點；C：白底＋`warmGray` 色帶＋4 個主題色小點 |
| 107-121 | 墨框對話框＋星寶 110pt | 星寶與對話框橫排、置中（B 對話框 18/900；C 16/700＋1.5px 邊） |
| 124-145 | 黃色便利貼＋墨框＋硬陰影、`doodleDisplay(38)` | B：`#FFE066` 貼紙＋4px 白邊＋黃柔影、30/900、旋轉 −2°；C：無底，34/900＋`#FFE08A` 螢光筆塊 |
| 168-180 | `.doodle(.darkInk)` 家長管理 | B 高 60、圓角 22、4px 白邊；C 高 58、圓角 20、無邊 |
| 258-345 `ChildPickerCard` | 290-301 漸層卡＋墨框＋硬陰影；305 `DashedStarRing`；343 旋轉 | B：整張用**該小孩自己的** `candy` 色＋4px 白邊＋對應柔影；C：白卡＋108pt 高、該小孩 `tint` 色的頭像框。兩者皆不旋轉、不畫星環 |
| 271-275 | `childPalette` 直接讀 `"doodlePalette.\(id)"` 字串 | 改呼叫 `ThemeManager.storedPalette(forOwnerID:)`，避免 key 重複定義 |

**DashboardView（`Views/Parent/DashboardView.swift`）**

| 行號 | 現況 | 要改成 |
|---|---|---|
| 126、132 | `DoodlePaperBackground`、`DoodleNavCircleButton` | 自動跟著元件改；B 的返回鈕放右上 48pt 白圓 |
| 258-279 `bannerContent` | 語意色填滿卡＋白色 75% 圖示章 | 「待審核」：B `#FFE066` 卡＋深墨「去審核」膠囊；C `agreement` 色組＋深墨鈕。其他橫幅（CloudKit 退回 210-223、兌換待處理 239-251）同規則換色 |
| 281-350 `childProgressCard` | 全部小孩同一張 `theme.cream` 卡；324-335 手寫 44pt 環（墨色 15% 軌道＋`theme.green`） | **每張卡改用該小孩自己的主題色**（`ThemeManager.storedPalette(forOwnerID: child.id)`）：B 用該色 `candy` 填滿＋64pt 白圓盤環；C 白卡＋該色 `vivid` 環＋`text` 色「完成 N 個」。版面改兩欄格狀、依家人順序、不排序不比較（對應「點點任務不做排行榜」原則） |
| 346、390、428、478、504、543、586 | `doodleCardStyle(background: theme.cream／paper)` | `cream` 在新色票中對應：B＝白、C＝白；旅行回憶／成長紀錄入口依設計稿改色：B 紫 `#C9B6FF`／橘 `#FFC98A`，C 綠 `#E2F7F1`＋`#BDEBDD`／紫 `#F1EAFF`＋`#DCCCFF` |
| 354-390 `growthCard`、446-478 `agreementCard` | 旋轉 −6°／−8° 的星星與圖示章 | 拿掉旋轉 |
| 434-441 `growthRowDivider` | 墨色虛線 | 1px 實線（B `#D6E6F5`、C `#ECE6DC`） |

**家長端其他手寫墨框熱點**（`stroke(theme.ink` 出現次數）：`GrowthTrackingView.swift` 6、`SettingsView.swift` 4、`AgreementSheetView.swift` 2、`DeleteWholeFamilySheet.swift` 2、`ApprovalQueueView.swift` 1、`Travel/*` 5 個檔各 1、`TravelShare/*` 2。小孩端：`DiaryDetailView.swift` 5、`DiaryComposeView.swift` 5、`DiaryListView.swift` 3、`DiaryRecordView.swift` 1、`Shared/WeekdayPickerView.swift` 1。另有 `Color(.systemBackground)` 手寫白卡：`Shared/MonthlySummaryView.swift` 2、`Shared/WeeklySummaryView.swift` 1、`Launch/PINEntryView.swift` 1、`Parent/Travel/TravelPickPlaceSheet.swift` 1。

> 注意：`Views/Parent/SettingsView.swift` 目前在 `claude/1.17` 工作樹有未提交修改（FamilyUploadStatus 相關），改外觀區（約 706-711 行）時要先和那批變更合併，行號可能位移。

> 長尾畫面的實作註（第 5 批，2026-09-23）：
> - 反覆出現的手寫樣式收進 `Views/Doodle/StyleComponents.swift`（圓形圖示鈕、可選取格、小膠囊文字鈕、照片框、虛線新增格、PIN 圓點），各頁呼叫；經典簡約兩條路（1.8 原生、1.16 手繪 A）照原程式畫。
> - B 的輸入框是天空藍 `#EAF6FF`，直接放在天空藍頁面上會看不見：`doodleFieldBox(onPage: true)` 改白底＋小柔影（旅行地點卡的一句話回憶、手動選地點的搜尋框）；刪除整個家庭的代碼區改收進白卡。
> - 停用的 `DoodleButtonStyle` 在 B／C 改實色淡底（B 分隔線藍、C 暖灰）＋次要字，不再整顆 45% 半透明，和第 2 批的工具列鈕、PIN 鍵一致。
> - 日記：拍立得在 B／C 不貼膠帶、不歪（膠帶與歪斜是手繪 A 的剪貼簿語彙）；錄音頁保留深色底（同慶祝頁的夜空遮罩），字幕卡改一般白卡。
> - 旅行迷你地圖快照的圖釘另有 B／C 畫法（不旋轉、白貼紙邊＋柔影）；快取 key 的畫法代號 B `b`、C `s`，經典簡約兩條路仍是 `c`／`d`，1.16 的快照照用。
> - PIN 圓點：未輸入是同色 2pt 圓圈、已輸入實心（淡色實心點放在 B 天空藍底上只有 1.1:1）。
> - 控制項的 `.tint(theme.primary)`（開關、日期選擇）在 B／C 是淡色填色，日曆選中日與開關幾乎看不出來；本批在約定、成長、旅行、任務四處改讀 `theme.primaryText`（經典簡約的 `primaryText` 就是 `primary`，逐值不變）。設定頁還有 8 處，因為 `claude/1.17` 工作樹正在改設定頁，留到合併後再改。

> 第 2、5 批的驗收修正（2026-09-23）：
> - 成長曲線右緣的 P 值標籤（SF Rounded bold 10，「P97」約 19pt）在 B／C 右側留 22pt，不再被 B 卡片的 4pt 白邊切成「P9」；經典簡約兩條路仍是 6pt。
> - 成長曲線 X 軸標籤（rebase 到 `adf211e` 後的合併修正；Austin 定案「少標幾個、不縮字」）：第 5 批的 SF Rounded bold 11 比 Gaegu 寬、右側又留 22pt 給 P 值標籤，中文最後一個「8.2 歲」被截成「8.2…」，英文「7.2 yrs」一個接一個黏在一起。B／C 改由 `GrowthAxisLabelPlan` 依**實際量到**的標籤寬度決定（不看語言）：相鄰標籤的文字框放得下（間距 ≥ 2pt）就全部標；放不下就隔一個刻度標一個（0、2、4…），最後一個刻度一定標，倒數第二個和它相撞就讓位；格線照畫。每個要標的標籤給到下一個要標的標籤前，最後一個可以伸進右側留白；還放不下才由 `minimumScaleFactor(0.7)` 縮字（最後一道防線）。iPhone 17 Pro 實測：中文、日文六個全標，英文標 7.2、7.6、8.2。
>   - 實作註：Charts 給 X 軸標籤的寬度只到下一條格線（最後一個到繪圖區右緣），標籤比那寬會被挪去置中；少畫幾個標籤也不會讓其他標籤變寬。所以每個刻度都放一個 1pt 寬、看不見的佔位給 Charts（左緣固定），看得見的字疊在上面照計畫的寬度往右畫；不標的只是不畫字（VoiceOver 不念）。標籤 view 回報不出自己在圖表裡的位置，格線位置改用 `ChartProxy.position(forX:)` 換算。
>   - 經典簡約兩條路的 `AxisMarks` 另寫一份、標籤 view 型別不變（在標籤裡包 if／else，Charts 的標籤位置會差 1/3pt）；中、英、日三張和基準逐像素相同。
> - 點擊範圍（§5.2 ≥ 44×44）：`DoodleIconPickerCell` 36pt 小格視覺不變、用 `styleHitArea` 撐到 44；任務範本與獎勵的圖示格（`DoodleIconPickerGrid`）在 B／C 改 6 欄——7 欄的欄距在 375–402pt 寬的 iPhone 只有約 40–43.7pt（iPhone 17 Pro 實測 43.7），44pt 命中區會和隔壁重疊，6 欄是 46.5–51pt；列距 12（每列 48pt）上下不重疊。經典簡約兩條路仍是 7 欄；約定原因貼紙（約 26pt 高）與「＋ 自己寫」用 `styleHitFrame` 把排版框撐到 44，`WrapChipsLayout` 列距改 0（上下兩列的命中區相接、不重疊，看起來的列間距約 18pt），整塊上下各收回 8pt，和標題、卡片底緣的距離不變。
> - 停用一律實色：`.buttonStyle(.plain)` 的按鈕停用時，系統會把整顆淡化約 50%（iOS 26.5 實測），B／C 自己畫停用樣式的按鈕因此改用 `StylePressScaleButtonStyle`（導覽列圓鈕、工具列文字鈕、日記編輯頁的播放膠囊）。呼叫端「整塊停用就半透明」的寫法改成 `classicDisabledOpacity`，只在經典簡約兩條路生效（導覽列「+」0.4、iCloud 關閉時的旅行共享卡 0.55、已指派的任務範本 0.45；rebase 後補：獎勵頁「拒絕」等總覽卡決定時 0.4、日記備份頁沒選小孩時的「匯出日記」0.45）。`DoodleActionLabel` 停用時同樣畫實色淡底＋次要字、拿掉影子；「拒絕」維持 `.borderless`（List 列裡兩顆按鈕各自的點擊範圍），實測 `.borderless` 停用時系統不會淡化；「匯出日記」原本是 `.plain`，B／C 改 `StylePressScaleButtonStyle`。B／C 的停用樣式都是淡底（B 分隔線藍、C 暖灰）＋次要色字與圖示；設定列 `DoodleSettingsRow` 停用時圖示章換淡底、標題換次要色。系統開關（Toggle）停用時維持 iOS 原生外觀（由系統淡化，不另畫）。
> - 回憶章：B／C 的地名／日期欄收進內圈虛線——小章約取內圈的內接方形寬（56pt 章欄寬 32，四個字的地名斷成兩行；44pt 章欄寬 24），大章留 16（日期必要時縮小）。


> 商店截圖驗收的修正（2026-09-24，`claude/1.17-polish`）：
> - 旅行地點卡（沒有導覽列的 sheet）：清爽繪本的暖灰色帶改由 `StyleHeaderBand` 畫在標題列後面，下緣＝標題列底＋16pt，地名換行或字級放大時跟著變高；背景那條固定 136pt 的色帶在這頁關掉（`DoodlePaperBackground(showsBand: false)`）。原本「當時／Back Then／当時」壓在 136pt 的下緣上。糖果貼紙沒有色帶、經典簡約兩條路不變（中、英、日和基準逐像素相同）。
> - 家長總覽「成長紀錄」列的「數值（日期）」：一行放得下就一行；放不下時日期整段移到第二行（`GrowthMeasurementSummaryText`），不再從日期中間斷行。iPhone 上原本會斷在日期中間（清爽繪本、經典簡約三語實拍都是；糖果貼紙和清爽繪本同字型），所以這項經典簡約也跟著改：總覽只有成長紀錄那兩列的字和修改前不同，列高不變（兩行版是同一個 Text 換行）。沒用整行縮字：6.9 吋 iPhone 上要縮到 80–90% 才塞得進一行，低於次要說明 12.5–13pt。兩行版不限行數：經典簡約的 `.footnote`、日文兩種新風格的 Zen Maru 都跟著系統字級放大，大字級時數值那段自己就會斷成兩三行，限兩行會把日期整段截掉（獨立驗收實測：寬 150pt 從 AX1 起、190pt 從 AX3 起）；預設字級時，副標寬度 125pt 以上和限兩行時逐像素相同（三種字都是）。比 125pt 窄時可能不同，看字型而定（量過的寬度裡：兩種新風格中英文的 SF Rounded 13 到 120pt 仍不同、125pt 起相同；經典簡約的 `.footnote` 到 110pt 仍不同、115pt 起相同；日文的 Zen Maru 到 80pt 仍不同、100pt 起相同）。不同的地方是：限兩行的舊寫法會縮字擠進兩行，新寫法不縮字、換到第三行（更窄時行數更多）。這符合同一段「沒用整行縮字」的原則：字不縮到次要說明的 12.5pt 以下。
> - 清爽繪本其他四個有導覽列的 sheet（記約定、退回任務、新增成長紀錄、手動選地點）量過固定 136pt 色帶的下緣：記約定的分段切換鈕整個在色帶內（白色膠囊下緣 132.5pt），頁面標題「和○○的約定」從 158.5pt 開始；另外三個 sheet 的下緣落在第一張卡片後面或欄位與卡片的空隙，卡片標題都在卡片裡（108–122pt）。沒有標題壓在下緣上，維持背景的固定色帶（iPhone 17 Pro、預設字級、真的導覽列）。
> - 使用者資料裡的 SF Symbol 名稱一律經 `StoredSymbol` 顯示：`ferriswheel`（預設獎勵「遊樂園一日遊」，iOS 26 起的符號目錄已經沒有）對應到 `ticket.fill`，其他找不到的名稱畫 sparkles；已存的資料不改。
> - 獎勵的共同順序 `sortedInCatalogOrder()`（sortOrder、星數，同星數再比建立時間、id）：小孩的獎勵商店、家長的獎勵目錄、封存頁一致。

---

## 4. 風格切換的資料模型

> 2026-09-25 改寫成四種風格（Austin 2026-09-24 定案：1.16 的手繪塗鴉加回來當第四種風格，所有人預設手繪塗鴉）。程式行號以分支 `claude/1.17-doodle` 的 30cb237 為準，路徑省略 `KidHabitTracker/`。§4.1–§4.4 的編號和主題沒動（程式註解有引用），升級規則與畫法分支放在新增的 §4.5。

### 4.1 型別與儲存

```swift
/// 1.17：畫面風格（Utilities/VisualStyle.swift:24-35、:84-86）。
/// 家長四選一；小孩三選一（沒有經典簡約）。allCases 的順序＝切換卡的順序。
enum VisualStyle: String, CaseIterable, Identifiable, Sendable {
    case doodle      // 1.16 手繪塗鴉 A（原樣；所有人沒選過時的預設）
    case candy       // B 糖果貼紙
    case storybook   // C 清爽繪本
    case classic     // 1.8 經典簡約（僅家長端可選）
    var id: String { rawValue }
    static let childChoices: [VisualStyle] = [.doodle, .candy, .storybook]
    static let parentChoices: [VisualStyle] = [.doodle, .candy, .storybook, .classic]
    var isLegacyLook: Bool { self == .classic || self == .doodle }   // 見 §4.5
}
```

| 項目 | 規則（程式位置） |
|---|---|
| 名稱 | App 內字串逐字（`Localizable.xcstrings`，zh-Hant／en／ja）：手繪塗鴉／Doodle／らくがき風、糖果貼紙／Candy Stickers／キャンディシール、清爽繪本／Storybook／すっきり絵本、經典簡約／Classic／クラシック（`displayName`，`Utilities/VisualStyle.swift:88-95`）。手繪塗鴉與經典簡約和 1.16 `ParentUIStyle` 共用同一個 key |
| UserDefaults key | `visualStyle.<ownerID>`（`Utilities/VisualStyle.swift:38-40`），與既有 `doodlePalette.<ownerID>` 同一套 ownerID（`profile.id.uuidString`；沒有登入者時是 `"default"`） |
| 預設值（沒存過值） | **所有角色都是手繪塗鴉**：小孩、家長、`"default"`（選人畫面、新手引導、PIN 閘門）（`defaultStyle(for:)` 一律回 `.doodle`，`Utilities/VisualStyle.swift:45-47`）。升級與全新安裝一樣，不做升級偵測、不加安裝旗標；糖果貼紙、清爽繪本純可選 |
| 遷移 | 家長第一次讀到自己沒有 `visualStyle.<id>` 時，看 1.16 的全域 key `parentUIStyle`：`classic` → 寫入 `.classic`；`doodle` 或不存在 → 寫入 `.doodle`。小孩與 `"default"` 不看舊 key、也不寫入（預設值隨時推得回來）（`resolveStored`，`Utilities/VisualStyle.swift:61-73`；`migrateAndLoadStyle`，`Utilities/DoodleTheme.swift:404-416`）。舊 key 保留不刪，方便回滾 1.16。對照表見 §4.5 |
| 夾法 | 經典簡約只給家長：小孩與 `"default"` 拿到 `.classic`（截圖掛鉤強制指定、或資料被改壞）一律退回手繪塗鴉（`clamped(for:)`，`Utilities/VisualStyle.swift:51-54`；`chooseStyle` 寫入前也先夾）。手繪塗鴉每個角色都能選 |
| 同步 | 和 `doodlePalette` 一樣只存本機、不進 CloudKit（每台裝置、每個人各自設定，避免 1.17 同步範圍擴大） |
| DEBUG 截圖掛鉤 | `-screenshotVisualStyle=` 接 `doodle`／`candy`／`storybook`／`classic`，強制覆寫（`classic` 只套用在家長，小孩與選人畫面夾回 `doodle`）；1.8 的舊掛鉤 `-screenshotParentStyle=` 接 `classic`／`doodle`，只影響家長：`classic` → 經典簡約、`doodle` → 手繪塗鴉，有 `-screenshotVisualStyle=` 時以它為準（`Utilities/DoodleTheme.swift:376-397`） |

### 4.2 ThemeManager 擴充（`Utilities/DoodleTheme.swift:315` 起）

- `private(set) var style: VisualStyle`（`:320`；初始值 `.doodle` 只是佔位，init 立刻 load `"default"` 蓋掉）。`bind(ownerID:role:)`（`:349`）多帶 `UserRole?`，決定沒存過值時怎麼解：每個角色都是手繪塗鴉，家長另外看 1.16 的 `parentUIStyle`。`DoodleThemeHost`（`:500` 起）傳 `appState.currentProfile?.role`，並注入 `\.visualStyle`、`\.doodleTheme`、`\.styleTokens`、`\.doodlePalette`。
- `chooseStyle(_:)`（`:366`）：先依角色夾（小孩選經典簡約 → 手繪塗鴉），再寫入 `visualStyle.<currentOwnerID>` 並更新 `ActiveDoodleTheme`。
- `static func storedStyle(forOwnerID:role:)`（`:448`）：唯讀，給選人畫面畫各小孩卡、家長總覽畫小孩進度卡時使用（對應既有 `storedPalette(forOwnerID:)`）；家長還沒遷移時回傳遷移「會得到」的值，不寫入。
- `ActiveDoodleTheme.set(style:palette:)`（`:490`）收 `(style, palette)`，讓 `Color.doodleInk`、`Color.appPrimary` 等 24 處舊別名也拿到同一組值；手繪塗鴉與經典簡約下逐值等於 1.16。

### 4.3 和 DoodlePalette／DoodleTheme／ParentUIStyle 的關係

- `DoodlePalette` 維持四個 case，不改 rawValue（已存資料不需遷移）。**主題色名稱四種風格統一**：切換卡標題「主題顏色」（1.16 是「主題配色」）、顏色名稱粉紅／藍色／綠色／紫色（1.16 是粉紅／粉藍／粉綠／粉紫）（`Utilities/DoodleTheme.swift:11-14`、`Views/Doodle/DoodlePaletteSwitcher.swift:30`、`:126`）。手繪塗鴉與經典簡約也跟著改，這是兩者「照 1.16 原樣」唯一的文字例外（§5.2）。
- `DoodleTheme.resolve(style:palette:)`（`Utilities/DoodleTheme.swift:126-133`）：手繪塗鴉與經典簡約回 `legacy(palette)`＝1.16 色票原封不動；糖果貼紙、清爽繪本依第 1 節填值（`ink`、`inkSoft`、`paper`、`cream`、`bgBase`、`primary`、`yellow`、`gold`、`lime`、`green`、`red` 等；例如 C 的 `primary` = 淡描邊色、B 的 `primary` = `candy` 色；`paper`／`cream` 兩者皆 `#FFFFFF`），B／C 共 8 組在第一次存取時算好快取。這一步讓 310 處 `theme.ink` 不改一行就在 B／C 換成新墨色。
- `StyleTokens`（`Utilities/VisualStyle.swift:128` 起；第 1 節的完整欄位：`candy`／`vivid`／`button`／`text`／`tint`／`tintBorder`／`track`／`hero`／`shadowRGB`、狀態色組、`cardBorder`、`cardShadow`、圓角表），用 `\.styleTokens` 注入；新元件讀它，舊元件照舊讀 `\.doodleTheme`。手繪塗鴉與經典簡約是同一組由 1.16 色票推出的值（只有 `style` 標籤不同，`:210`），只讓新元件在這兩種風格下不至於拿到空值，1.16 手繪 A 的畫面本身不讀它。
- `ParentUIStyle` 環境值保留：家長選經典簡約時 `ParentTabView` 注入 `\.parentUIStyle = .classic`（`Views/Parent/ParentTabView.swift:31-33`、`:92`），其餘三種（手繪塗鴉、糖果貼紙、清爽繪本）注入 `.doodle`，實際畫法由 `\.visualStyle` 決定（`VisualStyle.parentUIStyle`，`Utilities/VisualStyle.swift:77-79`）。字型修飾器在手繪塗鴉與 ParentTabView 之外的經典簡約用 1.16 手寫字（`Utilities/ParentUIStyle.swift:228`）。`ParentUIStyle.storageKey`（`:36`）改為唯讀遷移來源。

### 4.4 切換入口

| 誰 | 位置 | 內容 |
|---|---|---|
| 小孩 | 「我的」頁。糖果貼紙／清爽繪本（`styledBody`）放在個人卡下方（`Views/Child/MyProfileView.swift:128`）；手繪塗鴉（`legacyBody`，1.16 版面）放在 1.16 主題配色卡的位置：約定之後、徽章之前（`:599`） | 「畫面風格」三張卡（手繪塗鴉／糖果貼紙／清爽繪本，一列）＋「主題顏色」；說明「只會改變你的畫面」（B／C 在標題右側，塗鴉路在卡片下方）；即時生效、輕觸覺回饋 |
| 家長 | 設定 → 外觀（`Views/Parent/SettingsView.swift:2907-2931` `SettingsAppearanceSection`） | 「家長畫面風格」四張卡 2×2（手繪塗鴉／糖果貼紙／清爽繪本／經典簡約）＋「主題顏色」；卡片下方說明「只改變你自己的畫面；每個小孩在自己的「我的」頁各自選。」 |
| 選人畫面 | 不提供切換 | 固定用 `"default"` 的風格（預設手繪塗鴉）；每張小孩卡用該小孩自己的主題色 |

切換卡本身是 `VisualStyleSwitcher`（`Views/Doodle/DoodlePaletteSwitcher.swift:228` 起）：

- **兩條畫法**（`bodyVariant`，`:264-266`）：手繪塗鴉（`isLegacyLook`）與經典簡約的家長端畫 1.16 `ParentStyleSwitcher` 的卡——emoji＋名稱＋一行說明（🎨 手繪塗鴉「格線紙與手寫感」、🍬 糖果貼紙「糖果色的圓貼紙」、📖 清爽繪本「白底淡彩繪本感」、⚙️ 經典簡約「原生 iOS 樣式」），選中是墨框加粗＋右上墨色＋黃勾勾；經典簡約家長端的描邊與勾勾改原生顏色、卡上只放名稱。糖果貼紙／清爽繪本畫 1.17 的預覽卡（§3 表）。
- **排法**（`rows(for:)`，`:270-275`）：三張以內一列；四張（家長）2×2。B／C 的 137×100 縮圖四張一列每張只剩約 74pt，所以家長端一定是 2×2。
- **手繪塗鴉的縮圖**是 1.16 預覽原樣（格線紙＋淡藍線＋奶油色墨框卡、硬陰影、−2°），顏色跟目前的主題色（`DoodleTheme.legacy(palette)`）、不讀環境值（`VisualStylePreview` `:564` 起、`VisualStylePreviewCanvas` `:631` 起）。

### 4.5 升級規則與畫法分支（2026-09-25 新增）

**升級規則**（App Store 使用者從 1.16.0 直接升上 1.17；不做升級偵測，全新安裝等同「沒存過值」）：

| 1.16 時的狀態 | 升上 1.17 之後 |
|---|---|
| 家長在設定選過「經典簡約」（`parentUIStyle`＝`classic`） | 經典簡約 |
| 家長沒切過，或選「手繪塗鴉」（`parentUIStyle` 不存在或＝`doodle`） | 手繪塗鴉 |
| 小孩（1.16 的小孩端沒有風格可選） | 手繪塗鴉 |
| 選人畫面、新手引導、PIN 閘門（`"default"`） | 手繪塗鴉 |
| 全新安裝 | 所有人手繪塗鴉 |
| 主題色（`doodlePalette.<id>`） | 不變；只有名稱統一（§4.3） |

單元測試鎖住這張表：`KidHabitTrackerTests/VisualStyleTests.swift` 的 `testResolveStoredTable`、`testDefaultStyleIsDoodleForEveryRole`、`testLegacyClassicParentMigratesToClassic`、`testLegacyDoodleParentStaysDoodle`、`testChildCannotChooseClassic`、`testChildCanChooseDoodle`。

> **TestFlight 裝過 1.17.0 (1)／(2) 的裝置不照上表**：(1)／(2) 沒選過時是小孩糖果貼紙、家長清爽繪本，家長第一次進家長模式就把遷移結果寫進 `visualStyle.<id>`（清爽繪本；1.16 選過經典簡約的是經典簡約）。升到手繪塗鴉版之後照存值走，這些家長維持清爽繪本；小孩只要沒在「我的」頁選過就沒有存值，會變成手繪塗鴉。這是「不做升級偵測」的直接結果，只影響 TestFlight 測試員（mchiao、sunfly）的裝置；要在這些手機上看家長的手繪塗鴉，到設定 → 外觀手動選。

**畫法分支**（`Utilities/VisualStyle.swift:15-20` 檔頭註解；元件一律照這個順序判斷）：

```
visualStyle.<ownerID>（沒存值 → 手繪塗鴉；家長舊 key parentUIStyle=classic → 經典簡約）
        │
        ├─ candy / storybook ────────────────────► 1.17 新畫法（本文件 §1–§3）
        │
        └─ doodle / classic（isLegacyLook）
                 │
                 ├─ 在 ParentTabView 內，而且是經典簡約 ──► 1.8 原生 iOS（\.parentUIStyle = .classic）
                 │
                 └─ 其餘 ─────────────────────────────► 1.16 手繪 A：DoodleTheme.legacy(palette)、
                                                         Gaegu／Caveat、墨框硬陰影、格線紙、傾斜
```

- `isLegacyLook`（`Utilities/VisualStyle.swift:84-86`）＝手繪塗鴉，或家長選了經典簡約但畫面在 ParentTabView 之外（PIN 閘門、選人頁、各 sheet）。元件判斷要不要走新畫法一律用它，不直接比 `== .classic`（`VisualStyleTests.testNoComponentComparesVisualStyleToClassicDirectly` 守住）。
- **手繪塗鴉照 1.16 原樣、和 B／C 刻意不同的地方**（驗收時不要當成走樣）：已完成任務卡 0.65 半透明（`Views/Child/TodayView.swift:904`）；買不起的獎勵卡 0.55 半透明（`Views/Child/RewardShopView.swift:1240`）；家長分頁列「審核」沒有未讀數字徽章（`Views/Parent/ParentTabView.swift:37-38`）；總覽的「離開家長模式」箭頭在左上（B／C 在右上，`Views/Parent/DashboardView.swift:179`）；總覽的小孩是一人一張列卡「已通過 N · 待審核 N · 共 N」（B／C 是「今天的進度」兩欄小卡，`:770` 起）；小孩「我的」與「獎勵商店」整頁是 1.16 的 `legacyBody`（`Views/Child/MyProfileView.swift:31-49`、`Views/Child/RewardShopView.swift:130-148`），沒有 B／C 的「累積 N 顆」膠囊、「本週星星」兩格、「已申請」橫幅、「我要換」按鈕。
- **1.17 的行為修正在手繪塗鴉照樣接上、畫面不變**：獎勵共同順序 `sortedInCatalogOrder()`、使用者資料的圖示經 `Image(storedSymbol:)`、生日膠囊 44pt 命中區、獎勵卡整張合併朗讀、兌換與存檔走 `StarEventRecorder`、已申請的獎勵卡點了不再轉發（擋重複申請，卡片不畫標記）。

---

## 5. 實作分批與截圖驗收

### 5.1 分批（每批都能獨立編譯、截圖、merge）

| 批次 | 內容 | 覆蓋面 | 估計改動 |
|---|---|---|---|
| **0. 資料模型＋token** | `VisualStyle`、`StyleTokens`、`DoodleTheme.resolve`、ThemeManager 擴充、遷移、DEBUG 掛鉤、單元測試（預設值、遷移、每人獨立） | 310 處 `theme.ink`、24 處 `Color.doodleInk`、`appPrimary` 等立即換色 | 2 個新檔＋`DoodleTheme.swift`、`ColorTheme.swift` |
| **1. 五個高覆蓋元件** | `doodleCardStyle`／`DoodleCard`（72 處）、`DoodleButtonStyle`（29 處）、`DoodlePaperBackground`（36 處）、`DoodleAtmosphere`／`DoodleBackground`、`ParentFontSpec` 字型分支（316 處） | 全部家長頁與小孩頁的卡片、按鈕、背景、字型 | 6 個檔 |
| **2. 其餘共用元件** | `DoodlePill`、`DoodleStickerChip`、`DoodleIconBadge`、`DoodleActionLabel`、`DoodleToolbarTextButton`、`DoodleFormCard`、`doodleFieldBox`、`doodleListRow`、`DoodleNavCircleButton`、`DoodleProgressRing`、`ScribbleUnderline`、`MascotView`、`DoodleSpeechBubble`、`DoodlePINPadKey`、`DoodleIconPickerCell`、`DoodleSegmentedPicker`、兩個 TabBarStyler（UIKit 版） | 表單、審核、設定、PIN、成長頁 | 約 10 個檔 |
| **3. 小孩三頁手寫樣式** | 第 3.1 節 TodayView、TodayAgreementCard、StreakBadgeView、RewardShopView、MyProfileView（含新的風格切換卡） | 小孩端主要畫面 | 5 個檔，改動最大 |
| **4. 選人＋家長總覽＋切換器** | ProfilePickerView、DashboardView（每個小孩用自己的顏色）、`VisualStyleSwitcher`、設定外觀區 | 入口與家長首頁 | 4 個檔 |
| **5. 長尾畫面** | 日記四頁、旅行與分享、成長、約定、刪除家庭、週／月總覽、PIN 輸入 | 剩餘約 20 個檔的手寫墨框與系統白卡 | 逐檔 |
| **6.（可選）B 浮動分頁列** | 自訂 TabBar（隱藏系統列＋底部浮動條）；iOS 26 的系統分頁列是 Liquid Glass，外觀代理能改的有限，需實機確認 | 小孩端與家長端分頁列 | 2 個檔 |
| **7. 手繪塗鴉加回（2026-09-24 追加，分支 `claude/1.17-doodle`）** | WP-A 2324f83：`VisualStyle.doodle`、預設與遷移、101 處 `visualStyle ==/!= .classic` 換成 `isLegacyLook`、兩處走樣、測試；WP-B 670cd08：「我的」補回 1.16 `legacyBody`；WP-C 00ed38e：「獎勵商店」補回 1.16 `legacyBody`；WP-D 5559643：切換卡的塗鴉卡與縮圖、家長四張 2×2；7d86aa9：rebase 到 839c63a（真機堆疊修正）後縮圖拆 struct、型別深度絆線；30cb237：主題色卡日文名稱不在字中間折行 | 所有人預設的畫面（照 1.16 原樣）、兩個切換入口 | 63 個檔（含測試與本文件；多數檔只是 `isLegacyLook` 的一兩行替換） |

建議合併順序：0 → 1 → 3 → 4 → 2 → 5 → 6。第 0＋1 批做完就能截到「大致正確」的兩種風格，先給 Austin 看方向再往下做。第 7 批在 0–5 都合併之後才做（2026-09-24 開工，之後 rebase 到 1.17.0 (2) 的 839c63a）。

### 5.2 截圖驗收清單

截圖指令參數：`-screenshotVisualStyle=doodle|candy|storybook|classic`、`-screenshotPalette=pink|blue|green|purple`、`-screenshotTab=0..3`、`-screenshotParentStyle=classic|doodle`（1.8 舊掛鉤，只影響家長）。B／C 每張截圖與對應的 `*.dc.html` 並排比對；手繪塗鴉對 1.16 上架版的基準截圖比對。

**矩陣（必截）**：2 風格 × 4 顏色 × 下列 5 個畫面 = 40 張；家長端再加 `classic` × 4 顏色 × 總覽＝4 張。手繪塗鴉另外用同一套取景對 1.16 上架版的基準逐像素比（1.16 基準共 22 張，藍／紫兩色，含「我的」與「獎勵商店」），容許差異只有日期與相對時間、示範資料順序、動畫相位、設定頁外觀區與「我的」頁的畫面風格卡（卡數、主題色名稱，見本節最後第二項的例外）；B／C 與經典簡約對加回塗鴉之前的 build 比，期望沒有差異。

| 畫面 | 要確認的狀態 |
|---|---|
| 選人畫面 | 4 個小孩各自顏色、3 個以上小孩的分排（`a407232`）不被截掉、家長管理按鈕 |
| 今天 | 待完成、已完成、審核中、退回、部分完成、過期六種任務卡同時出現；約定橫幅；連續天數；全完成後進度卡可點重播煙火 |
| 獎勵 | 買得起、已申請、還差 N 顆三種卡；本週收支；星星不足 toast |
| 我的 | 風格三卡（選中與未選中）、顏色四點（選中外環）、換頭像列、約定記錄 |
| 家長總覽 | 兩個以上小孩各用自己的顏色、待審核橫幅、另一台裝置刪除確認、旅行／成長入口、分頁列未讀徽章 |

**逐項檢查**

- [ ] 糖果貼紙／清爽繪本的畫面找不到墨色硬陰影（offset 實心複製）與卡片旋轉（B 的星寶、完成徽章、選人標題除外）。手繪塗鴉與經典簡約照 1.16 本來就有，不算。
- [ ] 糖果貼紙／清爽繪本：TodayView 已完成卡不再半透明、RewardCardView 買不起卡不再半透明（原 `TodayView.swift:660`、`RewardShopView.swift:487`）。手繪塗鴉照 1.16 保留 0.65／0.55（§4.5）。
- [ ] 糖果色卡片上沒有 `#4A5578` 次要字（粉底只有 3.82）；C 粉／綠 `button` 色上沒有白色文字（只允許白色勾勾圖示）。
- [ ] 綠色主題 B 的「已完成」、藍色主題 B 的「審核中」仍能靠徽章與文字分辨。
- [ ] 小孩甲切成 C、小孩乙維持預設的手繪塗鴉、家長選經典簡約：三人互不影響；關掉 App 重開後保持。
- [ ] 升級與全新安裝照 §4.5 的表：1.16 家長選過 `classic` 的仍是經典簡約，原本 `doodle`（或沒切過）的維持手繪塗鴉；小孩與選人畫面全部是手繪塗鴉、主題色不變；全新安裝所有人預設手繪塗鴉（不做升級偵測），糖果貼紙／清爽繪本純可選。TestFlight 裝過 1.17.0 (1)／(2) 的家長維持清爽繪本是預期結果（§4.5 註）。
- [ ] 切換卡：家長設定頁四張 2×2、小孩「我的」三張一列；塗鴉路是 1.16 的卡（emoji＋名稱＋一行說明，選中勾勾墨色＋黃），塗鴉縮圖跟主題色；四種風格互切即時生效，切回手繪塗鴉時畫面回到 1.16 的樣子；375pt 寬、英文、日文都不截字，日文名稱不在字中間折行。
- [ ] 手繪塗鴉的家長分頁列「審核」沒有未讀數字徽章（照 1.16）；糖果貼紙／清爽繪本才有。
- [ ] 切換風格時分頁列即時換樣式（沿用 `restyleExistingTabBars` 手法），不會跳回第一個分頁、不會關掉已開的 sheet。
- [ ] 繁體中文所有標題沒有缺字（不可用 Zen Maru 當繁中字型）；日文介面維持 Zen Maru。
- [ ] 所有可點元件 ≥ 44×44；VoiceOver 念得出「已完成」「等爸媽確認」「還差 N 顆」。
- [ ] 真機主執行緒堆疊只有 1 MB（模擬器 8 MB 測不到，1.17.0 (1) 就是在這裡當機）：模擬器用 `-Xlinker -stack_size 0x80000`（512 KB）建置，四種風格各走一次主要畫面不當機；`MainThreadStackGuardTests` 的型別深度門檻全過。
- [ ] 手繪塗鴉（小孩、家長、選人畫面）與家長端經典簡約的**版面與畫法**和 1.16 逐像素一致（回歸）。**例外（Austin 2026-09-20 確認，2026-09-24 起手繪塗鴉同樣適用）**：產品用語四種風格統一——主題色名稱「粉藍／粉綠／粉紫」改為「藍色／綠色／紫色」（粉紅不變）、區塊標題「主題配色」改為「主題顏色」（`Utilities/DoodleTheme.swift:11-14`、`Views/Doodle/DoodlePaletteSwitcher.swift:126`）；畫面風格卡從 1.16 的兩張（手繪／經典）變成小孩三張、家長四張 2×2。1.17 的行為修正（§4.5 最後一項）不改畫面。
- [ ] 驗收由 fresh subagent 進行（B／C 對照 10 張設計稿、手繪塗鴉對照 1.16 基準），不由實作者自驗。
