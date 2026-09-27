# 1.17 iPad 操作介面收尾

## 2026-09-28 最新 r3 狀態（優先於下方歷史）

- **候選程式：`53df57f`，1.17.0 build 11。** `TabletBottomNavigation` 改以 VStack 實際預留底欄高度（actual bar height），Parent／Child 共用；不再依賴 TabView 外的 safeAreaInset。DEBUG fireworks 先 `approveAllTodaysTasks()`，再設 `showCelebration = allTasksDone`，避免全完成提示與背景進度矛盾。
- **Fresh code PASS（限定三檔 diff）**：ChildTabView／ParentTabView／TodayView 未見具體阻擋；iPhone 分支回傳原 content，TabView selection／tags 與 NavigationStack 未改，裝置類型分支不隨旋轉／視窗寬度切換。大字級仍按底欄實際高度布局並保留橫向捲動備援；fixture 呼叫與 helper 均有 DEBUG guard，正式 Release 不含此修改。
- **13 吋直橫／清單 render PASS（底部無遮擋）**：地圖直向摘要 y1142–1235、bar y1272；橫向摘要 y798–891、bar y928；家長總覽捲到底的最後拒絕記錄 y836–850、bar y928（座標依主 agent 實點回報）。fresh 目視直橫地圖、家長總覽與小孩頁末，摘要、末列及卡片底緣均完整在 bar 上方。這些是混語合成資料幾何圖，**不作正式商店素材 PASS**。
- **Full tests r3：1512 passed／0 failed／1 skipped，共 1513，Passed；主 agent 回報 exit 0。** 本 context 唯讀 `xcresulttool` 已核對 `/Users/austinweng/DianDianTest117/ui117_full_tests_r3.xcresult`（iPhone 17 Pro UI117／iOS 26.5），runtime warnings 為空。唯一 skip：`StarSimulatorTests/testStarProperty_exploreRange()`，原因「沒有設 STAR_PROPERTY_RANGE（排查用，驗收只看 1…2000）」；不是執行失敗，也不算該項通過。
- **r3 archive／export 已成功，實際 IPA fresh 驗證 PASS（Schrodinger）**：版本 1.17.0／11；`codesign --verify --deep --strict --all-architectures`、Apple Distribution、Production iCloud 兩個既有 container／APS、get-task-allow=false；六項 Linked=true／Tracking=false／AppFunctionality；binary 無 `-screenshot`，LC_MAIN stacksize=0。本輪已唯讀核對下列 verification.log；程式 commit 依建置交接指定，不從 IPA 反推。
- r3 IPA SHA-256：`dfcf2cdf5a778b7fe977fc43cc85922040142dccf626c398032a1159576f34e3`。證據：`/Users/austinweng/DianDianTest117/release117b11/export_r3/verify-7Q47xPW2/verification.log`；僅適用該 IPA，不代表已上傳。
- **r3 mini ReleaseHooks 512 KB 四風格 stack：76/76 PASS、0 FAIL，主 agent session 20942 exit 0。** Fresh 唯讀核對 `/Users/austinweng/DianDianTest117/ui117_stack_release_r3/RESULT.md`、build.log（Release 加 DEBUG 掛鉤、`-stack_size 0x80000`、BUILD SUCCEEDED）及 candy／storybook／classic／doodle 各 19 張、共 76 張 PNG；執行數與 exit code 依主 agent session 紀錄，不由截圖數反推。此閘門僅驗 launch／render 與程序存活，不代替完整視覺、AX／Split View 或 Production 同步驗收。
- **新 iPad raw 素材：zh-Hant／en-US／ja 各 10 張，共 30 張已逐張 fresh 目視 PASS。** 批次 `/Users/austinweng/DianDianTest117/shots117/ipad_b11/runs/20260928-022246-457714/raw/` 下各語系 `ipad13` 的直接 10 張 PNG（忽略 attempts）：02 地圖摘要、08 可見約定列文字無遮擋，09 慶祝背景為 100%／6/6；三組均未見混語示範資料、截斷或白頁。**ja 08 僅取景到「あおい」列，不宣稱呈現整頁底部。原生 final60 已驗像素／來源／尺寸，保留為素材來源；RGBA 為未解提示，實際 ASC 接受待上傳確認，不能將警告視為必然拒絕。** **r2 非最終候選，其 IPA／76 張 PASS 不得移植為 r3 PASS。**
- **原生 final60 像素／來源／尺寸 PASS（ASC 實際接受尚未確認）**：`/Users/austinweng/DianDianTest117/shots117/ipad_b11/runs/20260928-022246-457714/final60` 的 60 檔均與來源及同層 `final60_sources.json` 所列 SHA-256 一致；zh-Hant／en-US／ja 每語各 10 張 iPhone 1320×2868、10 張 iPad 2064×2752。PNG 原生模式實為 30 張 iPhone RGB、30 張 iPad RGBA；所有 RGBA 的 alpha min=max=255，未改圖或重編碼。**原生 final60 已驗像素／來源／尺寸，保留為素材來源；RGBA 為未解提示，實際 ASC 接受待上傳確認，不能將警告視為必然拒絕。** **格式副本均不採用，不再擴大轉碼**（依主 agent 回報）：pngcrush 首張 decompression failure、產物僅 186 bytes；ImageIO 首張雖為 color_type=2，但 profile chunks 由 sRGB 改成 gAMA／cHRM，未達本輪 metadata 完全一致要求。raw／原 final60 未變，程式 source `53df57f` 不變。
- **原 final60 dry-run：0 errors／31 warnings，主 agent 回報 exit 0**；已唯讀核對 `/Users/austinweng/DianDianTest117/asc117/preflight_b11_r3_final60.log`。30 項為原生 iPad RGBA alpha 通道，另 1 項為 review notes/en 的 U+201C／U+201D 彎引號（主 agent 人眼確認合法）。本次未帶 `--build`（11 尚未 upload），log 明載未掛 build、沒有送出任何寫入；31 項均為提示，不是已觀察到的 ASC 拒絕；尚未 upload，不能宣稱 ASC 實際接受，含 build 11 的後續檢查仍未完成。
- **送審狀態**：privacy 公開六項 Linked Yes／外部政策確認與發布仍 pending，Production 段 10 尚未做，逐次寫入仍須確認；**未 upload／未 submit，releaseType MANUAL**。一般 upload／metadata／submit 已獲授權，門檻通過後直接進行，不重問一般流程授權。
- **限制仍保留**：本輪 r3 未實測最大 AX／Split View、完整 VoiceOver 或新 build 雙實機 UI；舊版相關畫面驗證不可當新修改的全面驗收。

本輪幾何證據位於 `/Users/austinweng/DianDianTest117/shots/`：`ipad_map_inset_r3_retry.png`、`ipad_map_landscape_inset_r3.png`、`ipad_parent_bottom_inset_r3.png`、`ipad_child_bottom_inset_r3.png`。

## 變更

- iPad 家長 PIN 改用專用面板：直向上下布局、橫向左右布局，完整視窗數字鍵 96 pt，短視窗 80 pt，窄視窗保持至少 44 pt；可捲動並支援 Dynamic Type。
- iPad 寶寶／家長分類改為底部大按鈕導覽，保留 TabView selection、原頁面 NavigationStack 與捲動狀態。iPhone 繼續原生分類列與原 PIN 布局。
- 塗鴉返回／回總覽按鈕改紙色底與細框，適用 iPhone、iPad；動作不變。
- 設定頁同步技術資訊改為預設收合的「同步診斷」，需要時展開；上次檢查、重要問題提示與舊版旅行清理重試仍顯示在收合區外。
- Localization 已補齊：本輪新增「同步診斷」、iCloud 備份暫時無法使用提示、「分類導覽」與待審核數量四筆字串，繁體中文／英文／日文皆已提供翻譯；三語實際畫面與 VoiceOver 驗收尚未完成。
- 送審版本 A 的三語 What's New 已加入 iPad PIN 直橫布局、大分類按鈕與設定技術資訊收合，並更新 LF／CRLF 精確字元數；既定雙向同步、隱私文案及版本 B 未變更。
- `ICloudImportWaitingView.swift` 的 `-screenshotImportWaitSkip` 已限制在 `#if DEBUG`，Release 的 `showSkip` 預設為 false；正式匯入等待流程不變。
- 補齊既有發佈清單要求的 Health、User ID Privacy Manifest 宣告，無新增資料蒐集流程。本機候選六項 Health、User ID、Name、Other User Content、Photos or Videos、Device ID 的 `NSPrivacyCollectedDataTypeLinked` 均已為 true；Tracking 均為 false、Purpose 均為 App Functionality。此為本機實值，ASC 公開隱私標籤待使用者確認，尚未發布，不宣稱合規結案。
- ASC 2026-09-28 唯讀查詢共 54 個 build，歷史最大 build 10；本次 1.17.0 使用 build 11，符合專案跨版本遞增規則。

## 先前已執行驗證（r2 等歷史；不替代上述 r3 結果）

- iPad 13 吋 iOS 27 Simulator：PIN 輸入、刪除、一次錯碼提示、正確解鎖通過。
- 寶寶今天／獎勵／日記／我的四分類逐項切換；回到我的保留捲動位置；頁末內容可完整捲出。
- 家長分類按鈕一般字級約 122 × 68 pt，寶寶約 134 × 68 pt；已消除審核圖示誤帶 selected 無障礙屬性。
- iPad mini iOS 27：直向、橫向 PIN 全鍵可見；家長五分類可見。
- 最大輔助字體：按鍵數字與刪除鍵可放大、底部分類可橫向捲動。最終 iPad mini 日文 AX 截圖已核對：ScaledMetric 標題完整換行，0–9 與刪除鍵均完整可見（`ipadmini_pin_ja_ax_final.png`）。
- iPhone 17 Pro iOS 26.5：原生分類列保留，PIN 仍為既有 72 pt 鍵盤。
- ParentManagementFixTests：14 passed、0 failed、0 skipped；含 PIN lockout policy。
- Full tests r2：1,507 passed、0 failed、5 skipped（總數 1,512）；以 `xcresulttool get test-results summary` 讀取 `ui117_full_tests_r2.xcresult` 確認，結果為 Passed，裝置為 iPhone 17 Pro UI117／iOS 26.5 Simulator。5 項 skipped 不算已驗證通過。
- 截圖掛鉤修正後新增 `SyncSafetyReviewTests.testImportWaitScreenshotShortcutIsDebugOnly`，檢查參數僅在 DEBUG 分支、Release 預設 `showSkip = false`，並保留正常等待。以 `xcresulttool get test-results summary` 讀取 `ui117_syncsafety_final.xcresult`，target suite 為 23 passed、0 failed、0 skipped；此為新增測試後的定向驗證，不併入前次 full tests 數字。
- iPad mini 設定「同步診斷」收合／展開已由主 agent 實際點擊；fresh 核對兩張 final 截圖，收合時隱藏技術內容，展開時可見本機儲存與旅行共享診斷。這組畫面未涵蓋真實同步錯誤警告。
- fresh 目視 mini 英文 PIN 橫向與日文 gate 橫向 final 截圖：左右布局、標題／說明、0–9 與刪除鍵完整可見，英文預設 PIN 提示亦完整；設定收合／展開 final 截圖的卡片內容無文字溢出。單張設定截圖仍不能證明捲到底後清單完全避開底部分類列。
- ReleaseHooks 512 KB 堆疊閘門 r2：主 agent 回報 session60618 exit 0、76/76 PASS、0 FAIL。fresh 讀取輸出目錄的 build.log，確認 Release 組態、DEBUG 掛鉤及 `-stack_size 0x80000`，並核對 candy／storybook／classic／doodle 各 19 張、共 76 張截圖；目錄未另存執行結果摘要，PASS 數字與 exit code 依主 agent 的 session 回報記錄。此閘門不取代 PIN、Dynamic Type 或實際點擊驗收。
- fresh diff 確認截圖掛鉤修正僅新增 4 行條件編譯；`skipDelay = .seconds(12)`、`.task` 等待、取消時 return 與最後 `showSkip = true` 均未修改。r2 archive 與其正式 export IPA 的 binary 掛鉤掃描均已通過，詳見下段。
- 驗證只用 Simulator 合成資料；未更動真實家庭資料。

## r2 正式本機 export 驗證（歷史，非最終候選，未上傳）

- 來源程式 commit：`abe90a8b2bb18646f36edf8b3844bf903d7cb6aa`。主 agent 回報 r2 archive 及 app-store-connect 本機 export 均成功；fresh 驗證的是實際 `export_r2/KidHabitTracker.ipa`，未重新 export。
- PASS：解包 App 的版本／build 為 `1.17.0 / 11`，Bundle ID 為 `com.austinweng.KidHabitTracker`。
- PASS：`codesign --verify --deep --strict` exit 0；簽章為 `Apple Distribution: Maochiao Weng (4LBU4C8HPU)`，Team 為 `4LBU4C8HPU`。
- PASS：實際簽章 entitlements 為 `get-task-allow=false`、`aps-environment=production`、`com.apple.developer.icloud-container-environment=Production`，iCloud service 為 CloudKit；containers 恰為 `iCloud.com.austinweng.KidHabitTracker` 與 `iCloud.com.austinweng.KidHabitTracker.travel`。
- PASS（封裝實值）：Privacy Manifest 恰含 Health、UserID、Name、OtherUserContent、PhotosorVideos、DeviceID 六項，全部 Linked=true、Tracking=false、Purpose=AppFunctionality。全域 Tracking=false、TrackingDomains 為空；required-reason API 為 UserDefaults／CA92.1、FileTimestamp／C617.1。此結果不代表 ASC 公開隱私標籤已確認或發布，也不作合規結論。
- PASS（靜態 binary 檢查）：`strings -a` 未找到 `-screenshotImportWaitSkip`、`-screenshotMode`、`-screenshotGallery`、`DoodleComponentGallery`、`GalleryFullPage`，亦無任何 `-screenshot` 參數字串；`otool -arch arm64 -l` 顯示 `LC_MAIN stacksize=0`，未殘留 512 KB 測試覆寫。
- IPA SHA-256：`6221cb656dea8b3faa6e7b9f1ddd9baf0304de6af8ac1359fa4245ff5b654fe2`。以上驗證只對應此 IPA；後續重匯出須重新核對。
- archive 先前的 Apple Development 簽章為 export 前中間狀態，不列為產品缺陷；正式 IPA 已重簽並通過上述 Distribution／Production 檢查。

## 證據位置（本機，不隨 Git 發布）

- `/Users/austinweng/DianDianTest117/release117b11/KidHabitTracker_v1.17.0_b11_r2.xcarchive`
- `/Users/austinweng/DianDianTest117/release117b11/export_r2/KidHabitTracker.ipa`
- `/Users/austinweng/DianDianTest117/release117b11/export_r2/verify-7t9Mr0/Payload/KidHabitTracker.app`（本次新 mktemp 解包目錄；Info.plist、PrivacyInfo.xcprivacy、簽章與 executable 實值來源）
- `/Users/austinweng/DianDianTest117/ui117_parent_tests.xcresult`
- `/Users/austinweng/DianDianTest117/ui117_full_tests_r2.xcresult`
- `/Users/austinweng/DianDianTest117/ui117_syncsafety_final.xcresult`
- `/Users/austinweng/DianDianTest117/ui117_stack_release_r2/`（build.log 與四風格共 76 張截圖；執行結果見主 agent session60618）
- `/Users/austinweng/DianDianTest117/shots/ipadmini_pin_ja_ax_final.png`
- `/Users/austinweng/DianDianTest117/shots/ipadmini_pin_en_landscape_final.png`
- `/Users/austinweng/DianDianTest117/shots/ipadmini_gate_ja_landscape_final.png`
- `/Users/austinweng/DianDianTest117/shots/ipadmini_settings_collapsed_final.png`
- `/Users/austinweng/DianDianTest117/shots/ipadmini_settings_expanded_final.png`
- `/Users/austinweng/DianDianTest117/shots/ipad_ui_pin_portrait_v3.png`
- `/Users/austinweng/DianDianTest117/shots/ipad_ui_pin_landscape_v2.png`
- `/Users/austinweng/DianDianTest117/shots/ipad_ui_child_today_v2.png`
- `/Users/austinweng/DianDianTest117/shots/ipad_ui_child_profile_scrolled_v2.png`
- `/Users/austinweng/DianDianTest117/shots/ipad_ui_pin_accessibility_v3.png`
- `/Users/austinweng/DianDianTest117/shots/ipadmini_ui_pin_portrait_v3.png`
- `/Users/austinweng/DianDianTest117/shots/ipadmini_ui_pin_landscape_v3.png`
- `/Users/austinweng/DianDianTest117/shots/iphone_ui_parent_v3.png`
- `/Users/austinweng/DianDianTest117/shots/iphone_ui_pin_v3.png`

## 尚未宣稱通過

Split View 窄視窗實際操作、四風格完整視覺細節矩陣，以及新 build 雙實機 UI 驗證仍待完成。真實同步錯誤警告顯示、Localization 完整三語畫面及 VoiceOver 亦尚未全部驗收；上述 full tests 與 ReleaseHooks 閘門結果只對應各自已執行的版本，後續修改不能直接沿用為通過。

正式 r2 archive 與本機 export 的歷史結果見上段，但 r2 已不是最終候選。r3 archive／export 與 IPA fresh 驗證已通過；r3 mini stack 已完成 76/76 PASS、0 FAIL（主 agent session 20942 exit 0，證據見頂部）；三語 raw 素材共 30 張逐張目視 PASS（ja 08 僅到「あおい」列，不代表整頁底部）；原生 final60 已驗像素／來源／尺寸，保留為素材來源；RGBA 為未解提示，實際 ASC 接受待上傳確認，不能將警告視為必然拒絕。尚未 upload／submit，不代表 ASC 處理或送審已完成。r3 IPA 六項 Linked=true 等實值依頂部 verification.log 獨立核對，未沿用 r2 結果。ASC 公開隱私標籤仍待使用者確認、尚未發布，不宣稱合規通過；送審仍需 SUBMISSION.md 的段 10 與隱私／素材門檻結案，releaseType 維持 MANUAL。
