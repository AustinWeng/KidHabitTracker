# 1.16 旅行回憶「全家共享」規格（CKShare 共享區域）

> 決策日期：2026-09-18。研究來源：CloudKit 官方文件／WWDC／DTS 回覆（session scratchpad `ckshare_research/all.json`，含 3 個候選方案、判官評分、反駁驗證與缺漏審查）。
> 目標：另一位家長（不同 Apple ID）也能同步旅行、地點與**照片**；資料留在家庭自己的 iCloud，開發者不存取，App Store 隱私標籤維持「不收集資料」。

## 一、核心決策

| # | 決策 | 理由 |
|---|---|---|
| 1 | **第二個 iCloud 容器** `iCloud.com.austinweng.KidHabitTracker.travel` 專放共享區域 | Apple《Mirroring a Core Data store with CloudKit》明言已用鏡射（SwiftData 底層）的 app 不應在同一容器混用自訂 zone；新容器無既有資料、零搬遷。代價：Developer Portal 建容器＋entitlement 加一個 ID＋該容器獨立部署 Production schema。 |
| 2 | **旅行三個 model 搬出 SwiftData 私有庫鏡射**（獨立 `ModelConfiguration("Travel", cloudKitDatabase: .none)`），共享區域是唯一雲端路徑 | 避免三份儲存（owner 鏡射、共享 zone、participant 鏡射）與同 Apple ID 多裝置的重複資料；owner 自己的其他裝置也從私有庫的同一個 zone 拉。1.15 尚未上 App Store，沒有公開使用者要遷移；TestFlight 資料以一次性搬遷處理。`TravelTrip.family` 關係改為 `familyId: UUID?`（本機 Family.id 的值拷貝、可 nil；跨 configuration 不能有關係）。CKRecord 上仍以 familyCode 分 zone，與本機 familyId 無關（PR2 的 Codec 用 Family.code 對映，不是 TravelTrip 的欄位）。 |
| 3 | **zone-wide CKShare，`publicPermission = .readWrite`，分享 URL 放進家庭快照（v4 optional 欄位）與 Family model** | 信任模型與家庭代碼完全一致：拿得到代碼的人本來就拿得到全家資料。比判官的「userRecordID 自報＋owner 自動加參與者」少一個未驗證的 API（`shareParticipant(forUserRecordID:)`）與一整輪 owner 端自動化，接受流程仍全自動。開發者透過 Console 能讀到 URL 但**承諾不存取**（隱私文案用「我們不會存取」）。 |
| 4 | **Owner ＝ 第一台「登入 iCloud、有家庭代碼、跑 1.16」的裝置**，用快照 conditional save 選舉；`travelShareGeneration` 高者贏、同代較早者贏、nil 輸給任何值；owner 消失（zone 被刪→`unknownItem`）時 participant 接手 generation+1 | 對應缺漏審查第 1 條；不做 owner 轉移 UI（CloudKit 無此 API）。 |
| 5 | **內容欄位走 `encryptedValues`**（title／note／quote／firstTags／地名／行政區／經緯度／takenAt）；Reference、CKAsset、時間戳、sortOrder、schemaVersion 明文 | Console 讀不到內容；型別一次定對（Production 不能改）。 |
| 6 | **拉取用 change token 增量**（database changes → zone changes），**推送用本機 dirty 清單**（engine state 檔記每筆最後推送的 updatedAt）；記錄粒度 LWW（updatedAt 新者贏），**刪除永遠贏** | 缺漏審查第 10 條：encryptedValues 不能 query，全掃不可行。 |
| 7 | 照片：先拉 metadata（`desiredKeys` 排除 asset），asset 依可視需求／背景分批下載，`imageFetchedAt` 明文欄位區分「還沒下載」與「沒照片」；限 Wi-Fi 或使用者允許行動網路（設定開關，預設只 Wi-Fi） | 對應 prework 縮圖快取修正與網路政策。 |
| 8 | 每趟照片上限維持 100 張；首次啟用時若本機已有旅行，先顯示「將上傳 N 張約 X MB 到建立共享那位家長的 iCloud」確認；`quotaExceeded` 有專用文案（owner／participant 各一）並停止重試 | 缺漏審查第 4、5 條。 |
| 9 | 設定頁新增「旅行回憶家庭共享」開關（預設開）＋參與者數與角色顯示＋owner 可移除參與者；旅行頁狀態列顯示「等待另一位家長開啟 App」「同步中」「空間不足」 | 缺漏審查第 7、13 條。 |
| 10 | **不做推播**（1.17 再評估 CKDatabaseSubscription），觸發：進旅行頁、回前景（60 秒節流）、本機存檔後 | 推播不可靠且模擬器收不到，前景主動拉取已足夠。 |

## 二、資料與雲端結構

```
本機（每台裝置）
  SwiftData 主 store（鏡射 .automatic）：Family／UserProfile／Task…／Diary（不變）
  SwiftData Travel store（.none）：TravelTrip／TravelPlace／TravelPhoto（`familyId: UUID?` 取代 family 關係；CKRecord 的 familyCode 由 Codec 從 Family 取）
  Engine state（Application Support/TravelShare/<code>.json）：role、zoneID(含 ownerName)、dbChangeToken、zoneChangeToken、pushedStamps[id: updatedAt]、pendingDeletes、lastRunAt

雲端（容器 …KidHabitTracker.travel）
  owner.privateDB  zone "TravelShare-<code>"  ═ CKShare(zone, publicPermission .readWrite) ═  participant.sharedDB（zoneID.ownerName = owner）
    TravelTrip   recordName=<uuid>  fields: familyCode, title*, startDate, endDate, note*, participantIds, coverPhotoId, createdAt, updatedAt, schemaVersion
    TravelPlace  recordName=<uuid>  fields: trip(Reference .deleteSelf), name*, countryCode, adminArea*, locality*, latitude*, longitude*, hasCoordinate, visitedAt, sortOrder, geocodeStatus, firstTags*, quote*, createdAt, updatedAt, schemaVersion
    TravelPhoto  recordName=<uuid>  fields: place(Reference .deleteSelf), image(CKAsset), takenAt*, latitude*, longitude*, sortOrder, createdAt, updatedAt, schemaVersion
    （* = encryptedValues）
  publicDB（既有容器）FamilySync family-<code> 快照 v4 新增 optional：travelShareURL、travelShareUpdatedAt、travelShareGeneration、travelOwnerRecordName
```

- `participantIds` 存的是 UserProfile.id：套用 SnapshotMergeService 既有的 childIdRemap（缺漏審查 prework）。
- schemaVersion 閘門：讀到更高版本的記錄→忽略、不刪本機、不回推。

## 三、流程

1. **啟用（owner 候選）**：iCloud 已登入且有家庭代碼 → 檢查快照 travelShareURL：無 → 建 zone＋share → URL／generation 寫進 Family → sync()（conditional save）；成功者為 owner，失敗者刪自己的 zone 改走 participant。
2. **加入（participant）**：快照有 URL → `shareMetadata(for:)` → `.pending` 則 `accept` → databaseChanges 取得 shared zoneID（含 ownerName）→ 存 state → 首輪 pull。
3. **每輪同步**：pull（db changes → zone changes，套用刪除、upsert、asset 佇列）→ push（dirty 記錄 `.ifServerRecordUnchanged`，`serverRecordChanged` 時以 updatedAt 仲裁後重存；刪除直接刪）→ 更新 stamps／token。
4. **刪除所有資料**：owner 刪 zone（zoneNotFound 視為成功；其他錯誤阻止本機刪除並提示）；participant 只清 state 與本機。
5. **換家庭代碼**：state 作廢，本機旅行以新增推進新家庭的 zone（首次啟用確認文案同第 8 條）。
6. **1.15 → 1.16 搬遷**：首次啟動把主 store 內的 Travel 資料複製到 Travel store 後刪除原資料（TestFlight 唯一有資料的裝置是 Austin 的）。

## 四、實作切分（PR 順序）

- PR 1（對 1.15 無感，已完成）：Family／快照 4 個 optional 欄位＋SnapshotMerge 仲裁（generation）＋單元測試；TravelTrip.family → `familyId: UUID?` 與獨立 configuration（ModelStoreLayout）＋測試。**不含搬遷**：1.15 主 store 的舊旅行列會被 Core Data 就地輕量遷移（TravelTrip 換 ZFAMILYID 欄、Family 加 4 欄）後**保留**，對 app 不可見；TravelStoreSplitTests 以 1.15.0 (2) build 產生的真實 store fixture（含 ANSCK* 鏡射表）驗證開啟不炸。模擬器與單元測試只覆蓋主 store 以 `.none` 開啟；`.automatic` 見 PR3 升級腳本。
- 搬遷 PR（**已完成**，2026-09-18；PR2 之後、PR3 之前；TestFlight 唯一有資料的裝置是 Austin 的）：`Services/LegacyTravelMigration.swift`＋`LegacyTravelMigrationTests`（7 題：真實 1.15 fixture 整段搬遷、> 1 MB externalStorage 照片、冪等、插入後刪除前 crash、ledger 防復活、無殘留零成本、搬遷後「刪除所有資料」清空）。
  1. **偵測**：App 容器工廠在建正式容器**之前**用 sqlite 查主 store 三張旅行表有沒有列（READWRITE 連線、只跑 SELECT——READONLY 在 -wal／-shm 不存在時第一句查詢就 CANTOPEN，模擬器與 CLI 都實測過）。App Store 使用者永遠是 0 列、不開任何容器。
  2. **讀取**：有殘留才開暫時 ModelContainer（16 個 model、單一 configuration `LegacyTravelMigrationSource`、.none）直開主 store：Core Data 就地輕量遷移（family 關係 → familyId、Photo 加 imageFetchedAt），讀成 Sendable DTO（含照片 bytes，externalStorage 由 Core Data 透明處理）後釋放容器；正式容器接著照常開（同檔不再遷移）。
  3. **寫入**：ContentView 首次出現的背景 Task（引擎 configure 之前）由 @ModelActor 插進 Travel.store——id／createdAt／updatedAt 沿用舊值、familyId 補本機 Family.id、有 bytes 的照片 imageFetchedAt＝createdAt；以 TravelTrip.id 去重（Travel.store 既有 ＋ UserDefaults ledger），整趟旅行（地點＋照片）同一次 save。
  4. **刪舊列（設計 A：同一次啟動）**：Travel.store save 成功 → ledger 記這批 id → 再開暫時容器刪主 store 三表列（含孤兒地點／照片；externalStorage 外部檔隨列刪除由 Core Data 清掉，單元測試驗過）→ save → 清 ledger。正式容器此時開著同一個檔（SQLite WAL 多連線、兩個 coordinator），單元測試實測刪完後正式容器照常 fetch／save／重開。刪除失敗不丟出只記錄，下次啟動偵測到舊列走「只刪不再插」——自然退化成設計 B（記旗標下次刪）。選 A 的理由：第一次開 1.16 就看到舊旅行、主 store 同一次啟動清乾淨，「刪除所有資料」的承諾不用再等一次啟動。
  5. **crash-safe**：每步 save 都是單一 store 的 SQLite transaction。插入前 crash → 下次從頭再跑；插入後刪除前 crash → 下次重讀 DTO、全部略過、只刪；ledger 擋「刪除失敗但 app 沒 crash、使用者接著刪掉某趟旅行」被下次重跑復活。
  6. **明講的殘留**：主 store 的 ANSCK* 鏡射 metadata 可能留下指向已刪列的孤兒列——接受並記錄。私有庫的 CD_TravelTrip／Place／Photo 不在 1.16 鏡射的 configuration 裡，鏡射會不會順手把它們刪掉沒有證據（§五 升級腳本第 2 步實機看）；不刪也無妨：1.15 的 CD_Travel* 從未部署 Production。跨 store 刪除不原子（下一點）維持現狀：deleteLocalData 的 catch **不補** Travel 清除重試——同一原因（磁碟／權限）立刻重試多半仍失敗，而 Travel.store 殘留的旅行下次「刪除所有資料」會再清一次。
- PR 2（**已完成**，2026-09-18）：TravelShareEngine（actor）＋Codec（純函數，CKRecord 離線可測）＋state 檔＋錯誤對照表＋設定頁開關與診斷＋旅行頁狀態列＋三語。合併後經三位審查員（引擎反駁式／UI 鐵則三語／資料完整性）45 條發現全部修正，全套 437 測試綠、Release 0 警告。已決定並落地：
  - 匯出檔**不**視為家庭代碼等級的信任：檔案匯入（SettingsView.applyImport）在 merge 前把快照的 4 個 travelShare 欄位剝成 nil（`FamilySnapshotData.strippingTravelShare()`），加入代碼路徑不變。
  - 引擎在首次說明卡確認前**不跑任何雲端動作**（含手動「重新同步」）：`TravelShareSettings.hasConfirmedIntro`／`isFeatureArmed`（主開關＋子開關＋說明卡三合一）；「啟用 iCloud 同步」主開關關掉時引擎同樣不碰雲端。
  - 真機才會踩到的坑一併修掉：modify 的 partialFailure 逐筆處理＋存 change tag（編輯後不再永久衝突）；participant 只在 share 本身連續兩輪不存在才接手（accept 後 zone 延遲出現／被 owner 移除都不接手）；token 失效全量重抓會回放刪除；照片上傳受 Wi-Fi 政策；「刪除所有資料」用保留的家庭代碼刪 zone、失敗阻止本機刪除；遠端刪除（tombstone）時 owner zone 沒刪成 → 待清單（`TravelShareSettings.pendingZoneWipes`）回前景自動重試。
- PR 3：Production schema（travel 容器：三個 record type 含 encrypted 欄位；主容器 CD_Family 新欄位）→ 兩台實機腳本 → TestFlight。

## 五、實機驗證腳本（兩支不同 Apple ID 的手機，摘自缺漏審查）

owner 選舉（同時首開只留一個 zone）／participant 自動接受／照片分批補抓中途殺 App 續傳／同時編輯不同欄位／刪除永遠贏＋封面重算／encryptedValues 在 Console 不可讀／owner 刪除所有資料／配額不足文案／owner 消失接手／換家庭代碼／開關／行動網路政策／版本閘門／TestFlight＋Production 重跑核心項／300 張效能與記憶體。

**加一項：`-screenshotMode` 在已登入 iCloud 的裝置上零 CloudKit 流量。**（1.16 審查補）
`TravelShareEnvironment.canUseCloudKit` 的真值表已由單元測試覆蓋（截圖模式最優先、與登入狀態解耦），
但「整個 app 跑起來、已登入 iCloud、帶 `-screenshotMode`，travel 容器一行流量都沒有」只有實機驗得到——
模擬器沒登入 iCloud（`ubiquityIdentityToken == nil`），觀察到的零流量無法歸因到這道守門。
做法：實機 Debug build 加啟動參數 `-screenshotMode`，Console 過濾 `KidHabitTracker.travel` 與 `cloudd`，應為 0 行。

### 1.15 → 1.16 升級腳本（PR3 上 TestFlight 前必跑；PR1 的模擬器驗證只覆蓋主 store `.none`）

1. **鏡射 store 升級**：Austin 的實機（1.15 build、有旅行資料、同 Apple ID）**覆蓋安裝** 1.16 build → 正常啟動；設定頁「同步診斷卡」的本機儲存狀態為已啟用、**沒有「錯誤詳情」**（cloudKitInitErrorKey／localStoreInitErrorKey 都空）；家庭／小孩／任務／日記完好；旅行頁為空（PR1 不搬遷，搬遷 PR 之後應看到舊旅行）。真機主 store 是 NSPersistentCloudKitContainer `.automatic` 建的（persistent history＋CloudKit metadata 表、CD_TravelTrip／Place／Photo 已鏡射到私有庫），1.16 以 `.automatic` 開同一 store 但 configuration 少 3 個 entity、容器內混一個 `.none` 的 Travel store——PR1 只在 iPhone 17 模擬器以 `-forceCloudKitOnSimulator`（`.automatic`、無 iCloud 帳號）覆蓋安裝驗過容器初始化＋就地遷移正常（狀態「CloudKit 已啟用 (.automatic)」、無 init error、4／8／11 筆舊列保留、Travel.store 建立）；帳號存在時的鏡射行為零證據，只能實機驗。
2. **鏡射匯入不卡死**：同一台以 Xcode 加啟動參數 `-com.apple.CoreData.CloudKitDebug 1` 跑 1.16，看 import 遇到私有庫既有的 CD_TravelTrip／CD_TravelPlace／CD_TravelPhoto 紀錄時是否反覆報「entity not in store」之類錯誤並重試（不會 crash，但可能讓私有庫鏡射卡住）。若有，搬遷 PR 要明確處理：搬完後刪主 store 舊列，讓鏡射同步刪雲端紀錄；並確認 Console 私有庫的三種 record type 最後被清掉。
3. **升級後照常寫入**：新增一趟旅行 → Travel.store 有列、主 store 沒有新列；改一個家庭設定 → 私有庫鏡射仍在同步（第二台同 Apple ID 裝置看得到）。

## 六、需要 Austin 的事

1. Developer Portal 建 iCloud 容器 `iCloud.com.austinweng.KidHabitTracker.travel` 並掛到 App ID（或登入後由我用瀏覽器操作；容器建立後不能刪，所以要 Austin 說一聲）。
2. 決定 App Store 發布策略：建議 **1.15 只留 TestFlight，App Store 直接出 1.16（旅行回憶＋全家共享）**，避免公開使用者經歷一次資料搬遷；1.14 的 iOS 27 修正一起隨 1.16 出。
3. 實機驗證時提供第二支不同 Apple ID 的手機（另一半的手機裝 TestFlight）。
4. 主容器 `iCloud.com.austinweng.KidHabitTracker` 的 CD_Family 4 個新欄位已於 2026-09-18 18:36 由 iPhone 推上 development（CloudKit Console 核對：只改 CD_Family 6 欄＋10 索引，無其他型別）；**Deploy to Production 等 Austin 明說**。

## 七、明講的限制（寫進 What's New 與隱私文案）

- 照片存在「建立共享那位家長」的 iCloud 空間；那位家長空間滿了，另一位就存不進去。
- 同一地點同時編輯以較新者為準；刪除永遠贏。
- 拿到家庭代碼的人就能看到旅行回憶（和其他家庭資料一樣）；我們不會存取你的旅行資料。
