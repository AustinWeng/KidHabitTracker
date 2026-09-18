# 家庭刪除修正（1.16）設計與實作說明

> 分支 `claude/family-delete-fix`（從 `claude/dian-dian-download-growth-b17590` 的 bd2b1f6 分出）。
> 程式正本：`Services/FamilyMembership.swift`（純函式與決策表）、`Services/DeviceLocalWipe.swift`（R3 清除機制）、
> `Services/CloudKitSyncService.swift`（標記 v2、權限預檢、驗證、撤回、Apple ID 比對）、`Views/Parent/SettingsView.swift`、
> `Views/Parent/DeleteWholeFamilySheet.swift`、`Views/Launch/DeviceWipePendingView.swift`、`Views/Launch/ProfilePickerView.swift`（OnboardingView）、
> `App/KidHabitTrackerApp.swift`。測試：`KidHabitTrackerTests/FamilyMembershipTests.swift`。
> 第二輪（資料安全＋體驗合規兩路審查後）的修正紀錄在第十三節。
> **WP1（同步安全稽核後，第十四節）**：遠端刪除不再自動清空、以釘住的建立者 Apple ID 判斷、家庭代碼不再自動產生、首次啟動等 iCloud 匯入、
> 設定頁加入要先離開、同步開關關掉不碰雲端。新檔：`Services/ICloudImportGate.swift`、`Views/Launch/FamilyDeletedView.swift`、
> `Views/Launch/ICloudImportWaitingView.swift`、`KidHabitTrackerTests/FamilyLifecycleTests.swift`。§三／§六／§七／§十一 與第十四節衝突處以第十四節為準。
> **WP2（合併語意，第十五節）**：退回不再被同步蓋回、另一台傳來的小孩刪除改兩段式（家長總覽決定）、判刪看整個活動時鐘、
> 鏡射匯入中關聯還沒接上時不停用指派、同一秒停用＋標記、合併前再確認家庭還在。新檔：`Services/PendingChildDeletion.swift`、
> `Views/Parent/PendingChildDeletionCard.swift`、`KidHabitTrackerTests/MergeSemanticsTests.swift`。
> **WP3（旅行共享引擎防護，第十六節）**：Travel.store 退到記憶體模式時引擎停手、只推使用者明確的刪除、claim 要指到這個家庭的 zone 才跟、
> 只推目前家庭的旅行、沒 bytes 的照片不推且缺圖補傳、待清單不刪重新加入後的 zone、只有建立者的 Apple ID 建共享區域、使用者在「設定」App
> 刪了 iCloud 資料不自動重建、換 Apple ID 先作廢 state。新檔：`KidHabitTrackerTests/TravelShare/TravelShareSafetyTests.swift`。

## 一、事故（2026-09-19，已查證）

1. Austin 的主手機建立家庭 `4EE7QP`。第二支手機（TestFlight 1.16.0 (1)，Production）用家庭代碼加入，之後按「刪除所有家庭資料」。
2. `markRemoteAsDeleted` 先寫 `family-4EE7QP-tombstone`（成功），再刪 `family-4EE7QP`（失敗，資料記錄完整留存），回 false，**標記沒有回滾**。
3. 之後任何跑正式版的裝置，啟動與回前景時 `isRemotelyDeleted` 看到標記就 `wipeAllLocalDataDueToRemoteDelete`，把自己清空；
   加入家庭時 `fetchSnapshot` 先檢查標記、丟 `familyDeleted`，兩個加入畫面的 generic catch 卻顯示「找不到此家庭代碼」。
4. 同一個舊流程還會**無條件**刪私有庫的鏡射 zone——兩支手機若是同一個 Apple ID，這個 zone 就是主手機也在用的那一個。
5. 公開庫權限（Production＝Development）：FamilySync 的 `_world`＝Read、`_icloud`＝Create、`_creator`＝Write。
   `family-4EE7QP` 的建立者和 17:04:08 UTC 的改寫者是同一個 user record（`_1095e3d7…`），當時唯一跑 Production 的是第二支手機
   ⇒ 兩支手機很可能是同一個 Apple ID。所以**「建立者」必須是「建立家庭的那台裝置」，不能用 Apple ID 判斷**；而同 Apple ID 的
   兩台共用同一個私有庫鏡射，一台刪本機資料會經鏡射把刪除傳到另一台。
6. 標記已由 Austin 在 CloudKit Console 刪除，家庭資料無損。

Austin 同意的修法：① 加入的裝置只能「離開家庭並清除這台裝置」；② 只有建立家庭的裝置能「刪除整個家庭」，要輸入家庭代碼並說明
其他裝置也會被清空；③ 收到刪除標記先確認是建立者發出的；④ 家庭已刪除時直接說清楚。

## 二、總覽

```
            設定頁（依角色）                          雲端（公開庫 FamilySync）                   其他裝置
 ┌──────────────────────────────┐
 │ creator  刪除整個家庭 ───────┼─► 進行中紀錄 ─► 預檢：這個 Apple ID 是記錄建立者？       啟動／回前景：
 │          （PIN＋輸入家庭代碼）│   (代碼+發出者)   ├ 不是 → 擋下，什麼都不寫                RemoteDeletionStatus
 │          只清除這台裝置 ──┐  │                   └ 是 → tombstone v2 ─► 刪 family-<code>    ├ 資料記錄已不在 → 清本機＋提示
 │ member   離開並清除這台 ──┤  │                          刪失敗 → 確認記錄還在才撤標記        │  （建立者裝置遇到別台的刪除 → 先問）
 │ unknown  離開並清除這台 ──┤  │                   ─► 私有 zone ─► 旅行 owner zone ─► 本機   └ 其餘 → 忽略、照常同步
 │          刪除整個家庭（次要，強烈警告）          任何一步沒完成：保留紀錄、依雲端狀態給選項
 └───────────────────────────┼──┘                   （重試／只清這台／取消刪除／稍後／仍要刪除本機）     加入家庭：
                             ▼                                                                    已刪除／找不到／連線失敗
          一律：關 iCloud 同步＋記旗標 → 「請重新開啟」畫面                                      各自說清楚
                → 下次啟動在建立 ModelContainer 之前直接刪 store 檔
            （不寫標記、不刪 family-<code>、不刪私有 zone、不刪旅行 zone；Apple ID 關係只決定說明文案）
```

## 三、R1 裝置角色

- UserDefaults `familyRole`：`creator`｜`member`（`FamilyRoleStore`）。沒有值＝舊版升上來，交給推定規則。

| 時機 | 寫入 | 位置 |
|---|---|---|
| Onboarding「建立新家庭」→「開始使用」 | 先清掉殘留的 `familyCode`、進行中刪除紀錄、旅行引擎 state，再寫 `creator`（並清 `needsPINSetupAfterJoin`） | `OnboardingView.createContent` |
| Onboarding「加入家庭」成功 | `member`（並作廢舊家庭的進行中刪除紀錄） | `OnboardingView.joinFamily` |
| 設定頁「加入其他家庭代碼」合併成功 | `member`（原本是 creator 也改——那是舊家庭的身分） | `SettingsView.applyImport` 加入分支 |
| 刪除整個家庭完成／離開（arm）／被遠端清除 | 清除 | `deleteLocalData`、`DeviceLocalWipe.arm`、`wipeAllLocalDataDueToRemoteDelete` |

**舊版推定規則**（`FamilyRolePolicy.resolve`；先找過程式裡能區分「建立」與「加入」的既有痕跡）：

| 證據 | 推定 | 寫回 |
|---|---|---|
| 已有 `familyRole` | 照標記 | 否 |
| `needsPINSetupAfterJoin` 還在（兩條加入路徑都會設、設完 PIN 才清） | member | 是 |
| `family-<code>` 的 `creatorUserRecordID` 是別的 Apple ID（設定頁出現時非同步查） | member | **否**（只在這次畫面有效，見下） |
| 其他（含同 Apple ID、查不到） | **unknown** | 否（下次再推） |

Apple ID 比對與「刪除整個家庭被拒（notPermitted）」都**不寫回** member：Apple ID 會變（登出換帳號），寫回後切回建立者的帳號就
永遠失去刪除入口。這兩種結果只放在設定頁的 `inferredCreatorRelation`（@State），畫面重開會再查一次。

家庭代碼其實是設定頁第一次出現時才產生（`handleOnAppear`），但**刻意不在產生代碼時設 creator**：同一個 Apple ID 的新裝置
經私有庫鏡射拿到家庭、本機沒有代碼時也會走到那裡，它不是建立家庭的裝置。1.16 以後建立的家庭在 onboarding 就已標好 creator。

考慮過但**不採用**的弱痕跡：`Family.createdAt` 與雲端記錄 `creationDate` 比先後（1.7 年代的匯入流程可能重建過 Family；
同 Apple ID 的鏡射還可能把建立者的 Family 帶進加入的裝置）、`deviceName` 欄位（是最後一次上傳者，不是建立者）。
誤判成 member 會讓真正的舊版建立者失去 5.1.1(v) 的刪除入口，所以只採「確定不是建立者」的證據。

## 四、R2 設定頁 UI（「關於與隱私」區塊底部）

| 角色 | 主要列（紅卡） | 次要列（紙卡） | 區塊 footer |
|---|---|---|---|
| creator | 刪除整個家庭 | 只清除這台裝置 | 兩個動作各自的範圍 |
| member | 離開家庭並清除這台裝置 | （沒有） | 其他人不受影響；刪整個家庭請由建立家庭的裝置操作 |
| unknown | 離開家庭並清除這台裝置 | 刪除整個家庭（限建立家庭的裝置） | 無法確認；**家庭是在這台建立或只有你在用 → 選刪除整個家庭**；用別人代碼加入 → 選離開 |

unknown 的 footer 不再一律推薦「離開」：從 1.13 升上來的單機建立者全部落在 unknown，離開只清本機，雲端家庭快照與私有庫都會留著。

流程：點列 →（`beginDeletion` 再守三次：動作不在這個角色的選項裡就不動；有沒做完的「刪除整個家庭」就先處理它；刪整個家庭時
store 裡混了互不相干的家庭就擋下，見 R7）→ PIN（`VerifyDeletePINView`，說明依動作不同）→
- 刪除整個家庭：`DeleteWholeFamilySheet`——說明雲端與所有家長、孩子裝置上的這個家庭（**點名孩子的日記錄音、照片與旅行照片**）
  都會清除且無法復原、**建議先到「日記備份」匯出**；另一行說明存在另一位家長 iCloud 的共享旅行照片會在那台下次開 App 時刪除；
  unknown 另顯示紅框提醒「如果你是之後加入的，請改用離開家庭」；家庭代碼另以等寬字顯示（手寫字型裡 L／I、D／O 不好分辨），
  輸入代碼（去空白、不分大小寫、一字不差）才能按「刪除整個家庭」→ R7。
- 只清除這台／離開：先查 Apple ID 關係（列上轉圈），再跳確認 alert（`DeviceClearPlan`）。做法一律是重新開啟清除，按鈕一律
  「關閉同步並清除」；關係只決定說明：
  - creator 只清這台（不論關係）：不動 iCloud 上的家庭資料與同 Apple ID 的其他裝置＋「清除後這台就不再是建立家庭的裝置，之後無法
    從這台刪除整個家庭」。
  - 離開、同 Apple ID：和建立家庭的裝置同一個 Apple ID，為了不動到另一台，先關同步。
  - 離開、不同 Apple ID：用同一個 Apple ID 的其他裝置（例如孩子的 iPad）不會被一起清空；**這個 Apple ID 在 iCloud 裡的本 App
    資料會保留**，如果用這個 Apple ID 的裝置都不再用點點任務，可到 iOS 設定 > iCloud > 管理帳號儲存空間刪除。
  - 離開、無法確認：為了保險先關同步；iCloud 裡的資料會保留（不教刪除——那可能也是建立者在用的）。

旅行共享卡片的開關說明（原本指向已經不存在的「刪除所有資料」）改成依角色：creator「要清掉雲端上的共享照片，請用下方『刪除整個
家庭』」；member／unknown「共享照片存在建立共享區域那台裝置的 iCloud；離開家庭只會清除這台裝置上的照片」（`travelShareFooter`）。

## 五、R3 只清除這台裝置（不讓刪除經鏡射傳到別台）

**一律重新開啟清除**，不論 Apple ID 關係。私有庫鏡射是「同一個 Apple ID 的所有裝置」共用，跟這個 Apple ID 是不是建立者無關：
和建立者不同 Apple ID 的家長，如果在這次 process 裡刪資料，刪除一樣會經鏡射傳到**他自己的**其他裝置（例如用同一個 Apple ID 的
孩子 iPad），只存在那裡的日記（錄音、照片不在家庭快照裡）會永久消失。R3 對不同 Apple ID 只說「可以」照舊清除，改走重新開啟清除
仍然符合 R3 第一句「不得把刪除透過 iCloud 私有庫鏡射傳到其他裝置」。代價：不同 Apple ID 家長自己 iCloud 裡的本 App 資料不會被
這個動作刪除，確認文案說明並指到 iOS 設定的刪除方式（限不同 Apple ID）。

**Apple ID 關係**（`CloudKitSyncService.creatorRelation`，只用於說明文案與 R1 推定）：讀 `family-<code>` 的
`creatorUserRecordID.recordName`；是 `__defaultOwner__`（CloudKit 對「自己建立的記錄」的回法）或等於 `CKContainer.userRecordID()`
→ 同；不同 → 不同；未登入、離線、記錄不存在、欄位缺 → unknown。

| 做法 | 本機 | 私有 zone | 標記／family-<code> | 旅行共享 zone |
|---|---|---|---|---|
| 重新開啟後刪檔（所有情況） | 這次 process **不刪任何一列**；下次啟動容器建立前刪檔 | **不刪** | 不寫／不刪 | 不刪（只清本機 state） |

**做法**（比照 `LegacyTravelMigration` 在容器工廠前偵測）：

1. `DeviceLocalWipe.arm()`：`iCloudSyncEnabled=false`（先寫）、`iCloudSyncOffAfterLeavingFamily=true`、清家庭代碼／角色／
   `needsPINSetupAfterJoin`、最後設 `deviceLocalWipePending=true`。同時清不在 store 裡的本機狀態（通知排程、PIN 冷卻、
   縮圖與地圖快取、旅行引擎 state、說明卡旗標）。
2. ContentView 的 `@AppStorage(deviceLocalWipePending)` 一變成 true，整棵樹換成 `DeviceWipePendingView`：「還差一步就完成」＋
   關閉方式（含有主畫面按鈕的機型）＋為何關掉 iCloud 同步。**沒有任何寫資料的入口**；回前景的產生今日任務、家庭同步、旅行引擎、
   提醒、跨日重產任務全部跳過；`wipeAllLocalDataDueToRemoteDelete` 也不動作。
3. 下次啟動，`KidHabitTrackerApp.container` 工廠**第一步**（在讀 iCloud 開關、偵測舊旅行列、建立任何 ModelContainer 之前）
   `DeviceLocalWipe.performIfPending`：用 `FileManager` 刪 `KidHabitTracker.store-wal`／`-shm`／`.store`／`.KidHabitTracker_SUPPORT`
   （external storage：日記音檔與照片、頭像）、Travel.store 同一組、同目錄的 `ckAssetFiles`；同時再寫一次 iCloud 關閉、再清一次
   家庭代碼／角色／PIN 旗標（arm 途中被殺也不會帶著舊代碼回 Onboarding）。成功 → 清旗標；任何一個刪不掉 →
   旗標保留、錯誤寫進 `deviceLocalWipeLastError`，這次停在重新開啟畫面並顯示原因，下次啟動再試。
4. 工廠讀到 `iCloudSyncEnabled=false` → 主 store 以 `.none` 開一個全新的空檔 → Onboarding。

**為什麼不會匯出刪除**（驗證方式在 R8）：
- NSPersistentCloudKitContainer 只匯出 store 的 persistent history 記到的變更。刪檔發生在任何 coordinator 載入之前，沒有
  `NSManagedObjectContext` 刪除、沒有 history transaction；`ATRANSACTION`／`ACHANGE` 與 `ANSCK*` 鏡射 metadata 表都在 store 檔裡，
  跟著檔案一起消失。
- 新 store 以 `.none` 開，沒有鏡射 delegate。之後使用者就算重新打開 iCloud 同步，新 store 的鏡射只會做初次匯入／匯出現有物件，
  舊資料的刪除不在它的 history 裡。
- 「先關同步、再在這次 process 裡刪」**不安全**，所以沒有採用：刪除仍會記進 history，重新打開同步時鏡射會從上次匯出的 token
  接著匯出。
- arm 之後、重新開啟之前，這次 process 裡的鏡射容器還開著，但這台沒有任何本機刪除可以匯出（見限制 3）。

**旅行共享**：離開時**絕不刪**旅行共享 zone，就算這台是 owner 也只 `resetState()`。限制見十一-4。

## 六、R4 刪除標記 v2、權限預檢與回滾

`family-<code>-tombstone` 的既有 BYTES 欄位 `dataJSON`（不改 Production schema）寫
`{"deviceId":"…","issuedAt":"2026-09-19T17:04:08Z","issuer":"creator","v":2}`（`FamilyDeletionMarker`，sortedKeys＋ISO8601）。
issuer：角色 creator → `creator`；角色 unknown（次要入口）→ `unverified`；member 沒有這個動作。

`markRemoteAsDeleted(code:issuer:) -> RemoteFamilyDeleteResult`（`.deleted`／`.notPermitted`／`.failed(cloudUncertain:)`）：

| 步驟 | 結果 | 處理 |
|---|---|---|
| 0. 讀 `family-<code>`，比對 Apple ID | 別的 Apple ID | `.notPermitted`，**什麼都不寫** |
| | 分不出（拿不到自己的 user record）／讀取失敗（離線） | `.failed(cloudUncertain: false)`，什麼都不寫 |
| | 同 Apple ID／記錄本來就不在 | 繼續 |
| 1. upsert 標記 | 成功 | 記住「是我寫的」 |
| | permissionFailure（別的 Apple ID 早建了標記，改不動也刪不掉） | 照樣做第 2 步——建立者刪得掉資料記錄，舊標記＋資料記錄不在＝其他裝置視為已刪除 |
| | 其他錯誤 | `.failed(cloudUncertain: true)`（回應沒收到＝可能寫進去了） |
| 2. 刪 `family-<code>` | 成功／unknownItem | `.deleted` |
| | 失敗 → **先確認資料記錄還在** | 已不在（刪除其實成功、回應沒收到）→ `.deleted` |
| | 還在 → 刪掉我寫的標記 | 成功 → permissionFailure 時 `.notPermitted`，否則 `.failed(cloudUncertain: false)` |
| | 確認不了／撤不掉 | `.failed(cloudUncertain: true)` |

第 0 步是審查 DS-4 的修正：原本先寫標記、刪資料記錄被拒才知道沒權限——不同 Apple ID、離線時角色還推不出（unknown）的舊版成員
走次要入口就會寫出標記，家裡的 1.13 裝置一看到就自清。現在不同 Apple ID 的 1.16 裝置永遠寫不出標記。
第 2 步「先確認還在才撤」：刪除其實成功、回應沒收到時如果照撤標記，別台會看到「沒標記、沒資料記錄」而把家庭以自己的 Apple ID 重建。

## 七、R5 標記驗證（`RemoteDeletionStatus.classify`）

`remoteDeletionCheck(code:)` 先查標記；**有標記才查**資料記錄（沒有標記的常態仍只有一次 fetch），並回報標記是不是這台發出的
（`deviceId` 相同）。`remoteDeletionStatus(code:)` 只取狀態（同步閘門、加入家庭用）。

| 標記 | `family-<code>` | 結果 | 清本機？ |
|---|---|---|---|
| 不存在 | （不查） | `none` | 否 |
| 查詢失敗 | （不查） | `checkFailed` | 否（fail-safe） |
| 有 | 查詢失敗 | `checkFailed` | 否（fail-safe） |
| v2 creator | 不存在 | `deletedByCreator` | **是** |
| v2（creator 或 unverified） | 存在 | `ignoredUnverified` | 否 |
| 舊版（沒有 v2 內容）／v2 unverified／不認得的 issuer | 不存在 | `deletedLegacy` | **是**（只有建立者的 Apple ID 刪得掉資料記錄；1.13 建立者刪家庭仍要生效） |
| 舊版 | 存在 | `ignoredLegacy`（**事故那筆**） | 否 |

**與 R5 字面的差異（審查 DS-2）**：R5 寫「v2 且 issuer=creator → 視為刪除」。第一輪實作再加「資料記錄還在但兩筆同一個 Apple ID
也採信」，結果建立者刪除途中被打斷（App 被殺、撤回也失敗）時，其他裝置全部自清，建立者自己卻重試不了、公開記錄永久留著。現在
**只有資料記錄已經不在才算刪除**：R4 保證刪除成功一定刪掉資料記錄，「標記在、資料記錄也在」只可能是進行中／被打斷／回滾失敗，
交給建立者重試或撤回（R7 的進行中紀錄）。v2 creator 與舊版的差別只剩提示文案與建立者裝置的反應。

**這台怎麼反應**（`RemoteDeletionReaction.decide`，冷啟動與回前景）：

| 狀態 | 這台的角色 | 標記是這台發的？ | 反應 |
|---|---|---|---|
| 不是已刪除 | 任何 | — | 照常同步 |
| 已刪除 | member／unknown | — | 清本機＋提示 |
| 已刪除 | creator | 是 | 清本機＋提示 |
| 已刪除 | creator | **否** | **先問**：「保留並使用新代碼」或「清除這台的資料」（審查 DS-5） |

建立者裝置能確定「這不是我發出的刪除」（例如同 Apple ID 的 1.13 成員用舊版刪除、或 unknown 裝置走了次要入口），依需求③不自動清。
「保留」**不去撤標記、不重建舊代碼的資料記錄**（不跟那次刪除搶，也避免從備份還原出兩台 creator 時把真正想刪的家庭復活），改用新代碼
重新上傳，角色維持 creator；舊家庭的旅行共享 claim 清掉讓新代碼重新選 owner，這台若是舊共享區域的 owner 就刪掉它（失敗排進待清單）。
「清除」照一般遠端刪除清本機。附帶限制：刪除那台若也在本機刪資料（1.13 會），刪除仍可能經鏡射傳過來，這裡只擋得掉 App 邏輯主動自清。

提示文案（`RemoteDeletionStatus.wipeNotice`）：`deletedByCreator`「建立這個家庭的家長已刪除整個家庭……」；`deletedLegacy`
改成中性的「這個家庭已被刪除……」——舊版／unverified 標記可能是同 Apple ID 的其他裝置發的，不把事情算到建立者頭上。

四個呼叫點都改用新結果：冷啟動、回前景（`ContentView.handleRemoteDeletion`）、同步閘門（`performSync`，被忽略的標記不再擋同步）、
加入家庭（`fetchSnapshot`）。同步閘門另加一道：狀態不是 `none`（有標記、或剛才查不到）而 `family-<code>` 讀到 unknownItem
時**不建新記錄**——那可能是建立者剛刪掉，建新記錄會以這台的 Apple ID 讓家庭復活；只有確認沒有標記時才做「新代碼第一次上傳」。

## 八、R6 加入家庭錯誤（`FamilyJoinFailure`，兩條加入路徑共用）

| 錯誤 | 分類 | 文案（zh-Hant key） |
|---|---|---|
| `familyDeleted`（R5 判定已刪除） | familyDeleted | 這個家庭已被建立者刪除。可以建立新的家庭，或請家人提供新的家庭代碼。 |
| CKError `unknownItem`（含 partialFailure 內層） | notFound | 找不到此家庭代碼，請確認代碼是否正確 |
| 網路類 CKError、URLError、其他未知錯誤 | connection | 連線失敗，請稍後再試 |
| `needsUpgrade` | needsUpgrade | 對方的資料由較新版本的點點任務建立，請先更新 App 再加入。 |
| CKError `serverRejectedRequest` | serviceNotReady | 雲端服務設定中，請稍後再試 |
| CKError `notAuthenticated` | notSignedIn | 這台裝置還沒登入 iCloud。請先到「設定」App 登入 iCloud，再回來加入家庭 |
| `invalidData`、DecodingError | unreadable | 這個家庭的雲端資料暫時無法讀取，請稍後再試。 |

`OnboardingView.searchFamily` 與 `SettingsView.performJoin` 的 catch 都只剩 `FamilyJoinFailure(error).message`；設定頁原本
自己那句「找不到代碼「…」的家庭資料」拿掉，兩處一致。`SyncError` 搬成 file-scope 的 `FamilySyncError`（保留
`CloudKitSyncService.SyncError` 別名），非 MainActor 的分類函式才能比對。R6 明訂的「已被建立者刪除」保留（包含 `deletedLegacy`：
資料記錄只有建立者的 Apple ID 刪得掉）；日文改用「家族コード」統一用語。

## 九、R7 刪除整個家庭

`deleteAllData`（member 再守一次；有沒做完的刪除就不開新的；store 裡混了互不相干的家庭就擋下）→
**先寫進行中紀錄** `WholeFamilyDeletionJournal`（UserDefaults `pendingWholeFamilyDeletion`：代碼＋發出者）→ 清家庭代碼（家庭同步與
旅行引擎都比對代碼，會立刻停手）→ `runCloudDeletionThenLocal`（代碼與發出者從紀錄讀，不靠 @State）：

1. `markRemoteAsDeleted`（R4，含預檢與回滾）；
2. **只有第 1 步成功**才 `wipePrivateZone()`；
3. 再 `TravelShareEngine.wipeSharedZoneIfOwner`；
4. 全部成功 → `deleteLocalData()`（清掉紀錄）；`notPermitted` → 清紀錄、還原代碼、提示「這台目前登入的 iCloud 帳號沒有權限」
   （不寫回 member）；其他失敗 → **保留紀錄、代碼維持清空**，依雲端狀態顯示選項：

| 狀態（`WholeFamilyDeletionFailure`） | 何時 | 選項 |
|---|---|---|
| `cloudUnchanged` | 預檢失敗、或標記已確認撤回 | 重試／**只清除這台裝置**（走 R3 重新開啟清除，不經鏡射）／取消刪除（直接還原） |
| `cloudUncertain` | 寫標記或撤回時回應沒收到 | 重試／取消刪除（先查雲端）／稍後再說 |
| `familyAlreadyDeleted` | 公開庫已刪，私有 zone 或旅行 zone 沒清完 | 重試／仍要刪除本機（經鏡射刪除，此時正確；旅行 zone 排進待清單）；系統另加的「取消」只關掉 alert（紀錄保留，下次開設定頁再問） |
| `interrupted` | App 在途中被關閉，下次開設定頁 | 繼續刪除／取消刪除（先查雲端）／稍後再說 |

「取消刪除（先查雲端）」＝`cancelWholeFamilyDeletion`：資料記錄還在 → 刪掉這台可能留下的標記 → 還原代碼、家庭照常；資料記錄
已刪且有標記 → 家庭已刪、無法撤回，說明後清本機；資料記錄不在也沒有標記（從沒上傳過）→ 還原；查不到 → 請連上網路再試。

「仍要刪除本機」只在公開庫已刪之後出現（審查 DS-3）：第一輪在家庭還活著時也給這個選項，直接用 `modelContext` 刪，刪除會經鏡射
傳到同 Apple ID 的其他裝置（可能正是建立者的手機），而「雲端副本會保留直到之後成功刪除」的承諾也沒有程式實現。現在家庭還活著時
改給「只清除這台裝置」（重新開啟清除），文案說清楚雲端家庭會保留、清除後就無法再從這台刪除整個家庭。

進行中紀錄存在時：設定頁不產生新代碼（否則家庭悄悄換代碼、原本的雲端記錄再也刪不到）、開設定頁就跳 `interrupted`、刪除列與
「加入其他家庭代碼」都先導回它（加入新家庭後再繼續刪，會連新家庭一起刪）；Onboarding 建立／加入新家庭時作廢它（屬於舊家庭）。

**互不相干的家庭**（審查 DS-7，`FamilyDeletionPolicy.hasUnrelatedFamilies`）：把 store 裡「共用任何一個成員 id」的 Family 併成
一組，超過一組就擋下刪除整個家庭（`deleteLocalData` 會刪掉 store 裡所有 Family、`wipePrivateZone` 會刪掉整個共用 zone，經鏡射
連別的家庭一起刪）。同一個家庭的多份複本（同 Apple ID 用代碼加入時新建 F2 再合併快照，孩子 id 沿用）算同一組，照常可刪。

和 1.13 的差別：以前公開庫刪除失敗仍**無條件**刪私有 zone（事故時同 Apple ID 的主手機也在用那個 zone）；現在失敗就停。

## 十、R8 測試

`FamilyMembershipTests`（55 題，全部 `.none`、不碰真 CloudKit、UserDefaults 用獨立 suite）：

- 角色推定矩陣（標記優先、PIN 旗標、不同 Apple ID＝只在這次當 member 不寫回、同 Apple ID／查不到＝unknown）、`familyRole` key 與值。
- 刪除選項（三種角色）、member 沒有任何整個家庭的入口與 issuer、刪除代碼確認（空白、大小寫、長短、空代碼）。
- 互不相干家庭：複本（共用孩子 id）不算、空家庭不算、獨立家庭算、鏈狀共用併成一組。
- Apple ID 關係分類、所有清除說明都是「關閉同步並清除」、說明 4 種、creator 附加提醒、不同 Apple ID 不再說「iCloud 資料也會一併刪除」。
- 標記 v2 的 JSON 形狀（四個 key、ISO8601）、round trip、舊版／空／快照 JSON／v1／未知 issuer。
- R5 矩陣逐格（**任何標記＋資料記錄還在＝忽略**、事故情境、只有兩種狀態會清本機）、提示文案依狀態、建立者對別台刪除的反應矩陣。
- 進行中紀錄 round trip／壞資料、四種未完成狀態的選項（經鏡射的本機刪除只在公開庫已刪時出現）、撤回是否先查雲端、文案互不相同且帶原因、按鈕角色。
- 加入錯誤分類（SyncError、CKError 各類、partialFailure、URLError、DecodingError）、只有 unknownItem 說「找不到」。
- 所有新文案在 app bundle 的 zh-Hant／en／ja `Localizable.strings` 都有非空值；「刪除所有資料」的舊說明已不在。
- DeviceLocalWipe：arm 只改 UserDefaults；沒旗標不動檔；真 SwiftData store（含 512 KB external storage blob）＋Travel.store＋
  `ckAssetFiles` 全部刪除、重開 0 個家庭 0 趟旅行；**1.15 真機 fixture**（含 `ATRANSACTION` 與 18 張 `ANSCK*` 鏡射表）刪除後
  重開沒有鏡射 metadata；目錄唯讀刪不掉 → 旗標保留、錯誤記錄、iCloud 仍是關；正式工廠刪的路徑＝`.automatic` 開的路徑。
- 呼叫點結構（View 不易單元測試）：兩條加入路徑都用 `FamilyJoinFailure`；設定頁只有加入路徑寫 member；Onboarding 建立先清舊代碼；
  冷啟動與回前景都走 `remoteDeletionCheck`＋`RemoteDeletionReaction`；標記只在權限預檢之後寫；工廠在讀 iCloud 開關／偵測舊旅行列／
  第一個 ModelContainer 之前刪檔；離開路徑不含 `modelContext.delete`／`wipePrivateZone`／`deleteLocalData`／標記／旅行 zone，
  不同 Apple ID 的立即清除已移除；雲端失敗後「只清這台」走 arm、經鏡射的刪除只走 `finishLocalDeletionAfterCloudDeletion`；
  進行中紀錄先於清代碼寫入、設定頁不產生新代碼、加入前先處理。

回歸：全部單元測試（第十三節記錄當次數字）。

**模擬器實測（第一輪，2026-09-19，iPhone 17 Pro 模擬器，Debug build）**：
- 刪檔機制端到端：以截圖模式種好示範資料（主 store 1 個家庭、3 個 profile，Travel.store 4 趟旅行，兩個 `_SUPPORT` 資料夾都在）→
  以 `-deviceLocalWipePending YES` 啟動 → 工廠在開容器前刪檔 → 結束後主 store 0／0、Travel.store 0、兩個 `_SUPPORT` 消失、新 store 沒有
  `ANSCK*` 表、`iCloudSyncEnabled=false`、旗標已從 app 的 plist 移除；畫面停在「還差一步就完成」。
- 畫面：設定頁三種角色、刪除整個家庭 sheet、離開／只清這台確認 alert、重新開啟畫面都截圖確認。DEBUG 截圖鉤子：
  `-screenshotPush=deleteWholeFamily`、`=leaveSame`／`=leaveUnknown`／`=leaveOther`／`=clearCreator`，角色用 `-familyRole creator|member`
  啟動參數（UserDefaults argument domain）。

**實機腳本（CloudKit 行為單元測試測不到，送審前請跑；需要兩個 Apple ID）**：
1. A（Apple ID X）建立家庭；B（同 Apple ID X）用代碼加入 → B 設定頁只有「離開家庭並清除這台裝置」→ 確認文案是同 Apple ID 版 →
   「關閉同步並清除」→ 重新開啟畫面 → 殺掉重開 → Onboarding。A 過 5 分鐘、並冷啟動一次後資料完整；Console：沒有 tombstone、
   `family-<code>` 還在；B 的 iCloud 同步是關、footer 有說明。
2. C（Apple ID Y）加入 → 離開 → 文案是不同 Apple ID 版、同樣重新開啟清除；A 不受影響；Y 登入的另一台裝置（若有）資料完整。
3. C 在 1.16 以 unknown 角色（清掉 `familyRole` 模擬舊版）走次要入口刪除整個家庭 → 出現「沒有權限」→ Console：**沒有** tombstone。
4. A「刪除整個家庭」→ Console：tombstone 的 dataJSON 是 v2 creator、`family-<code>` 已刪 → C（若還在）回前景自動清除並提示。
5. A 在刪除途中切飛航模式 → 依步驟出現「無法確認雲端資料是否已刪除」或「雲端資料刪除失敗」→ 恢復網路後「取消刪除」→ Console
   沒有 tombstone、家庭照常；再試一次「刪除整個家庭」並在寫完標記後殺 App → 重開設定頁出現「上次的『刪除整個家庭』沒有完成」→ 繼續刪除完成。
6. Development 環境用另一個 Apple ID 手動建一筆沒有 dataJSON 的 tombstone（家庭資料記錄保留）→ 1.16 裝置冷啟動、回前景、
   用代碼加入都不受影響（驗 `ignoredLegacy`）。
7. 核對：`creatorUserRecordID` 對自己的記錄回 `__defaultOwner__`、刪別人的記錄回 `permissionFailure`、鏡射暫存資料夾名稱
   `ckAssetFiles`——這三點依 CloudKit 文件與慣例實作，尚未在實機上看到。事故中「同 Apple ID 照理刪得掉家庭記錄卻失敗」的原因至今沒有
   解釋（比較像是兩個不同 Apple ID），新設計兩種情況都能處理，但請在實機確認。

## 十一、舊版相容與已知限制

1. **1.13 App Store 客戶端**仍照舊：任何人都能寫舊版標記，看到任何標記就清本機。1.16 裝置能做的是：自己**不再寫**（member
   沒有入口、不同 Apple ID 的預檢擋下）、**不採信**資料記錄還在的任何標記、同步不被它擋住。1.13 裝置只能靠更新。
2. **不同 Apple ID 的 1.13 成員**寫的標記：刪資料記錄會失敗（沒有 Write），標記卻留著，而且建立者改不動也刪不掉
   （`_creator`＝Write 只屬於標記的建立者）。1.16 裝置忽略它；**家庭裡的 1.13 裝置每次啟動都會清空自己**，直到更新或由開發者在
   CloudKit Console（Production → Public → FamilySync → `family-<code>-tombstone`）刪掉。
3. **同 Apple ID 的 1.13 成員**按刪除：資料記錄刪得掉（權限上就是建立者）→ member／unknown 的 1.16 裝置判定 `deletedLegacy` 而清除；
   建立者裝置（1.16、角色 creator）改為先問（保留並改用新代碼／清除）。伺服器端無法區分同一個 Apple ID 的兩台裝置；1.13 那台自己的
   本機刪除仍可能經鏡射傳到同 Apple ID 的其他裝置。
4. **旅行共享**：離開時不刪 zone。離開的裝置若是旅行共享 owner（owner 是 Apple ID 層級），zone 留在該 Apple ID 的 travel 容器
   私有庫、仍分享給家人；要刪只能由建立者「刪除整個家庭」（若建立者就是 owner）或在 iOS 設定 → iCloud → 管理儲存空間刪除。
   建立者只是參與者、owner 是成員時，「刪除整個家庭」只清建立者本機的共享 state，共享 zone 要等 owner 那台（1.16）開 App 處理到刪除
   才會刪；那台若不再開啟就會一直留著——確認頁已說明「存在另一位家長 iCloud 的共享旅行照片，會在那台裝置下次開啟時刪除」。
5. **刪除進行中的時間窗**：建立者寫完 v2 標記、刪資料記錄之前，其他 1.16 裝置一律忽略（資料記錄還在）；1.13 裝置看到標記就會自清。
   刪除中斷後（進行中紀錄還在、標記可能留著）若建立者一直不開設定頁處理，1.13 裝置會持續自清——撤回或繼續刪除都在設定頁。
6. **離開後 iCloud 同步維持關閉**。使用者之後自己打開，這台會匯入該 Apple ID 私有庫的資料（可能是建立者的家庭，而且沒有家庭代碼），
   這台之後建立的家庭也會同步到同 Apple ID 的其他裝置；iCloud 區塊 footer 事先說明。同 Apple ID 共用鏡射是既有架構，本修正不改。
7. **arm 之後、重新開啟之前**，正在跑的一輪家庭同步仍可能把雲端快照 merge 進本機（新增／更新，以及雲端 tombstone 帶來、其他
   裝置本來就會套用的刪除）並經鏡射匯出；它不會上傳（race guard 比對家庭代碼），也不會產生「這台離開」造成的刪除。
8. **不同 Apple ID 的家長離開後，他自己 iCloud 裡的本 App 資料保留**（重新開啟清除不碰私有庫）。確認文案指到 iOS 設定的刪除方式；
   沒有做「連 iCloud 一起刪」的 App 內選項（那會清掉同一個 Apple ID 的其他裝置，要另做明確選項與文案）。
9. creator「只清除這台裝置」之後，沒有任何裝置是 creator：家庭記錄會一直留在公開庫，除非某台 unknown 角色的裝置用次要入口刪。
10. **同 Apple ID 的新裝置經鏡射拿到家庭、本機沒有代碼**（全新安裝、換手機沒從備份還原）：設定頁仍會產生新代碼並上傳（1.8 起的既有行為，
    家庭會分成兩個代碼），角色是 unknown、看得到次要入口。它的 store 若只有這一個家庭，刪除整個家庭會連同 Apple ID 其他裝置一起清
    （PIN＋輸入代碼＋強烈警告擋在前面）；混了別的家庭則被 R7 擋下。根治要把家庭代碼綁進 Family 模型（改私有庫 schema）或不在鏡射來的
    家庭上自動產生代碼（產品行為改變），不在本次範圍。
11. **互不相干家庭的判斷**以成員 id 是否有交集為準；兩個家庭若都沒有成員（空家庭）不算，極端情況（某個複本的孩子全被刪光）會被當成
    不相干而擋下刪除，此時可先「只清除這台裝置」。

## 十二、觀察到但不在本次範圍

- 公開庫 FamilySync 若真的是 `_creator`＝Write、`_icloud`＝Create，**不同 Apple ID 的成員無法改寫 `family-<code>`**：
  `performSync` 的 conditional save 會拿到 permission 錯誤，跨 Apple ID 的家庭快照同步實際上是「建立者 → 成員」單向；1.16 旅行
  共享的 owner 選舉靠 `syncAndWait` 上傳成功，成員那台也贏不了。建議另開任務用兩個 Apple ID 實機確認，再決定調整 security role
  （例如讓 `_icloud` 有 Write）或改資料模型。
- `ProfilePickerView.swift` 的 `import CloudKit` 在本修正後已無用途（保留，不影響建置）。
- 時間軸封面：縮圖 task 只看 trip 的欄位，封面照片下載完成後不一定自動換上（舊行為）；可把封面照片的 `imageFetchedAt` 納入 task id。
- 日文「家族コード」／「ファミリーコード」、「家族に参加」／「ファミリーから退出」在既有字串裡仍混用，建議另開任務統一。

## 十三、第二輪審查修正紀錄（2026-09-19）

收到兩路審查：資料安全 10 條（must 1、should 6、nit 3）、體驗合規 13 條（must 1、should 7、nit 5）。

驗證：建置 0 warning；`FamilyMembershipTests` 55／55 通過；全部單元測試 521 題通過、0 失敗（另以 `-skip-testing` 跳過 4 題需要
麥克風權限的真錄測試——模擬器跳出麥克風權限對話框會卡住整輪，與本修正無關）。模擬器（3E3A14AF，未登入 iCloud、截圖模式）截圖確認：
刪除整個家庭確認頁（新內文、等寬代碼框）、四種未完成 alert 其中三種（zh／en／ja）、不同 Apple ID 離開確認（en）、旅行共享卡片說明
（member／creator）、unknown 角色刪除列（ja）。

| # | 發現 | 處理 |
|---|---|---|
| DS-1 must | 不同 Apple ID 的立即清除會經鏡射清掉這位家長自己的其他裝置 | 修：一律重新開啟清除；移除 `clearThisDeviceImmediately`／`DeviceClearMethod`；文案改寫（§五） |
| DS-2 should | 建立者刪除中途被打斷 → 其他裝置自清、公開記錄變孤兒 | 修：R5 改成資料記錄不在才算刪除；進行中紀錄＋設定頁接回（§七、§九） |
| DS-3 should | 「仍要刪除本機」經鏡射清同 Apple ID 其他裝置、承諾不實 | 修：家庭還活著時改「只清除這台裝置」（重新開啟清除）＋實話文案；經鏡射刪除只在公開庫已刪後 |
| DS-4 should | 標記寫在確認權限之前 | 修：寫任何東西前先比對 Apple ID（§六） |
| DS-5 should | 建立者被別台的刪除清空 | 修：建立者裝置先問，保留時改用新代碼（不撤標記、不重建舊記錄，理由見 §七） |
| DS-6 should | Onboarding 建立新家庭沒清舊代碼 | 修：建立前清代碼、進行中紀錄、旅行 state |
| DS-7 should | 刪本機會刪掉 store 裡所有家庭 | 部分修：互不相干家庭擋下刪除整個家庭、iCloud footer 補說明；「有家庭沒代碼時不產生代碼」不做（產品行為改變，見限制 10） |
| DS-8 nit | notPermitted 永久寫成 member | 修：不寫回；Apple ID 推定也只在這次畫面有效 |
| DS-9 nit | 參與者身分的建立者刪不到 owner 的共享 zone | 文案說明（確認頁新增一行）；程式行為不變（參與者沒有權限刪 owner 的 zone） |
| DS-10 nit | `firstPhoto` 全部展開 | 修：`lazy`；封面刷新是舊行為，列入第十二節 |
| UX-1 must | 旅行共享卡片指向不存在的「刪除所有資料」 | 修：依角色兩種說明，三語 |
| UX-2 should | unknown footer 一律推薦離開 | 修：依情況引導 |
| UX-3 should | deletedLegacy 也說是建立者刪的 | 修：依狀態兩種提示（R6 加入錯誤文案依需求保留） |
| UX-4 should | 立即清除文案說其他裝置不受影響 | 修：立即清除已移除（同 DS-1） |
| UX-5 should | 「仍要刪除本機」沒走 R3、承諾不實 | 修（同 DS-3） |
| UX-6 should | 查不到 Apple ID 關係時沒有說 iCloud 資料不會刪 | 修：說明補上；「稍後再試」不需要——做法已不依關係而變 |
| UX-7 should | 刪除確認頁沒點名日記錄音、照片、旅行照片與備份 | 修：三語 |
| UX-8 should | scratchpad 的審核備註 txt 仍是舊入口 | 修 repo 版（ASC 英文段重寫，3,938 字元／CRLF 3,973）；scratchpad txt 不在本 worktree，未改，檔頭註明以 repo 版為準 |
| UX nit 日文用語 | 「ファミリーコード」 | 修該句；其餘既有混用列入第十二節 |
| UX nit 重新開啟畫面 | 只寫 Face ID 手勢、灰字對比低 | 修：補主畫面按鈕機型、改主要文字色 |
| UX nit iCloud footer | 「重新開啟後」有歧義 | 修：「重新打開 iCloud 同步後」 |
| UX nit 口吻 | 「離開家庭」偏重 | 不改：R1／R2 明訂按鈕名稱「離開家庭並清除這台裝置」 |
| UX nit 代碼字型 | 手寫字型難分辨 | 修：代碼另以等寬字＋底色顯示 |

## 十四、WP1 家庭生命週期與遠端刪除（2026-09-19，同步安全稽核後）

> 對應稽核：snapshot A1／A4／A5／A8／A11、destructive A1／A3／A4／A6／A8／A10、mirror A2／A4、travel A5。
> **本節取代**：§三「notPermitted／Apple ID 比對推 member」的依據、§六 R4 第 0 步、§七 R5 矩陣與「這台怎麼反應」表、
> §十一-2／3 的權限前提、§十一-10「設定頁仍會產生新代碼」。其餘各節照舊。

### 14.0 前提：公開庫權限兩種都要安全

2026-09-19 起 Production 的 FamilySync 是 `_icloud`＝Write（任何 Apple ID 都能改寫或刪除 `family-<code>` 與標記），之後可能退回
`_icloud`＝Create（不同 Apple ID 只能建立、不能改寫或刪除別人的記錄，成員只能單向同步）。§一～§十三 的設計假設「只有建立者的
Apple ID 刪得掉資料記錄」，Write 下不成立：1.13 的成員按刪除會寫舊版標記**並且真的刪掉**資料記錄，R5 判 `deletedLegacy` →
1.16 裝置照樣自清（稽核 snapshot A1 等 4 條）。App Store 的 1.13 與 TestFlight 1.16.0 (1) 的行為改不了，1.16 新版要能防禦。

WP1 的原則：**判斷可能錯，所以任何遠端訊號都不直接刪資料**；身分只看伺服器填、客戶端偽造不了的欄位，並以**本機釘住的值**為準。

```
 冷啟動／回前景（同步開著、有代碼、本機有家庭）
   │ remoteDeletionCheck：標記？ ──無──► none：照常同步
   │                        └有──► 讀 family-<code>（順便釘住建立者）＋標記的 creator／lastModified
   ▼
 RemoteDeletionStatus.classify(標記寫入者 ∋ 釘住的建立者？, 資料記錄在不在)
   ├ 建立者寫的 ＋ 記錄不在 ── deletedByCreator ──────────────► 「這個家庭已被刪除」頁
   ├ 非建立者／無法驗證 ＋ 記錄不在 ── deletedUnverified ─┬ 這台＝釘住的建立者 ► 修復：刪標記＋用本機資料重建
   │                                                  └ 其他 ─────────────► 「這個家庭已被刪除」頁
   ├ 建立者寫的 ＋ 記錄在 ── creatorDeletionPending ──────────► 忽略（建立者重試或撤回）
   └ 非建立者 ＋ 記錄在 ── ignoredNotByCreator ─┬ 這台＝釘住的建立者 ► 修復：刪標記（Write 成功；Create 刪不掉→只提示一次）
                                             └ 其他 ─────────────► 忽略、照常同步
 「這個家庭已被刪除」頁（FamilyDeletedView，擋住整棵樹；家庭同步與旅行引擎停手）
   ① 先匯出備份（家庭資料 JSON＋「日記備份」）
   ② 保留這台的資料並離開這個家庭（清代碼與角色，本機資料留著 → 設定頁「家庭代碼遺失」卡）
   ③ 清除這台裝置的資料（DeviceLocalWipe：關同步 → 重新開啟後在開資料庫前刪檔，不經鏡射）
   回前景重新查到家庭回來了（建立者修復、標記撤回）→ 自動拿掉這一頁
```

### 14.1 item 1：取消所有無聲的自動清空

- `ContentView.wipeAllLocalDataDueToRemoteDelete`、`keepFamilyWithNewCode`、建立者「先問」alert 全部移除；`RemoteDeletionReaction`
  只剩 `none`／`showDeletedPage`／`repairAsCreator`，**沒有清本機的分支**（`testNoReactionEverWipes`、`testRemoteDeletionNeverWipesAutomatically`）。
- 頁面狀態 `FamilyDeletedNotice`（UserDefaults `familyDeletedNotice`：代碼＋來源）持久化：冷啟動離線時仍擋著；
  `FamilySyncGate.allows` 讓 `sync`／`syncAndWait`／`performSync` 與旅行引擎（`poke`、`performCycle`）在這段期間不碰雲端。
  只在本機還有家庭資料時才擋（資料已經不在——例如同 Apple ID 的其他裝置刪除後經鏡射清空——交給 Onboarding）。
- 文案依來源（`FamilyDeletedNotice.Source`）：`creator`（釘住的建立者是別的 Apple ID 且寫過標記）才說「建立這個家庭的家長已刪除整個家庭」；
  `sameAppleID`（這台就是建立者的 Apple ID，刪除由同 Apple ID 的其他裝置發出）與 `unverified` 中性描述。每一種都說「這台裝置上的資料都還在，
  App 沒有清除任何東西」。頁面顯示原本的家庭代碼（等寬字），之後在設定頁輸入原本代碼時用得到。
- ③ 清除和設定頁「離開家庭並清除這台裝置」同一條路（抽成 `DeviceLocalWipe.armClearingLocalState()`）；arm 與重新開啟刪檔都會清掉頁面狀態。
- **遠端觸發的流程一律不刪旅行共享 zone**（以前 owner 在自清時刪 zone）；② ③ 都只作廢旅行引擎的本機 state。
- 沒有查雲端（同步開關關掉、未登入）回 `RemoteDeletionCheck.notChecked`（status＝checkFailed），不會誤把頁面拿掉。
- 加入家庭的「家庭已被刪除」錯誤改成中性：「這個家庭已被刪除。可以建立新的家庭，或請家人提供新的家庭代碼。」（加入時沒有釘住的建立者可比對。
  這是 R6 原文「已被建立者刪除」的刻意偏離。）

### 14.2 item 2：釘住家庭建立者（`FamilyCreatorPin`）

- UserDefaults `familyCreator.<代碼>`＝`family-<code>` 的 `creatorUserRecordID.recordName`（`__defaultOwner__` 用 `CKContainer.userRecordID()`
  換成實名）。**還沒釘才寫、之後不改**：Write 下記錄可以被別人刪掉再由自己的同步重建，「當下記錄的建立者」會換人（稽核 snapshot A8）。
- 寫入時機：新家庭第一次上傳成功（`performSync` 建新記錄後釘自己）、加入時 `fetchSnapshot`、以及之後每次成功讀到 `family-<code>`
  （同步、刪除檢查、角色推定、刪除預檢共用 `fetchFamilyRecord`）；衝突重試拿到的 fresher 也釘。
- 標記是不是建立者發出的：`TombstoneLookup.writers`＝標記記錄的 `creatorUserRecordID` 與 `lastModifiedUserRecordID`（伺服器欄位）；
  **任一個等於釘住的建立者**才算。dataJSON 的 v2 `issuer` 只剩診斷用途（Write 下任何人都能改寫）。1.13 建立者寫的舊版標記也驗得過。
  沒有釘住的建立者 → 一律 `deletedUnverified`／`ignoredNotByCreator`（不說是建立者刪的）。
- 刪除權限預檢（`markRemoteAsDeleted` 第 0 步）改成 `FamilyDeletionPolicy.cloudPermission(釘住的建立者, 這台帳號, 記錄在不在)`：
  不是釘住的建立者 → `.notPermitted`、什麼都不寫；記錄在卻沒得比 → 不寫；沒有釘住值且記錄不在 → 照常（沒有家庭資料可保護）。
  **不再依賴 permissionFailure**（Write 下不會出現）。unknown 角色的次要入口因此也擋得住不同 Apple ID。
- `creatorRelation`（角色推定與離開文案）改比釘住值。

### 14.3 item 3：建立者裝置遇到非建立者的標記（`repairForeignDeletion`）

這台的 Apple ID＝釘住的建立者、標記的寫入者不含建立者：
1. 重新讀標記（已不在就略過；其實是建立者寫的 → 照一般「已被刪除」處理）。
2. 刪標記：Write 成功；Create 拿到 permissionFailure → 只在這台忽略。
3. 資料記錄不在 → 以「建立者修復」模式跑一輪同步，用本機資料重建 `family-<code>`（不受標記閘門限制；建新記錄只需要 Create，兩種權限都行）。
4. 任何網路錯誤 → `.failed`：不清任何資料，下次回前景再試。

提示（`ForeignDeletionRepair.notice`）：重建了家庭 → 「已恢復家庭的雲端資料」；標記刪不掉、家庭照常 → 「已忽略一個刪除要求」＋
建議舊版裝置更新（每個代碼只提示一次）；標記刪掉、記錄本來就在 → 不打擾。資料記錄還在時也會刪非建立者的標記：家裡的 1.13 裝置看到任何標記都會自清。

### 14.4 item 4：家庭代碼不再自動產生

- Onboarding「開始使用」在 seed 之後 `generateFamilyCode()` 寫入代碼、設 creator（建立者 Apple ID 在第一次上傳成功時釘住）；
  事前照舊清掉舊代碼、刪除紀錄，另清「已被刪除」頁狀態。
- 設定頁 `handleOnAppear` **不再產生代碼**。本機有家庭但代碼空白（重裝、同 Apple ID 新裝置、保留資料離開）→ 家庭代碼卡換成
  「家庭代碼遺失」＋「輸入原本的家庭代碼」＋「建立新的家庭代碼」（確認後才產生；清掉舊家庭的旅行共享 claim、設 creator、同步）。沒有代碼期間不同步。
- 輸入原本的家庭代碼＝合併回原本的家庭：`FamilyRejoinPolicy.looksLikeSameFamily`——兩邊都有孩子時至少一位相同 id，否則擋下
  （不相干的家庭合併會把同名孩子併成一位，稽核 snapshot A11）。成功後角色清成 unknown（資料來自同 Apple ID 的鏡射，分不出是不是建立的那台；
  刪除整個家庭仍要過釘住建立者的預檢）。
- 沒有代碼時刪除選項只剩「離開家庭並清除這台裝置」（`FamilyDeletionOptions.forRole(_:hasFamilyCode:)`），footer 另一版說明。
- 資料記錄不在時能不能建新記錄（`mayCreateFamilyRecord`）：建立者修復可以；釘住的建立者是別的 Apple ID 不行（顯示「暫時找不到家庭的雲端資料，
  已暫停上傳」）；其他（新代碼第一次上傳、舊版升上來還沒釘）**重新查一次標記**，沒有才建——建立者刪除先寫標記再刪記錄，所以在
  「記錄不在」之後再查一定看得到標記，關掉 snapshot A8 的時間窗。

### 14.5 item 5：首次啟動等 iCloud 匯入

- `ICloudImportGate.shouldWait`：本機 store 空、主 store 這次以 `.automatic` 鏡射開起來（工廠寫 `ModelContainerMirroringActive`）、
  已登入、同步開著、不是截圖／測試 → 顯示「正在從 iCloud 載入你的資料…」（`ICloudImportWaitingView`）。
- 結束條件：`NSPersistentCloudKitContainer.eventChangedNotification` 的第一個**完成的匯入**（成功 → 沒資料就進 Onboarding；
  失敗 → Onboarding＋說明）、設定失敗、或 45 秒逾時（Onboarding 加一行：資料出現時畫面會自動切換，在那之前建立新家庭可能變成兩個家庭）。
- @Query 不刷新的修法：store 空的期間收到 `NSPersistentStoreRemoteChange` 或匯入完成事件，直接 `fetchCount(Family)`；有資料而畫面上的
  @Query 還是空 → App 以新的 `.id` 重建 ContentView，@Query 重新抓，進「誰在使用？」。有資料之後不再做任何事，不打斷一般使用。
- 模擬器預設 `.none` 不鏡射，不會等；截圖鉤子 `-screenshotImportWait`／`-screenshotImportGaveUp` 顯示兩種畫面。

### 14.6 item 6：設定頁「加入家庭」要先離開

本機已連上家庭時，「加入其他家庭代碼」只顯示「要先離開目前的家庭」說明（合併會把同名孩子併成一位、兩家資料混在一起；請先用
「離開家庭並清除這台裝置」／建立者用「只清除這台裝置」，重新開啟後再加入）。`performJoin` 也守 `familyCode.isEmpty`。
設定頁唯一的加入入口是「家庭代碼遺失」卡的「輸入原本的家庭代碼」（14.4）。檔案匯入（匯入家庭資料）維持原樣（備份還原用途）。

### 14.7 item 7：「啟用 iCloud 同步」關掉 = 不碰雲端

`FamilySyncGate`：`sync`／`syncAndWait`／`performSync` 開頭、`remoteDeletionCheck`（回 notChecked）、旅行引擎（原本就守）。
設定頁雲端共享卡顯示「iCloud 同步已關閉，這台不會和其他家人同步。」；角色推定也不為此查雲端。加入家庭（Onboarding 查代碼）是使用者明確的動作，
照做，但加入分頁先說明「加入後請到設定打開同步」。刪除整個家庭（5.1.1(v)）也照做。

### 14.8 兩種權限下的行為

| 情境 | `_icloud`＝Write | `_icloud`＝Create |
|---|---|---|
| 1.13 成員（不同 Apple ID）按刪除 | 舊版標記＋資料記錄被刪。1.16 成員：頁面（unverified）；1.16 建立者：刪標記、重建記錄、提示；1.13 裝置仍自清（改不了） | 標記在、記錄刪不掉。1.16 成員忽略；1.16 建立者刪標記失敗 → 只提示一次；1.13 裝置仍自清 |
| 同 Apple ID 的 1.13 成員按刪除 | 建立者的 Apple ID 寫的 → 其他 Apple ID 的 1.16 裝置：頁面（creator 文案）；同 Apple ID 的 1.16 裝置：頁面（sameAppleID）＋鏡射刪除照舊會傳過來 | 同左（同 Apple ID 本來就有權限） |
| 1.16 unknown 角色、不同 Apple ID 走次要入口 | 預檢以釘住值擋下，什麼都不寫 | 同左 |
| 1.16 建立者刪除整個家庭 | 標記＋刪記錄 → 成員頁面（creator 文案），各自選 | 同左 |
| 記錄被別人刪掉後重建 | 釘住值不變；判斷不受影響 | 別人刪不掉，不會發生 |

### 14.9 刻意不做（與理由）

- **不改 CloudKit schema**（Console 登入逾時）：家庭代碼仍只在 UserDefaults，沒有跟著 Family 鏡射（稽核 snapshot A4 fix (1)）；以「不自動產生＋遺失卡」替代。
- **重複 Family 去重、@Query 排序**（snapshot A5 fix (2)(3)／destructive A8）：牽涉搬移關聯與 cascade，風險高、不在 WP1 範圍；等待匯入已擋掉最常見的來源。
- **同 Apple ID 的鏡射刪除**：建立者刪除整個家庭（或 1.13 裝置自清）經私有庫鏡射傳到同 Apple ID 的其他裝置，是既有架構，App 邏輯擋不住；確認頁已明寫。
- **遠端刪除後的旅行共享 zone**：不再自動刪。owner 若是其他家長，共享照片留在他的 iCloud 由他處理（確認頁已改文案）；arm／保留只作廢本機 state。
- **1.13 客戶端**：任何標記都會自清，只能靠更新；建立者修復會刪掉非建立者的標記（Write 下）以減少觸發。
- **匯入家庭資料（檔案）**：仍是合併，沒有加同一家庭檢查（備份還原的正常用途；稽核 snapshot A11 的檔案路徑列為後續）。
- 同步開關關掉期間的本機刪除，重新打開後仍會經 persistent history 匯出（mirror A8 後半），不在本次範圍。

### 14.10 測試

`FamilyLifecycleTests`（新，釘住建立者、權限預檢、頁面狀態與來源文案、同步閘門、保留資料離開、清除時頁面作廢、修復提示、同一家庭判斷、
沒有代碼的刪除選項、等待匯入的條件與結束事件、加入錯誤中性化、三語、呼叫點結構）＋ `FamilyMembershipTests`（R5 矩陣改成以釘住值判斷、
Write 下成員刪除不算建立者、沒有任何反應會清本機、結構測試更新）。數字見 commit 訊息與回報。

實機腳本（送審前；CloudKit 權限行為單元測試測不到）：
1. Write 權限下，用另一個 Apple ID 在 Development 手動寫一筆沒有 dataJSON 的 tombstone 並刪 `family-<code>` → 建立者裝置回前景：
   標記被刪、`family-<code>` 重建、出現「已恢復家庭的雲端資料」；成員裝置（1.16）先看到「這個家庭已被刪除」，再回前景自動回到家庭。
2. Create 權限下同樣寫 tombstone（資料記錄刪不掉）→ 建立者提示「已忽略一個刪除要求」一次；成員照常同步。
3. 建立者「刪除整個家庭」→ 其他 Apple ID 的成員：頁面（creator 文案）→ 匯出 JSON、日記備份可開 → 「保留並離開」→ 設定頁「家庭代碼遺失」卡；
   另一台選「清除」→ 重新開啟畫面 → Onboarding。
4. 同 Apple ID 的新裝置首次開啟（家庭有日記照片）：先看到「正在從 iCloud 載入」，資料到了直接進「誰在使用？」，不用重開。
5. 關掉「啟用 iCloud 同步」→ Console 看 `family-<code>` 的 modificationDate 不再變動；重新打開後恢復。

## 十五、WP2 合併語意（2026-09-19，同步安全稽核後）

> 對應稽核：snapshot A3／A7／A13／A15、destructive A5／A15、mirror A6／A7。
> 前提同 §14.0：公開庫 `_icloud` 可能是 Write（不同 Apple ID 的成員寫得回，積了幾個月的刪除標記會一次湧進來）也可能退回
> Create（成員上傳 permissionFailure、只能單向同步）。WP2 全部在「merge／apply／UI」這一層，不動 CloudKit schema、不動權限，
> 兩種權限下行為一樣；差別只在「另一個 Apple ID 的變更會不會送到」。

### 15.1 退回不會被同步蓋回（snapshot A7）

以前 instance 只比 `mergeRank`（approved 4 > partial 3 > submitted 2 > rejected／expired 1 > pending 0）。小孩交任務後
submitted 已上傳；家長按退回觸發同步，抓回雲端的 submitted，rank 較高 → 本機改回 submitted、reviewedAt 清掉，再上傳。
**只要有代碼、登入 iCloud 就必定發生（包括只有一台裝置的家庭）**，退回等於失效。

`SnapshotMergeService.instanceWinner`：只有「一邊 submitted、另一邊是對同一次提交的裁決（rejected，或補救任務被撤銷的 expired）」
這一對改比 `submittedAt`——裁決那一邊保留了它審的那次提交時間，兩個值都出自小孩那台的時鐘，不受兩台時鐘誤差影響：

```
 submitted.submittedAt − 裁決.submittedAt ≥ 1 秒 → 退回後重新提交 → submitted 贏
 否則（同一次提交；快照日期只到秒，差距在 1 秒內）   → 裁決贏
 裁決那邊沒有 submittedAt：rejected 改比 reviewedAt（沒有就 updatedAt）與提交時間，同秒裁決贏；
                         expired ＝ 從沒交過就被七天自動過期的待辦 → 維持 rank（小孩真的交了就算數）
 其他組合 → 照 mergeRank（TaskSchedulerService 同日去重用的 mergeRank 不動）
```

其他狀態轉移逐一確認過：核准（含退回後改判通過）、部分完成都是 rank 往上，不受影響；七天自動過期只作用在 pending；
兌換「已決定贏過未決定」、約定 `active → redeemed` 單向 rank，都沒有同類問題。
退回原因也跟著同步：`InstanceSnap.rejectionReason`（optional 新 key，v4 相容；舊版解碼時忽略）只在 rejected 時寫，
`""`＝沒寫原因、`nil`＝舊版裝置寫的（套用時不動本機的值）；狀態不是 rejected 就清掉（和本機重交／改判通過一致）。

### 15.2 另一台傳來的小孩刪除改兩段式（snapshot A3／destructive A5／mirror A6）

以前 merge 判定小孩被另一台刪了就 `context.delete(child)`，cascade 帶走這台上那個小孩的**日記錄音與照片**（日記不進家庭快照、
其他裝置沒有副本）、成長紀錄、任務紀錄，再經鏡射刪到同 Apple ID 的其他裝置；刪除端的警語只提醒刪除端自己的日記。

```
 merge：profile 刪除標記 ≥ 小孩的活動時鐘（整秒比較，同秒標記贏）
   │  活動時鐘＝max(profile／星星／連續天數時鐘、成長紀錄、約定、兌換、任務的提交與審核時間、這台最新一篇日記)
   │  （不看 instance.updatedAt：每天自動產生的待辦與七天自動過期也寫它，算進來的話刪掉的小孩每天都會被排程復活）
   ├ 活動晚於標記 → 小孩活著、updatedAt 帶上活動時間、標記丟掉（別台看不到這台的日記，要靠這個時鐘才會一起復活）
   └ 判刪 → 不刪，放進 PendingChildDeletions（UserDefaults `pendingRemoteChildDeletions`，只在這台）
         ├ 這台：各清單（誰在使用、總覽、審核、兌換、任務管理、成長、設定、旅行勾選、提醒名單）隱藏；
         │       快照上傳與「匯出家庭資料」排除（連同任務紀錄、兌換、約定、徽章）；「日記備份」照樣列出
         ├ 正在用這台的小孩剛好被放進去 → 回到「誰在使用？」
         ├ 家長總覽頂端：PendingChildDeletionCard「另一台裝置刪除了『X』」
         │    ├ 先匯出日記備份（有日記才顯示；預選這個小孩）
         │    ├ 保留（會恢復到其他裝置）→ updatedAt＝max(現在, 標記＋1 秒)、移除這台的標記 → 下一輪依規則 2 復活並推回
         │    └ 刪除 → 確認後跟設定頁刪小孩同一條路（寫以現在為準的標記、刪列、cascade）
         └ 自動收掉：小孩已不在 store（別台刪了、經鏡射同步過來）／合併結果又出現這個小孩（別台按了保留、刪除後又有活動）
```

- apply 不再刪任何小孩；隱藏中的列也不讓同名的新小孩認領（另一台刪了又建一個同名的，新的拿新列，舊的日記不會跑過去）。
- 清單只在 apply 存檔成功後才寫；清除這台（`DeviceLocalWipe.arm`）時一起清掉。
- 口吻中性：只說「另一台裝置」，不說是哪位家長。本機家長自己在設定頁刪小孩的流程不變。
- 同 Apple ID 的兩台：各自的清單各自決定；一台按刪除 → 經鏡射刪到另一台 → 另一台自動收掉；一台按保留 → 上傳後另一台合併到復活的小孩自動收掉。

| 情境 | `_icloud`＝Write | `_icloud`＝Create |
|---|---|---|
| 不同 Apple ID 的成員（1.16）刪小孩 | 標記上傳成功 → 其他 1.16 裝置出現決定卡；有活動的小孩直接復活並推回 | 成員上傳失敗，標記只在成員那台；建立者照常 |
| 1.13 成員刪小孩 | 同左（1.13 那台自己照舊硬刪） | 同左 |
| 1.13 裝置收到別台的刪除 | 仍會當場硬刪（改不了，只能靠更新） | 同左 |
| 1.16 裝置按「保留」 | 復活上傳，所有裝置（含 1.13）依規則 2 復活 | 成員按保留只在自己那台復活；建立者按保留全家復活 |

### 15.3 鏡射匯入中關聯還沒接上（destructive A15／mirror A7）

- `TaskSchedulerService.reconcileAssignments`：template 是 nil 的指派**完全不動**（以前停用並寫 updatedAt＝現在，這個較新的時鐘
  經鏡射與家庭快照贏過全家）。`generateTodaysTasks` 本來就不替沒有 template 的指派產生任務，真正刪掉的範本（isActive＝false）照樣停用。
- 合併：assignment 的 `templateId`／`templateTitle` 在 LWW 贏家是 nil／空白時沿用另一邊（懸空那台匯出的空值不是使用者的修改）。
- `DataSeeder.dedupeBuiltinLevels`（冷啟動與每次回前景）：同一個 builtinKey 兩列以上時，只刪「沒被改過的預設等級」——
  組內有改過的就刪全部沒改過的、改過的都留；全都沒改過就留 updatedAt 最早的（原本那組）。每刪一列寫 `.level` 標記，其他
  Apple ID 的裝置（含舊版）也跟著刪。規則只看列本身，同 Apple ID 的每台各自算結果相同。

### 15.4 其他

- **同一秒停用＋寫標記**（snapshot A15）：`killingTombstone` 兩邊都截到整秒比，同秒標記贏（`>=`）。以前本機存標記也會經過
  snapshot encoder 截掉小數，下一輪就判「已復活」把標記丟掉。下一秒以後的編輯照樣算「刪除後重建」。
- **合併前再確認**（snapshot A13）：`performSync` 在 fetch 回來、`mergeRemote` 之前檢查 `mayStillMerge`——沒被取消、代碼沒換
  （離開／清除／刪除整個家庭都先清代碼）、同步閘門仍開、Family 沒被刪。以前只在上傳前擋，合併會寫進已經不在的 Family。

### 15.5 刻意不修（已知限制與後續方向）

- **星星群組 LWW 丟掉另一台同時段的加扣**（snapshot A6、destructive A9）：既有設計（檔頭規則 5）。後續方向：每台依代碼＋小孩記
  上次合併後的 (currentStars, totalStarsEarned, starsClock) 當 base，兩邊都動過時做三方合併（遠端＋本機差額）；不改 wire format。
- **時鐘被調快／停在過去**（snapshot A10、destructive A12）：所有 LWW 與標記都用裝置時鐘。後續方向：merge 前把遠端時間戳夾到
  `record.modificationDate + 5 分鐘`、匯出時夾到 now＋容忍值、丟掉未來時間的標記。活動時鐘同樣受影響（未來時間的活動會讓刪除一直不生效）。
- **超過 180 天沒開的裝置復活已刪資料**（snapshot A12）：標記修剪後的復活。後續方向：記 `lastSuccessfulUploadAt`，只有本機有、
  又早於上次上傳成功的實體當成遠端已刪（比照 15.2 兩段式）。
- **檔案匯入合併的同名小孩**（snapshot A11 檔案路徑）、**旅行共享欄位被舊版剝掉時的選舉**（snapshot A14）：不在 WP2 範圍。
- **公開庫 index**（snapshot A2）：要到 Console 確認並移除 queryable index，不是程式能做的。
- **快照 apply 遇到懸空的列**：匯入途中若小孩／指派的上層關聯還沒接上，apply 找不到它會另建一列同 id 的資料。WP1 的「等 iCloud 匯入」
  已擋掉最常見的首次匯入；徹底修要依 id 全域認領孤兒列，牽涉每一種 model，列為後續。
- 週／月摘要與兌換歷史仍會列出隱藏中小孩的舊紀錄（只讀、不可操作）；決定卡處理完就一致。
- 按「保留」時，已經硬刪的裝置（1.13、或已確認刪除的 1.16）會從快照拿回小孩與快照帶得到的紀錄；它們自己的日記已經刪了，救不回。

### 15.6 測試

`MergeSemanticsTests`（新）：退回整段流程（小孩交→雲端→家長退回→雲端→小孩那台，JSON 來回模擬快照只到秒）、重交贏、稽核原始重現資料、
沒有 submittedAt 的退回、核准／部分完成照 rank、補救撤銷 vs 自動過期、退回原因（純函式與 store）；判刪活動時鐘（成長、日記、交任務算，
自動待辦不算）、復活在刪除端收斂；兩段式 store 測試（判刪不刪只隱藏、匯出排除、保留後推回、確認刪除、別處保留自動收掉、同名新小孩不認領、
刪除後寫的日記讓小孩留下）；reconcile 懸空 template、合併沿用範本參照、重複預設等級收斂；同一秒標記；合併前再確認；三語文案與接線。
`SnapshotMergeTests`、`FamilyLifecycleTests`、`FamilyMembershipTests` 全綠。數字見 commit 訊息。

## 十六、WP3 旅行共享引擎防護（2026-09-19，同步安全稽核後）

> 對應稽核：travel A1–A14、mirror A1／A5／A10。程式：`Services/TravelShare/*`（引擎、Diff、State、Gateway、ModelActor、Types）、
> `Services/TravelPhotoRemoval.swift`、`Services/DeviceLocalWipe.swift`、`App/KidHabitTrackerApp.swift`（容器工廠）、
> `Views/Parent/SettingsView.swift`／`Views/Launch/ProfilePickerView.swift`（加入家庭）、`Views/Parent/Travel/TravelTripDetailView.swift`／
> `TravelTripFormSheet.swift`（刪旅行）、`Views/Parent/TravelShare/TravelShareDetailView.swift`（footer）。
> 新測試：`KidHabitTrackerTests/TravelShare/TravelShareSafetyTests.swift`（每條稽核的重現資料都跑一次）。
> 不改 CloudKit schema（主容器與 travel 容器都沒有新欄位；TravelTrip 也沒有加欄位）、不改公開庫權限。

### 16.0 為什麼兩種公開庫權限都安全

旅行共享走第二個容器（`iCloud.com.austinweng.KidHabitTracker.travel`）的私有庫＋CKShare，公開庫 FamilySync 只經手
Family 上的 claim 四欄（家庭快照 merge）。公開庫權限影響的只有「誰的家庭快照上傳得了」：

| 情境 | `_icloud`＝Write | `_icloud`＝Create |
|---|---|---|
| 成員（不同 Apple ID）想建共享區域 | 以前上傳成功就當選（照片存到成員的 iCloud）；**現在 elect 前先比對釘住的建立者，成員一律等** | 以前上傳 permissionFailure → 等；現在一樣等 |
| 別家／別代碼的 claim merge 進來 | 各裝置只跟 zone 名稱＝`TravelShare-<目前代碼>` 的 claim | 同左 |
| Travel.store 退到記憶體模式 | 引擎整個停手 | 同左 |
| 本機少了東西（空檔、孤兒） | 不推刪除、全量重抓拉回 | 同左 |

### 16.1 Travel.store 不在磁碟上 → 引擎停手（travel A1、mirror A1，必修）

- `TravelStoreHealth.of(container)`（configure 時算一次）：找名為 `Travel` 的 configuration；`isStoredInMemoryOnly` 或找不到 → 停手。
- `performCycle` 在建 gateway 之前擋：不拉、不推、不刪 zone，狀態 `error(.travelStoreUnavailable)`（三語標題＋說明：「這次開啟 App 時，這台裝置的
  旅行資料沒有順利載入……不會上傳或刪除任何東西」）。`retryPendingZoneWipes` 同樣不動。state 檔原封不動，Travel.store 恢復後照常接續。
- 只有測試的假容器（單一 in-memory configuration）用 `Configuration.requiresPersistentTravelStore = false` 關掉。

### 16.2 只推明確的刪除（travel A1 修法 (3)、A13、mirror A1 修法 (3)）

```
 使用者刪旅程／地點／照片（TravelPhotoRemoval.removeTrip／removePlaces／removePhoto，存檔成功後）
   └→ TravelShareSettings.localDeletions（UserDefaults，id → type；旅程連同底下的地點與照片一起記；90 天修剪）
 push：deletes ＝ 清單 ∪ pendingDeletes（本機又出現的不刪、移出清單）
       stamps 有、本機沒有、清單也沒有 → unexplainedMissing：不推刪除；stamp 拿掉、zoneChangeToken＝nil（下輪全量重抓拉回本機）
 pull：清單裡的 id 不套回本機（刪除永遠贏）；遠端已刪的移出清單；遠端刪旅程時本機 cascade 掉的地點／照片 stamp 一起對齊
 換 zone（resetForNewZone）不清清單 → 離線刪除後剛好換 zone，刪除照樣推進新 zone（A13）
 resetState（換家庭、清除這台、刪除所有資料）與 DeviceLocalWipe 才清
```
- 刪旅行的兩個呼叫點（詳情頁「刪除這趟旅行」、新增旅行存地點失敗時撤掉空旅行）都改走 `TravelPhotoRemoval.removeTrip`。
- 以前的推論式刪除（stamps − 本機）在「本機少了東西但不是使用者刪的」時會刪光共享區域、另一位家長也跟著刪；現在失敗模式變成「沒記到的刪除會被拉回來」，
  不會再有刪到別人資料的路徑。
- `DeviceLocalWipe.performIfPending` 另外刪 `Application Support/TravelShare`（state 檔），不再只靠 arm 當下非同步的 resetState（travel A1 修法 (4)）。

### 16.3 claim 要指到這個家庭的 zone 才跟（travel A3、A4）

claim（Family 四欄）經鏡射與家庭快照 merge 而來：同一個 Apple ID 的另一台在別的代碼寫的、加入別的家庭時 merge 進來的舊 claim，都會出現在這台的 Family 上。
`claimTarget(url)`＝`fetchShareMetadata(url).zoneID.zoneName` 與 `TravelShare-<目前代碼>` 比對（URL→zone 名稱快取在記憶體）。

| 這台的角色 | claim 變成 | 以前 | 現在 |
|---|---|---|---|
| owner | 空的 | 刪自己的 zone | 照常當 owner（merge 會從公開記錄補回） |
| owner | 同一個 Apple ID、同一個 zone 的新 share URL | 刪自己的 zone、重建、gen+1（兩台互刪） | 對齊新 URL（當新 zone：stamps 重來，不刪） |
| owner | 同一個 Apple ID、別的代碼的 zone | 同上 | 不刪、不改寫 claim（不互搶） |
| owner | 別的 Apple ID、別的家庭的 zone | 刪自己的 zone、加入別家 | 不刪、不跟 |
| owner | 別的 Apple ID、這個家庭的 zone、share 在 | 刪自己的 zone、加入 | 同左（真的落選） |
| owner | share 已不存在 | 刪自己的 zone | 以 gen+1 重新宣告自己的 URL |
| participant | 空的／別家的／已不存在的 | 重設 stamps 全部重傳（別家的還會加入過去） | 留在目前的 zone |
| 沒有角色 | 同 Apple ID、別的代碼 | 在這個代碼另建 zone、改寫 claim | 等（phase waitingForOwner） |
| 沒有角色 | 別家的 share | accept 並把本機旅行推過去 | `join` 比對 zone 名稱，不 accept、不推 |
| 選舉 | conditional save 後贏家是別家的 claim | 刪自己剛建的 zone、加入別家 | 不刪、等 |

- 設定頁「輸入原本的家庭代碼」（applyImport 加入路徑）：merge 之後把 Family 四欄設成對方快照的 claim（不和本機仲裁）再 save，才提交代碼。
- 同一個 Apple ID 兩台、兩個代碼共用一個鏡射的 Family 這種狀態下，只有其中一個代碼有旅行共享（另一個等）；沒有刪除、沒有跨家庭加入。

### 16.4 只推目前家庭的旅行（travel A10）

`TravelShareModelActor.snapshot` 標出 `foreignIDs`：`familyId` 有值、卻不是這台 store 裡任何一個 Family 的旅行（舊家庭的 Family 已刪、Travel.store
不會跟著鏡射刪，之後在 onboarding 建立／加入新家庭），連同底下的地點與照片。它們留在本機、不推、也不算「本機沒有」。`familyId` 為 nil 的舊旅行、
同 Apple ID 鏡射合併出的多個 Family 列都算目前家庭。詳情頁 footer 改為「加入別的家庭後，原本家庭的旅行回憶只留在這台裝置，不會上傳到新家庭」。
不加 TravelTrip 欄位（原稽核建議的 shareFamilyCode 需要 model 變更，本次不做）。

### 16.5 照片 asset（travel A7）

- push：本機沒有 bytes 的照片（`imageFetchedAt` nil）一律不推，不論有沒有 stamp——換 zone 後不會再把 hasImage=false 搶先寫進新 zone。
- pull：雲端記錄 hasImage=false、這台有 bytes → `assetReuploads`：拿掉 stamp，push 以「第一次推」帶 asset 補上（updatedAt 相等或雲端較新都一樣）。
- 衝突仲裁：時間相等但雲端缺照片、本機有 → `overwriteServer`（覆寫路徑本來就會在雲端缺 asset 時重新 stage）。

### 16.6 待清單不刪重新加入後的 zone（travel A2、mirror A5）

- `TravelSharePendingZoneWipe` 多記 `shareURL`、`userRecordName`（Optional，1.16.0 (1) 的舊項目解成 nil）。
- 重試：代碼＝目前在用的 → 移出不刪；記了帳號且不同 → 不刪、留著；記了 URL → `currentShareURL(zoneName:)` 讀目前的 share，不在或不同 → 移出不刪，相同才刪。
- 兩條加入路徑、elect、「owner 是我」重開 zone 之前都 `removePendingZoneWipe(familyCode:)`。
- 運維：Austin 的實機 UserDefaults `travelSharePendingZoneWipes` 若有 4EE7QP 的舊項目，新版開啟時因代碼＝目前在用而自動移出，不會刪到 zone。

### 16.7 只有建立家庭的 Apple ID 建共享區域（travel A6）

`Configuration.ownerEligibility`（正式版＝`CloudKitSyncService.creatorRelation`，比對 WP1 釘住的建立者；主容器與 travel 容器的 user record 名稱不同，
不能拿 travel 的 `me` 比）。`elect`（含 participant 連續兩輪 share 不在的接手）只有 `.eligible` 才建 zone；`.notCreator`／`.unknown` → 等。
已經是 owner 的成員（1.16.0 (1) 在 Write 權限下當選的）不降級（降級會讓全家換 zone、重傳）。代價：建立者沒開旅行共享前，其他家長只能等（Create 權限下本來就是這樣）。

### 16.8 使用者在「設定」App 刪了 iCloud 資料（travel A9）

- gateway：`CKError.userDeletedZone` 單獨對應 `.userDeletedZone`；`databaseChanges` 的 `Deletion.reason == .purged` 回報成 `purgedZones`；
  `ensureZoneAndShare(zoneName:recreateIfUserDeleted:)` 沒有同意就丟 `.userDeletedZone`。
- owner 撞到 → 角色歸零、state 記 `userDeletedZone`、狀態 `error(.zoneDeletedByUser)`（「……旅行共享已暫停，不會自動重新上傳。……要重新開始共享，請按「重新同步」」）。
  回前景、開旅行頁、存檔都不重建；使用者按「重新同步」（manual）或重新打開共享開關（setEnabled(true)）才以 `recreateIfUserDeleted: true` 重建。
  還沒偵測到就按「重新同步」也不算同意：先撞到、顯示說明，再按一次才重建。participant 撞到照 zoneMissing 處理。

### 16.9 其他

- **換 Apple ID**（travel A12）：state 檔記 `userRecordName`；每輪開頭與目前帳號比，不同就整份作廢，之後才可能 deleteZone。
  `wipeSharedZoneIfOwner` 也先比對：state 是別的帳號寫的就不刪（那個 zone 在原帳號的私有庫）。
- **解不開／沒抓成的記錄**（travel A14）：gateway 回報 `undecodableIDs`／`unavailableIDs`；全量重抓補算刪除時視為還在；有沒抓成的記錄時兩個 token 都不前進（下輪重抓），最多連續 3 輪
  （state `tokenHoldRounds`），之後照樣前進，免得永久失敗的單筆讓每一輪都重抓。解不開的（未知 record type 等永久性）照樣前進 token。
- **容器工廠**（mirror A10）：第一次（主 store 鏡射＋Travel.store）失敗後，iCloud 同步開著時先試「主 store 鏡射＋記憶體 Travel」——成功代表壞的是 Travel.store，
  家庭資料照常鏡射（診斷字「旅行回憶資料庫開啟失敗：……家庭資料照常備份與同步」）；再失敗才照舊退到兩個 .none fallback。
- **遠端清空的順序**（travel A11）：WP1 已移除遠端觸發的自動清空；設定頁的本機刪除本來就先清代碼再刪資料。加上 16.2，就算有一輪同步撞在中間，
  清空也不會變成雲端刪除。只加測試鎖住順序。

### 16.10 刻意不做（與理由）

- **遺留的共享 zone**（travel A8）：「刪除整個家庭」只刪這台 state 記得的 `TravelShare-<代碼>`。列出 travel 容器私有庫所有 `TravelShare-*` 一併刪除
  會刪到同一個 Apple ID 在**別的家庭**（另一台裝置、另一個代碼）正在用的 zone，風險大於收益；留待之後做「設定頁列出這個 Apple ID 名下的共享區域、
  由使用者逐一確認刪除」。16.3 與 16.7 讓新的遺留 zone 幾乎不再產生（不再因 claim 翻轉另建、成員不再建 zone）。
- **成員已經是 owner 的家庭**（travel A6 的既有狀態）：不自動降級；成員離開時 zone 仍在成員的 iCloud（§十一限制 4 不變）。
- **TravelTrip 加 shareFamilyCode**（travel A10 原建議）：要 model 欄位與輕量遷移，本次不改 model；以 familyId 對照 Family 達成同樣效果。
- **說明卡的張數／容量**：`TravelShareIntro.localPhotoStats` 仍算本機全部照片（含舊家庭、含還沒下載 bytes 的），只會高估、不會少報。
- **owner 讀自己 share 的 metadata**：claim 比對在「同 Apple ID」路徑先用 `currentShareURL` 讀自己私有庫的 share（不依賴 owner 能否 fetchShareMetadata）；
  只有 URL 對不上時才讀 metadata，讀不到就當「查不到」（不刪、不換、下輪再看）。

### 16.11 測試

`TravelShareSafetyTests`（新）：記憶體模式守門（Fallback 2 版圖、健康磁碟版圖、找不到 Travel configuration）、空 store＋殘留 state 不刪而重抓拉回、
刪除清單（三個刪除 helper、修剪、離線刪除後換 zone 仍推進新 zone）、待清單（重新加入同代碼、目前代碼、URL 變了、zone 不在、換 Apple ID、舊格式項目）、
claim 比對（同 Apple ID 別代碼、claim 清空、同 zone 新 URL、空白裝置等待、別家的 share 不 accept、owner 不跟別家、participant 留在原 zone、
選舉輸給別家 claim 不刪 zone、設定頁加入取對方 claim）、owner 資格（成員不建、unknown 等、成員不接手）、照片 asset（不推沒 bytes 的、相等衝突帶 asset 覆寫、
雲端缺圖補傳）、userDeletedZone（purged 停手到使用者要求、重開時撞到不靜默重建、manual 先顯示說明、錯誤對應）、別家旅行不推、snapshot 的 foreignIDs、
換 Apple ID（state 作廢在刪 zone 之前、wipe 不刪別帳號的同名 zone、舊 state 解碼）、全量重抓解不開的不刪、沒抓成的 token 不前進、清除這台刪 state 與清單、
容器工廠順序、清空順序、刪旅行的呼叫點。既有 `TravelShareEngineTests`／`TravelShareDiffTests`／`TravelShareGatewayTests`／`TravelShareUITextTests`
依新語意更新（刪除要有清單、遠端 cascade 不再重推刪除、userDeletedZone 單獨對應、待清單多兩欄）。數字見 commit 訊息。
