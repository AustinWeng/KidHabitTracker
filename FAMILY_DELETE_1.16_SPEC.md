# 家庭刪除修正（1.16）設計與實作說明

> 分支 `claude/family-delete-fix`（從 `claude/dian-dian-download-growth-b17590` 的 bd2b1f6 分出）。
> 程式正本：`Services/FamilyMembership.swift`（純函式與決策表）、`Services/DeviceLocalWipe.swift`（R3 清除機制）、
> `Services/CloudKitSyncService.swift`（標記 v2、驗證、Apple ID 比對）、`Views/Parent/SettingsView.swift`、
> `Views/Parent/DeleteWholeFamilySheet.swift`、`Views/Launch/DeviceWipePendingView.swift`、`Views/Launch/ProfilePickerView.swift`（OnboardingView）、
> `App/KidHabitTrackerApp.swift`。測試：`KidHabitTrackerTests/FamilyMembershipTests.swift`。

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
            設定頁（依角色）                          雲端（公開庫 FamilySync）           其他裝置
 ┌──────────────────────────────┐
 │ creator  刪除整個家庭 ───────┼──► tombstone v2{issuer:creator} ─► 刪 family-<code> ─► 啟動／回前景：
 │          （PIN＋輸入家庭代碼）│      刪失敗 → 回滾 tombstone        │                  RemoteDeletionStatus
 │          只清除這台裝置 ──┐  │                                       │                  ├ 驗證過 → 清本機＋提示
 │ member   離開並清除這台 ──┤  │   （不寫標記、不刪 family-<code>）   │                  └ 其餘 → 忽略、照常同步
 │ unknown  離開並清除這台 ──┤  │
 │          刪除整個家庭（次要，強烈警告）                                                  加入家庭：
 └───────────────────────────┼──┘                                                        已刪除／找不到／連線失敗
                             ▼                                                             各自說清楚
          比對 Apple ID（這台 vs family-<code> 的 creatorUserRecordID）
            ├ 不同 → 立即清：本機刪除（鏡射到**自己的**私有庫）＋刪自己的私有 zone
            └ 相同／拿不到 → 關 iCloud 同步＋記旗標 → 「請重新開啟」畫面
                              → 下次啟動在建立 ModelContainer 之前直接刪 store 檔
```

## 三、R1 裝置角色

- UserDefaults `familyRole`：`creator`｜`member`（`FamilyRoleStore`）。沒有值＝舊版升上來，交給推定規則。

| 時機 | 寫入 | 位置 |
|---|---|---|
| Onboarding「建立新家庭」→「開始使用」 | `creator`（並清掉殘留的 `needsPINSetupAfterJoin`） | `OnboardingView.createContent` |
| Onboarding「加入家庭」成功 | `member` | `OnboardingView.joinFamily` |
| 設定頁「加入其他家庭代碼」合併成功 | `member`（原本是 creator 也改——那是舊家庭的身分） | `SettingsView.applyImport` 加入分支 |
| 刪除整個家庭被 CloudKit 拒絕（permissionFailure） | `member`（證明不是建立者的 Apple ID） | `SettingsView.runCloudDeletionThenLocal` |
| 刪除整個家庭／立即清除這台／同 Apple ID 清除（arm）／被遠端清除 | 清除 | `deleteLocalData`、`DeviceLocalWipe.arm`、`wipeAllLocalDataDueToRemoteDelete` |

**舊版推定規則**（`FamilyRolePolicy.resolve`；先找過程式裡能區分「建立」與「加入」的既有痕跡）：

| 證據 | 推定 | 寫回 |
|---|---|---|
| 已有 `familyRole` | 照標記 | 否 |
| `needsPINSetupAfterJoin` 還在（兩條加入路徑都會設、設完 PIN 才清） | member | 是 |
| `family-<code>` 的 `creatorUserRecordID` 是別的 Apple ID（設定頁出現時非同步查） | member | 是 |
| 其他（含同 Apple ID、查不到） | **unknown** | 否（下次再推） |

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
| unknown | 離開家庭並清除這台裝置 | 刪除整個家庭（限建立家庭的裝置） | 更新前就在用、無法確認，一般請選離開 |

流程：點列 →（`beginDeletion` 再守一次：動作不在這個角色的選項裡就不動）→ PIN（`VerifyDeletePINView`，說明依動作不同）→
- 刪除整個家庭：`DeleteWholeFamilySheet`——說明雲端與所有家長、孩子裝置都會清空且無法復原；unknown 另顯示紅框提醒
  「如果你是之後加入的，請改用離開家庭」；輸入家庭代碼（去空白、不分大小寫、一字不差）才能按「刪除整個家庭」→ R7。
- 只清除這台／離開：先查 Apple ID 關係（列上轉圈），再跳確認 alert，文案依做法不同（`DeviceClearPlan`，5 種內文）：
  不同 Apple ID 說明「連同這個 Apple ID 在 iCloud 裡的本 App 資料」；同 Apple ID 說明「為了不動到另一台，先關 iCloud 同步，
  完成後要重新開啟 App」；查不到說明「無法確認，為了保險」。creator 只清這台另加一句「清除後這台就不再是建立家庭的裝置，
  之後無法從這台刪除整個家庭」。按鈕：「清除這台裝置」／「關閉同步並清除」。

## 五、R3 只清除這台裝置（不讓刪除經鏡射傳到別台）

**Apple ID 關係**（`CloudKitSyncService.creatorRelation`）：讀 `family-<code>` 的 `creatorUserRecordID.recordName`；
是 `__defaultOwner__`（CloudKit 對「自己建立的記錄」的回法）或等於 `CKContainer.userRecordID()` → 同；不同 → 不同；
未登入、離線、記錄不存在、欄位缺 → unknown，**一律比照同 Apple ID**（`FamilyDeletionPolicy.clearMethod`）。

| 關係 | 做法 | 本機 | 私有 zone | 標記／family-<code> | 旅行共享 zone |
|---|---|---|---|---|---|
| 不同 Apple ID | 立即 | `modelContext` 刪除（鏡射匯出到**他自己的**私有庫） | best-effort 刪**他自己的** | 不寫／不刪 | 不刪（只清本機 state） |
| 同 Apple ID／無法確認 | 重新開啟後 | 這次 process **不刪任何一列**；下次啟動容器建立前刪檔 | **不刪**（是建立者也在用的） | 不寫／不刪 | 不刪（只清本機 state） |

**同 Apple ID 的做法**（比照 `LegacyTravelMigration` 在容器工廠前偵測）：

1. `DeviceLocalWipe.arm()`：`iCloudSyncEnabled=false`（先寫）、`iCloudSyncOffAfterLeavingFamily=true`、清家庭代碼／角色／
   `needsPINSetupAfterJoin`、最後設 `deviceLocalWipePending=true`。同時清不在 store 裡的本機狀態（通知排程、PIN 冷卻、
   縮圖與地圖快取、旅行引擎 state、說明卡旗標）。
2. ContentView 的 `@AppStorage(deviceLocalWipePending)` 一變成 true，整棵樹換成 `DeviceWipePendingView`：「還差一步就完成」＋
   關閉方式＋為何關掉 iCloud 同步。**沒有任何寫資料的入口**；回前景的產生今日任務、家庭同步、旅行引擎、提醒、跨日重產任務全部
   跳過；`wipeAllLocalDataDueToRemoteDelete` 也不動作。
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

**不同 Apple ID**：先清代碼、`deleteLocalData()`（save 失敗就還原代碼、不刪 zone）、再 best-effort `wipePrivateZone()`
（先本機後 zone：鏡射若因 zone 消失而重建，本機已經沒有資料可上傳；zone 刪不掉也沒關係，本機刪除本來就會匯出到他自己的私有庫）。

**旅行共享**：離開時**絕不刪**旅行共享 zone，就算這台是 owner 也只 `resetState()`。限制見十一-4。

## 六、R4 刪除標記 v2 與回滾

`family-<code>-tombstone` 的既有 BYTES 欄位 `dataJSON`（不改 Production schema）寫
`{"deviceId":"…","issuedAt":"2026-09-19T17:04:08Z","issuer":"creator","v":2}`（`FamilyDeletionMarker`，sortedKeys＋ISO8601）。
issuer：角色 creator → `creator`；角色 unknown（次要入口）→ `unverified`；member 沒有這個動作。

`markRemoteAsDeleted(code:issuer:) -> RemoteFamilyDeleteResult`：

| 步驟 | 結果 | 處理 |
|---|---|---|
| 1. upsert 標記 | 成功 | 記住「是我寫的」 |
| | permissionFailure（別的 Apple ID 早建了標記，改不動也刪不掉） | 照樣做第 2 步——建立者刪得掉資料記錄，舊標記＋資料記錄不在＝其他裝置視為已刪除 |
| | 其他錯誤 | `.failed`（什麼都沒動） |
| 2. 刪 `family-<code>` | 成功／unknownItem | `.deleted` |
| | permissionFailure（不是建立者的 Apple ID） | 回滾我寫的標記 → `.notPermitted`（UI：無法刪除整個家庭，改用離開；角色寫成 member） |
| | 其他錯誤 | 回滾我寫的標記 → `.failed`（UI：重試／仍要刪除本機） |

回滾刪除的是「剛寫的那筆」；若第 1 步是改寫同 Apple ID 留下的舊標記（例如事故那種），回滾也一併把它清掉——正好修好。
回滾本身失敗只記 log：標記留著但資料記錄還在，R5 只在兩筆出自同一個 Apple ID 時才採信，重試會再走完整流程。

## 七、R5 標記驗證（`RemoteDeletionStatus.classify`）

`remoteDeletionStatus(code:)` 先查標記；**有標記才查**資料記錄（沒有標記的常態仍只有一次 fetch）。

| 標記 | `family-<code>` | 結果 | 清本機？ |
|---|---|---|---|
| 不存在 | （不查） | `none` | 否 |
| 查詢失敗 | （不查） | `checkFailed` | 否（fail-safe） |
| 有 | 查詢失敗 | `checkFailed` | 否（fail-safe） |
| v2 creator | 不存在 | `deletedByCreator` | **是** |
| v2 creator | 存在，且兩筆 creatorUserRecordID 相同（非空） | `deletedByCreator` | **是** |
| v2 creator | 存在，建立者不同或拿不到 | `ignoredUnverified` | 否 |
| 舊版（沒有 v2 內容） | 不存在 | `deletedLegacy` | **是**（只有建立者的 Apple ID 刪得掉資料記錄；1.13 建立者刪家庭仍要生效） |
| 舊版 | 存在 | `ignoredLegacy`（**事故那筆**） | 否 |
| v2 unverified／不認得的 issuer | 不存在 | `deletedLegacy` | **是** |
| v2 unverified／不認得的 issuer | 存在 | `ignoredUnverified` | 否 |

四個呼叫點都改用 `.isDeleted`：冷啟動、回前景（`ContentView`）、同步閘門（`performSync`，被忽略的標記不再擋同步）、
加入家庭（`fetchSnapshot`）。同步閘門另加一道：狀態不是 `none`（有標記、或剛才查不到）而 `family-<code>` 讀到 unknownItem
時**不建新記錄**——那可能是建立者剛刪掉，建新記錄會以這台的 Apple ID 讓家庭復活；只有確認沒有標記時才做「新代碼第一次上傳」。「家庭已被刪除」alert 內文改成「建立這個家庭的家長已刪除整個家庭，這台裝置上的家庭資料也一併清除了。」

「v2 creator＋資料記錄還在＋同一個 Apple ID」也採信，是依 R5 的「v2 且 issuer=creator → 視為刪除」再加一道 Apple ID 比對：
這個狀態只會出現在建立者寫完標記、還沒刪掉資料記錄的那一瞬間，或回滾失敗後。代價見限制 5。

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
`CloudKitSyncService.SyncError` 別名），非 MainActor 的分類函式才能比對。

## 九、R7 creator 刪除整個家庭

`deleteAllData`（member 再守一次）→ 先清家庭代碼（防同步復活）→ `runCloudDeletionThenLocal`：

1. `markRemoteAsDeleted`（R4，含回滾）；
2. **只有第 1 步成功**才 `wipePrivateZone()`；
3. 再 `TravelShareEngine.wipeSharedZoneIfOwner`；
4. 全部成功 → `deleteLocalData()`；任何一步失敗 → 還原家庭代碼，`notPermitted` 顯示「無法刪除整個家庭」、其他顯示既有的
   「雲端資料刪除失敗：重試／仍要刪除本機」。

和 1.13 的差別：以前公開庫刪除失敗仍**無條件**刪私有 zone（事故時同 Apple ID 的主手機也在用那個 zone）；現在失敗就停。

## 十、R8 測試

`FamilyMembershipTests`（全部 `.none`、不碰真 CloudKit、UserDefaults 用獨立 suite）：

- 角色推定矩陣（標記優先、PIN 旗標、不同 Apple ID、同 Apple ID／查不到＝unknown）、`familyRole` key 與值、不認得的值。
- 刪除選項（三種角色）、member 沒有任何整個家庭的入口與 issuer、刪除代碼確認（空白、大小寫、長短、空代碼）。
- Apple ID 關係分類（`__defaultOwner__`、相同、不同、缺值）、清除做法、`DeviceClearPlan` 5 種內文與 creator 附加提醒。
- 標記 v2 的 JSON 形狀（四個 key、ISO8601）、round trip、舊版／空／快照 JSON／v1／未知 issuer。
- R5 矩陣逐格（含事故情境：舊版標記＋資料記錄還在＝忽略）、只有兩種狀態會清本機。
- 加入錯誤分類（SyncError、CKError 各類、partialFailure、URLError、DecodingError）、只有 unknownItem 說「找不到」。
- 所有新文案在 app bundle 的 zh-Hant／en／ja `Localizable.strings` 都有非空值。
- DeviceLocalWipe：arm 只改 UserDefaults；沒旗標不動檔；真 SwiftData store（含 512 KB external storage blob）＋Travel.store＋
  `ckAssetFiles` 全部刪除、重開 0 個家庭 0 趟旅行；**1.15 真機 fixture**（含 `ATRANSACTION` 與 18 張 `ANSCK*` 鏡射表）刪除後
  重開沒有鏡射 metadata；目錄唯讀刪不掉 → 旗標保留、錯誤記錄、iCloud 仍是關；正式工廠刪的路徑＝`.automatic` 開的路徑。
- 呼叫點結構（View 不易單元測試）：兩條加入路徑都用 `FamilyJoinFailure`、三個角色寫入點都在、四個刪除檢查都用 `.isDeleted`
  （同步閘門有「有標記就不建新記錄」）、
  工廠裡 `performIfPending` 在讀 iCloud 開關／偵測舊旅行列／第一個 ModelContainer 之前、離開路徑的函式本體不含
  `markRemoteAsDeleted`／`wipeSharedZoneIfOwner`，同 Apple ID 路徑不含 `modelContext.delete`／`wipePrivateZone`／`deleteLocalData`。

回歸：`SnapshotMergeTests`、所有名稱含 Travel 的測試類、`DataSeederRestoreTests`。

**模擬器實測（2026-09-19，iPhone 17 Pro 模擬器，Debug build）**：
- 刪檔機制端到端：以截圖模式種好示範資料（主 store 1 個家庭、3 個 profile，Travel.store 4 趟旅行，兩個 `_SUPPORT` 資料夾都在）→
  以 `-deviceLocalWipePending YES` 啟動 → 工廠在開容器前刪檔 → 結束後主 store 0／0、Travel.store 0、兩個 `_SUPPORT` 消失、新 store 沒有
  `ANSCK*` 表、`iCloudSyncEnabled=false`、旗標已從 app 的 plist 移除；畫面停在「還差一步就完成」。
- 畫面：設定頁三種角色（creator 中文、member 英文、unknown 日文）、刪除整個家庭 sheet（unknown 日文含提醒框、creator 英文）、
  離開／只清這台確認 alert（同 Apple ID 中文、creator 日文含附加提醒、不同 Apple ID 英文）、重新開啟畫面（中文）都截圖確認。
  DEBUG 截圖鉤子：`-screenshotPush=deleteWholeFamily`、`=leaveSame`／`=leaveUnknown`／`=leaveOther`／`=clearCreator`，
  角色用 `-familyRole creator|member` 啟動參數（UserDefaults argument domain）。

**實機腳本（CloudKit 行為單元測試測不到，送審前請跑）**：
1. A（Apple ID X）建立家庭；B（同 Apple ID X）用代碼加入 → B 設定頁只有「離開家庭並清除這台裝置」→ 確認文案是同 Apple ID 版 →
   「關閉同步並清除」→ 重新開啟畫面 → 殺掉重開 → Onboarding。A 過 5 分鐘、並冷啟動一次後資料完整；Console：沒有 tombstone、
   `family-<code>` 還在；B 的 iCloud 同步是關、footer 有說明。
2. C（Apple ID Y）加入 → 離開 → 文案是不同 Apple ID 版、立即清除；A 不受影響。
3. A「刪除整個家庭」→ Console：tombstone 的 dataJSON 是 v2 creator、`family-<code>` 已刪 → C（若還在）回前景自動清除並提示。
4. Development 環境用另一個 Apple ID 手動建一筆沒有 dataJSON 的 tombstone（家庭資料記錄保留）→ 1.16 裝置冷啟動、回前景、
   用代碼加入都不受影響（驗 `ignoredLegacy`）。
5. 核對：`creatorUserRecordID` 對自己的記錄回 `__defaultOwner__`、刪別人的記錄回 `permissionFailure`、鏡射暫存資料夾名稱
   `ckAssetFiles`——這三點依 CloudKit 文件與慣例實作，尚未在實機上看到。

## 十一、舊版相容與已知限制

1. **1.13 App Store 客戶端**仍照舊：任何人都能寫舊版標記，看到任何標記就清本機。1.16 裝置能做的是：自己**不再寫**（member
   沒有入口）、**不採信**資料記錄還在的舊版標記、同步不被它擋住。1.13 裝置只能靠更新。
2. **不同 Apple ID 的 1.13 成員**寫的標記：刪資料記錄會失敗（沒有 Write），標記卻留著，而且建立者改不動也刪不掉
   （`_creator`＝Write 只屬於標記的建立者）。1.16 裝置忽略它；**家庭裡的 1.13 裝置每次啟動都會清空自己**，直到更新或由開發者在
   CloudKit Console（Production → Public → FamilySync → `family-<code>-tombstone`）刪掉。
3. **同 Apple ID 的 1.13 成員**按刪除：資料記錄刪得掉（權限上就是建立者）→ 所有裝置（含 1.16）判定 `deletedLegacy` 而清除。
   伺服器端無法區分同一個 Apple ID 的兩台裝置，只能靠更新。
4. **旅行共享**：離開時不刪 zone。離開的裝置若是旅行共享 owner（owner 是 Apple ID 層級），zone 留在該 Apple ID 的 travel 容器
   私有庫、仍分享給家人；要刪只能由建立者「刪除整個家庭」（若建立者就是 owner）或在 iOS 設定 → iCloud → 管理儲存空間刪除。
5. **R5 的時間窗**：建立者寫完 v2 標記、刪資料記錄之前，另一台剛好檢查 → 採信並清除；若建立者接著刪除失敗並回滾，那一台已被
   清空（與建立者當下的意圖一致，建立者會看到「重試」）。若那一台和建立者同 Apple ID，它的本機刪除也會經鏡射傳回建立者裝置。
6. **同 Apple ID 離開後 iCloud 同步維持關閉**。使用者之後自己打開，這台會匯入該 Apple ID 私有庫的資料（可能是建立者的家庭，
   而且沒有家庭代碼）；iCloud 區塊 footer 事先說明。同 Apple ID 共用鏡射是既有架構，本修正不改。
7. **arm 之後、重新開啟之前**，正在跑的一輪家庭同步仍可能把雲端快照 merge 進本機（新增／更新，以及雲端 tombstone 帶來、其他
   裝置本來就會套用的刪除）並經鏡射匯出；它不會上傳（race guard 比對家庭代碼），也不會產生「這台離開」造成的刪除。
8. **不同 Apple ID 立即清除**會經鏡射清掉同一位家長（同一個成員 Apple ID）其他裝置上的資料——需求明訂「他自己的私有庫是他的
   資料，可以照舊清除」。
9. creator「只清除這台裝置」之後，沒有任何裝置是 creator：家庭記錄會一直留在公開庫，除非某台 unknown 角色的裝置用次要入口刪。

## 十二、觀察到但不在本次範圍

- 公開庫 FamilySync 若真的是 `_creator`＝Write、`_icloud`＝Create，**不同 Apple ID 的成員無法改寫 `family-<code>`**：
  `performSync` 的 conditional save 會拿到 permission 錯誤，跨 Apple ID 的家庭快照同步實際上是「建立者 → 成員」單向；1.16 旅行
  共享的 owner 選舉靠 `syncAndWait` 上傳成功，成員那台也贏不了。建議另開任務用兩個 Apple ID 實機確認，再決定調整 security role
  （例如讓 `_icloud` 有 Write）或改資料模型。
- `ProfilePickerView.swift` 的 `import CloudKit` 在本修正後已無用途（保留，不影響建置）。
