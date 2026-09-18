# 1.16 旅行回憶「全家共享」規格（CKShare 共享區域）

> 決策日期：2026-09-18。研究來源：CloudKit 官方文件／WWDC／DTS 回覆（session scratchpad `ckshare_research/all.json`，含 3 個候選方案、判官評分、反駁驗證與缺漏審查）。
> 目標：另一位家長（不同 Apple ID）也能同步旅行、地點與**照片**；資料留在家庭自己的 iCloud，開發者不存取，App Store 隱私標籤維持「不收集資料」。

## 一、核心決策

| # | 決策 | 理由 |
|---|---|---|
| 1 | **第二個 iCloud 容器** `iCloud.com.austinweng.KidHabitTracker.travel` 專放共享區域 | Apple《Mirroring a Core Data store with CloudKit》明言已用鏡射（SwiftData 底層）的 app 不應在同一容器混用自訂 zone；新容器無既有資料、零搬遷。代價：Developer Portal 建容器＋entitlement 加一個 ID＋該容器獨立部署 Production schema。 |
| 2 | **旅行三個 model 搬出 SwiftData 私有庫鏡射**（獨立 `ModelConfiguration("Travel", cloudKitDatabase: .none)`），共享區域是唯一雲端路徑 | 避免三份儲存（owner 鏡射、共享 zone、participant 鏡射）與同 Apple ID 多裝置的重複資料；owner 自己的其他裝置也從私有庫的同一個 zone 拉。1.15 尚未上 App Store，沒有公開使用者要遷移；TestFlight 資料以一次性搬遷處理。`TravelTrip.family` 關係改為 `familyCode: String`（跨 configuration 不能有關係）。 |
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
  SwiftData Travel store（.none）：TravelTrip／TravelPlace／TravelPhoto（familyCode 取代 family 關係）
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

- PR 1（對 1.15 無感）：Family／快照 4 個 optional 欄位＋SnapshotMerge 仲裁（generation）＋單元測試；TravelTrip.family → familyCode 與獨立 configuration＋一次性搬遷＋測試。
- PR 2：TravelShareEngine（actor）＋Codec（純函數，CKRecord 離線可測）＋state 檔＋錯誤對照表＋設定頁開關與診斷＋旅行頁狀態列＋三語。
- PR 3：Production schema（travel 容器：三個 record type 含 encrypted 欄位；主容器 CD_Family 新欄位）→ 兩台實機腳本 → TestFlight。

## 五、實機驗證腳本（兩支不同 Apple ID 的手機，摘自缺漏審查）

owner 選舉（同時首開只留一個 zone）／participant 自動接受／照片分批補抓中途殺 App 續傳／同時編輯不同欄位／刪除永遠贏＋封面重算／encryptedValues 在 Console 不可讀／owner 刪除所有資料／配額不足文案／owner 消失接手／換家庭代碼／開關／行動網路政策／版本閘門／TestFlight＋Production 重跑核心項／300 張效能與記憶體。

## 六、需要 Austin 的事

1. Developer Portal 建 iCloud 容器 `iCloud.com.austinweng.KidHabitTracker.travel` 並掛到 App ID（或登入後由我用瀏覽器操作）。
2. 決定 App Store 發布策略：建議 **1.15 只留 TestFlight，App Store 直接出 1.16（旅行回憶＋全家共享）**，避免公開使用者經歷一次資料搬遷；1.14 的 iOS 27 修正一起隨 1.16 出。
3. 實機驗證時提供第二支不同 Apple ID 的手機（另一半的手機裝 TestFlight）。

## 七、明講的限制（寫進 What's New 與隱私文案）

- 照片存在「建立共享那位家長」的 iCloud 空間；那位家長空間滿了，另一位就存不進去。
- 同一地點同時編輯以較新者為準；刪除永遠贏。
- 拿到家庭代碼的人就能看到旅行回憶（和其他家庭資料一樣）；我們不會存取你的旅行資料。
