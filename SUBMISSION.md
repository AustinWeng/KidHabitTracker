# 點點任務 — App Store 上架進度

> 上次更新：2026-09-25
> 目前版本：**1.16.0 (2) 已上架（2026-09-19 13:31 手動發布，READY_FOR_SALE）**，兩機實測紀錄見 TWO_PHONE_TEST_1.16.md｜前一版 1.13.0（2026-09-03）｜**1.15.0 (1)(2)** 只留 TestFlight，不單獨上 App Store｜**1.16.0 (2)** 已於 2026-09-19 07:33 送審，**同日中午審核通過（PENDING_DEVELOPER_RELEASE）**（發布方式 MANUAL：兩支實機測試後才由 Austin 手動發布；1.14 iOS 27 修正＋1.15 旅行回憶＋1.16 旅行回憶全家共享＋家庭刪除與同步安全修正同車），見下方「1.16.0」節｜**1.17.0**：(1)（提交 8bc5538，2026-09-24 02:56 上傳 TestFlight）真機一進家長頁就當機、不送審；(2)（839c63a，當機修正）2026-09-25 03:02 上傳 TestFlight；**送審改出 (3)＝手繪塗鴉加回來、所有人預設塗鴉的版本**（分支 claude/1.17-doodle），完整實測與 (3) 介面冒煙都通過才送審，見最上面「1.17.0」節
> 下次打開時請說：「**繼續上架點點任務**」

---

## 1.17.0 四種介面風格（手繪塗鴉加回、所有人預設塗鴉）＋跨 Apple ID 雙向同步（開關關閉）（TestFlight 已有 build 1、2；送審預定 build 3，尚未送審）

> **送審 build**：預定 **1.17.0 (3)**＝手繪塗鴉加回來的版本（分支 claude/1.17-doodle，目前 30cb237；獨立驗收通過、併回 claude/1.17、版號改 3 之後打包）。(1)（提交 8bc5538，分支 claude/1.17，2026-09-24 02:56 上傳 TestFlight）真機當機，不送審；(2)（提交 839c63a，2026-09-25 03:02 上傳 TestFlight，Upload succeeded）是當機修正版，用來跑三機實測。只動文件的提交不影響任何 build。
> **正式簽章**：Apple Distribution（team 4LBU4C8HPU）；entitlements aps-environment=production、icloud-container-environment=Production、兩個容器（`iCloud.com.austinweng.KidHabitTracker` 與 `iCloud.com.austinweng.KidHabitTracker.travel`）；Info.plist ITSAppUsesNonExemptEncryption=false。

### 發布策略
- **完整實測通過才送審**：三機實測（TWO_PHONE_TEST_1.17.md，當天照 RUNSHEET_1.17.md 走）在 (2) 上跑。**(3) 的同步程式與 (2) 相同，(3) 只做介面冒煙，不重跑實測腳本**（839c63a..30cb237 改的是畫面、風格模型、字串、測試與專案檔，`Services/`、`Models/` 一行都沒改）。**實測一定要在 (2) 上跑完**：(3) 起已申請、等家長確認的獎勵點了不再受理（擋重複申請，5559643 與 00ed38e），實測腳本 10-4「再兌換一次」只有 (2) 做得到；實測做完之前 A、B 不要更新到 (3)。實測與 (3) 的介面冒煙都通過之後才送 (3)。
- releaseType **MANUAL**：審核通過後由 Austin 手動發布。
- **審核備註走 B 路線**：揭露雙向同步由伺服器端開關控制、目前關閉，並承諾開放給 App Store 使用者之前，先送一版開啟狀態、審核員可以實測的版本（承諾句一字不動）。草稿在本機實測資料夾 `~/DianDianTest117/asc117/`（REVIEW_NOTES_1.17_B.md，中文對照 REVIEW_NOTES_1.17_B_zh.md），**Austin 過目後定稿**；2026-09-25 已把 New in 1.17 那句（selectable → two more interface styles）與 LOOK & FEEL 兩行改成四種風格、預設手繪塗鴉。APPSTORE_REVIEW_NOTES.md 等定稿後再更新。
- 遠端開關（appconfig-v1 的 memberSyncEnabled）在 1.17 上架期間一律是 0；雙向同步等下一版才打開。

### 1.17.0 (1) 真機當機與 (2) 的修正
- **症狀**：TestFlight 1.17.0 (1) 在 Austin 的 iPhone 15 Pro（iOS 27.0）一進家長頁就當機：`EXC_BAD_ACCESS`／`KERN_PROTECTION_FAILURE`，位址在主執行緒堆疊的保護頁，也就是主執行緒堆疊溢位。
- **原因**：家長畫面的 SwiftUI 型別巢狀太深。設定頁 `SettingsView.listWithSheet` 的 closure 把十個 `some View` 區塊的值攤在同一個 frame（Release 實測 378 KB），再加上 runtime `decodeMangledType` 解型別的遞迴（44 幀），撞到真機 1 MB 的主執行緒堆疊。iOS 27 的 TabView 在家長頁第一次渲染時就把每個分頁建起來，所以還沒點設定就當。模擬器的主執行緒堆疊是 8 MB，單元測試與截圖都測不到。
- **修正（69c7da0）**：SettingsView、DashboardView、TaskManagementView、ApprovalQueueView、RewardManagementView、TravelMemoryView、AgreementSheetView 七個家長畫面的區塊改成同檔的 private struct 子 View（不用 AnyView），父層只持有小 struct 值。型別深度：設定頁 74 → 50 層、ModifiedContent 372 → 63；總覽 48 → 21；約定 42 → 16；旅行 45 → 19。驗證：用 `-Xlinker -stack_size 0x80000`（512 KB，比真機更嚴）建置，Debug 與 ReleaseHooks、iOS 26.5 與 27.0、16 個畫面 × 3 種風格共 192 個案例全部畫出畫面；正式 Release 512 KB 手動走新手引導 → PIN → 總覽 → 審核 → 任務 → 獎勵 → 設定不當；全套 1,434 支測試 0 失敗；新增 `MainThreadStackGuardTests`（容器只有 struct、沒有 AnyView、型別深度門檻）。
- **(2)（839c63a）**：只改版號（build 1 → 2）與 RUNSHEET_1.17.md（開工條件改成 build 至少 (2)；P4 裝好 B 之後先做當機冒煙：家長五個分頁、設定頁捲到底、旅行回憶與約定頁）。2026-09-25 03:02 上傳 TestFlight。
- **之後加畫面或加分支的 View**：真機主執行緒堆疊只有 1 MB，要用 512 KB 堆疊的模擬器建置走一遍；`MainThreadStackGuardTests` 的深度門檻不要隨手調高。

### 手繪塗鴉加回（Austin 2026-09-24 定案）與 (3) 的計畫
- **定案**：1.16 的「手繪塗鴉」加回來當第四種風格，一律照 1.16 原樣。家長四選一（手繪塗鴉、糖果貼紙、清爽繪本、經典簡約），小孩三選一（手繪塗鴉、糖果貼紙、清爽繪本）。所有人預設手繪塗鴉（升級與全新安裝都是）；1.16 家長選過經典簡約的，升級後維持經典簡約；不做升級偵測。主題色名稱統一為「主題顏色」「粉紅／藍色／綠色／紫色」。規格見 DESIGN_1.17_STYLES.md §4（升級規則在 §4.5）。
- **實作**（分支 claude/1.17-doodle，已 rebase 到 839c63a）：2324f83 WP-A（`VisualStyle.doodle`、預設與遷移、`isLegacyLook` 全面替換、兩處走樣、測試）；670cd08 WP-B（小孩「我的」補回 1.16 版面）；00ed38e WP-C（「獎勵商店」補回 1.16 版面，兌換照走 `StarEventRecorder`）；5559643 WP-D（畫面風格切換卡的塗鴉卡與縮圖、家長四張 2×2、糖果貼紙／清爽繪本的獎勵卡擋重複申請）；7d86aa9（rebase 後的合併修正：縮圖拆 struct、塗鴉畫面的型別深度絆線）；30cb237（主題色卡的日文名稱不在字中間折行）。
- **開發線已驗證**（提交訊息）：512 KB 主執行緒堆疊閘門 19 個畫面 × 四種風格，Debug 與 ReleaseHooks × iOS 26.5／27.0 四組都 76/76；全套 1,469 支測試 0 失敗（1 支照舊跳過）；Release 乾淨建置 0 個 Swift 警告；手繪塗鴉的「我的」「獎勵商店」對 1.16 基準截圖（藍／紫）只剩 Dynamic Island、背景裝飾飄移、動畫相位與半像素進位的差異。**獨立驗收（對 30cb237）進行中。**
- **(3) 的步驟**：
  1. 30cb237 獨立驗收通過（有必修就先修）。
  2. 併回 claude/1.17；`CURRENT_PROJECT_VERSION` 改 3、xcodegen 重生；Release archive → 上傳 TestFlight。內部群組「測試」會自動拿到每個 build：上傳前確認三機實測已經在 (2) 做完；還沒做完的話，A、B 的 TestFlight 先關掉自動更新，免得實測中途被更新成 (3)。
  3. 真機介面冒煙（**不重跑三機實測腳本**）：手繪塗鴉下，家長五個分頁、設定頁捲到底、旅行回憶與約定頁；小孩四個分頁，「我的」捲到畫面風格卡、「獎勵商店」申請一次兌換再由家長處理；設定 → 外觀四張卡、「我的」三張卡各切一次再切回手繪塗鴉。任何閃退就停，手機接 Mac 拉當機紀錄。
  4. 注意：裝過 (1)／(2) 而且進過家長頁的手機，家長的風格已經被 (1)／(2) 存成清爽繪本（1.16 選過經典簡約的是經典簡約），升到 (3) 會照存值維持；小孩沒選過的才會變手繪塗鴉（DESIGN_1.17_STYLES.md §4.5 註）。所以在這兩支手機上要到設定 → 外觀手動選手繪塗鴉才看得到家長的塗鴉；「從 1.16 直接升上來、家長預設塗鴉」要用沒裝過 (1)／(2) 的裝置或模擬器（保留 1.16 資料覆蓋安裝）驗。App Store 使用者是從 1.16 直接升，不受影響。

### CloudKit（主容器 Production，**部署在上傳前**）
- [x] **Development 補欄位（2026-09-23）**：補上 1.17 會寫入、Development 還沒有的 18 個欄位（FamilySync 10 個、FamilyMember 8 個）。缺欄位在開關關閉時看不出來，要到建立者第一次寫擴充欄位、或成員第一次寫成員記錄時才整筆被拒（設定頁紅字「雲端服務設定中，請稍後再試或聯絡開發者」）；Production 的 Console 不能加欄位，只能回 Development 補好再部署。
- [x] **22:04 部署到 Production**：FamilySync 加 11 個 ext 欄位（含 9/19 就在 Development 的 extEpoch，都沒有索引）；新增 FamilyMember（14 欄，只有 familyCode 是 QUERYABLE）、AppConfig（5 欄）兩個型別。權限：FamilyMember `_icloud` Read＋Create、`_creator` Write、`_world` 無；AppConfig `_world`／`_icloud` Read、`_creator` Write；FamilySync 維持 `_world` Read、`_icloud` Create、`_creator` Write。Changes 分頁沒有任何 Delete／Remove，部署後讀回三個型別的欄位、索引、權限都符合預期。FamilySync 四個 1.16 舊欄位的自動索引（1.16 稽核 A2）刻意不在這次部署，之後另外單獨部署。
  **坑（Diff View 的假刪除）**：新型別依字母序排在舊型別前面時（FamilyMember 排在 FamilySync 前），文字 diff 會把舊型別顯示成「−」行（這次是 `RECORD TYPE FamilySync (` 和四個舊欄位，共 5 行），實際上沒有刪除。要看 Changes 分頁的語意清單有沒有 Delete／Remove，部署後再讀回舊欄位、索引與權限，確認都沒變。
- [x] **22:10 建立 appconfig-v1**（Console 開發者模式，沒有按 Act As iCloud Account）：memberSyncEnabled 0、generation 0、minBuild 0、heldChildDeletionHours 24，note 留空。Created By 與 Modified By 都是 Austin 的 `_1095e3d78c9d7b880c11aa725ed5f173`，和 AppConfigSwitch.swift 寫死的值逐字相同。
- 報告在本機實測資料夾：`~/DianDianTest117/SCHEMA_AUDIT_1.17.md`（部署前稽核）、`~/DianDianTest117/DEPLOY_1.17_REPORT.md`（部署與建立紀錄，含完整 Diff View 對照）。

### TestFlight
- [x] **2026-09-24 00:44 清理外部群組「Family」**（Austin 授權，經 App Store Connect API）：移出 3 位非本人測試員（只移出群組）、關閉不限人數的公開連結，只剩 sunfly。內部群組「測試」（mchiao、sunfly）照常自動拿到每個 build，沒有改動。紀錄在本機實測資料夾 `~/DianDianTest117/asc117/family_cleanup/`。
  **坑**：App Manager 金鑰 `CW4SRXXJ36` 寫群組（PATCH betaGroups、DELETE 測試員關聯）會回 403 FORBIDDEN_ERROR，要改用 **Admin 金鑰 `AX4U24N8CU`**。唯讀盤點照樣可以用 App Manager 金鑰。

### 送審 checklist
- [ ] 三機實測（TWO_PHONE_TEST_1.17.md）在 (2) 上全部通過。
- [ ] 塗鴉分支 30cb237 獨立驗收通過 → 併回 claude/1.17 → 1.17.0 (3) 上傳 TestFlight → 真機介面冒煙通過（上面「(3) 的步驟」）。
- [ ] 商店截圖 60 張：**Austin 還沒決定**沿用現有的新風格截圖（小孩糖果貼紙、家長清爽繪本），或改拍手繪塗鴉；兩案利弊見 APPSTORE_COPY_1.17.md 第九節。決定之前不推截圖。
- [ ] 描述改一句（【家長這邊】介面風格那一行改成四種，三語；草稿在本機實測資料夾 `~/DianDianTest117/asc117/DESCRIPTION_1.17_draft.md`，2026-09-25 已改）。
- [ ] What's New 用版本 A（APPSTORE_COPY_1.17.md 第一節，2026-09-25 已改成四種風格，不提雙向同步）。
- [ ] 審核備註 B 定稿（2026-09-25 已把 New in 1.17 那句與 LOOK & FEEL 兩行改成四種風格、預設手繪塗鴉；承諾句沒動）。
- [ ] 用 asc_push_117.py 推素材：`--build 3`；`--copy-file` 指到 repo 的 APPSTORE_COPY_1.17.md（腳本預設讀同層的 `docs117/APPSTORE_COPY_1.17.md`：暫存資料夾那份是搬進 repo 前的三種風格舊稿，本機實測資料夾那份已改名成 `docs117_搬進repo前舊版_勿用`，不帶這個參數會讀到舊稿或讀不到）；`--notes-file` 指到審核備註定稿；`--with-description`；推廣文字要換成 APPSTORE_COPY_1.17.md 第二節的新版就加 `--with-promo`（不加會留著 1.16 的推廣文字）；`--shots-dir` 指到決定好的那組截圖。先 dry-run 看過再 `--apply`。
- [ ] 送審。

### 已知延到下一版
- 開啟雙向之前必做的事（F27 (e)(f)、F30、低於 minBuild 的假舊版卡、build 號跨版本遞增、審核備註 B 路線的承諾等），見 SYNC_1.17_SPEC.md §13「開啟雙向前必做（下一版）」。

---

## 🗺️ 1.15.0 旅行回憶（TestFlight 1.15.0 (1)(2)；App Store 不單獨出，併入 1.16.0）

- 功能：家長總覽新增「旅行回憶」入口卡＋獨立頁（地圖／時間軸／旅程詳情／地點卡／新增旅行／手動選地點）。設計稿：Claude Design 畫布 https://claude.ai/artifact/VZCCZ4JRcggJteUKFPGEsw。
- 資料：三個新 model **TravelTrip／TravelPlace／TravelPhoto**（Family.trips 關係），只走本機＋自己 iCloud 私有庫鏡像，**不進家庭共享快照**（同 DiaryEntry 鐵則，SnapshotSchema 未動、版本仍 v4）。
  - **1.16 PR1 起改為獨立 Travel store**（`ModelConfiguration("Travel", cloudKitDatabase: .none)`，ModelStoreLayout）：Family.trips 關係移除、TravelTrip 改存 `familyId: UUID?`，不再走私有庫鏡像（1.16 的雲端路徑是 CKShare 共享區域，TRAVEL_SHARE_1.16_SPEC）；Family／快照多 4 個 optional 共享欄位（版本仍 v4）。1.15 主 store 的舊旅行列由首次啟動的 `LegacyTravelMigration` 搬進 Travel.store 後刪除（搬遷 PR 已完成，設計見 spec 四）；上 TestFlight 前的實機升級腳本見 spec 五。
- 隱私：不需要相簿或定位權限（PhotosPicker 回傳原檔含 EXIF GPS，壓縮前讀取，壓縮後照片本身不含位置）；座標只存私有庫 → App Privacy 維持「不收集資料」，PrivacyInfo.xcprivacy 不需新增。

### 送審 checklist
> 2026-09-18 起發布策略改為 App Store 直接出 1.16（1.15 只留 TestFlight），本節 checklist 由下方「1.16.0」節接手；以下保留作紀錄。

- [ ] ~~**CloudKit production schema 部署**~~（**作廢**：1.16 PR1 起旅行資料改存獨立 Travel store、不鏡射，CD_TravelTrip／Place／Photo 不需部署；雲端路徑改為 travel 容器，見 1.16 節 CloudKit checklist）原文：（上 TestFlight 前必做，否則私有庫鏡像靜默失效退回本機）：照 1.8 的做法備忘（下方）跑 `-initializeCloudKitSchema`，Console Development 應出現 **CD_TravelTrip、CD_TravelPlace、CD_TravelPhoto**（含 imageData_ckAsset）與 CD_Family 新增 trips 關係欄位 → Deploy Schema Changes to Production（diff 全為 Create/Modify 無刪除）→ 記錄日期與欄位數。
- [x] 版本號 bump 到 1.15.0（project.yml MARKETING_VERSION）＋ CURRENT_PROJECT_VERSION 歸 1。（1.15.0 (1)(2) 已上 TestFlight；2026-09-18 再 bump 為 1.16.0 (1)）
- [ ] What's New 三語（WHATS_NEW_1.15.md 草稿 → en／ja）。
- [ ] 審核備註（APPSTORE_REVIEW_NOTES.md）加一段：旅行回憶只讀使用者選取照片的 EXIF，不用定位權限；資料只在裝置與使用者 iCloud。
- [ ] App Store 行銷截圖：新增地圖頁＋旅程詳情兩張（三語 × iPhone 6.9"／iPad 13"）；截圖鉤子 `-screenshotMode -screenshotRole=parent -screenshotTab=travel [-screenshotTravel=timeline|trip|place|add|pick|empty] [-screenshotParentStyle=classic]`。
- [ ] ASC 1.14.0 版本記錄已存在（Prepare for Submission，年齡分級「社群媒體」問卷已答否）；~~若 1.14 與 1.15 同車送審，把該版本記錄的 versionString 改成 1.15.0 後掛 build~~ → 改成 **1.16.0**（見 1.16 節）。
- [ ] 實機驗證：真機用自己相簿的旅行照片走一次匯入（含一張截圖驗手動選地點）、iCloud 未下載的照片、關掉選擇器「位置」選項的照片。

---

## 🧭 1.16.0 旅行回憶全家共享（2026-09-19 已 Submit，build 2）

> **送審紀錄（2026-09-19）**：1.16.0 (2)（commit 153891d，含 family-delete-fix）上傳 → VALID → asc_push_116.py 推版號、三語文案、審核備註（3,943 字元）、60 張截圖、releaseType MANUAL、掛 build → 獨立唯讀驗收全數一致 → 07:33 送審，reviewSubmission `8d990eae-0363-4039-8bef-4b6ed2893c32`（WAITING_FOR_REVIEW）→ 同日中午 reviewSubmission COMPLETE、版本 **PENDING_DEVELOPER_RELEASE**，等 Austin 兩機實測後手動發布 → 兩機實測主線 1a–3e 全數通過（TWO_PHONE_TEST_1.16.md）→ **13:31 經 API 發布（appStoreVersionReleaseRequests），READY_FOR_SALE**。build 1 只留 TestFlight（它有「加入的家長能刪整個家庭」的問題，不要再裝）。
> **同日 12:2x–12:3x（Austin 授權，經 Console／ASC 網頁）**：CloudKit FamilySync `_icloud` 退回 Create 並部署 Production；App Privacy 標籤改為 5 種資料（Device ID、Photos or Videos、Health、Name、Other User Content，全部 Not Linked／App Functionality／非追蹤）並發布。

### 發布策略（Austin 2026-09-18 決定）
- **App Store 直接出 1.16.0**，1.15 只留 TestFlight（1.15.0 (1)(2)），不單獨送審。1.16.0 一車帶三件事：**1.14** iOS 27／Xcode 27 修正（錄音取消還原鎖屏、拔耳機／音訊重置收尾、播放後釋放音訊、前景通知）、**1.15** 旅行回憶、**1.16** 旅行回憶全家共享（CKShare 共享區域，TRAVEL_SHARE_1.16_SPEC.md）。
- ASC：既有 **1.14.0** 版本記錄（Prepare for Submission、尚無 build、年齡分級問卷已答否）**不另建版本**，把 versionString 改成 **1.16.0** → 掛 build → 填三語 What's New（WHATS_NEW_1.16.md）。同 1.12.2→1.13.0 的做法（hotfix 與批次修正併成一次送審，沿用既有版本記錄改名）。
- 版號（已改，2026-09-18）：project.yml `MARKETING_VERSION` **1.16.0**、`CURRENT_PROJECT_VERSION` **1**（1.15.0 用掉 (1)(2)，1.16.0 從 (1) 重新起算）。
- 程式（已改，2026-09-18）：`KidHabitTracker.entitlements` 列兩個容器（主容器＋`iCloud.com.austinweng.KidHabitTracker.travel`）；app target `SWIFT_ACTIVE_COMPILATION_CONDITIONS: "$(inherited) TRAVEL_SHARE_CONTAINER_READY"`（Debug＝`DEBUG TRAVEL_SHARE_CONTAINER_READY`、Release＝`TRAVEL_SHARE_CONTAINER_READY`），引擎從此會建 travel 容器的 CKContainer。真機建置若報「Provisioning profile doesn't include the iCloud container」＝Portal 那邊還沒掛好，不是程式問題。

### CloudKit checklist（TestFlight 走 Production，**部署一律在上傳前**）
- [x] **主容器** `iCloud.com.austinweng.KidHabitTracker`：CD_Family 4 個新欄位（travelShareURL／travelShareUpdatedAt／travelShareGeneration／travelOwnerRecordName）**已於 2026-09-18 部署 Production** ✅（Austin 確認）。
- [x] **travel 容器** `iCloud.com.austinweng.KidHabitTracker.travel`：**2026-09-18 六步全部完成** ✅（Austin 同意建容器與部署）。Portal 建容器（描述 KidHabitTracker Travel）→ App ID 顯示 Enabled iCloud Containers (2) → Austin 的 iPhone 15 Pro 跑 `-seedTravelShareSchema` 印 `wrote 3 record types` → Development 逐欄核對（TravelTrip 10 欄、TravelPlace 16 欄、TravelPhoto 10 欄，與 TravelShareCodec 一字不差；title／note／name／adminArea／locality／firstTags／quote 為 ENCRYPTED STRING，latitude／longitude 為 ENCRYPTED DOUBLE，takenAt 為 ENCRYPTED TIMESTAMP）→ Deploy to Production（diff：Create 4 record types 含 cloudkit.share、Create 49 indexes、_world／_icloud／_creator 預設授權，無刪除）→ Production 再開確認 TravelPhoto 10 欄在。下面是原始步驟（之後 Codec 加欄位時照做）：
  1. Developer Portal → Certificates, Identifiers & Profiles → Identifiers → **iCloud Containers** 建 `iCloud.com.austinweng.KidHabitTracker.travel`。
  2. App ID `com.austinweng.KidHabitTracker` → iCloud capability → 勾上新容器（自動簽章的 development／distribution profile 會重新產生）。
  3. **實機 Debug build 帶 `-seedTravelShareSchema`**：Xcode → Product → Scheme → Edit Scheme → Run → Arguments Passed On Launch 加 `-seedTravelShareSchema`，裝到已登入 iCloud 的真機執行（設定頁「啟用 iCloud 同步」開著）。App 啟動時會在 travel 容器 **Development** 私有庫寫入 **TravelTrip／TravelPlace／TravelPhoto** 三種 record type 各一筆「所有欄位非 nil」的記錄（含 CKAsset 與 encryptedValues 欄位，欄位清單以 `TravelShareCodec.schemaSeedRecords`／`encryptedKeys` 為準）再整個 zone 刪掉；Xcode console 應印 `[TravelShare] schema seed wrote 3 record types`。印 `wrote 0`＝gateway 沒建起來（真機未登入 iCloud／主開關關／跑在模擬器）；印 `failed: containerUnavailable`＝第 1／2 步沒完成或 profile 沒更新。
  4. CloudKit Console → travel 容器 → **Development** → Schema → Record Types：核對三種 record type 都在、欄位齊（encrypted 欄位在 Console 只看得到名字看不到值，正常）。
  5. **Deploy Schema Changes to Production**：diff 應全為 Create、無刪除 → 部署 → 在這裡記日期。
  6. 上傳 TestFlight 前再開一次 **Production** 確認三種 record type 都在。之後每次 Codec 加欄位：改程式 → 重跑第 3 步 → 再部署（Production 欄位型別不能改、只能加；`TravelShareSchema.version` 同步 bump）。

### 實機驗證（上 TestFlight 前必跑）
- **兩台不同 Apple ID 的手機**：照 TRAVEL_SHARE_1.16_SPEC.md **§五** 逐項跑（owner 選舉／participant 自動接受／照片分批補抓中途殺 App 續傳／同時編輯不同欄位／刪除永遠贏＋封面重算／encryptedValues 在 Console 不可讀／owner 刪除所有資料／配額不足文案／owner 消失接手／換家庭代碼／開關／行動網路政策／版本閘門／300 張效能與記憶體），TestFlight＋Production 再重跑核心項。
- **1.15 → 1.16 升級**（spec §五「1.15 → 1.16 升級腳本」，三步）：Austin 的手機裝著 1.15 TestFlight build 且有旅行資料，是唯一的升級樣本。覆蓋安裝 1.16 後：主 store 就地輕量遷移（TravelTrip 換 ZFAMILYID、Family 加 4 欄）；**舊旅行列由 `LegacyTravelMigration`**（搬遷 PR，已在分支上）在第一次啟動從主 store 讀進 Travel.store、再刪主 store 舊列（Xcode console：`[LegacyTravelMigration] staged 4 trips / 8 places / N photos …` 接著 `inserted 4/8/N, skipped 0 trips, deleted 4/8/N legacy rows`）；私有庫既有的 CD_TravelTrip／Place／Photo 不在 1.16 鏡射的 configuration 裡，鏡射會不會順手刪掉沒證據、不刪也無妨。驗證點：正常啟動、同步診斷卡無「錯誤詳情」、家庭／小孩／任務／日記完好、旅行頁看得到舊旅行**含照片**、`-com.apple.CoreData.CloudKitDebug 1` 下鏡射匯入不反覆報錯、升級後新增旅行只落在 Travel.store、（可選）「刪除所有資料」後 Application Support 的 KidHabitTracker.store 與 Travel.store 三張旅行表都是 0 列。

### 送審 checklist
- [x] 搬遷 PR（`LegacyTravelMigration`：主 store 舊旅行列 → Travel.store，含 externalStorage 照片 blob；7 題單元測試含真實 1.15 fixture）——分支上已完成，隨 PR3 一起 merge。
- [x] travel 容器 Production 部署（上方 CloudKit checklist 第 1～6 步）——2026-09-18 完成。
- [x] 搬遷反駁式審查兩條 must 修正（commit 63212b0）：Travel.store 退到記憶體模式時不搬不刪；啟動路徑只偵測、不讀照片 bytes（背景推播喚醒不再吃記憶體）；逐趟讀寫；刪除失敗寫進設定頁診斷卡＋重試上限。另有獨立驗證員的 IndependentMustVerificationTests（純 sqlite 讀取、不依賴修正員斷言）。
- [x] 1.15→1.16 升級實機（部分）：Austin 的 iPhone 已實跑搬遷，`staged 3 trips / 3 places / 3 photos` → `inserted 3/3/3 … deleted 3/3/3`；拉 App 容器檔案清單確認 `.Travel_SUPPORT/_EXTERNAL_DATA` 有三張照片（405／529／657 KB）；第二次正常啟動搬遷不再跑、CoreData 與鏡射錯誤 0 筆（首次搬遷後有兩行鏡射 clone 已刪外部檔的一次性錯誤，已自癒）。雙機項目仍待第二支手機。
- [ ] 兩台實機腳本＋1.15→1.16 升級腳本跑過、結果記在這裡。
- [x] What's New 三語：WHATS_NEW_1.16.md（zh-Hant／en／ja 已寫，2026-09-18；送審前 Austin 過目定稿）。
- [ ] 審核備註（APPSTORE_REVIEW_NOTES.md）補兩段：1.15 旅行回憶只讀使用者選取照片的 EXIF、不用定位權限；1.16 共享走第二個 iCloud 容器的 CKShare，資料只在使用者之間的 iCloud，開發者不存取；App Privacy 維持「不收集資料」。
- [ ] 行銷截圖：旅行地圖＋旅程詳情（1.15 鉤子 `-screenshotTab=travel`）＋共享狀態（`-screenshotTravelShare=waiting|syncing|error|intro`），三語 × iPhone 6.9"／iPad 13"。
- [ ] ASC：1.14.0 版本記錄改名 1.16.0 → 掛 build → 三語 What's New → 送審。
- [x] TestFlight 上傳：**1.16.0 (1) 已於 2026-09-19 00:08 上傳成功**（archive 內含兩個 iCloud 容器；正式簽章 aps-environment=production、icloud-container-environment=Production、beta-reports-active=1）。
  ⚠️ **坑**：entitlements 新增 iCloud 容器後，第一次 export 用 App Manager 金鑰 `CW4SRXXJ36` 會失敗——「Cloud signing permission error」＋本機快取的「iOS Team Store Provisioning Profile」不含新容器。App Manager 沒有重新產生描述檔的權限，要改用 **Admin 金鑰 `AX4U24N8CU`** 跑 `-exportArchive -allowProvisioningUpdates`，Xcode 才會產生含新容器的 App Store 描述檔。之後同一組 capability 不變時，App Manager 金鑰又能照常上傳。

---

## 🎙️ 1.11.0 語音日記（2026-08-01 已 Submit）

- **狀態：Waiting for Review**（2026-08-01 23:22 送出，「1 Item Submitted」確認畫面已見；過審自動上架）
- 送審內容：build 1.11.0 (5)＋三語描述/關鍵字/What's New/宣傳文字＋三語副標換新
  （任務、獎勵、日記，陪孩子長大／Chores, stars & kids' diary／おてつだい・ごほうび・にっき）
  ＋審核備註 1.11 段＋六組截圖各 10/10（繁中兩尺寸換掉 1.9 的約定兩張，en/ja 直接補位）

- **build 1.11.0 (5)**：核心（1）→ 錄音檔 finalize 修復（2）→ 停頓字幕連續聽寫（3）
  → **字幕真兇：辨識器每句歸零**（4）→ 匯出手機動線改善（5）
- **CloudKit production schema 已部署**（2026-08-01）：Create CD_DiaryEntry（27 欄，
  含 audioData/photo1~3Data 及各自 _ckAsset）＋33 索引＋3 個 security role Modify，
  **零刪除**；Production 環境已驗證。日記＝本機＋自己 iCloud 私有庫，不進家庭共享快照。
- ASC 1.11.0：三語描述／關鍵字／What's New／宣傳文字全部更新（繁中補上先前漏寫的
  約定機制與成長追蹤）、審核備註加語音日記段、綁 build 5、12 張日記行銷截圖
  （中英日 × iPhone 6.9"/iPad 13" × 列表＋錄音頁；繁中位置已滿故換掉 1.9 的兩張約定截圖）

### 1.11 開發期間的三個關鍵教訓（下次照抄）

1. **媒體管線一定要驗「親手錄的檔」**，不能只驗 demo 種子——1.10 的壞檔 bug 就是
   demo 走另一條路所以沒抓到（tap closure strong capture AVAudioFile → moov 永不落盤
   → 入庫壞檔且原檔已刪＝原聲永久遺失）。修法＝box 間接持有＋removeTap→stop→釋放
   順序＋入庫前 DiaryAudioValidator 三道閘門，驗不過絕不刪原檔。
2. **行為型 bug 第一時間要實機錄影，不要靠 API 心智模型推理**。「停頓後字幕消失」
   連兩次診斷錯誤（先猜任務結束要重啟、再猜是自己加的降級防護），都是 Austin 給的
   17 秒錄影一次定案：**on-device 辨識停頓後任務不會結束，而是把 transcript 歸零
   從下一句重算**；照單覆蓋顯示＝前句被刪。真修＝isNewUtterance 自行比對前後文字
   判句子邊界（延長／共同前綴≥60% 視為同句修訂；分岔或大幅變短＝新句先收舊句）。
3. **「保護機制」可能比它要防的問題更糟**。build 2 我加的「連續失敗就降級」把靜默
   時的正常「沒聽到語音」誤判成故障，1.5 秒就關掉字幕、把畫面上的字整段換成提示語。
   現在的原則：UI 永遠優先顯示已經取得的內容，降級路徑不得抹掉既有資料。

### 匯出備份在 iPhone 上的限制（實測）
iOS「檔案」App 預覽 HTML **不播放媒體**（QuickLook 限制；改成 data URI 內嵌也一樣），
但**照片會顯示**、直接點 media 裡的 .m4a 也能正常播。故 1.11 的作法：錄音檔名帶上
日期＋日記開頭 12 字（手機上一眼可辨、點了就聽），HTML 頂端加提示卡說明
「電腦上可直接播放；iPhone/iPad 請進 media 資料夾」。電腦上開 index.html 一切正常。

---

## 🌏 1.10.0 多語系版送審（2026-07-31 已 Submit）

- **狀態：Waiting for Review**（2026-07-31 20:36 送出，「1 Item Submitted」確認畫面已見；過審自動上架）
- 綁定 build **1.10.0 (1)**（ASC 曾提示「Newer Build Available」＝1.11.0(1)，刻意不選——1.11 尚未真機驗證與部署 schema）
- **首次美日雙市場**：Pricing and Availability 已加開 **Japan**（原：台灣／美國／中國大陸；「Processing to Available」24 小時內生效）
- ASC 三語商店頁（全部網頁自動化完成）：
  - App 名稱／副標：zh 點點任務・讓孩子養成好習慣的星星獎勵 App／en **DotDot Tasks**・Kids' chores & star rewards／ja **ポチポチクエスト**・おてつだい×ほし×ごほうび
  - en-US：描述 1190 字元、關鍵字 82、What's New、Promotional Text
  - ja：描述 527 字元、關鍵字 43、What's New、Promotional Text（丁寧語）
  - zh What's New：「點點任務會說英文和日文了！」
  - 審核備註：前置補「1.10 多語言」段
  - 行銷截圖：en/ja × (iPhone 6.9" 8 張＋iPad 13" 8 張)＝**32 張**（用 1.10.0(1) 的碼拍，無日記 tab；zh 原 20 張未動）
- **ASC 加語言的坑**：新增 localization 時 ASC 會把主語言（zh）內容**預填**進新語言欄位，不是空的——必須逐欄覆蓋，否則會把中文送上美日商店。
- **en/ja 截圖上傳實戰**（Media Manager）：新語言初始為「Using Chinese (Traditional)」fallback，要先點該尺寸區的 **Edit** 建立自己的截圖集才會出現 Choose File；原生 picker 對合成鍵盤事件完全無效（Cmd+Shift+G 手法失效），改「把檔案複製到 picker 當前資料夾的子目錄→純滑鼠雙擊選檔」＋用名稱欄排序切換讓目標檔都在可視範圍。

---

## 🆕 1.9.0 正式送審（2026-07-29 已 Submit）

- **狀態：Waiting for Review**（2026-07-29 00:39 送出，「1 Item Submitted」確認畫面已見；過審自動上架）
- 前情：1.8.0 已由 Austin 送審並過審上架（ASC 顯示 Ready for Distribution），故 1.9.0 為全新版本（非改草稿）。
- ASC 1.9.0 版本內容（全部網頁自動化完成）：
  - What's New＝1.9 聚焦版（約定機制六點＋配色/雙風格一句＋收尾）
  - Build 綁 **1.9.0 (1)**（TestFlight processing 完成後由 Add Build 選入）
  - 審核備註全文更新：新增【1.9 版新增：約定機制】段（含建議測試流程：記約定→小孩端提示→補救→審核通過星星加回）
  - 截圖：繼承 1.8 的 16 張＋**補 4 張約定機制**（iPhone 6.9" 與 iPad 13" 各 2 張，位置 9=家長記約定 sheet、10=小孩全螢幕提示；一張一張傳保順序）
  - Release 設定＝過審自動釋出（沿用）
- 截圖上傳實戰補充（Media Manager 版，2026-07-29）：
  1. 版本頁的截圖區在「沿用 6.9"」狀態下 Choose File 是 **disabled**，別點 Edit（那是 6.5" 專屬編輯、規格不合）——走「**View All Sizes in Media Manager**」，6.9"/13" 區的 Choose File 才可用。
  2. 開原生 picker 仍要**實體點擊**（cliclick）；Chrome 偵錯橫幅會自己出現/消失造成座標上移下移 ~34pt，**每次點擊前重拍全螢幕讀當下座標**，並把「activate Chrome→點擊→後續鍵鼠」塞進同一條指令避免 Claude 視窗搶前景。
  3. picker 的 Go to（Cmd+Shift+G）在 picker 沒開時會變成 Chrome 頁內搜尋（find bar）——先確認 picker 真的開了；Go to 面板按 Enter 不可靠，**雙擊建議列**再點「打開」最穩；picker 會記住上次資料夾，第二張起直接雙擊檔名即可。
- 送審後待辦：過審信件後確認上架；Austin 的 iPhone 從 TestFlight/App Store 更新掉 debug build。

## 🆕 1.8.0 正式上架準備（2026-07-21）

### 版本內容
完整功能清單與消費者文案見 [WHATS_NEW_1.8.md](WHATS_NEW_1.8.md)；審核備註見 [APPSTORE_REVIEW_NOTES.md](APPSTORE_REVIEW_NOTES.md)。
**有 schema 變更**（新 model GrowthRecord＋新欄位），上架前必部署 CloudKit production schema。

### TestFlight 歷程（1.8.0）
- Build 1–5：開發疊代（同步 v4 → 隱私 → 成長追蹤 → 慶祝動畫/成長頁 Doodle → 家長雙風格＋新 icon）
- **Build 6（送審候選）**：煙火改家長審核完 100% 才觸發＋移除切換卡頓動畫；iPhone＋iPad 全面驗證 PASS（32 unit tests 綠）
- Build 6 上傳記錄：2026-07-21 18:59 `xcodebuild -exportArchive` 直傳 **Upload succeeded**（archive：`build/KidHabitTracker_v1.8.0_b6.xcarchive`）

### 正式送審 checklist
- [x] What's New 文案（WHATS_NEW_1.8.md，<400 字純文字可直貼）
- [x] 審核備註更新（PIN 0000 流程、1.8 功能摘要）
- [x] iPad 全頁面驗證（13"＋mini、直＋橫、兩種家長風格、煙火）
- [x] **CloudKit production schema 已部署**（2026-07-21）：Create CD_GrowthRecord/CD_Achievement/CD_RewardRedemption＋8 個既有 type 補欄位＋11 組索引，Console 顯示「Changes Deployed」、Production 環境已驗證 CD_GrowthRecord (18 fields) 存在。
  做法備忘（下次改 schema 照抄）：模擬器鎖 CloudKit `.none`＋真機 just-in-time 導致新 model 上不了 development schema——用 DEBUG 鉤子 `-initializeCloudKitSchema`（KidHabitTrackerApp.swift，官方 initializeCloudKitSchema API 一次推齊）：
  1. `xcodebuild -configuration Debug -destination 'platform=iOS,id=<device-udid>' -allowProvisioningUpdates build`（真機需登入 iCloud）
  2. `xcrun devicectl device install app --device <udid> <path>/KidHabitTracker.app`
  3. `xcrun devicectl device process launch --device <udid> com.austinweng.KidHabitTracker -- -initializeCloudKitSchema`（注意 `--` 分隔）
  4. CloudKit Console → Development → 確認新 record types/欄位 → Deploy Schema Changes to Production → 檢查 diff（應全為 Create/Modify 無刪除）→ Deploy
  5. 跑完把手機上的 debug build 換回 TestFlight 版
- [x] App Store 行銷截圖重拍：16 張（iPhone 6.9" 1320×2868×8＋iPad 13" 2064×2752×8），存 `build/appstore_screenshots_1.8/`
- [x] **ASC 1.8.0 版本已建好草稿**（2026-07-21）：What's New 貼上、16 張截圖換新（順序 01→08）、build 6 綁定、審核備註更新（PIN 0000/1.8 功能/權限說明）、Release 設定＝過審自動釋出——**只剩「Add for Review」由 Austin 按**
- [x] Austin 已送審且過審上架（ASC 顯示 1.8.0 Ready for Distribution，2026-07-29 確認）

備忘（ASC 網頁自動化三坑，下次照抄）：
1. API key CW4SRXXJ36 是 Developer 角色——能傳 build 不能建版本/編 metadata（fastlane deliver 會 403 forbidden），版本操作走網頁。
2. 截圖上傳：CDP/JS 合成點擊開不了原生 file picker——用 CDP `cf.focus()` ＋ osascript 實體 `keystroke return` 開 picker（picker 屬 openAndSavePanelService 獨立行程，偵測不到 Chrome sheet 是正常的）；選檔用 Cmd+Shift+G 貼**檔案完整路徑**（pbcopy＋Cmd+V）→ return 選中 → return 打開；多檔全選上傳順序不可控，**要順序就逐張傳**。
3. 座標點擊陷阱：javascript_tool 使用時 Chrome 頂部會出現「已開始偵錯」橫幅，把頁面推移 ~45pt——座標換算是移動靶，一律用 focus＋鍵盤或 CDP ref 點擊。

---

## 1.7.0 發布準備(2026-04-22)

### 改動範圍
**純 UI 改版,資料層零改動。** 從 1.6 升級到 1.7 的用戶**不會遺失任何資料**。

- ✅ Models/ 完全未動(Family / UserProfile / TaskTemplate / TaskInstance / Reward / RewardRedemption / StreakRecord / Achievement / LevelDefinition)
- ✅ Services/ 完全未動(PointsService / TaskSchedulerService / CloudKitSyncService 等)
- ✅ SwiftData schema 相容
- ✅ CloudKit schema 相容
- ✅ 既有 UserDefaults keys 全部保留

詳見:[WHATS_NEW_1.7.md](WHATS_NEW_1.7.md)

### 1.7 新增功能
- [x] 手繪塗鴉風視覺系統(DoodleTheme / DoodleCard / DoodleButton / 星寶吉祥物 等)
- [x] 四組主題配色:粉紅 / 粉藍 / 粉綠 / 粉紫
- [x] **每個小孩獨立主題偏好**(寫入 `doodlePalette.<childUUID>` UserDefaults key)
- [x] 手寫風字體:Fredoka / Gaegu / Caveat / Zen Maru Gothic(Google Fonts OFL 商用)
- [x] 深度重繪 ProfilePicker(星寶氣泡、太陽/雲/彩虹裝飾、雙色漸層小孩卡、深紫家長按鈕)
- [x] 全畫面風格一致化(Today / Rewards / MyProfile / Dashboard / Settings)

### 上傳紀錄
- [x] `xcodegen generate` + `xcodebuild archive` — ARCHIVE SUCCEEDED
- [x] `xcodebuild -exportArchive` → IPA 10 MB
- [x] 簽章驗證:Apple Distribution / aps-environment=production / beta-reports-active=true / icloud-container-environment=Production
- [x] `xcrun altool --upload-app` — **UPLOAD SUCCEEDED**
  - **Delivery UUID: `fca9989b-c856-4be5-90c6-d0256eefeddc`**
  - 10–30 分鐘後在 ASC → TestFlight 會從 Processing → Ready to Test

### 待辦(手動在 ASC 網頁做)
- [ ] **Export Compliance**(首次 1.7 build 需回答加密聲明)
  - ASC → App → TestFlight → 1.7.0 Build 1 → Missing Compliance
  - 點點任務沒用自訂加密,可勾「Uses encryption that is exempt from export regulations」
- [ ] **填 TestFlight What to Test** — 複製 [WHATS_NEW_1.7.md 的消費者版](WHATS_NEW_1.7.md) 貼上
- [ ] **加測試員** — Internal Testing 先驗證實機
- [ ] (待決)App Store 截圖更新 — 1.7 UI 大改,若要送 App Store Review 建議重拍
- [x] 字體授權 `FONTS_LICENSE.md`(1.7.0(2),App 內亦可檢視)

### Release Notes(ASC 用)
見 [WHATS_NEW_1.7.md 的「消費者版」](WHATS_NEW_1.7.md)

---

## 📜 歷史版本

## ✅ 已完成

### 環境與憑證
- [x] Apple Developer Portal capability：iCloud CloudKit、Associated Domains、Push Notifications
- [x] Apple Distribution 憑證 `8682C7D67FD795157E78C4FAE7CFEB8B9E1B98FC`
- [x] Provisioning Profile 已下載並內嵌到 IPA
- [x] App Store Connect App 記錄（Bundle ID `com.austinweng.KidHabitTracker`）
- [x] ASC API Key `~/.appstoreconnect/private_keys/AuthKey_CW4SRXXJ36.p8`
  - Key ID：`CW4SRXXJ36`
  - Issuer ID：`69a6de82-ed2e-47e3-e053-5b8c7c11a4d1`
  - Team ID：`4LBU4C8HPU`

### 1.5 版新增功能 & 修正
- [x] **刪除所有家庭資料**（App Store Review Guideline 5.1.1(v)）
  - 需再次輸入家長 PIN（3 次錯誤 30 秒冷卻、5 次鎖定）
  - 二次確認 alert
  - 清除本機 SwiftData + familyCode + 通知排程
  - CloudKit public DB tombstone（`family-<code>-tombstone`）+ 刪除資料 record
  - 另一台裝置下次啟動時自動偵測 tombstone → 自動清本機 + 跳 alert
- [x] **PrivacyInfo.xcprivacy** 補 `NSPrivacyCollectedDataTypes`：Name、Other User Content、Photos or Videos（皆未連結、未追蹤、App Functionality）
- [x] **Info.plist 加 `CFBundleIconName: AppIcon`** — 修 ASC 網頁 icon 線框問題

### TestFlight
- [x] Build 1.5 (1) — 初版（已被 (3) 覆蓋）
- [x] Build 1.5 (2) — 加刪除功能 + PIN 驗證
- [x] Build 1.5 (3) — tombstone 跨裝置刪除 + 修 icon（**要送審這版**）
  - Delivery UUID：`cd3f1f44-62a5-4c3e-a74c-4824c19ab4a0`
  - TestFlight External Group「Family」：Waiting for Review（~24–48h）

### CloudKit
- [x] Production schema 已 deploy
- [x] 兩台真機實測 tombstone 跨裝置刪除傳遞驗證通過
  - Device A 刪除 → Device B 下次回前景 → 自動清本機 + 顯示「家庭已被刪除」alert ✓
  - Production Public DB 查到 `family-B69JNL-tombstone` record，原資料 record 已消失 ✓

### App Store 素材
- [x] 截圖 7 張 × 2 sizes：`AppStoreScreenshots/v1.5/`
  - `6.9_iPhone_17_Pro_Max/` — 1206×2622
  - `13_iPad_Pro_M5/` — 2064×2752
- [x] 用 `-screenshotMode` 啟動參數配合 `DataSeeder.seedScreenshotDemoData` seed 資料
- [x] SettingsView + `CloudKitSyncService.syncNow` 在 screenshot mode 略過 CloudKit 寫入（避免 sim 上紅色 sync error）
- [x] App Review Notes：`APPSTORE_REVIEW_NOTES.md`（含 PIN `0000`、測試流程、App Privacy 問卷對照）

---

## ⏳ 剩下要做的

### 1. 等 TestFlight Beta App Review 過（可並行）
External Group「Family」的 2 位測試者要等 Apple Beta Review 通過（~24–48h）才能裝。過了之後同版本後續 build 自動 approve。

### 2. App Store Connect 填完欄位並送審

- [ ] **App Information**
  - Subtitle：`讓孩子養成好習慣的星星獎勵 App`
  - Primary Category：**Lifestyle**（刻意不進 Kids Category，避免外部連結 Parental Gate）
  - Secondary Category：空
  - Content Rights：No（不含第三方內容）
  - Age Rating：4+
- [ ] **Version Information（1.5）**
  - Promotional Text（170 字內）
  - Description（純文字，無 emoji — ASC 對 Description 的字元驗證嚴格）
  - Keywords：`任務,習慣,獎勵,兒童,星星,集點,家長,家庭,育兒,小孩`
  - Support URL：`mailto:mchiao.weng@gmail.com`
  - Marketing URL：空
  - Privacy Policy URL：`https://www.privacypolicies.com/live/1362d73e-1319-4a7c-88e8-ca1e6eb9fdb0`
- [ ] **截圖上傳**
  - 6.9" iPhone：拖 `AppStoreScreenshots/v1.5/6.9_iPhone_17_Pro_Max/` 的 7 張按編號順序
  - 13" iPad：拖 `AppStoreScreenshots/v1.5/13_iPad_Pro_M5/` 的 7 張
- [ ] **App Privacy** 問卷：依 `APPSTORE_REVIEW_NOTES.md` 最後一節
  - 勾 Contact Info → Name
  - 勾 User Content → Photos or Videos + Other User Content
  - 三項都：Linked=No、Tracking=No、Purpose=App Functionality
- [ ] **App Review Information → Notes**：整段貼 `APPSTORE_REVIEW_NOTES.md` 的「Review Notes」段（含 PIN `0000` 提示）
- [ ] **Export Compliance**：Uses Encryption=Yes、15 CFR 740.17(b)(3)(i) exemption=Yes
- [ ] **Build** 選 1.5 (3)
- [ ] 右上 Save → Add for Review → **Submit for Review**

### 3. 等 App Store Review 結果
通常 24–48 小時有結果，會 email 通知。

---

## 🛠️ CLI 備忘

### 新 Build 完整流程

```bash
cd "/Users/austinweng/Library/CloudStorage/GoogleDrive-mchiao.weng@gmail.com/我的雲端硬碟/Claude/獎勵app"

# 1. Bump CURRENT_PROJECT_VERSION in project.yml
# 2. 重新生成 xcodeproj
xcodegen generate

# 3. Archive
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild archive \
  -project KidHabitTracker.xcodeproj \
  -scheme KidHabitTracker \
  -configuration Release \
  -destination "generic/platform=iOS" \
  -archivePath "build/KidHabitTracker_v1.5_bN.xcarchive" \
  -allowProvisioningUpdates

# 4. Export signed IPA
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -exportArchive \
  -archivePath "build/KidHabitTracker_v1.5_bN.xcarchive" \
  -exportPath "build/KidHabitTrackerExport_v1.5_bN" \
  -exportOptionsPlist "build/ExportOptions.plist" \
  -allowProvisioningUpdates

# 5. Upload
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun altool --upload-app \
  --type ios \
  --file "build/KidHabitTrackerExport_v1.5_bN/KidHabitTracker.ipa" \
  --apiKey CW4SRXXJ36 \
  --apiIssuer 69a6de82-ed2e-47e3-e053-5b8c7c11a4d1
```

### 重拍 App Store 截圖

```bash
# Boot 目標 simulator
xcrun simctl boot 1BE96EE4-A88D-4500-852B-E05FEAA5B08B  # iPhone 17 Pro Max
xcrun simctl boot 89A2C1E4-D9EB-48B7-BB39-3D145E319EDC  # iPad Pro 13 M5

# 先用 Debug build 裝 app
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild \
  -project KidHabitTracker.xcodeproj -scheme KidHabitTracker \
  -configuration Debug \
  -destination "generic/platform=iOS Simulator" \
  -derivedDataPath /tmp/kht-sim build

# 跑自動化截圖
/tmp/take_screenshots.sh
# 輸出：AppStoreScreenshots/v1.5/{6.9_iPhone_17_Pro_Max,13_iPad_Pro_M5}/
```

### 裝 Debug build 到實機

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun devicectl list devices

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

---

## 📦 關鍵檔案位置

| 項目 | 路徑 |
|---|---|
| 專案根目錄 | `/Users/austinweng/Library/CloudStorage/GoogleDrive-.../Claude/獎勵app/` |
| `project.yml`（版本號、Info.plist 都在這） | 同上 `/project.yml` |
| `DESIGN.md`（規格文件） | 同上 `/DESIGN.md` |
| `APPSTORE_REVIEW_NOTES.md`（要貼進 ASC Review Notes） | 同上 |
| 最新 Archive | `build/KidHabitTracker_v1.5_b3.xcarchive` |
| 最新 IPA | `build/KidHabitTrackerExport_v1.5_b3/KidHabitTracker.ipa` |
| 最新截圖 | `AppStoreScreenshots/v1.5/` |
| ASC API Key | `~/.appstoreconnect/private_keys/AuthKey_CW4SRXXJ36.p8` |

---

## 🚨 常見雷 & 解法

| 症狀 | 原因 | 解法 |
|---|---|---|
| ASC 網頁 icon 顯示線框 | 缺少 top-level `CFBundleIconName`（`GENERATE_INFOPLIST_FILE=false` 時 actool 不會自動塞） | project.yml 的 Info.plist properties 加 `CFBundleIconName: AppIcon` |
| ASC Description 「invalid characters」 | emoji / 全形標點 / en-dash | 改純文字、半形括號、emoji 改用文字 bullet |
| altool 回 "Invalid bundle version" | 同 build number 重複上傳 | 在 project.yml bump `CURRENT_PROJECT_VERSION` |
| 「ITMS-90683 Missing Purpose String」 | 新用到系統功能但沒加 usage description | Info.plist 加對應 `NS{Feature}UsageDescription` |
| CloudKit `serverRejectedRequest` | Production schema 沒 deploy 或欄位不存在 | CloudKit Console 檢查 schema 並從 Dev deploy 到 Production |
| 設定頁紅色 sync error 出現在 screenshot | Simulator 沒有 iCloud | `syncNow` 與 SettingsView.onAppear 已加 `-screenshotMode` guard |
| TestFlight external testers 看到 Waiting for Review | 每個版本首次開放給 external 都要 Beta App Review | 等 24–48h；或改加到 Internal Testing 群組立刻用 |
| CloudKit Console「Field 'recordName' is not marked queryable」 | Production 預設 recordName 無 queryable index | 改用 `familyCode EQUALS <code>` 當 filter，或在 Schema → Indexes 加 recordName queryable |

---

## 🧪 CloudKit Console 驗證刪除流程

```
Production → Public Database → _defaultZone → FamilySync
Filter: familyCode EQUALS <code>
```

- 刪除前：看到 `family-<code>` 有 dataJSON
- 刪除後：該 record 消失，多出 `family-<code>-tombstone`（只有 familyCode/updatedAt/deviceName，無 dataJSON）
