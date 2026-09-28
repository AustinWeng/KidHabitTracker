# 1.17 隱私權政策替換草稿

> **使用者已於 2026-09-28 授權發布本政策，並接受 Precise Location 需申報的限定技術結論；本輪尚未執行外部發布。** 對應 1.17.0 build 11 候選，不代表線上 privacypolicies.com、ASC 或已封裝 App 內容已更新。英文區供替換原政策；不得連同本節或下方內部查核／待核實事項直接發布。
> 本稿依限定程式資料流查核撰寫，不是法律合規認證。未承諾 COPPA 合規、統一保留期限、立即刪除或已撤銷所有讀取權。移除原「不服務 16 歲以下」及無來源的自動 analytics／marketing 模板敘述；兒童相關法定義務仍須產品持有人與法律確認。

## 英文替換候選（以下至「英文候選結束」）

# Privacy Policy for DotDot Tasks (KidHabitTracker)

Last updated: September 28, 2026

DotDot Tasks helps parents and guardians manage children's profiles, tasks, stars, rewards, growth records and family memories. This policy describes how these features store and share information. Parents and guardians set up and manage their family's use of the app.

### Information used by the app

The information you enter may include family and child names, birthdays, gender, height and weight, growth notes, tasks, rewards and activity records. Optional features also use photos, diary recordings and text, and travel details. Travel information may include places, dates, notes and coordinates, including location and capture-time metadata from photos you select.

The app uses family codes, record identifiers and an app-specific iCloud user identifier supplied by Apple to connect family records and synchronize changes. It also uses a persistent device identifier for synchronization bookkeeping. Device nicknames are names a parent or member chooses in the app; these labels are not automatically filled with the device's system name or Apple ID name.

These identifiers and the associated family data are linked to accounts, devices and family records. They are not anonymized before synchronization merely because an identifier is an Apple-assigned code rather than a person's real name.

### On-device storage and your iCloud account

The app stores information on your device. With iCloud synchronization enabled and available, the primary data store can also synchronize through your Apple account's private iCloud database. Diaries, including their recordings, text and photos, are part of this private-store path; they are not included in the public family snapshot described below.

Optional diary transcription uses on-device speech recognition when supported and authorized. If on-device recognition is unavailable, the app does not fall back to server-based speech recognition. This does not mean a saved diary recording can never leave the device: saved diary data can synchronize through the private iCloud store.

### Family Sync and public-database access

Family Sync uses Apple's iCloud CloudKit public database. When family synchronization is enabled, a family snapshot is stored under your family code so other devices can join the family. The snapshot includes family and child profile information, growth records, tasks, stars, rewards and related synchronization information. The parent PIN and its hash/salt are not included in this snapshot. Diary contents and photo-proof image files are not included through this public-snapshot channel.

**The family snapshot is readable by anyone who knows the family code, including someone who is not signed in to iCloud. A family code is not an access restriction limited to approved family members.** Share it only with people you trust, and consider this access risk before entering names, growth information or other personal details.

For cross-Apple-ID two-way synchronization, a joining member's pending changes are stored in a separate member record in the public database. The record includes the family code, the member's app-specific iCloud user identifier, their chosen nickname, synchronization status and pending family changes. The member identifier also forms part of the record name. These pending changes are stored in a readable family-data format, without app-level encryption of the payload. Anyone signed in to iCloud who knows the family code can read them; this is not restricted to members approved to submit changes.

The family record also contains a member list with member identifiers, chosen nicknames and status, and deletion summaries that can include an item's type, title, time, member identifier and chosen device label. These are subject to the family record's public read access. Successful merge processing clears the pending snapshot payload from an idle member record but may retain synchronization status and other metadata. This is not a guarantee of immediate deletion of every related record or copy.

### Travel Memories sharing

Travel Memories uses a separate CloudKit sharing path. When a parent starts sharing, the app stores shared trips, places and photos in a CloudKit shared zone in that parent's iCloud account. The family snapshot contains the sharing link and the owner's app-specific iCloud identifier. Trips are linked to the family, places to trips, and photos to places; photos and associated dates or coordinates can be part of the shared records.

**The share is configured for read-and-write access by people who obtain the sharing link and sign in to iCloud.** Because the link is included in the family snapshot, someone who knows the family code can obtain it. Do not assume that possession of the link or code is limited to people you intended to invite.

### Purposes, advertising and tracking

The app uses these data flows to provide app functionality: managing family activities and records, synchronizing changes and sharing selected family memories. The app does not display advertising or use these data for advertising tracking across other companies' apps or websites. It does not integrate an advertising or analytics SDK for these purposes.

The synchronization paths described above use Apple's iCloud and CloudKit services. Public-database and sharing-link access should not be confused with a promise that only your own devices can access the data.

### Children's information

The app includes child-facing features and processes information about children that parents or guardians set up and manage. A parent or guardian manages the family profiles, parental controls and sharing choices. Please review what is entered and shared, particularly names, birthdays, growth information, photos and recordings, and avoid entering unnecessary personal information.

The parent PIN protects parental actions in the app; it does not make the public CloudKit family record private or replace the sharing-link access rules above.

### Managing information and deletion

Parents can manage records and use the app's synchronization, family membership and deletion controls. Clearing a device, leaving a family, removing a member and deleting shared records are different operations. Do not assume that disabling synchronization, uninstalling the app or removing a member erases all cloud data or revokes access to a known family code or sharing link.

Cloud changes and cleanup depend on the operation, iCloud sign-in, connectivity and subsequent synchronization. Some status records, deletion summaries or recovery data may remain as part of synchronization and recovery. This policy does not promise a single retention period or immediate deletion across all devices, cloud records, exports or copies held by others.

### Questions and privacy requests

For privacy questions or requests, email mchiao.weng@gmail.com. Describe the request without sending a parent PIN, Apple account password or unnecessary information about a child.

## 英文候選結束

## 發布授權與待核實事項（繁中，非公開政策）

- **發布者與聯絡方式**：英文保留 2026-09-28 實際公開政策 Contact Us 的既有 email，未換新收件人。產品持有人仍需确认資料控制者的正式名稱、所在地，以及實際能處理的查詢、存取、更正與刪除請求流程。
- **兒童資料義務**：由產品持有人與法律確認適用年齡、地區、家長同意機制及權利告知。家長設定／PIN 不等於已符合 COPPA 或其他兒童隱私法；不沿用 under-16 排除模板。
- **刪除與保留**：需逐一確認本機清除、離開家庭、建立者刪家庭、成員移除、CKShare 停止共享、離線重試，以及 Apple 備份／他人匯出副本的差異。本稿未把程式中的個別清除或重試天數寫成全體資料保留期限，也未承諾即時刪除。
- **公有庫權限**：本稿依程式、SYNC_1.17_SPEC.md 與已記錄的 Production 部署紀錄；本輪未碰 Console／ASC，沒有重新查伺服器權限。發布前仍須核對實際部署與這些存取描述一致。
- **其他資料流與標籤完整性**：本輪只查家庭同步、旅行分享、相關本機／私有庫與日記辨識路徑；並非全 App／Apple 服務的資料盤點。地圖／地理編碼服務、支援聯絡及 Apple 平台診斷若需政策敘述，應先另查，不套用 analytics／marketing 模板。旅行精確座標與日記音訊的限定查核已記錄於下節；七項 linked Yes 的結論不等於其他類型已全部驗收。
- **標籤與本機 manifest 狀態**：Name、Other User Content、Photos or Videos、Device ID、Health、User ID、Precise Location 七項應 Linked Yes／App Functionality／Not Tracking；使用者已批准原六項並接受定位結論，本機候選 manifest 已補定位。本輪未操作 ASC，公開標籤狀態由主代理依實際操作確認。
- **生效與替換**：使用者已於 2026-09-28 授權發布，英文日期已填 September 28, 2026。發布時只替換英文政策區，移除本檔內部審查區；本輪未操作外部網站，亦未 build，主代理負責 build 與發布流程。發布授權不是法律合規認證，也不代表下列程式以外的資料流已查核。

## 定位與音訊限定查核（2026-09-28，非政策正文）

- **Precise Location：Yes，需額外申報。** TravelPlace 與 TravelPhoto 的經緯度以原始 Double 寫入 encryptedValues，沒有降低精度；旅行造訪／照片拍攝位置符合 Apple 的經緯度三位小數以上定位定義。FamilySnapshotData 把 travelShareURL 放入公有 FamilySync.dataJSON，而 CKShare.publicPermission 設為 readWrite。開發者可從公有 record 取得連結，再以 iCloud 帳號加入共享並讀取解密後的座標；encryptedValues 不會消除這條存取路徑。資料持續保存、仍關聯家庭／帳號，故申報 Linked Yes／App Functionality／Not Tracking。家庭成員本身不等於 third-party partner，結論依據是目前分享連結使開發者亦有可存取路徑。
- **Audio Data：No，日記音訊不需額外申報。** DiaryEntry.audioData 僅保存在本機與同 Apple ID 的 private CloudKit 鏡射，未納入公有 Family snapshot 或 Travel 分享。辨識要求 requiresOnDeviceRecognition = true，不支援時不改走伺服器辨識。Apple 說私有庫紀錄不在 developer portal 對開發者可見，且開發者不需申報 Apple 自身蒐集的資料；在這條限定資料流中，音訊不符合 developer／partners 可存取的 collected 定義，並非依 optional disclosure 免揭露。

```text
旅行座標 -> encryptedValues / owner private zone -> CKShare -> 參與者可解密讀取
公有 FamilySync.dataJSON -> travelShareURL -> 持連結的 iCloud 帳號可加入（readWrite）
日記音訊 -> 本機 DiaryEntry -> 同 Apple ID private CloudKit；不進公有／旅行共享
日記辨識 -> on-device；不支援時停用辨識
```

官方來源（Apple primary docs，2026-09-28 查核）：

- [App Privacy Details](https://developer.apple.com/app-store/app-privacy-details/)：collect 的 developer／partners 存取與保存條件、Precise Location 定義、on-device 與 Apple 服務的申報指引。
- [publicCloudDatabase](https://developer.apple.com/documentation/cloudkit/ckcontainer/publicclouddatabase)：公有資料庫可由 App 使用者讀取，內容可在 developer portal 存取。
- [CKShare.publicPermission](https://developer.apple.com/documentation/cloudkit/ckshare/publicpermission)：權限高於 none 時，持分享 URL 的使用者可以加入。
- [CKRecord.encryptedValues](https://developer.apple.com/documentation/cloudkit/ckrecord/encryptedvalues)：上傳前加密、下載後解密；共享參與者可取得對應存取能力。
- [CKDatabase.Scope.private](https://developer.apple.com/documentation/cloudkit/ckdatabase/scope/private)：私有庫紀錄不對開發者的 developer portal 顯示。

這是指定工作樹原始碼與官方定義的技術推論；本輪未存取使用者雲端資料、未重查 Production 權限，沒有宣稱法律合規認證。英文正文原已涵蓋 coordinates，本輪只填更新日期，不重寫其資料流描述。

## 限定程式證據（2026-09-28 工作樹，非政策正文）

| 敘述 | 來源 |
|---|---|
| 原始 CloudKit 帳號 ID 與公開庫 | `KidHabitTracker/Services/FamilyCloud/FamilyCloudGateway.swift:95`、`:135-140` |
| 成員 ID、家庭代碼、暱稱及資料同存；idle 清 pending payload | `KidHabitTracker/Services/FamilyCloud/MemberRecordStore.swift:34`、`:761-789` |
| canonicalize／hash 不是匿名化 | `KidHabitTracker/Services/FamilyCloud/MemberRecordStore.swift:327-346` |
| 名單、刪除摘要與自取裝置名 | `KidHabitTracker/Services/FamilyCloud/FamilyRecordExtras.swift:681-710`、`:726-750`；`KidHabitTracker/Services/FamilyCloud/DeletionVault.swift:85-105` |
| 家庭快照內容／PIN 排除／照片不經此 channel | `KidHabitTracker/Services/SnapshotSchema.swift:24-78`、`:462-489` |
| 公開庫讀取範圍 | `SYNC_1.17_SPEC.md:156`、`:272`；SUBMISSION.md「CloudKit」2026-09-23 Production 部署紀錄；`KidHabitTracker/Views/Parent/FamilySyncPrivacyView.swift:18-39` |
| 持久裝置 ID | `KidHabitTracker/Services/CloudKitSyncService.swift:414-428` |
| 旅行 share readWrite 與資料關聯 | `KidHabitTracker/Services/TravelShare/TravelShareGateway.swift:269-303`；`KidHabitTracker/Services/TravelShare/TravelShareCodec.swift:250-291` |
| 照片選取 metadata 含 GPS／拍攝時間 | `KidHabitTracker/Services/TravelPhotoMetadata.swift:5-18`、`:60-110` |
| 日記資料及私有庫鏡射路徑 | `KidHabitTracker/Models/DiaryEntry.swift:4-37`；`KidHabitTracker/Services/ModelStoreLayout.swift:53`、`:72-79`；`KidHabitTracker/App/KidHabitTrackerApp.swift:147-163` |
| 語音只做 on-device 辨識；不支援時不 fallback | `KidHabitTracker/Services/DiaryRecorderService.swift:394-409`、`:493-499` |
| iCloud 手動停用與清除後重新加入不是同一語意 | `KidHabitTracker/Services/FamilyMembership.swift:909-940` |
| 旅行定位與分享連結 | `KidHabitTracker/Services/TravelShare/TravelShareCodec.swift:266-267`、`:284-285`、`:338-339`、`:361-362`；`KidHabitTracker/Services/TravelShare/TravelShareGateway.swift:288-289`、`:361-365`；`KidHabitTracker/Services/SnapshotSchema.swift:75-78`、`:607-610`；`KidHabitTracker/Services/FamilyCloud/FamilyCloudGateway.swift:95`、`:325`、`:333` |
| 非追蹤用途與無廣告／分析 SDK 的限定核對 | `KidHabitTracker/Resources/PrivacyInfo.xcprivacy`（七項 functionality、linked=true、tracking=false）；`project.yml` 無第三方 package 依賴；產品碼關鍵字掃描未見 Firebase／AdSupport／AppTrackingTransparency／Mixpanel／Amplitude／GoogleMobileAds。這不代替完整封存依賴稽核。 |
