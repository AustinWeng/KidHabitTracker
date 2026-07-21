# 點點任務 1.8 — What's New

> 從 1.7 升級到 1.8，**零資料遷移**。所有任務、獎勵、星星、家庭資料完全保留。
> （1.7.1 的修復未曾單獨上架，全部併入本版。）

---

## 消費者版（App Store / TestFlight Release Notes）

### 中文（< 400 字，可直接複製貼上 ASC）

```
大家敲碗的功能來了，還有全新慶祝動畫！

任務與獎勵管理大升級：
- 長按拖曳調整任務、獎勵的排列順序
- 任務和獎勵都能直接編輯內容與星星難度，不用刪掉重建
- 任務可以指定一週哪幾天要做（例如只有週一到週五）
- 修正「刪除內建範本任務後小孩端仍然出現」的問題

完成任務更有成就感：
- 小孩交出任務時，星星噴泉入帳動畫
- 家長全部審核通過的那一刻，繽紛煙火大秀慶祝真正的 100%
- 點一下 100% 進度卡，隨時再看一次煙火

全新成長追蹤（家長端）：
- 記錄小孩身高體重，自動畫出成長曲線
- 對照 WHO 生長標準顯示身高、體重百分位
- 一眼看到「跟上個月比」與「近半年成長」

家長介面兩種風格：
- 手繪塗鴉（預設）或經典簡約，喜歡清爽原生質感的家長可以切換

更可靠的家庭同步：
- 跨裝置同步改為逐筆智慧合併，兩位家長同時操作不再互相覆蓋
- 家長在自己手機審核，小孩平板上的星星也會正確入帳

隱私強化：
- 家長 PIN 只留在裝置上，不再跟著家庭資料傳遞
- 小孩端修改生日、使用相簿照片當頭像需要家長 PIN

還有全新的 App 圖示，以及大量細節修正與效能改善。

適用版本：iOS 17.0 以上
```

### TestFlight「What to Test」補充

```
重點測試：
1. 任務長按拖曳排序、點任務直接編輯難度
2. 任務指定星期幾後，非指定日小孩端不出現
3. 小孩交任務→家長審核全部通過→小孩端自動放煙火（每天首次）
4. 家長端設定→外觀→切換「經典簡約」風格
5. 家長端「成長」tab：新增身高體重、看 WHO 百分位
6. 兩台裝置同時操作，確認資料互相合併不覆蓋
```

---

## 開發者版（內部 Changelog 摘要）

完整技術分析與修復記錄見 `ANALYSIS_1.7_REVIEW.md`（44 項發現＋1.8 路線圖）。

### 資料層（有 schema 變更——上架前必部署 CloudKit production schema）

- **新 @Model**：`GrowthRecord`（身高體重記錄）
- **新欄位**：`UserProfile.gender`、`UserProfile.starsUpdatedAt`、`TaskTemplate.sortOrder`/`updatedAt`、`Reward.sortOrder`/`updatedAt` 等 per-entity `updatedAt`
- **快照 v4**：`FamilySnapshotData` 含 instances/redemptions；tombstones；PIN hash 移出快照
- ⚠️ **上架前必做**：CloudKit Console → 確認 Development schema 有 `CD_GrowthRecord` 與新欄位 → **Deploy Schema Changes to Production**。未部署 = TestFlight/App Store build 同步靜默失效。

### 主要模組

| 模組 | 內容 |
|---|---|
| 同步 v4 | `SnapshotMergeService` 純函式合併引擎（updatedAt 仲裁＋tombstone＋statusRank＋totalStarsEarned max）；read-merge-write；v4 拒絕套用 version>4 快照 |
| 1.7.1 修復 | 範本刪不掉（四道防線＋啟動 `reconcileAssignments` 自癒）；sortOrder 拖曳排序；範本/獎勵就地編輯 sheet；`WeekdayPickerView` 指定星期 |
| 成長追蹤 | `GrowthStandardsService`（WHO LMS→Z→百分位，男女雙檔在 `Resources/GrowthStandards/`）；圖表＋參考帶＋上月/半年比較；10 歲後體重改 BMI |
| 慶祝動畫 | `CelebrationEffects.swift`：StarFountain（提交，半透明金星＝待審誠實語意）＋DoodleFireworksView（全 approved 自動一次/日/child，可點進度卡重播）；TimelineView+Canvas 純時間函數粒子；Reduce Motion fallback |
| 家長雙風格 | `ParentUIStyle` enum（doodle/classic）via EnvironmentKey，只在 ParentTabView 注入；classic＝原生 iOS 質感保留 palette primary；小孩端永遠 doodle |
| 調色盤修復 | `appPrimary` 錯接共用淡紫→改接 `current.primary`；21 處補 `@Environment(\.doodleTheme)` 訂閱；TabBar onChange 就地重刷；鎖 Light mode |
| 效能 | 移除 root 整樹隱式動畫（身分切換卡頓＋內容滑入的源頭）；四個裝飾元件 `withAnimation(.repeatForever)` 反模式改值綁定 `.animation(_, value:)` |
| App icon | 「夜空慶祝星」深紫夜空＋金色星寶＋煙火粒子（1024 無 alpha） |

### 測試

`KidHabitTrackerTests` 32 tests＝迴歸防線（SnapshotMerge 15／GrowthStandards 8／RecurrenceRule 6／DataSeederRestore 3）。動同步或 WHO 計算必跑。

### 新增 UserDefaults keys

- `parentUIStyle`（doodle/classic）
- `fireworksCelebratedDate-<childUUID>`（當日煙火防重複，存 yyyyMMdd）

### 升級驗證指引（實機）

1. 安裝 1.7 建立家庭＋任務＋完成幾項＋兌換
2. Over-install 1.8
3. 檢查：資料完整、星數正確、範本刪除後小孩端消失、兩裝置合併同步、成長記錄跨裝置出現
