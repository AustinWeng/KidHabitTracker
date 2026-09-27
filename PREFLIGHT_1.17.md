# 1.17 App Store 送審前檢查（Preflight）

## 2026-09-28 最新 r3 候選：53df57f／1.17.0 build 11（未上傳、未送審）

本節優先於下方歷史檢查。**使用者已授權門檻通過後直接 upload／metadata／submit，不重問一般流程授權。** 新增六項 Linked Yes 公開變更、外部政策發布及 Production 每次寫入仍須各自確認；候選產出不代表驗收／送審門檻已清除。

| 項目 | 最新狀態 |
|---|---|
| 候選版本／封裝 | r3 `53df57f`／build 11；主 agent 唯讀盤點 ASC 全歷史 54 個 build、最大 build 號為 10。**r3 archive／export 成功，IPA fresh PASS（Schrodinger）**。r2 已非最終候選，不得 upload；本輪 r3 結果來自獨立實值驗證，未沿用 r2。 |
| r3 IPA fresh 證據 | 1.17.0／11；`codesign --verify --deep --strict --all-architectures`、Distribution、Production iCloud 兩 container／APS、get-task-allow=false；六項 Linked=true／Tracking=false／AppFunctionality；binary 無 `-screenshot`、LC_MAIN stacksize=0。已唯讀核對 `/Users/austinweng/DianDianTest117/release117b11/export_r3/verify-7Q47xPW2/verification.log`；SHA-256：`dfcf2cdf5a778b7fe977fc43cc85922040142dccf626c398032a1159576f34e3`。 |
| Full tests r3 | **1512 passed／0 failed／1 skipped，total 1513，Passed／exit 0**。`/Users/austinweng/DianDianTest117/ui117_full_tests_r3.xcresult` 已唯讀 fresh 核對；唯一 skip：`StarSimulatorTests/testStarProperty_exploreRange()`，原因「沒有設 STAR_PROPERTY_RANGE（排查用，驗收只看 1…2000）」；runtime warnings 為空。 |
| Fresh code | 三檔 diff PASS：Parent／Child 的 TabletBottomNavigation 以 VStack 預留 actual bar height，iPhone 回傳原 content，導覽 selection／tags 不變，大字級仍按實際高度布局；TodayView fireworks 先 approveAllTodaysTasks 再 showCelebration=allTasksDone，呼叫與 helper 均有 DEBUG guard。 |
| r3 stack gate | **r3 mini ReleaseHooks 512 KB 四風格 stack：76/76 PASS、0 FAIL，主 agent session 20942 exit 0。** Fresh 唯讀核對 `/Users/austinweng/DianDianTest117/ui117_stack_release_r3/RESULT.md`、build.log（Release 加 DEBUG 掛鉤、`-stack_size 0x80000`、BUILD SUCCEEDED）及 candy／storybook／classic／doodle 各 19 張、共 76 張 PNG；執行數與 exit code 依主 agent session 紀錄，不由截圖數反推。此閘門僅驗 launch／render 與程序存活，不代替完整視覺、AX／Split View 或 Production 同步驗收。 |
| 隱私分類 | **Name、Other User Content、Photos or Videos、Device ID、Health、User ID：六項 Linked Yes／App Functionality／Not Tracking。** 本機候選 manifest 已修正。 |
| 分類依據與歷史 | userRecordName 與 FamilyMember 的 memberId／familyCode／dataJSON、FamilySync 名單及旅行共享資料可關聯，收集前未去識別；匿名代號不等於不連結。9/26 User ID Linked No 決定保留為歷史，已被技術證據指出不符，**不可作操作指示**。檔案與行號見 APPSTORE_COPY_1.17.md §5.1。 |
| 公開 App Privacy | 事實結論已接受；六項 Linked Yes 公開變更待使用者確認，**未寫入／未發布**。本機 manifest 不能替代公開標籤。 |
| 外部政策 | 最新 curl 據主 agent 回報仍為 Last updated April 14，無 Family Sync；「不服務 16 歲以下」模板與家長管理兒童資料用途矛盾，**pending、送審前必處理**。本機 PRIVACY_POLICY_1.17_DRAFT.md 未核准／未發布，待產品持有人／法律確認。 |
| iPad render／商店素材 | **13 吋直橫地圖、家長總覽及小孩頁末 fresh render PASS**：摘要、末列與卡片底緣完整在 bar 上方；主 agent 實點／捲到底亦通過。混語幾何圖不代表正式素材 PASS；**新 iPad raw 素材：zh-Hant／en-US／ja 各 10 張，共 30 張已逐張 fresh 目視 PASS。** 批次 `/Users/austinweng/DianDianTest117/shots117/ipad_b11/runs/20260928-022246-457714/raw/` 下各語系 `ipad13` 的直接 10 張 PNG（忽略 attempts）：02 地圖摘要、08 可見約定列文字無遮擋，09 慶祝背景為 100%／6/6；三組均未見混語示範資料、截斷或白頁。**ja 08 僅取景到「あおい」列，不宣稱呈現整頁底部。原生 final60 已驗像素／來源／尺寸，保留為素材來源；RGBA 為未解提示，實際 ASC 接受待上傳確認，不能將警告視為必然拒絕。** 本輪最大 AX／Split View 未實測。 |
| assembly60 本機核對 | **原生 final60 像素／來源／尺寸 PASS（ASC 實際接受尚未確認）**：`/Users/austinweng/DianDianTest117/shots117/ipad_b11/runs/20260928-022246-457714/final60` 的 60 檔均與來源及同層 `final60_sources.json` 所列 SHA-256 一致；zh-Hant／en-US／ja 每語各 10 張 iPhone 1320×2868、10 張 iPad 2064×2752。PNG 原生模式實為 30 張 iPhone RGB、30 張 iPad RGBA；所有 RGBA 的 alpha min=max=255，未改圖或重編碼。**原生 final60 已驗像素／來源／尺寸，保留為素材來源；RGBA 為未解提示，實際 ASC 接受待上傳確認，不能將警告視為必然拒絕。** **格式副本均不採用，不再擴大轉碼**（依主 agent 回報）：pngcrush 首張 decompression failure、產物僅 186 bytes；ImageIO 首張雖為 color_type=2，但 profile chunks 由 sRGB 改成 gAMA／cHRM，未達本輪 metadata 完全一致要求。raw／原 final60 未變，程式 source `53df57f` 不變。 |
| 素材 dry-run | **原 final60 dry-run：0 errors／31 warnings，主 agent 回報 exit 0**；已唯讀核對 `/Users/austinweng/DianDianTest117/asc117/preflight_b11_r3_final60.log`。30 項為原生 iPad RGBA alpha 通道，另 1 項為 review notes/en 的 U+201C／U+201D 彎引號（主 agent 人眼確認合法）。本次未帶 `--build`（11 尚未 upload），log 明載未掛 build、沒有送出任何寫入；31 項均為提示，不是已觀察到的 ASC 拒絕；尚未 upload，不能宣稱 ASC 實際接受，含 build 11 的後續檢查仍未完成。 |
| 雙機實測 | **段 10 未做**，不得以單元測試或 UI PASS 代替緊急關閉預演。 |
| 送審／發布 | privacy／Production 段 10 仍 pending；**未 upload／未 submit，releaseType MANUAL**，審核後不自動發布。 |

下方 9/23–9/25 的 build、結論及行號保留歷史上下文；現行候選與尚未完成門檻以本節及 SUBMISSION.md checklist 為準。

> 檢查範圍：分支 `claude/1.17-ui25` 當時的內容（等於主線 `9abeaf8` ＋ PR3–PR7 同步程式碼）。
> 唯讀檢查，未編譯、未跑模擬器、未做任何 git 操作、未修改原始碼。
> 檢查方式：`app-store-preflight-skills` 的 Required Reason API／Privacy Manifest 規則 ＋ 直接讀原始碼比對 `SYNC_1.17_SPEC.md`。
> 檢查日期：2026-09-23。

## 2026-09-25 歷史現況：1.17.0 改成「雙向同步開啟」送審（當時 build 4）

**範圍變更**：Austin 2026-09-25 決定 1.17.0 以跨 Apple ID 雙向同步**已開啟**的狀態送審（送審 build 1.17.0 (4)＝5bff3e2；Production appconfig-v1 送審時是 {1, 1 或 2, 4, 24}）。下面 2026-09-24 那一節「已知、延到下一版修的三項（都不影響 1.17 上架期間）」的前提（上架期間開關一律是關的）**不再成立**，改成下表。

| 項目 | 2026-09-25 現況 | 依據 |
|---|---|---|
| 版號 | 1.17.0 (4)。**build 號從 1.17 起跨版本不歸 1**（本檔 §5 原本照舊慣例建議「換新版歸 1」，已不適用）：minBuild 只比 `CFBundleVersion` 的整數，歸 1 會讓新版全部低於 minBuild 4、雙向靜默關閉 | `project.yml:33-34`；`KidHabitTracker/Services/FamilyCloud/AppConfigSwitch.swift:42-50`、`:146-147`；SUBMISSION.md 1.17.0 節 |
| F27 (e)(f) | 已修（fb504ec、528d72a）；排查種子 3028 是 (e) 的殘留，記為已知限制（模擬器「半鏡射」比實際寬鬆才走得到） | `SYNC_1.17_SPEC.md` §9 F27 |
| F30（關閉期間拒絕兌換） | 已修（eeb2975）：關閉期間仍保留還在舊世代卡上的扣星 id，「拒絕」照樣反灰並說明原因 | `SYNC_1.17_SPEC.md` §9 F30；雙機實測 10-6、10-6b |
| 低於 minBuild 時的假舊版卡 | 採 runbook：上架後一律先 kill switch，修好後 minBuild、generation 加 1、開三個一起改，**禁止「開關開著只調 minBuild」**；程式修正排 1.17.1 | SUBMISSION.md 1.17.0 節「緊急關閉」；`SYNC_1.17_SPEC.md` §13 第 3 項 |
| **新：F31（G2）時鐘偏快** | 加入的裝置時鐘比伺服器快 5 分鐘以上時，建立者的退回會跑回待審核；1.17.0 只在那台設定頁提示打開「自動設定」，正式修法排 1.17.1 | `SYNC_1.17_SPEC.md` §9 F31；`KidHabitTracker/Views/Parent/TwoWaySyncSettingsViews.swift:189-201` |
| **Guideline 2.1 當機風險**（開關開著時審核員一定會看到雙向畫面） | 已處理：26 個雙向畫面加進 512 KB 主執行緒堆疊閘門（四種風格 × Debug／ReleaseHooks × iOS 26.5／27.0），§6「開始雙向同步之前」拆成 struct；build 4 的雙向閘門 104/104 | bba3e72；SUBMISSION.md 1.17.0 節 |
| **Guideline 2.3.1（遠端開關）** | 審核備註主動揭露遠端開關、審核期間是開的、只在緊急時關；不給示範家庭、附操作影片 | `APPSTORE_REVIEW_NOTES.md`「ASC 貼上版」 |
| **Guideline 5.1.1 隱私** | App 隱私標籤要加 Identifiers → User ID（成員名單寫出 CloudKit userRecordName）；隱私權政策（privacypolicies.com，外部）補一段家庭同步說明（含成員名單那一句）；審核備註 ICLOUD 段照實寫 | `APPSTORE_COPY_1.17.md` 第五節 |
| PrivacyInfo.xcprivacy | 2026-09-28 最新補註：build 11 本機候選六種皆 Linked Yes／App Functionality／Not Tracking；ASC 公開變更待使用者確認，外部政策 pending。詳見本檔頂部最新候選狀態 | `KidHabitTracker/Resources/PrivacyInfo.xcprivacy`；`APPSTORE_COPY_1.17.md` §5.1 |
| 本檔 §3 的 AppTransaction／覆寫判斷 | 不變：沒存過覆寫值的裝置（App Store 使用者、審核員）一次都不讀 AppTransaction；覆寫只有允許名單（mchiao、sunfly）在 TestFlight／Xcode 上存得進去 | `AppConfigSwitch.swift:504-523` |

## 2026-09-24 的現況（開關關閉送審時，保留作紀錄）

**原本「要修」的兩項（§2 裝置名稱、§5 版號）都已解決，目前沒有已知的送審阻擋項。** 本檔原本檢查的是分支 `claude/1.17-ui25` 當時的內容（9abeaf8＋PR3–PR7）；之後主線又有 ee5f005、adf211e、c1b54cb 與 **0f09c2f**（「實測前必修第三輪」修正：重開防護只擋建立者裝置、建立者照 1.16 上傳時的結算）。**0f09c2f 已經獨立驗收 PASS**（本機實測資料夾 `~/DianDianTest117/REOPEN_VERDICT.md`：本輪兩項必修都修好；全新建置的 Release 0 個 Swift 警告；指定的 170 支測試 0 失敗）。下表是最終程式的現況，行號以提交 0f09c2f 為準（2026-09-24 逐一核對過；介面分支 claude/1.17-ui25 合併後，`SettingsView.swift` 等被它改到的檔行號會再位移）；下面 §1 到 §6 保留當時的檢查紀錄，裡面的行號是當時 `claude/1.17-ui25`（9abeaf8＋PR3–PR7）的。

| # | 原本的結論 | 現況 | 在哪個提交解決或改變 | 依據（最終程式） |
|---|---|---|---|---|
| 2 | ❌ 刪除紀錄與 vault 的裝置名稱用 `UIDevice.current.name` | ✅ 已解決。寫的是建立者在「設定 → 家長帳號共享 → 這台裝置的名稱」自己取的名字，**沒取名就不寫**，讀的那一台顯示中性的「另一台家長裝置」；存法比照成員暱稱，上限 40 字、不自動帶入裝置名稱或 Apple ID 名稱。產品碼已沒有 `UIDevice.current.name` 的呼叫 | adf211e「1.17 實測前必修：A–G 全項修正＋版號 1.17.0 (1)」（B 項） | `KidHabitTracker/Services/FamilyCloud/DeletionVault.swift:73-106`（`CreatorDeviceLabel`）；`KidHabitTracker/Services/CloudKitSyncService.swift:1524-1532`；設定列 `KidHabitTracker/Views/Parent/SettingsView.swift:1099-1104`、`KidHabitTracker/Views/Parent/TwoWaySyncSettingsViews.swift:84-100`；隱私說明頁照實寫 `KidHabitTracker/Views/Parent/FamilySyncPrivacyView.swift:27-29`；測試 `TwoWaySyncScreenWiringTests.testCreatorDeviceNameRowIsWiredAndTheSystemNameIsNeverWritten`、`RecentDeletionsPolishTests.testCreatorDeviceLabelIsTrimmedCappedAndNeverAutoFilled` |
| 5 | ⚠️ 版號仍是 1.16.0 (2) | ✅ 已改成 1.17.0 (1) | adf211e「1.17 實測前必修：A–G 全項修正＋版號 1.17.0 (1)」（G 項） | `project.yml:33-34`：`CURRENT_PROJECT_VERSION: "1"`、`MARKETING_VERSION: "1.17.0"` |
| 3 | ✅ `AppTransaction` 只在打開隱藏選單那一刻呼叫、絕不在同步路徑上 | 仍然 fail-closed，但**呼叫時機變了**：這台存過同步實驗室的覆寫值時（只有允許名單上的 TestFlight／Xcode 裝置存得進去），冷啟動、回前景、以及同步那一輪開始前發現還沒讀到時，也會讀 `AppTransaction`（在閘門函式之外等它）；讀不到就整輪不同步，設定頁同步卡顯示原因與［清除開關覆寫］（要家長 PIN）。**沒存過覆寫值的裝置（App Store 使用者一定是）仍然一次都不讀**；審核員的裝置也存不了覆寫值（同步實驗室要允許名單上的帳號才打得開），所以同樣一次都不讀 | 讀取時機：adf211e（A 項「除錯覆寫接線」）；同步卡的原因與［清除開關覆寫］：c1b54cb「1.17 扣退配對收斂與覆寫重開防護：性質測試直測不變式，修正兩處配對缺口」；［清除開關覆寫］上方的後果說明：0f09c2f（實測前必修第三輪） | `KidHabitTracker/Services/FamilyCloud/AppConfigSwitch.swift:491-506`、`:532-537`、`:575-601`；`KidHabitTracker/Services/CloudKitSyncService.swift:299-341`、`:556-564`、`:600-605`、`:2633-2645`；`KidHabitTracker/Views/Parent/SettingsView.swift:1325-1344` |
| 1 | ✅ Privacy Manifest 涵蓋 | 不變。之後新增兩處讀檔案修改時間，都是 App 自己容器裡的檔案（`PreActivationBackup/` 清單、`DeletionVault/` 修剪），仍落在已宣告的 `C617.1`；新增的 UserDefaults key（例如 `creatorDeviceLabel.<代碼>`）落在 `CA92.1` | — | `KidHabitTracker/Views/Parent/TwoWaySyncSettingsViews.swift:336`；`KidHabitTracker/Services/FamilyCloud/DeletionVault.swift:285`；`KidHabitTracker/Resources/PrivacyInfo.xcprivacy`（`CA92.1`、`C617.1`） |
| 6 | ✅ print 只印 redact 過的片段 | 不變，那一行移到 `AppConfigSwitch.swift:429` | — | `KidHabitTracker/Services/FamilyCloud/AppConfigSwitch.swift:428-430`、`:109-111` |
| 4 | ✅ Info.plist 權限說明 | 不變：仍然只有麥克風與語音辨識兩個權限說明，三語都是 translated | — | `KidHabitTracker/Info.plist:27-30`；`project.yml:91-92`；`KidHabitTracker/Resources/InfoPlist.xcstrings`（兩個 key 的 en、ja、zh-Hant 都是 translated） |

**已知、延到下一版修的三項（都不影響 1.17 上架期間）**

1.17 上架期間開關一律是關的：appconfig-v1 的 memberSyncEnabled 維持 0，沒有任何家庭會打開雙向，1.17 的行為和 1.16 相同。下面三項都要某個家庭的開關開過（記錄器記過事件、出過舊世代卡，或家庭記錄仍是開）才碰得到，所以上架期間走不到；要等正式開啟前在下一版修。

| 項目 | 什麼情況會發生 | 來源 |
|---|---|---|
| F27 | 建立者裝置照 1.16 上傳時，某個小孩的星星交代不出來，那個小孩那一輪不結算；其中「建立者的退回被帳本扣住＋這個小孩同時有交代不出來的變動」會淨多。三個條件要同時成立 | 規格已知限制，`SYNC_1.17_SPEC.md:1128` |
| 關閉期間拒絕兌換 | 扣星還在舊世代卡上時關掉開關，關閉期間按「拒絕」（卡片被清掉，拒絕不再反灰；退回不記事件），換世代重開後照預設略過會多出 cost 顆。0f09c2f 之前就有的缺口 | 本機實測資料夾 `~/DianDianTest117/REOPEN_VERDICT.md` 建議 1；`KidHabitTracker/Views/Parent/RewardManagementView.swift:157-160`、`KidHabitTracker/Services/CloudKitSyncService.swift:950` |
| 低於 minBuild 時的假舊版卡 | 開關開著、這台建立者手機低於 minBuild 的期間，一般的加扣星照 1.16 上傳而不更新雜湊，升級後跳出假的「舊版覆寫」卡。0f09c2f 造成 | 本機實測資料夾 `~/DianDianTest117/REOPEN_VERDICT.md` 建議 2；`KidHabitTracker/Services/FamilyCloud/CreatorPublishPlanner.swift:921-925`、`:1010-1018` |

TestFlight 實測（`TWO_PHONE_TEST_1.17.md` §0.1 最後一段）也走不到這三項：全程只按「同意」，關閉期間 A 不動星星、明寫不按「拒絕」，也不改 minBuild。

## 2026-09-23 原始結論摘要（歷史，非目前送審判定）

6 項裡 **1 項是確認的功能失效（要修）、1 項是送審前必做但目前無風險（要修）、1 項是可做可不做的小建議、3 項 OK**。最嚴重的是 §2：UIDevice 裝置顯示名稱在「同一位家長兩台同型號裝置」時無法區分，會讓「最近刪除」的復原指引失效。

| # | 項目 | 結論 |
|---|---|---|
| 1 | Privacy Manifest / Required Reason API | ✅ OK |
| 2 | `UIDevice.current.name` 裝置顯示名稱 | ❌ 要修（功能失效，非退件風險） |
| 3 | `AppTransaction` 除錯覆寫判斷 | ✅ OK |
| 4 | Info.plist 權限說明字串 | ✅ OK |
| 5 | 版號 MARKETING_VERSION／CURRENT_PROJECT_VERSION | ⚠️ 要修（送審前必做，現狀不算錯） |
| 6 | 硬寫測試資料／DEBUG 掛鉤／print 洩漏 | ✅ OK（1 項極低風險小建議） |

---

## 1. Privacy Manifest / Required Reason API — ✅ OK

現有 `KidHabitTracker/Resources/PrivacyInfo.xcprivacy` 已宣告兩類：

- `NSPrivacyAccessedAPICategoryUserDefaults`（理由碼 `CA92.1`）
- `NSPrivacyAccessedAPICategoryFileTimestamp`（理由碼 `C617.1`）

比對 1.17 新增程式碼實際用到的 API：

- **File Timestamp**：`KidHabitTracker/Services/FamilyCloud/MemberActivationFlow.swift:63、:70` 讀 `PreActivationBackup/`（§6 捨棄前備份，App 自己的 Application Support 目錄）的 `.contentModificationDateKey`；`KidHabitTracker/Services/DiaryExportService.swift:657-668`、`KidHabitTracker/Views/Parent/Travel/TravelMiniMapView.swift:213-219` 也是讀 App 自己容器內檔案的修改時間。三處都落在「App 容器內檔案」，適用已宣告的 `C617.1`，**不需要新增宣告**。
  （`TravelShareCodec.swift:310`、`FamilyCloudGateway.swift:417` 的 `creationDate` 是 `CKRecord.creationDate`，屬於 CloudKit 自身 metadata，不是 Required Reason 清單裡的檔案系統 API，不算數。）
- **Disk Space**（`volumeAvailableCapacity`／`statfs`／`statvfs`）：全專案沒有使用。
- **System Boot Time**（`systemUptime`／`mach_absolute_time`）：全專案沒有使用。
- **UserDefaults**：1.17 新增的 `MemberSyncState.<code>`、`UnexplainedStars.<code>`、`AppConfigCache`、`MemberSyncDebugOverride`（`AppConfigSwitch.swift:361`）等都是 `UserDefaults`，已落在已宣告的 `CA92.1`。

結論：1.17 沒有引入需要新宣告的 Required Reason API 類別，現有 manifest 涵蓋。

---

## 2. `UIDevice.current.name` 裝置顯示名稱 — ❌ 要修（功能失效）

**結論：屬實，而且開發者自己已經在註解裡寫下這個限制，但沒有處理「同型號雙機」這個規格明確要支援的情境。**

- 唯一呼叫點：`KidHabitTracker/Services/CloudKitSyncService.swift:244`
  ```swift
  private var deviceDisplayName: String { UIDevice.current.name }
  ```
  上方 `:240-243` 的註解已經寫明：
  > 「沒有 user-assigned-device-name entitlement 時 iOS 16+ 回型號名（「iPhone」），仍比 UUID 可讀。」
- 專案的 `KidHabitTracker/KidHabitTracker.entitlements` 裡**沒有** `com.apple.developer.device-information.user-assigned-device-name`（我已讀過整份檔案，只有 `aps-environment`、`com.apple.developer.icloud-container-identifiers`、`com.apple.developer.icloud-services` 三項）。這個 entitlement 本來就不是 Xcode Capabilities 可自助申請的項目，Apple 主要發給 MDM／裝置管理用途的 App，一般消費性 App（含這個專案）申請下來的機會很低。
- 影響範圍（`deviceDisplayName` 往下傳的位置）：
  - `CloudKitSyncService.swift:1208、:1210` → 寫進 `extDeletionLogJSON`（`byLabel`／`vaultDeviceName`）與 `DeletionVault`
  - `Services/FamilyCloud/DeletionVault.swift:44、:53、:63、:211、:222`
  - `Services/FamilyCloud/CreatorDeletionDetector.swift:99-108`
  - `Services/FamilyCloud/RecentDeletions.swift:82、:187、:244-246、:498-501`
  - 實際顯示給家長看的文案在 `Views/Parent/RecentDeletionsView.swift:262-268`：
    ```swift
    Text("完整資料存在「\(name)」，請在那台裝置復原。")
    ```

**問題在哪**：這個機制存在的目的，就是給「建立者 Apple ID 有兩台裝置」這個 §2.2 明確支援的情境用（同一位家長的手機＋平板，或兩支手機）。iOS 16+ 沒有 entitlement 時只回傳通用型號名：

```
建立者 Apple ID
  ├─ 裝置 A：UIDevice.current.name → "iPhone"   ← 這台存了 vault
  └─ 裝置 B：UIDevice.current.name → "iPhone"   ← 家長現在拿著這台看「最近刪除」

RecentDeletionsView 顯示：「完整資料存在『iPhone』，請在那台裝置復原。」
家長此刻手上拿的也是一支 iPhone → 完全看不出是不是同一台，
功能名存實亡（若兩台都是 iPad 也一樣；iPhone／iPad 混用時至少還分得出來）。
```

不是退件風險（Apple 不會因為這個拒絕 App），但是規格明確要撐的情境下功能會靜默失效，且不容易在測試時發現（測試者常用不同機型，剛好會分得出來、掩蓋掉問題）。

**建議修法**：不要用 OS 裝置名，仿照 `FamilyMember.label`（`SYNC_1.17_SPEC.md` §2.4：「成員自己取的暱稱…不自動帶入裝置名稱」）的作法，讓建立者也能替**這台裝置**取一個 App 內自訂名稱（存在本機 UserDefaults 即可，不需要進 CloudKit schema）；沒設定時才 fallback 到 `UIDevice.current.name`。這樣兩台同型號裝置只要家長各自取過名字就能分辨，也维持「拿不到就顯示型號名，好過顯示 UUID」的現有 fallback 精神。

---

## 3. `AppTransaction` 除錯覆寫判斷 — ✅ OK

程式位置：`KidHabitTracker/Services/FamilyCloud/AppConfigSwitch.swift:363-403`（`DebugSwitchOverride`）。已讀完整段邏輯，是 fail-closed 設計，沒有發現邊界漏洞：

- **雙重關卡**：`isAvailable(environment:userRecordName:)`（:363-368）同時要求 `environment ∈ {.sandbox, .xcode}` **且** `userRecordName` 在寫死的白名單（`allowedRecordNames`，:356-359，只有 Austin 本人與階段 0 測試帳號）裡，任一條件拿不到就回 `false`。
- **TestFlight 與正式版同一份 Release 執行檔**這件事，程式碼註解（:383-386）明確寫出來了：「只檢查允許名單是不夠的…`environment` 是唯一能區分兩者的東西」——這正是 `SYNC_1.17_SPEC.md` M8 要求的處理方式，且確實只用 `environment` 是不夠的，程式碼也確實兩者都查，邏輯一致。
- **呼叫時機隔離**：註解（:370-373）與 `CloudKitSyncService.swift:2042` 都寫明「只在使用者打開設定頁隱藏選單那一刻才呼叫，絕不在同步路徑上」——避免 `AppTransaction.shared` 在沒有網路、沒有 StoreKit configuration 時丟錯或彈登入框卡住正常同步流程。
- **失敗方向安全**：`currentEnvironment()`（:375-383）用 `do/catch`，任何錯誤都回 `nil`；`isAvailable` 對 `nil` environment 直接回 `false`。也就是說「驗證失敗」和「非 sandbox/xcode 環境」的結果完全一樣——都是「沒有覆寫、走遠端開關」，不會 fail-open。
- **App Review 的邊界情況**：Apple 審查團隊審查中的版本，StoreKit 環境通常也回報 `.sandbox`（因為還沒有真正的正式購買憑證），但審查人員的 `userRecordName` 不會在寫死的白名單裡，第二道關卡仍會擋下——不會因為 environment 這關被 sandbox 放行就出現「審查時看到隱藏選單」的狀況。

沒有發現需要修的地方。

---

## 4. Info.plist 權限說明字串 — ✅ OK

- 現有兩個權限說明鍵：`NSMicrophoneUsageDescription`、`NSSpeechRecognitionUsageDescription`（`KidHabitTracker/Info.plist`，日記錄音功能用，非 1.17 新增）。
- 專案用的是 Xcode 15+ 的 String Catalog 同步機制：`KidHabitTracker/Resources/InfoPlist.xcstrings` 裡兩個鍵在 `en`／`ja`／`zh-Hant` 三語都存在，且 `state` 都是 `"translated"`（不是 `needs_review` 或缺漏），繁中原文與 Info.plist 裡的字面值完全一致，同步機制沒有斷掉。
- 1.17 新功能（雙風格介面、跨 Apple ID 同步）沒有用到任何需要新權限說明的 API：
  - 換頭像用的是 `Views/Shared/AvatarPickerGrid.swift`（內建圖案選擇）＋ `MyProfileView.swift` 的 `PhotosUI`／`PhotosPicker`（iOS 14+ 的 `PHPickerViewController` 家族，App 沙盒外執行，**不需要**任何 Info.plist 權限字串）。
  - 同步機制全部走 CloudKit（既有 `com.apple.developer.icloud-services` entitlement），沒有新增系統權限需求。
- 沒有發現漏掉的權限說明，也沒有新增需要宣告的權限。

---

## 5. 版號 MARKETING_VERSION／CURRENT_PROJECT_VERSION — ⚠️ 要修（送審前必做）

> **2026-09-25 更正**：下面「換新版時 CURRENT_PROJECT_VERSION 一律歸 1」的慣例從 1.17 起**停用**——遠端開關的 minBuild 比的是 build 號整數，1.17.0 送審 build 是 4，之後永遠往上加、跨版本不歸 1（見本檔開頭現況表與 SUBMISSION.md 1.17.0 節）。

- 現值：`project.yml:33-34`
  ```yaml
  CURRENT_PROJECT_VERSION: "2"
  MARKETING_VERSION: "1.16.0"
  ```
  這是 1.16.0 的第二次上傳（build 2），當時 `claude/1.17-ui25`（9abeaf8）還沒 bump 版號——這不是錯誤，是因為它還在開發中，尚未進入送審流程。
- 本專案既有慣例（`SUBMISSION.md:20、:37`，9abeaf8 當時的行號；現在在 1.15.0、1.16.0 兩節講版號的那兩條）：**每次 MARKETING_VERSION 換新版，CURRENT_PROJECT_VERSION 一律歸 1**；同一個 MARKETING_VERSION 內重新上傳才累加 build number。例如 1.15.0 用掉 (1)(2)，1.16.0 從 (1) 重新起算。
- 依此慣例，1.17 送審前應改成：
  ```yaml
  CURRENT_PROJECT_VERSION: "1"
  MARKETING_VERSION: "1.17.0"
  ```
  這件事現在不用做（不編譯、不碰原始碼是本次任務的限制），但要在真正 archive／上傳 TestFlight 前完成，否則 altool 會用舊版號送出（或被判定為重複版本）。

---

## 6. 硬寫測試資料／DEBUG 掛鉤／print 洩漏敏感資訊 — ✅ OK（1 項極低風險小建議）

**截圖驗證掛鉤（`-screenshotXxx=` 系列）**：`KidHabitTracker/App/KidHabitTrackerApp.swift` 裡 1.17 新增的掛鉤（`-screenshotMemberActivation`、`-screenshotPendingChildDeletion`、`-screenshotRemovedFromFamily`、`-screenshotDeletionBanner`、`-screenshotSyncCards=`、`-screenshotMemberWaiting` 等，散在 `KidHabitTrackerApp.swift`、`DashboardView.swift`、`SettingsView.swift`、`MemberActivationView.swift`）延續的是 1.9／1.11／1.15 就在用、已經上架多次的既有模式：每一處都用 `guard`／`if` 檢查 `ProcessInfo.processInfo.arguments.contains("-screenshotXxx")` 才會啟動展示資料，**預設（沒有這個 launch argument）完全不會觸發**。真正的使用者從 App Store 下載後開啟 App，沒有辦法附加 process launch argument（只有接 Xcode／`simctl launch --args` 才能傳），所以即使部分掛鉤沒有另外包 `#if DEBUG`（例如 `KidHabitTrackerApp.swift:436` 那段檢查在 `#if DEBUG` 區塊之外），也不構成可被一般使用者觸發的風險。有明確包 `#if DEBUG` 的部分（例如 `-screenshotMemberActivation` 在 `KidHabitTrackerApp.swift:364-370`）在 Release build 會被整段編譯器移除，更保守。這是延續既有慣例，不是 1.17 新引入的風險。

**print() 掃過 `Services/FamilyCloud/*`、`Services/CloudKitSyncService.swift` 全部 print 呼叫**，內容都是錯誤訊息、位元組數、布林值、路由名稱（如 `route.diagnosticName`）等，沒有直接印出 `familyCode`、原始 `userRecordName` 或 CloudKit record 內容。唯一會經手身分資訊的一處：

- `Services/FamilyCloud/AppConfigSwitch.swift:315`
  ```swift
  print("[AppConfig] 驗證不通過，當作這筆記錄不存在：\(reason)")
  ```
  `reason` 字串本身已經用 `redacted()`（`AppConfigSwitch.swift:109-111`：只留前 10 碼＋`…`）處理過（`AppConfigSwitch.swift:97、:101`），**不是**直接印出完整 `userRecordName`。

極低風險小建議（非必做）：`redacted()` 保留的前 10 碼仍是 CloudKit userRecordName 的一段真實內容，嚴謹一點可以整段拿掉或改成純布林/雜湊；但這屬於「可以更好」而非「有漏洞」，且只在驗證失敗這種異常路徑才會印，不影響送審。

---

## 要修項目清單（依嚴重度排序）

1. **【功能失效】`UIDevice.current.name` 裝置顯示名稱在同型號雙機情境下無法區分** — `KidHabitTracker/Services/CloudKitSyncService.swift:244`（連動 `DeletionVault.swift`、`CreatorDeletionDetector.swift`、`RecentDeletions.swift`、`RecentDeletionsView.swift:262-268`）。建議：比照 `FamilyMember.label` 的做法，讓建立者替本機裝置自訂顯示名稱（本機 UserDefaults 存放即可），沒設定時才 fallback 現有的 `UIDevice.current.name`。
2. **【送審前必做，現狀非錯誤】版號未 bump** — `project.yml:33-34`，現在是 `1.16.0 (2)`，正式送審前依既有慣例改成 `MARKETING_VERSION "1.17.0"` ／ `CURRENT_PROJECT_VERSION "1"`。
3. **【極低風險，選做】`AppConfigSwitch.swift:315` 的 print 帶部分 redact 過的身分片段** — 已有 `redacted()` 處理，若要更嚴謹可整段拿掉或改雜湊，非必要。

其餘（Privacy Manifest／Required Reason API、`AppTransaction` 除錯覆寫、Info.plist 三語權限說明、截圖掛鉤與其餘 print）逐項比對後皆為 OK，未發現退件或功能失效風險。
