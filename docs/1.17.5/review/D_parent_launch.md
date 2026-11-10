FAIL

# 區塊 D：App 啟動、身分與等待頁、家長端 Views（1.17.5 (15) 唯讀靜態審查）

審查對象：`/Users/austinweng/Library/Caches/claude-kht/review-1175/KidHabitTracker/`，只讀程式碼，未改檔、未 build、未跑模擬器。
結論先講：家長 PIN 的主閘門（`PINEntryView`／`ParentPINGateSheet`）與持久化冷卻是完整的；但刪除／清除用的第二道 PIN 閘 `VerifyDeletePINView` 仍是記憶體狀態、關掉 sheet 就歸零，而且這個閘門掛在**未登入也看得到**的「這個家庭已被刪除」頁上，守著「匯出全部家庭資料」與「清除這台」。這正是專案自己在 1.13 (#4) 對 `ParentPINGateSheet` 修掉的同一種側門（`ParentPINGateSheet.swift:13-16` 的註解），所以判 FAIL。其餘發現都不到阻擋級。

---

## 阻擋級

### D-P1-1　`VerifyDeletePINView` 的鎖定狀態只在記憶體，關掉 sheet 就重來；且從未登入的「家庭已被刪除」頁就能到達

- 位置：`Views/Parent/SettingsView.swift:2814-2959`（`@State private var attempts`、`lockedUntil`、`isPermanentlyLocked`，2827-2829；`verifyPIN` 2943-2958）；入口 `Views/Launch/FamilyDeletedView.swift:158-169`（`.sheet(item:)` → `VerifyDeletePINView`）、`335-341`（`request(_:)`）；另一入口 `SettingsView.swift:4809-4819`（`.verifyDeletePIN`）。
- 一句話問題：這個 PIN 閘不走 `PINLockoutPolicy` 的三個持久化 key（`PINEntryView.swift:116-123`、`ParentPINGateSheet.swift:65-69` 都走），每次重新打開 sheet 都是全新的 `@State`，「PIN 已鎖定／請關閉後重新開啟以解鎖」（2866-2869）的文案恰好說明了繞法。
- 觸發情境：
  1. 家庭在雲端被刪（或同 Apple ID 另一台刪了），這台冷啟動路由到 `FamilyDeletedView`（`KidHabitTrackerApp.swift:386-387`），這一頁在選身分之前，小孩拿著裝置就看得到（檔頭註解 17-19 行自己也這麼寫）。
  2. 點「匯出家庭資料」或「清除這台裝置的資料」→ 出 `VerifyDeletePINView`；連猜 3 組 → 30 秒冷卻；按「取消」→ 再點一次按鈕 → `attempts` 歸零、再猜 3 組。沒有任何持久化，10,000 組 PIN 最多約 3,334 次開關 sheet。主閘門相同次數要撞上 10 分鐘冷卻上限（`PINLockoutPolicy`），這裡沒有。
  3. 猜中後 `parentVerified = true`（`FamilyDeletedView.swift:163`），整頁的匯出 JSON（`SettingsView.familyExportData`，含所有小孩星星、任務、成長紀錄）與「日記備份」不再問 PIN；「清除這台」每次都問，但同樣可以暴力。
- 影響：未登入狀態下繞過 PIN 冷卻策略，拿到完整家庭資料匯出、或把這台裝置的資料 arm 成下次啟動刪檔（`DeviceLocalWipe.armClearingLocalState`）。設定頁那一條（刪整個家庭／只清這台）已在家長模式內，影響較小，但同一支 view。
- 順帶的不一致（同一個修法一起處理）：成功時不把共用的 `PINLockoutPolicy` 狀態歸零、失敗不計入；只驗 `family`（primary）的 PIN，不像 `PINEntryView.swift:395` 與 `ParentPINGateSheet.swift:340` 透過 `ParentPINCandidates` 也接受同一家庭其他份的 PIN——1.17.4 之後 iPad 自己設的 PIN 能進家長模式、卻過不了刪除閘（見 D-S-8）。
- 建議修法：讓 `VerifyDeletePINView` 改用 `PINLockoutPolicy` 的 `@AppStorage` 三個 key＋`ParentPINCandidates.registerFailure`（和 `ParentPINGateSheet` 逐行相同），或直接以 `ParentPINGateSheet(family:subtitle:onVerified:)` 取代它（設定頁與 `FamilyDeletedView` 兩個呼叫點都只用 `onVerified`）；並補一支測試釘住「所有 PIN 閘都不得持有自己的 `@State attempts`」（見測試品質）。

---

## 疑點

### D-Q-1（信心：中）　目前身分的刪除守門只看 `allProfiles.count`，刪一列又插一列時不會觸發
- `App/CurrentProfileDeletionGuard.swift:11`：`.onChange(of: allProfiles.count)`。同一批鏡射匯入若同時刪掉目前登入的小孩、插入另一個 profile（另一台在兩次同步之間刪了 A、新增了 B），count 不變 → `CurrentProfileGuard.isStale` 不會被問 → `appState.currentProfile` 持續指向已刪除的 model，小孩端讀屬性可能 trap（檔頭註解 3-5 行自己描述的風險）。
- 怎麼驗：單元測試建兩個 profile，登入其一，在同一次 `save()` 內 `delete` 它並 `insert` 新列，確認 `allProfiles.count` 不變；或雙機同 Apple ID 實測。
- 修法方向：改成 `.onChange(of: allProfiles)`（`PersistentModel` 是 `Hashable`）或比對 `persistentModelID` 集合。

### D-Q-2（信心：中）　設定頁「小孩管理」列出所有 Family 列的小孩，刪非主家庭的那一份會把墓碑寫到主家庭
- `SettingsView.swift:203-206`：`children` 只濾 `family != nil`，沒限定 `families.primary`、也沒用 `liveChildren` 收斂同 id；`deleteChild` → `PendingChildDeletionDecision.confirmDelete(child, family: families.primary, …)`（1266）把同 id 的墓碑 append 到**主家庭**。
- 觸發：重複資料狀態（同 Apple ID 的 iPad 用代碼加入後鏡射把原家庭帶來、或等待頁選「不等了，在這台建立一份」）→ 設定頁出現兩個「阿倢」→ 家長刪掉「多的那個」→ 下一輪同步時主家庭那一份對上墓碑（`SnapshotMergeService.swift:159-189`，活動時鐘早於墓碑）→ 這台與全家每台都把他放進 `PendingChildDeletions`，畫面隱藏、總覽出現「另一台裝置刪除了『阿倢』」卡，要各台家長按「保留」才回來；被刪那一份本機的日記 cascade 消失。
- 不算阻擋級的原因：WP2 讓墓碑只「停等決定」不硬刪，可復原；且 D3 合併卡就在同一個 Section 上方（3091）。
- 怎麼驗：造兩個 Family、同 id 小孩各一列；在設定頁刪非 primary 那列；跑一輪 merge；看 primary 那列是否進 `PendingChildDeletions`。
- 修法方向：設定頁只列 `families.primary?.profiles` 的小孩（或 `.liveChildren`），非主家庭的列只能經合併卡處理。

### D-Q-3（信心：中）　刪整個家庭的本機階段會刪掉 store 裡**所有** Family／UserProfile，但「混了別的家庭」的守門只在開始時查一次
- `SettingsView.swift:1673-1677`（`deleteLocalData`：`for family in families { modelContext.delete(family) }`、`for profile in allProfiles { … }`）；守門 `wholeFamilyDeletionBlocker`（1293-1297）只在 `deleteAllData()`（1449）檢查。本機階段可能在很久以後才跑：雲端階段失敗留下 journal，之後在設定頁選「刪除這台的資料」（1545-1565 → 1645-1656）或撤回時發現已刪（1578-1580）。這段期間同 Apple ID 的私有庫鏡射若帶進另一個不相干的 Family，會一起被刪、再經鏡射刪到那台。
- 怎麼驗：開始刪除時讓雲端失敗（離線），store 另插一個 Family，再選「刪除這台的資料」。
- 修法方向：`deleteLocalData` 內再跑一次 `wholeFamilyDeletionBlocker`，或只刪 journal 代碼所屬那組相關家庭。

### D-Q-4（信心：低）　獎勵設定的副作用掛在 `onChange(of: family.dailyCompletionBonusEnabled)`，鏡射進來的值變動也會觸發
- `SettingsView.swift:3728-3763`、`3785-3808`：`onChange` 不分「使用者撥的」還是「另一台同 Apple ID 撥的、經鏡射進來的」，都跑 `PointsService.revokeOrAdjustTodayBonus` 並存檔同步。另一台已經改過星星與 `StreakRecord.lastDailyBonusDate`；只有兩張表在同一次匯入落地時這裡才是 no-op，Family 列先到、StreakRecord 後到就會再扣／再加一次。
- 怎麼驗：兩台同 Apple ID 都停在設定頁，A 關掉全勤獎勵，觀察 B 的小孩星星是否扣兩次。
- 修法方向：副作用放在 `Toggle`／`Stepper` 的 `set:`（使用者動作），不放在模型值的 `onChange`。

---

## 建議（不影響 PASS／FAIL）

- D-S-1　`App/KidHabitTrackerApp.swift:257`：`try! ModelContainer(...)` 是主 store 損毀或將來 schema 遷移失敗時的唯一出口，每次啟動都 crash、沒有任何復原畫面（註解寫明與 1.15 對等）。建議最後一層改成把壞檔搬到旁邊保留、以空 store 開啟並顯示「資料庫無法開啟」頁（提供搬走檔案的匯出），遷移失敗時才不會整批使用者卡死。
- D-S-2　`Views/Launch/DeviceWipePendingView.swift` 沒有出口；`DeviceLocalWipe.performIfPending`（`Services/DeviceLocalWipe.swift:169-185`）只要有一個檔刪不掉就留著 `pendingKey`，每次啟動都停在「請再關閉並重新開啟一次」。建議失敗 N 次後給「放棄清除、保留資料」（需 PIN）的出口。
- D-S-3　跨 Family 列的 `@Query` 沒有限定主家庭：`SettingsView.swift:209` 的 `parents`（合併第一階段只把輸家**小孩**拿出家庭，`Services/DuplicateFamilyMerge.swift:339`，家長列留在輸家 Family；第二階段預設關，所以「iPad」那位家長會一直列在「家長帳號共享」）；`KidHabitTrackerApp.swift:459-460、566-567` 提醒文案的小孩名字；`ParentTabView.swift:37-44` 審核徽章；`ApprovalQueueView.swift:21-23` 待審清單（其他 Family 列小孩的任務也會出現）。建議一律以 `families.primary` 或 `.liveChildren` 為準。
- D-S-4　`ProfilePickerView.swift:33-36` 與 `DashboardView.swift:48-52` 的 `children` 沒有用 `liveChildren`／`ChildSnapCollapse` 收斂同 id；重複資料狀態下 `ForEach(id: \.id)` 會拿到重複 id（SwiftUI 順序不定、主控台警告）。小孩端已改用 `liveRow`／`liveChildren`，家長端建議對齊。
- D-S-5　`-screenshotMode` 在 Release 也被讀：`CloudKitSyncService.swift:507`（整個 sync 早退）、`SettingsView.swift:970-974`、`KidHabitTrackerApp.swift:449、734`、`ParentTabView.swift:197`。只會略過網路與通知，種資料與切身分都在 `#if DEBUG` 內，App Store build 也無法被塞啟動參數，所以沒有實際暴露；建議仍包進 `#if DEBUG` 以免日後有人在這些分支加上會改資料的事。
- D-S-6　PBKDF2 十萬輪在主執行緒：`PINEntryView.swift:349`（每次開 PIN 頁算一次 `isUsingDefaultPIN`）、`395-396`（候選家庭數 N 就算 N 次）、`ProfilePickerView.swift:132`、`ParentTabView.swift:182`。舊機每次約 50–150 ms 的卡頓；建議快取或移到背景再回主執行緒。
- D-S-7　啟動與每次回前景的 reconcile（`KidHabitTrackerApp.swift:543-555、716-725`：`reconcileAssignments`／`generateTodaysTasks`／`expireOldPendingTasks`／`dedupeBuiltinLevels`／`backfillBuiltinKeys`）都在主執行緒同步跑。以家庭資料量目前沒問題，但 `TaskInstance` 會逐年累積，建議量一次大資料的耗時。
- D-S-8　`VerifyDeletePINView` 只驗 primary 的 PIN（`SettingsView.swift:2944`），與 `ParentPINCandidates` 不一致——同一家庭另一份（iPad）自己設的 PIN 進得了家長模式、卻過不了「刪除／清除」閘。隨 D-P1-1 一起統一。
- D-S-9　新手引導建立的家庭以「0000」起跑，而且 PIN 頁對任何人顯示「預設 PIN：0000」（`PINEntryView.swift:181-183、349`）直到家長改掉；強制設定 PIN 只在加入路徑（`needsPINSetupAfterJoin`）。產品決定，但建議建立家庭也走一次 `ChangePINView(isForcedSetup: true)`。
- D-S-10　這個區塊內對 `currentStars`／`totalStarsEarned`／`starsUpdatedAt` 的直接寫入只有截圖鉤子（`KidHabitTrackerApp.swift:593-595`，`#if DEBUG`）；正式路徑全部經 `PointsService`，很好，記錄備查。
- D-S-11　`ProfilePickerView.swift:1097` 對**每一種**加入都先呼叫 `SameAppleIDJoin.relinkIfStoreHasFamily`：查詢到按加入之間若鏡射帶來一個不相干的家庭，這次加入被靜默轉成 `.notRelated` 等待（`PendingSameAppleIDJoin` 連同 `unrelatedArrivedAt` 留在 UserDefaults），使用者直接落到另一個家庭的選人頁且沒有代碼，只能靠設定頁「家庭代碼遺失」卡恢復；之後若 store 清空，Onboarding 會因這筆殘留預設停在「加入」分頁的等待頁。可接受，建議把原因在選人頁講清楚、並在非同 Apple ID 的情況清掉殘留。

---

## 逐項檢查

### 1. PIN 守門完整性
- 期望：所有會改資料的家長動作都在 `PINEntryView`／`ParentPINGateSheet`（持久化冷卻）之後；從小孩模式、選人頁、等待頁、deep link、截圖參數都到不了。
- 實際（逐一核對）：

```
入口                                   守門                                     判定
──────────────────────────────────────  ──────────────────────────────────────  ────
選人頁「家長管理」                       PINEntryView（PINLockoutPolicy 持久化）   ✔ ProfilePickerView.swift:119-122, 180-183
家長分頁內：新增/編輯/刪除小孩、編輯家長/等級、  已在 ParentTabView 之後；刪小孩多一個 alert     ✔ SettingsView.swift:367-385, 3098-3152
  匯入/匯出、恢復預設、已封存重新上架、
  每日獎勵/扣星設定、建立新代碼/重新連結、日記備份
變更 PIN                                 ChangePINView 先驗舊 PIN                 ✔ SettingsView.swift:2099-2110
加入後強制設 PIN                          ChangePINView(isForcedSetup) 無取消、禁滑關   ✔ SettingsView.swift:2068-2075；ProfilePicker/ParentTab 都會重出
刪整個家庭 / 只清這台 / 離開              VerifyDeletePINView（記憶體鎖定）＋代碼確認   ✘ D-P1-1；DeleteWholeFamilySheet 代碼比對 ✔
同步實驗室（版本列連點 7 次）              syncLabAvailable() 雙閘 → ParentPINGateSheet  ✔ SettingsView.swift:4692-4704, 907-920
清除開關覆寫                               ParentPINGateSheet                        ✔ SettingsView.swift:924-935
家庭成員 允許/不允許/移除                  ParentPINGateSheet → ParentPINProof        ✔ FamilyMembersView.swift:118-127, 406-409
最近刪除 復原/撤銷                         ParentPINGateSheet → ParentPINProof        ✔ RecentDeletionsView.swift:81-90, 342-368
總覽「另一台刪除了 X」卡 刪除/保留          家長分頁內＋alert                          ✔ PendingChildDeletionCard.swift:87-98
FamilyDeletedView（未登入可見）匯出/日記/保留/清除  VerifyDeletePINView（記憶體鎖定）     ✘ D-P1-1；「稍後再說」不需 PIN 是規格
RemovedFromFamilyView（未登入可見）保留/清除  ParentPINGateSheet                      ✔ RemovedFromFamilyView.swift:96-106
Onboarding 建立/加入（store 空）            無 PIN                                    規格如此
Deep link                                 Info.plist 無 CFBundleURLTypes；無 onOpenURL   ✔
-screenshot* 啟動參數                      切身分/種資料全在 #if DEBUG；Release 只剩略過網路   ✔（D-S-5）
iPad 多視窗                               UIApplicationSupportsMultipleScenes=true，AppState 全視窗共用   不是繞過，但一窗進家長模式＝全窗家長模式
sheet 疊 sheet                            設定頁單一 activeSheet＋三個 isPresented sheet；PIN sheet 收起 0.35 秒後才開下一個   ✔
```
- 結論：主閘門與其他 10 條入口都正確；`VerifyDeletePINView` 一條不合格（D-P1-1）。

### 2. UI 直接改 model 繞過服務層
- 期望：星星、`starsUpdatedAt`、墓碑、`isActive` 只由 `PointsService`／`FamilyMembership`／`PendingChildDeletion` 等服務改。
- 實際（grep 家長端＋啟動層全部寫入點）：
  - 星星三欄位：只有 `KidHabitTrackerApp.swift:593-595` 的 `-screenshotDuplicateMerge` 鉤子（DEBUG）。✔
  - `updatedAt`：`ApprovalQueueView.swift:130/238/249`（`TaskInstance` 沒有服務層，星星仍經 `PointsService.awardPoints`／`redeemPenalty`，失敗整批回捲 ✔）；`SettingsView.swift:2348/2422/2533`（等級／家長／小孩的名字頭像等編輯，正確只碰 `updatedAt` 不碰 `starsUpdatedAt`，符合 B1 ✔）；`ArchivedItemsView.swift:145-156`（重新上架：`isActive=true`、`updatedAt`、`families.primary?.removeTombstone` ✔）。
  - `context.delete`：僅 `SettingsView.swift:1676-1677`（刪整個家庭的本機階段，設計如此；守門時機見 D-Q-3）。刪小孩一律走 `PendingChildDeletionDecision.confirmDelete`（`SettingsView.swift:1266`、`PendingChildDeletionCard.swift:111`）✔。
  - 扣星設定寫 `penaltySettingsUpdatedAt` ✔（3819、3842）；全勤獎勵沒有時鐘欄位（合併工具 P3-10 自己有特例）。
- 結論：沒有繞過服務層的星星／墓碑寫入；墓碑寫到哪個 Family 的問題在 D-Q-2。

### 3. `@Query` 與家庭範圍
- 期望：每個 `@Query` 的用法都按 `families.primary` 與 `.live`（`family != nil`）過濾。
- 實際：

```
檔案:行                                   Query                      用法／判定
ContentView(App) 299-300                   families, allProfiles      路由用 families.primary ✔；提醒名字用全部小孩 ✗(D-S-3)
ParentTabView 17-22                        families, instances, profiles  primary ✔；徽章計全部 instance ✗(D-S-3)
DashboardView 13-19                        profiles, instances, redemptions, trips  children 濾 family!=nil ✔ 但不收斂同 id ✗(D-S-4)
ApprovalQueueView 9-11                     instances, families, profiles  primary ✔；待審清單不限主家庭 ✗(D-S-3)
SettingsView 61-62                         profiles, families         children 濾 family!=nil ✔ 不限 primary ✗(D-Q-2)；parents 全列 ✗(D-S-3)
SettingsView 2453 (EditChildView)          families                   primary ✔
SettingsView 4400 (診斷列)                  families                   只讀全部，刻意 ✔
FamilyMembersView 18-19                    families, profiles         primary ✔
RecentDeletionsView 22-23                  families, profiles         primary ✔
PendingChildDeletionCard 19-20             families, profiles         primary ✔
ArchivedItemsView 16-21                    templates, rewards, families, profiles  需看 .live 套用（未深入，屬其他審查者的 .live 規則）
SyncLabView 19-20                          families, profiles         primary ✔
FamilyDeletedView 30-31                    families, profiles         primary ✔；匯出含全部 profiles（備份語意）✔
RemovedFromFamilyView 29                   families                   primary ✔
PINEntryView 100 / ParentPINGateSheet 55   allFamilies                ParentPINCandidates 相關群組 ✔
ProfilePickerView —                        用傳入的 family（primary）   children 不收斂同 id ✗(D-S-4)
```
- `families.first`／`families[0]` 殘留：只剩 `KidHabitTrackerApp.swift:407` 的 `?? families[0]`（primary 非空時不為 nil，安全）。
- 結論：主家庭選取全部已改 `primary`；跨 Family 列與同 id 收斂在家長端仍有 5 處沒套（D-Q-2、D-S-3、D-S-4）。

### 4. 啟動與等待頁狀態機
- 期望：每個等待頁都有出口；兩個條件同時成立不抖動；容器建立失敗不無聲清資料；reconcile 不卡主執行緒。
- 實際（`KidHabitTrackerApp.swift:380-412` 的路由順序）：

```
localWipePending ──► DeviceWipePendingView      出口：重新開啟（容器工廠刪檔）；刪檔持續失敗無出口 (D-S-2)
detachRelaunchPending ─► KeepDataRelaunchView   出口：重新開啟（工廠 consumeRelaunchPending，142）✔
blockingDeletedNotice ─► FamilyDeletedView      出口：稍後再說（@State 只到本次）、PIN 後三個動作 ✔；回前景重查會自動拿掉 ✔
showsRemovedFromFamily ─► RemovedFromFamilyView 出口：兩個都要 PIN（規格 §3.5）；小孩單獨拿著裝置會停在這裡，是規格
memberActivationScreenshotFamily ─► DEBUG only
families.isEmpty ─► importWait==.waiting ? ICloudImportWaitingView : Onboarding
                     等待頁 12 秒出「先不等了」、45 秒逾時 → gaveUp ✔；匯入完成無資料 → Onboarding ✔
                     Onboarding 內 SameAppleIDJoinWaitingView：再等等／不等了 ✔（不設逾時，設計）
currentProfile==nil ─► ProfilePicker ；isParentMode ─► ParentTabView ；否則 ChildTabView
```
  - 抖動：`deletedPageDeferred`、`removedNoticeDismissed` 是 `@State`，只會在 `rootGeneration` 重建時重設，而重建只發生在 `families.isEmpty` 期間（871-877），不影響 ✔。已刪除頁與被移出頁同時成立時由順序決定、穩定 ✔。
  - 容器建立：三層 fallback（183、217、239）都不刪任何檔；最後 `try!`（257）會 crash（D-S-1）。Travel.store 壞掉時主 store 照樣鏡射 ✔。
  - 主執行緒：`onAppear` 與每次 `.active` 的 reconcile 同步跑（D-S-7）；`DeviceLocalWipe.performIfPending` 的檔案刪除在工廠同步跑（檔案數固定、可接受）。
- 結論：沒有找到「資料狀態導致永久卡住」的路徑，除了刪檔反覆失敗（D-S-2，機率極低）；crash 只剩刻意保留的 `try!`。

### 5. Crash 與並發風險
- 期望：無 force unwrap／越界／`try!`／非主執行緒碰 ModelContext／`onChange` 寫 model 迴圈／iPad 缺來源的 dialog。
- 實際：
  - force unwrap：`families[0]`（App 407，前面已判非空）、`URL(string:)!`（SettingsView 53，字面常數）、`waiting[0]`（Dashboard 648，前面 `count == 1`）、`kids[index]`（ProfilePicker 63，同一次 body 的 layout）——都安全。`try!` 只有 App 257（D-S-1）。
  - 並發：這個區塊沒有 `Task.detached`／`DispatchQueue.global`；`Task {}` 都從 View 方法啟動（繼承 MainActor）；`DispatchQueue.main.asyncAfter` 只用來排 presentation。`nonisolated` 只有 `familyImportDecoder`（純值）與通知 delegate。✔
  - `onChange` 寫 model：獎勵區的 `onChange` 會改星星並可能 `rollback()`，rollback 讓 Toggle 值回彈再觸發一次，第二次值已一致、有界 ✔；但鏡射也會觸發（D-Q-4）。
  - 已刪除 model 的存取：`CurrentProfileDeletionGuard` 的觸發條件有漏洞（D-Q-1）。
  - iPad：這個區塊沒有 `confirmationDialog`／popover，全部用 `.alert`／`.sheet` ✔；`ParentPINGateSheet`／`PINEntryView` 有 iPad 專屬 `tabletBody` ✔。
- 結論：無新增 crash 路徑；D-Q-1 是唯一可能 trap 的時序。

---

## 測試品質

- 有實質斷言的：`ParentManagementFixTests`（門檻邊界、`PINLockoutPolicy` 冷卻升級／1 小時歸零／舊永久鎖遷移、匯入版本探針）、`ChildCardGridLayoutTests`（排數、卡寬、星環不超出）、`ChildFamilyOrderTests`（排序不受列順序影響）、`StyleHeaderBandTests`（實際渲染量像素）、`IndependentMustVerificationTests`（自己開 sqlite 數列數）。沒有看到恆真斷言。
- 只掃原始碼子字串的：`MainThreadStackGuardTests` 全檔、`FamilyLifecycleTests.swift:408-499`（例如 431 行只斷言 App 檔不含 `modelContext.delete(`，446 行只斷言含 `SettingsView.familyExportData(`）。這類測試釘結構不釘行為：D-P1-1 這種「同名 view 自己維護 `@State attempts`」完全不會被抓到；而且讀不到檔案時 `XCTSkip`，在不同 runner 下會靜默跳過。
- `testPersistedKeysAreSharedAndClearable`（`ParentManagementFixTests.swift:338-358`）註解寫「兩個閘門…必須用同一組 key」，實際只斷言 key 的字串值——沒有任何測試驗證「每一個 PIN 閘都走這組 key」，這正是 `VerifyDeletePINView` 漏網的原因。
- 最該補的三個情境：
  1. **PIN 閘門鎖定狀態跨 sheet 持久**：對 `PINEntryView`、`ParentPINGateSheet`、`VerifyDeletePINView` 三支各做一次「輸錯 → 關閉 → 重開」，斷言 `PINLockoutPolicy.attemptsKey` 遞增且 `remainingAttempts` 不回到 3；最低限度加一支原始碼守門：PIN view 不得宣告 `@State private var attempts`／`lockedUntil`。
  2. **`CurrentProfileGuard` 在刪一列插一列時仍被詢問**：建 in-memory container，登入小孩 A，同一次 save 刪 A 插 B，斷言守門會登出（目前以 count 為觸發會失敗）。
  3. **刪整個家庭的本機階段在「混了別的家庭」時拒絕**：journal pending 狀態下插入不相干 Family，呼叫本機刪除路徑，斷言那個 Family 仍在（目前 `deleteLocalData` 會一併刪掉）。

---

## 讀過的檔案與行數範圍

- `App/KidHabitTrackerApp.swift` 1-931（全）；`App/AppState.swift` 1-67（全）；`App/CurrentProfileDeletionGuard.swift` 1-17（全）
- `Views/Launch/ProfilePickerView.swift` 1-1203（全）；`PINEntryView.swift` 35-432；`FamilyDeletedView.swift` 1-381（全）；`RemovedFromFamilyView.swift` 1-210（全）；`DeviceWipePendingView.swift` 1-126（全）；`SameAppleIDJoinWaitingView.swift` 1-113（全）；`ICloudImportWaitingView.swift` 1-75（全）
- `Views/Shared/ParentPINGateSheet.swift` 1-355（全）；`TabletPINEntryContent.swift` 1-80
- `Views/Parent/ParentTabView.swift` 1-201（全）；`SettingsView.swift` 1-3470、3703-4120、4380-4846（略過 3470-3703 同步狀態卡、4120-4380 診斷卡的純顯示段）；`DashboardView.swift` 1-700、900-1000、1370-1420＋700-1907 的 grep 索引；`ApprovalQueueView.swift` 1-330（330-662 為拆出的純顯示 struct，僅看索引）；`FamilyMembersView.swift` 1-140、380-447；`RecentDeletionsView.swift` 1-120、330-419；`DeleteWholeFamilySheet.swift` 1-203（全）；`PendingChildDeletionCard.swift` 1-134（全）；`ArchivedItemsView.swift` 100-190；`SyncLabView.swift` 1-240（全）；`FontsLicenseView.swift`／`FamilySyncPrivacyView.swift` 僅 grep force unwrap／Bundle
- `Services/PointsService.swift` 1-425（全）；`FamilyMembership.swift` 799-1059＋型別索引；`PendingChildDeletion.swift` 1-250（全）；`DeviceLocalWipe.swift` 1-187（全）；`SameAppleIDJoin.swift` 1-205（全）；`ICloudImportGate.swift` 1-84（全）
- 邊界確認（不深審）：`Services/CloudKitSyncService.swift` 480-566、499-504、2675-2700、2896-2902；`Services/SnapshotMergeService.swift` 1-35、135-200；`Services/DuplicateFamilyMerge.swift` 103-133、300-345、495-560；`Services/ChildSnapCollapse.swift` 77-101；`Services/DataSeeder.swift` 99-150；`Services/FamilyCloud/FamilyRoster.swift` 437-449
- `Models/Family.swift` 1-288（全）；`UserProfile.swift` 1-120、200-203；`Family+Primary.swift`、`UserProfile+Live.swift`、`TaskTemplate+Live.swift`（全）
- `Info.plist`（URL scheme／scene manifest／背景模式）
- 測試：`ParentManagementFixTests.swift` 1-60、100-180、265-377；`MainThreadStackGuardTests.swift` 1-80、230-273；`IndependentMustVerificationTests.swift` 1-60；`FamilyLifecycleTests.swift` 測試名清單＋390-499；`ChildCardGridLayoutTests.swift`、`ChildFamilyOrderTests.swift`（全）；`StyleHeaderBandTests.swift` 1-84
