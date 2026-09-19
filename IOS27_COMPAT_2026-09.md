# 點點任務 iOS 27／Xcode 27 相容性評估（2026-09-17）

## 結論

**相容性綠燈。** 用 Xcode 27.0（Swift 6.4、iOS 27.0 SDK）重編 1.13.0 原始碼：Debug 與 Release 都建置成功、零 deprecation 警告；正式 app 在 iOS 27 模擬器「未登入 iCloud」情境 11 次啟動零崩潰；9 個主要畫面在 iOS 26.5 與 iOS 27.0 外觀一致。
目前上架中的 1.13.0（iOS 26.5 SDK 建）在 iOS 27 上沒有官方已知問題；所有「以 27 SDK 建置才生效」的行為變更對它不生效。

下一次送審前有三件必做：ASC 年齡分級問卷新增的「社群媒體功能」兩題尚未回答、單元測試要明確關閉 CloudKit（否則 iOS 27 模擬器上 12 個測試崩潰）、清掉 Xcode 27 的 15 個編譯警告。

```
 環境事實
 ┌─ 上架中 1.13.0 ── Xcode 26.5 / iOS 26.5 SDK ── 2026-09-03 上線 ──▶ iOS 27 裝置：情境 A（僅 OS 層變更影響）
 └─ 下一版        ── Xcode 27.0 / iOS 27.0 SDK（開發機只剩這個）──▶ iOS 17–27：情境 B（SDK 條件式變更全部生效）
 Apple 期限：2027-04 起必須用 iOS 27 SDK 上傳（自然符合）
```

## 一、實測結果

| 項目 | 結果 | 佐證 |
|---|---|---|
| Xcode 27 Debug 建置＋測試（iPhone 18 Pro, iOS 27.0） | 建置成功；209 測試：196 通過、12 崩潰（原因見二） | scratchpad `ios27_build_test.log` |
| Xcode 27 Release 建置（generic iOS device） | BUILD SUCCEEDED，無 error | `ios27_release_build.log` |
| 編譯警告 | 15 個（見四），0 個 deprecation，0 個 TN3211（@State／ContentBuilder）錯誤 | 同上 |
| 正式 app、無 iCloud 帳號、`cloudKitDatabase: .automatic`、iOS 27 | 11 次啟動（5 次示範資料 seed＋5 次跨日重生任務＋1 次首啟）全部存活；每次都真的嘗試鏡像並以 CKAccountStatusNoAccount 失敗；app 程序內 0 筆 `No eligible connection`；0 份崩潰報告 | `applevel_summary.log`、`log show` |
| 探針：磁碟 store `.automatic`，鏡像失敗當下每 35ms 連續存檔 4 秒 | 2/2 通過（iOS 27）；in-memory／async／延遲各變體亦通過 | `probe2_summary.log` |
| 畫面對照 9 組（iPhone 17 iOS 27.0 vs iPhone 17 Pro iOS 26.5，同一 build） | 小孩 4 個 tab、日記撰寫、家長總覽／任務／設定／成長：版面、懸浮 tab bar、工具列、圖表皆一致 | `ui_compare/cmp_*.png` |

## 二、iOS 27 模擬器上的測試崩潰：測試環境問題，不是產品問題

症狀：`NSInternalInconsistencyException: No eligible connection available`（CoreData `_obtainPermanentIDsForObjects` 於 `context.save()`），前置日誌為 `NSCloudKitMirroringDelegate ... Unable to initialize without an iCloud account (134400)`。iOS 26.5 上同一套測試 209 全綠。

根因鏈：
```
15 個測試 helper 都用 ModelConfiguration(isStoredInMemoryOnly: true)   ← cloudKitDatabase 預設 .automatic
  └─ 測試宿主帶 iCloud entitlement → 每個 in-memory 容器（URL 都是 /dev/null）都嘗試 CloudKit 鏡像
       └─ 模擬器無帳號 → 初始化失敗 → 復原流程 + 前一個容器的 teardown 在背景 queue 進行
            └─ [iOS 27] 同程序連續建立多個 in-memory 容器時，下一個測試的 save 撞上 → 例外
```
- 單一容器（探針 6 個變體、正式 app 11 次啟動）都重現不了；只有「同程序多個 in-memory 容器」會。
- 網路上唯一同型回報（GitHub muhiro12/Cookle #110，2026-09-16）也是用 `cloudKitDatabase: .none` 修掉；Apple iOS 27／Xcode 27 release notes 沒有相關條目。
- **修法**：15 個測試檔的 `ModelConfiguration(isStoredInMemoryOnly: true)` 改為 `ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)`。順便消掉測試日誌裡的 CloudKit 噪音。
- 正式 app 工廠（`KidHabitTrackerApp.swift` 真機分支 `cloudKitRequested = iCloudEnabled`）**維持現狀**：DTS 對「先查帳號再決定 .automatic／.none」的官方態度是「可行但不完整」（使用者中途登出仍要處理），且實測無帳號時 `.automatic` 不會崩潰。

## 三、官方變更逐項對照（只列與本 app 有關的）

| 變更（來源：iOS 27／Xcode 27 release notes、WWDC26、Apple news） | 情境 | 本 app 狀態 |
|---|---|---|
| 27 SDK 建置必須有 launch screen key（`UILaunchScreen` 等），否則拒絕 | B | ✅ 已有 `UILaunchScreen`（project.yml） |
| 27 SDK 建置必須用 scene-based life cycle | B | ✅ SwiftUI App lifecycle＋`UIApplicationSceneManifest`；Xcode 27 build 已在 iOS 27 模擬器啟動 11 次 |
| `UIDesignRequiresCompatibility` 在 27 SDK 被忽略 | B | ✅ 未使用（1.12 起已是 Liquid Glass） |
| `TabView` selection 指向隱藏 tab 會 crash | B | ✅ 兩個 TabView 都是固定 tab（0–4／0–3），selection 由 AppState 重設 |
| sheet／popover 內 `controlSize` 等環境值重設 | B | ✅ 只有 ProgressView 自帶 `.controlSize`，無外層繼承依賴 |
| `Text` + `.textSelection` 改用系統選取手勢 | B | ✅ 只在字型授權頁，無自訂手勢 |
| `canOpenURL` deprecated | B | ✅ 未使用 |
| `@State` 改 macro、`@ContentBuilder`（TN3211） | B | ✅ 建置無錯誤 |
| Swift Charts：target < 27 時 Chart 內條件分支警告／崩潰 | B | ✅ 建置無此警告 |
| iPad 以 27 SDK 建置一律可連續縮放、方向設定僅為偏好 | B | ✅ 無 `UIScreen.main`／方向判斷；SwiftUI 版面自適應（未做 iPad 多尺寸目視，建議送審前用 Xcode 27 Device Hub 拉一次） |
| Speech／AVFoundation／CloudKit／UserNotifications／StoreKit requestReview／PhotosPicker | A、B | ✅ 27 無 deprecation 或行為變更；`SFSpeechRecognizer` 未被 deprecate |
| SwiftData 27.0 修 @Query 與 ModelActor deadlock | A | ✅ 受益 |
| 2027-04 起必須用 iOS 27 SDK 上傳 | 時程 | ✅ 下一版自然符合 |
| ASC 年齡分級問卷「社群媒體功能」自 2026-09 起必答 | 送審 | ❌ **API 查到 `socialMedia`／`socialMediaAgeRestricted` 皆為 null** |
| iOS 27 Time Allowances：主／次類別為 Entertainment／Games 者納入額度管制 | 送審 | ✅ 類別為 Education／Lifestyle |
| Privacy manifest required-reason API | 送審 | ✅ `PrivacyInfo.xcprivacy` 宣告 UserDefaults CA92.1、FileTimestamp C617.1，涵蓋所有用法 |
| Accessibility Nutrition Labels | 送審 | 目前自願、未填（建議先填） |
| iPhone Duo（10/23，iOS 27.1）：27.0 SDK build 內屏部分延伸，完整支援需 Xcode 27.1 | A、B | 不影響功能，之後再處理 |

## 四、Xcode 27 編譯警告（15 個，全部可修）

| 警告 | 位置 | 修法 |
|---|---|---|
| `cannot use enum 'Publishers'…'Combine' was not imported by this file`（×6） | `PINEntryView.swift:120`、`SettingsView.swift:2379`、`ParentPINGateSheet.swift:29` | 三檔加 `import Combine` |
| main actor-isolated static property `everydayDays`／`weekdayDays`／`weekendDays` 在 nonisolated context（×5＋測試 ×3） | `TaskManagementView.swift:578-602`、`RecurrenceRuleTests.swift:96-98` | 把 `RecurrenceRule` 的這三個常數標 `nonisolated static let` |
| main actor-isolated property `theme` 在 Sendable closure（×2） | `DiaryComposeView.swift:203, 208` | 先在 closure 外取值再捕捉 |
| `'nonisolated(unsafe)' has no effect on property 'latestPower'` | `DiaryRecorderService.swift:219` | 改 `nonisolated` |
| call to main actor-isolated `demoGradientPhotoData()` in nonisolated context | `DataSeeder.swift:500` | 標 `nonisolated` 或改在 MainActor 呼叫 |
| `expression implicitly coerced from 'UIImage??'`（測試 ×4） | `DiaryPhotoProcessingTests.swift:128-161` | 明確 unwrap |
| `will never be executed` | `KidHabitTrackerApp.swift:114`（模擬器分支） | 可忽略（#if 造成） |

## 五、建議的 iOS 專屬改善（依價值／成本）

1. **錄音與通知的功能缺口（盤點時發現，與 27 無關，S）**：`cancelRecording` 與 `startRecording` 失敗路徑不還原 `isIdleTimerDisabled`；`DiaryAudioPlayer` 把 AVAudioSession 設成 `.playback` 後永不 deactivate（會壓住其他 app 音樂）；沒有 route change／media services reset 監聽；沒有 `UNUserNotificationCenterDelegate`，app 在前景時「任務已審核／獎勵結果」本地通知不顯示。
2. **互動式 Widget＋App Shortcuts（iOS 17+，M）**：全部使用者可用；小孩 widget「完成→待核准」、家長 widget「待核准 N 件」；同一組 `AppIntent` 之後給 Siri／Live Activity 重用。做 widget 時要測 iOS 26 的 clear／tinted 模式（手繪圖示需簡化版）。
3. **SpeechAnalyzer 語音日記升級（iOS 26+，M）**：完全 on-device、長篇更準、`audioTimeRange` 可做點字幕跳轉；需 `#available(iOS 26, *)` 分流，且**繁體中文支援未經官方文件證實**，先在實機呼叫 `SpeechTranscriber.supportedLocales` 驗證，不支援就退回現有 `SFSpeechRecognizer`。
4. **家長端 Foundation Models「日記週摘要／鼓勵語草稿」（iOS 26+，M）**：摘要是官方明列強項，繁中／日文在 Apple Intelligence 支援語言；只在家長裝置、on-device、固定情境 prompt＋`@Generable` 收斂輸出；13 歲以下兒童帳號無法啟用 Apple Intelligence，小孩裝置要降級；只有 iPhone 15 Pro 以上可用。
5. **Liquid Glass 微調（S）**：實測 iOS 27 與 26.5 一致，無破圖；工具列內手繪圓鈕（`DoodleNavCircleButton` ×11）可用 iOS 26 的 `.sharedBackgroundVisibility(.hidden)` 去掉系統玻璃底（需 `#available`）；子 tab bar 的 `UITabBarAppearance` 不透明設定在 26+ 已被系統玻璃取代，可視情況移除。
6. **送審面（S）**：填 Accessibility Nutrition Labels（VoiceOver、Larger Text、Sufficient Contrast、Reduced Motion；固定淺色不要勾 Dark Interface）；App Store 新版 product page header 影片位（iOS 27 顯示）。
7. **不建議**：Image Playground／Genmoji（13 歲以下不可用、與不做收集鐵則衝突）、Family Controls（授權門檻高、與無帳號定位衝突）、Private Cloud Compute 模型（違反資料留在裝置的定位）。

## 六、執行紀錄（2026-09-18）

- [x] ASC 年齡分級問卷：`socialMedia`／`socialMediaAgeRestricted` 已填「否」。註：正式版的 App Info 不可編輯（API 回 409），需先建新版本記錄——已用 Admin 金鑰建立 **1.14.0（Prepare for Submission）**，問卷填在它的 App Info 上；App Manager 金鑰對此端點回 403。
- [x] 15 個測試 helper 改 `cloudKitDatabase: .none`。
- [x] Xcode 27 編譯警告全部清除（Debug 與 Release 皆 0）。`latestPower` 不能照編譯器建議改 `nonisolated`（@Observable 追蹤屬性不允許），改為 `@ObservationIgnored` 加 `nonisolated(unsafe)`。
- [x] project.yml `xcodeVersion` 改 "27.0"；模擬器分支改用 `-forceCloudKitOnSimulator` 啟動參數。
- [x] 第五節第 1 項（錄音／播放／通知缺口）已修：idle timer 取消與失敗路徑還原、route change 與 media services reset 監聽、播放器釋放 audio session 與中斷同步、`UNUserNotificationCenterDelegate` 前景顯示。
- 驗證：iOS 27 模擬器 214 個測試全綠（新增 5 個：取消還原鎖屏、route change 只在拔裝置時收尾、閒置時 no-op、前景通知策略、AppDelegate 掛 delegate）。
- 未動：`startRecording` 在 main thread 呼叫 `AVAudioSession.setActive`，系統執行期會警告可能卡 UI（AVAudioSession_iOS.mm:978）；改成 async 需重構錄音啟動流程，留待之後。
- [ ] 選 1.14 的其他 iOS 專屬功能（建議下一個做互動式 Widget＋App Shortcuts）。

研究原始報告（含 86 個來源 URL）：session scratchpad `ios27_compat_research.md`、`ios27_opportunities_research.md`、`ios27_code_audit.md`。
