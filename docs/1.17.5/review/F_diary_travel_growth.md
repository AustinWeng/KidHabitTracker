PASS

# 區塊 F 審查報告：日記、旅遊與 TravelShare、成長（KidHabitTracker 1.17.5 (15)）

審查方式：唯讀靜態閱讀 `/Users/austinweng/Library/Caches/claude-kht/review-1175/`，未改檔、未 build、未跑測試。所有結論以程式碼實際行為為準；文件（TRAVEL_SHARE_1.16_SPEC、PRIVACY_POLICY_1.17_DRAFT）只拿來對照承諾。

結論一句話：五個檢查項都沒有找到「媒體永久遺失、隱私外洩、資料毀損、crash」等級的問題；錄音管線「驗不過不刪原檔」在每條停止路徑都成立，日記與旅遊照片都沒有進 `FamilySnapshotData`，TravelShare 的刪除只推明確意圖、遺失改重抓，遷移冪等且有 ledger 防復活，WHO 計算對越界年齡一律回 nil。下面列出 4 個拿不準的疑點與 12 條建議，皆不影響 PASS。

---

## 阻擋級（F-P1-n）

無。

---

## 疑點（F-Q-n，附信心）

### F-Q-1　「刪除所有資料」與進行中的 `modelActor.apply` 競爭，可能讓雲端記錄在本機清空之後落地（信心：中）
- 位置：`KidHabitTracker/Services/TravelShare/TravelShareEngine.swift:1020-1021`（`checkCurrent` 在 `apply` 之前，`apply` 之後沒有再檢查）、`TravelShareModelActor.swift:114-263`、`Views/Parent/SettingsView.swift:1525`→`1683`（先 `wipeSharedZoneIfOwner`、再 `deleteAllTravelData`、最後 `resetState`）。
- 情境：同步輪正在 `await modelActor.apply(plan)`（actor 可重入，引擎在此掛起），使用者此刻按「刪除所有資料」：`wipeSharedZoneIfOwner` 讓 epoch+1 → SettingsView 刪 Travel.store 全部列並 save → `apply` 的 `modelContext.save()`（`TravelShareModelActor.swift:251`）隨後才落地 → 剛被刪的旅行／地點／metadata-only 照片回到 Travel.store；而 `apply` 用的 `familyId = Family.primary?.id`（`:116`）此時可能已是 nil → 下一個家庭 onboarding 時這些列被 `snapshot(familyCode:)` 視為「目前家庭」（familyId nil＝目前家庭，`TravelShareModelActor.swift:39-41`）。
- 影響：舊家庭的旅行標題／地點名／座標殘留在裝置上並可能被推進新家庭的共享區域；視窗只有 `apply` 的執行時間（數十毫秒），且需要使用者在同步中按刪除。
- 驗證方式：在 FakeTravelShareGateway 的 `zoneChanges` 回傳後、`apply` 內部 save 之前插入 hook 呼叫 `resetState()`＋`deleteAllTravelData`，看 Travel.store 最後是否為空。
- 修法方向：`apply` 開頭與 save 之前各讀一次「epoch／家庭代碼」（由引擎傳入 closure 或把 epoch 存進 ModelActor），不一致就 rollback；或讓 SettingsView 在刪本機資料前 `await` 引擎真正 idle（inFlight==false）。

### F-Q-2　永久失敗的單張 asset 會讓 `pendingAssetDownloads` 卡住不前進（信心：中）
- 位置：`TravelShareEngine.swift:1233-1264`（`downloadAssets`）、`TravelShareGateway.swift:603-640`（`perRecordResultBlock` 失敗就略過、整批 partialFailure 回已抓到的）。
- 情境：雲端照片記錄 `hasImage=true` 但 asset 下載一直失敗（owner 上傳時 asset 寫壞、或伺服器端 asset 已被回收）；該 id 永遠留在 `state.pendingAssetDownloads`，每輪重抓同一批 10 張、`pendingDownloadCount` 永遠大於 0（狀態列持續顯示「還有 N 張要下載」）。只有該記錄被遠端刪除時 `markDeleted` 才會把它移出。
- 影響：UI 誤導、每輪多一次 CKFetchRecordsOperation；不會遺失資料。
- 驗證：Fake gateway 讓某 id 的 `downloadAssets` 永遠不回 URL，跑三輪看 `pendingAssetDownloads` 與 `pendingDownloadCount`。
- 修法方向：每筆下載加 strike 計數，連續 N 輪失敗就移出清單並在下一次 fullFetch 再排進來。

### F-Q-3　本機刪除清單 90 天修剪可能丟掉「還沒推出去」的刪除意圖，造成已刪旅行復活（信心：低）
- 位置：`TravelShareTypes.swift:278`（`localDeletionRetention = 90 天`）、`:290`（每次 `recordLocalDeletions` 都修剪）、`TravelShareDiff.swift:128-132`（stamps 有、本機沒有、清單沒有 → `unexplainedMissing` → 重抓）。
- 情境：裝置 A 曾是共享成員並推過旅行 T（stamp 存在）；之後共享子開關關閉或主開關關閉超過 90 天，期間使用者在 A 刪掉 T（進清單）、再刪別的東西（觸發修剪，T 的刪除被丟掉）；重新打開共享 → push 把 T 判為「不是使用者刪的遺失」→ stamp 拿掉、全量重抓 → T 從雲端回到 A。
- 影響：使用者明確刪掉的旅行復活（不是資料遺失，但違反使用者意圖）。
- 驗證：單元測試把 `deletedAt` 設在 91 天前、stamps 保留 T、本機沒有 T，跑一輪看 T 是否被拉回。
- 修法方向：修剪只針對「state 沒有 stamp、也不在 pendingDeletes」的項目；或 push 前先把清單裡的 id 寫進 `state.pendingDeletes` 再修剪。

### F-Q-4　匯出 zip 的條目名稱長度以 `UInt16(...)` 直接轉型，超長小孩名字會 trap（信心：低）
- 位置：`DiaryExportService.swift:758`、`:774`（`UInt16(nameBytes.count)`）；`:845`（`UInt16(year << 9 | ...)`，年份 > 2107 同樣溢位）。
- 情境：zip 內路徑＝`{小孩名}的日記_yyyyMMdd/media/001_….m4a`，小孩名字來自 UserProfile.name（UI 無長度上限，亦可由家庭快照同步而來）；UTF-8 長度 ≥ 65,536 bytes（約 2.2 萬個中文字）時 `UInt16(...)` 在 Swift 是 runtime trap，匯出頁直接 crash。年份部分需要裝置時鐘跑到 2108 年才會踩到。
- 影響：crash（可重現但需要極端輸入）；沒有資料遺失。
- 驗證：`StoreZipWriter.archive(entries:)` 餵 70,000 bytes 的 path。
- 修法方向：`beginEntry` 先 `guard nameBytes.count <= Int(UInt16.max) else { throw .tooLarge }`；`exportFolderName` 對小孩名做 `prefix(64)` 之類的截斷；`dosDateTime` 以 `min(year, 127)` 鉗住。

---

## 建議（F-S-n，不影響 PASS）

- **F-S-1**　`DiaryRecorderService.startRecording`（`:351-487`）在 `AVAudioFile(forWriting:)` 之後、`engine.start()` 失敗時，只 `removeTap` 就 throw：AVAudioSession 仍 active（其他 App 的音樂維持被壓下去）、tmp 留下一個空 `.m4a`。建議失敗路徑補 `setActive(false)` 並刪檔。
- **F-S-2**　`finalizeFailed` 刻意把 `diary-recording-*.m4a` 留在 tmp 供診斷（`:664-667`），但全 App 沒有任何清掃（grep 無其他引用）；App 被殺時正在錄的檔也會殘留。小孩聲音檔在沙盒內不算外洩，但會無限累積，建議啟動時掃掉超過 N 天的殘檔。
- **F-S-3**　`cancelRecording` 可在 `isFinishing` 期間被「先不要記」按到（`DiaryRecordView.swift:241-269` 的取消鈕沒有 `.disabled(recorder.isFinishing)`，只有停止鈕有）；目前因為流程隨即 `dismiss()`、`MainActor.run` 用 `[weak self]`，結果只是被丟掉，行為正確。但 `state` 會被背景 task 在 cancel 之後改回 `.finished`，若日後有人在 cancel 後不 dismiss 而重新 `startRecording`，舊結果會蓋掉新錄音的 `.recording` 狀態。建議 stopRecording 的收尾 closure 也比對一個 teardown 世代號。
- **F-S-4**　`handleInterruption`（`:564-569`）不分 `.began`／`.ended`，任何中斷通知都收尾。目前因為 `.began` 先到、`.ended` 到時已非 `.recording` 所以無害；建議明確只處理 `.began`，避免未來系統只送 `.ended` 的情境誤停。
- **F-S-5**　連續聽寫換手後，tap 在 `pendingRecognitionRestart` 期間不餵任何 request（`:525`、`:536-552`），要等 level ≥ 0.05 或 2 秒才開新任務，下一句的前 50–100 ms 不會進辨識器（錄音檔不受影響）。可考慮在等待期先把 buffer 暫存一小段、新任務開起來時補餵。
- **F-S-6**　`StoreZipWriter.regularFiles`（`DiaryExportService.swift:663-664`）用 `fileURL.path.replacingOccurrences(of: directory.path + "/", with: "")` 算相對路徑；若 enumerator 回來的 path 以不同形式解析（`/private/var` 與 `/var`）會整條絕對路徑進 zip。目前兩端都來自同一個 `temporaryDirectory` URL 所以一致，但用 `pathComponents` 差集會更穩。
- **F-S-7**　`TravelTripDetailView.deleteTrip`（`:378-385`）`_ = try? TravelPhotoRemoval.removeTrip(...)` 後無條件 `dismiss()`：save 失敗（磁碟滿）時旅行其實還在，使用者卻看到「刪掉了」。地點卡的同類路徑（`TravelPlaceCardView.swift:596-605`）有 `showRemovalError`，這裡建議對齊。
- **F-S-8**　`TravelPlaceCardView.addPhoto`（`:607-654`）在主 context 插入帶 0.3–0.6 MB `imageData` 的 TravelPhoto 並 save，違反各檔頭「主 context 不碰 imageData」的鐵則（新增旅行走 TravelTripSaver 背景 actor，單張加照片沒有）。功能正確，只是主執行緒有一次 blob 落地的小卡頓；建議也交給 TravelTripSaver 類的 ModelActor。
- **F-S-9**　`TravelPlaceClustering.cluster`（`:109-110`）質心取算術平均，haversine 距離本身跨 ±180° 是對的，但質心會算到經度 0 附近（兩張相距 2 km 內、分跨換日線的照片 → 反向地理編碼到幾內亞灣）。檔頭已自承不處理；若要補，用「以第一張為基準做經度展開後再平均」即可。
- **F-S-10**　TravelShare 的 LWW 以各裝置牆鐘 `updatedAt` 仲裁（`TravelShareDiff.swift:87-89`，容差 1 ms）；時鐘差距大的兩台，慢的那台永遠輸。規格決策如此，但可在設定頁診斷卡顯示「本機時間與伺服器差 N 秒」提醒。
- **F-S-11**　`GrowthTrackingView.deleteRecords`（`:359-370`）在 `families.primary == nil` 時靜默 return（使用者按刪除沒有反應）、`try? modelContext.save()` 吞錯；成長新增／編輯 `save()`（`:1832`）同樣 `try?`。建議至少顯示儲存失敗提示。
- **F-S-12**　`DiaryThumbnailCache.prune(keepingKeys:)` 由 `DiaryListView.task`（`:91-95`）用 `allEntries`（全部小孩）算 key，正確；但 `TravelThumbnailCache.prune` 與 `TravelMemoryView.swift:140` 同理。兩者都在每次進頁掃一次目錄，100+ 篇時是 O(檔案數) 的 I/O，可改為每日一次。

---

## 逐項檢查

### 1. 錄音管線的檔案安全
- **期望**：每條停止路徑都是「removeTap → engine.stop → 釋放 AVAudioFile（flush moov）→ 重讀驗證三閘門 → 通過才入庫並刪暫存；不通過絕不刪」；tap closure 不直接持有 AVAudioFile；遲到的辨識回呼被世代號擋掉；`isNewUtterance` 對極端輸入不炸。
- **實際**：
  - 五條停止路徑（大圓停止鈕、5 分鐘上限 `tick`→`stopRecording`、`handleInterruption`、`handleEngineConfigurationChange`、`handleRouteChange(.oldDeviceUnavailable)`、`handleMediaServicesReset`）全部收斂到 `stopRecording()`（`DiaryRecorderService.swift:644-689`），順序固定：`removeTap`（`:653`）→ `engine.stop`（`:654`）→ `writerBox.file = nil`（`:655`）→ `DiaryAudioValidator.awaitValidatedRecording`（`:660`，100 ms 輪詢、上限 3 s）→ 通過才 `removeItem`（`:663`）、不過只 print 並保留（`:666`）→ `.finished`／`.finalizeFailed`。驗證器本身只讀不刪（`DiaryAudioValidator.swift:84-110`）。App 無 `audio` 背景模式（`Info.plist:48-51` 只有 remote-notification），進背景時系統中斷 → 同一路徑收尾，時長改用驗證器量到的實際音訊長度（`finalDuration`，`:606-609`），不會灌進背景時間。
  - tap 只捕獲 `DiaryTapWriterBox`／`DiaryRecognitionBox`／`service`（`:772-786`），不捕獲 AVAudioFile；`writerBox.file = nil` 時盒子是唯一持有者。`cancelRecording`（`:702-721`）同樣先關檔再刪，且 idle 時不碰 session。
  - 世代號：`startRecording`、`rotateRecognition`、`detachForTeardown` 各 `&+= 1`（`:439`、`:518`、`:745`），`handleRecognition` 以 `generation == recognitionGeneration && state == .recording` 守門（`:506`）。`stopRecording` 先讀 `partialText` 再 `detachForTeardown`，同步在 MainActor 上，遲到 hop 必被擋。
  - `isNewUtterance`（`:111-124`）：`previous` 空直接 false（無除零）；只有標點／空白的 incoming 在 `apply` 先 trim、空字串不覆蓋（`:133-135`）；極長句只是 `commonPrefix` O(n)。極端輸入會產生殘字重複（「今天」→「今」→「今天，今天去」），是文件明說「寧可多一個殘字」的取捨，不是 crash。
- **結論**：通過。`isFinishing` 期間取消鈕未停用與啟動失敗殘留見 F-S-1／F-S-3／F-S-4。

### 2. 日記隱私與匯出
- **期望**：日記文字／音檔／照片只在本機與同 Apple ID 私有庫；不進 `FamilySnapshotData`、不進 TravelShare、不進診斷／log；手寫 zip 格式正確、邊界明確拋錯；HTML 轉義；暫存會清；匯出大檔不把整本相簿讀進記憶體。
- **實際**：
  - `ModelStoreLayout.swift:39-55`：DiaryEntry 在主 store（私有庫鏡射）；`SnapshotSchema.swift` grep 不含任何 Diary／audio／photo 欄位（只有 `GrowthSnap` 與 travelShare 四欄）；`SnapshotMergeService.swift:1504` 與 `DuplicateFamilyMerge.swift:617/877` 只讀日記的 createdAt／updatedAt／數量或改 `child` 關係，不碰內容。匯出檔 `strippingTravelShare()`（`SnapshotSchema.swift:331-351`）把共享連結剝掉。Log 只印檔名（`DiaryRecorderService.swift:666`）。與 `PRIVACY_POLICY_1.17_DRAFT.md:24-30、81、86` 的承諾一致。
  - zip（`DiaryExportService.swift:579-848`）：local header／central directory／EOCD 欄位齊全，method 0、bit 11 UTF-8、CRC-32 table-driven 逐塊計算；單檔／偏移超過 UInt32 與條目數 ≥ 65535 都 `throw`（`:738-741`、`:787`）而不是寫出壞檔；`archive(directory:…to:)` 串流寫 FileHandle，失敗由 `FileHandleSink.error` 攔住再丟。測試以自寫 parser 驗 central directory、CRC、payload 一致（`DiaryExportServiceTests.swift:126-187`）。
  - HTML：所有使用者文字、檔名、心情都經 `escapeHTML`（`&<>"'`，`:557-563`），`<p class="text">` 內文與 `src` 屬性皆轉義，`lang` 來自 Locale；測試覆蓋 `<溜滑梯> &`。
  - 暫存：工作目錄 `DiaryExport-<uuid>/`，失敗整個刪（`:215-219`）；成功的 zip 由 `DiaryExportView.onDisappear → discardExportedZip`（`:106-110`、`:370-376`）與進頁 `removeStaleExports(keeping:)`（`:101-104`）清掉。
  - 記憶體：每篇一個臨時 `ModelContext` 讀 externalStorage blob、落檔即丟（`:128-146`、`:285-301`）；統計也逐篇算（`:151-161`）。
- **結論**：通過。路徑名長度／年份轉型見 F-Q-4，相對路徑計算見 F-S-6。

### 3. TravelShare 共享引擎
- **期望**：兩台同編的仲裁規則清楚、刪除與編輯衝突不會把別人的旅程蓋掉或複製；ModelActor 與主 context 的邊界只傳值型別；gateway 錯誤（配額、過大、衝突）有重試與回滾；安全測試宣稱的性質由程式保證。
- **實際**：
  - 仲裁：pull 端「刪除永遠贏、updatedAt 新者贏、相等算 inSync、schema 更高忽略」（`TravelShareDiff.swift:140-193`）；push 端以 `.ifServerRecordUnchanged` 帶上次 change tag（`TravelShareCodec.swift:180-191`、`Gateway:507`），衝突由 `arbitrate`（`Diff:220-232`）決定 applyServer／overwriteServer／alreadyInSync，照片只在雲端缺 asset 時重傳（`Engine:1175-1188`）。覆寫失敗（再次衝突）不 markPushed，下輪重推（`:1207-1210`）。同 UUID 不會重複；兩台各自建的旅行 UUID 不同、本來就是兩筆。刪除只推「本機刪除清單＋pendingDeletes」（`Diff:117-127`），「stamps 有、本機沒有、清單沒有」改重抓（`:128-132`、`Engine:1074-1081`），所有本機刪除入口（刪照片／地點／旅行、表單失敗撤回）都走 `TravelPhotoRemoval`（`TravelPhotoRemoval.swift:59、124、153`；呼叫端 `TravelTripDetailView.swift:360/368/383`、`TravelPlaceCardView.swift:585/599`、`TravelTripFormSheet.swift:1091`），grep 沒有繞過的 `context.delete`。
  - actor 邊界：`TravelShareModelActor` 只進出 `TravelShareLocalSnapshot`／`TravelSharePullPlan`／`ApplyResult`／`URL`／`String`（`TravelShareModelActor.swift:43-74、114-263、269-310`），imageData 只在臨時 context 讀寫；引擎對 Family 四欄的讀寫以 `@MainActor static func` 走 `mainContext`（`Engine:1387-1415`）；UI 只看 `TravelShareStatus.shared`。主 context 對已被背景刪掉的 model 以 `fetchCount` 先確認存在（`TravelPhotoRemoval.swift:160-173`）並用 `remoteDeletedIDs` 關頁（`TravelTripDetailView.swift:57-61`）。
  - gateway 錯誤：`limitExceeded` 對半拆批（`Gateway:475-489`）、`partialFailure` 逐筆拆成 saved／conflicts／failures（`:542-599`）、`quotaExceeded` 停止自動重試（`Engine:512-515、679`）、行動網路擋照片視為等待 Wi-Fi（`:1135-1140`）、`changeTokenExpired` 清 token 全量重抓（`:974-977、998-1005`）、`unavailableIDs` 讓 token 最多停 3 輪（`:1051-1057`）。staging 檔在成功／失敗都刪（`:1137、1142、1145`）。epoch＋家庭代碼在每個寫入點檢查（`checkCurrent`），作廢的 state 不落盤（`:1336-1339`）。
  - `TravelShareSafetyTests`（1,036 行）逐條對應 WP3 稽核項：記憶體模式停手、空 store 不推刪除而重抓、刪除走 ledger、換 zone 後離線刪除照推、待清單不刪重新加入後的同名 zone、非建立者不建 zone、purged zone 不自動重建、換 Apple ID 作廢 state、不可解碼記錄不當刪除等——都是行為斷言，且由程式對應段落支撐（逐一核對過 `Engine:242-245、500-503、1074-1081、379-408、836、544-557、534-538、1007-1014`）。
- **結論**：通過。`apply` 期間的 resetState 競爭見 F-Q-1、永久失敗的 asset 見 F-Q-2、90 天修剪見 F-Q-3。

### 4. 旅遊遷移、照片與地理
- **期望**：1.15→1.16 遷移中途失敗可重跑、不重複建旅行、不刪未落地的資料；刪照片與縮圖一致、快取有上限會清；EXIF optional 安全；地理編碼節流與離線；聚類在換日線／極地不炸。
- **實際**：
  - `LegacyTravelMigration.run`（`:417-503`）：Travel.store 記憶體模式或版圖不對直接 `.blocked`（`:428-435`）；以 `TravelTrip.id`＋UserDefaults ledger 去重（`:446-478`），save 成功後才記 ledger（`:474-477`）；刪主 store 舊列前先用 sqlite 數磁碟上的旅行列（`:484-489`），不足就不刪；刪除失敗只記錄、連續 5 次停止自動重試（`:436-442、494-501`）。`insert` 以 `fetchCount == 0` 守門、整趟同一次 save（`:621-696`）。測試覆蓋冪等、插入後 crash、ledger 防復活、記憶體模式不刪（`LegacyTravelMigrationTests.swift:369-483、581`）。
  - `TravelPhotoRemoval`（`:27-156`）在 delete 前算好替代封面、save 失敗 rollback 並丟出、成功才清縮圖 key 與記 ledger；`TravelThumbnailCache`（`:36-40`）NSCache `countLimit = 300`，磁碟層 `prune`／`remove(key:)`／`removeAll`，key 帶 updatedAt＋imageFetchedAt 讓 metadata-only 期間不寫「讀不到」標記（`TravelThumbnailLoader.swift:26-45`）；「刪除所有資料」連 Caches 一起清（`TravelThumbnailCache.swift:160-168`）。
  - `TravelPhotoMetadata.extract`（`:62-115`）全程 optional 鏈、`doubleValue` 過濾非有限值、座標範圍與 (0,0) 檢查、空字串日期擋掉（`:120-126`）。
  - `TravelGeocoder`（`:121-191`）一次一請求、≥0.6 s 節流、3 位小數快取、失敗不快取；座標越界先丟 `invalidCoordinate`；離線由呼叫端把狀態標 `failed`，`TravelMemoryView.swift:168-199` 之後重試並 bump updatedAt。
  - `TravelPlaceClustering`（`:53-135`）haversine 跨換日線距離正確（`sin(dλ/2)` 吃 359.8° 仍得小值）、極地 `cos(φ)=0` 退化為純緯差，不會除零；`clusters.sort` 對重複 id 用 `uniquingKeysWith`，不 trap。質心算術平均跨 ±180° 會偏，見 F-S-9。
- **結論**：通過。

### 5. 成長紀錄與 WHO 計算
- **期望**：年齡 < 0、> 表尾、未設生日／性別、L=0、資料表缺列、未來日期都回 nil 或安全處理；圖表在 0／1 筆資料時軸範圍合法；GrowthRecord 進快照欄位無明顯缺漏。
- **實際**：
  - `GrowthStandardsService.interpolatedLMS`（`:127-152`）`ageDays >= 0`、小於首列或大於末列回 nil，二分搜尋 `lo ≥ 1` 才取 `rows[lo-1]`；體重 10 歲後 `wt` 為 null → `lms(for:)` nil → nil（表尾 6938.04 天，`who_lms_*.json` 2,025 列已實際讀取確認）。`zScore`（`:168-173`）L=0 走 log 分支；`percentile` 先擋 `value > 0`。`inverseStandardNormalCDF` 有 `precondition(p∈(0,1))`，唯一呼叫端用固定 [3,15,50,85,97]（`:189`、`GrowthTrackingView.swift:1043`），不可能傳 0／100。
  - 未設性別／生日：`GrowthRecord.ageDays(birthDate:)` 負數回 nil（`:55-63`）；`GrowthTrackingView` 百分位 `guard let gender, let birthDate, let latest, let ageDays`（`:876-880`）、參考帶 `guard usesAgeAxis, let gender`（`:1041`）、早於生日的紀錄不畫（`:995-1004`）並在存檔時擋下（`:1769-1773`）。`Gender` 只有 male／female（`Enums.swift:11-13`），未知 raw 讀成 nil 而不是誤用男生表。
  - 軸範圍：`xDomain` 無資料回 `0...1`，有資料時 `max(0, lo-pad)...(hi+pad)` 且 pad ≥ 0.25（`:1027-1032`），單筆也是合法 ClosedRange；`yDomain` 同理（`:1051-1056`）。
  - 快照：`GrowthSnap`（`SnapshotSchema.swift:296-303`）帶 id／date／heightCm／weightKg／note／updatedAt，匯出時過濾非有限值（`:487-494`）；刪除先寫 `Tombstone(kind: .growth)` 再刪（`GrowthTrackingView.swift:363-366`）。缺 `createdAt` 但合併只靠 updatedAt，不算缺漏（合併規則由區塊 A 審）。
- **結論**：通過。靜默吞錯見 F-S-11。

---

## 測試品質

- 整體：上列測試幾乎都是行為斷言，沒有 `XCTAssertTrue(true)` 類恆真斷言（grep 無命中）。真錄音 integration 在沒有麥克風時 `XCTSkip`，有裝置時會驗 moov／可播放／時長（`DiaryAudioValidatorTests.swift:188-219`、`DiaryRecorderServiceTests.swift:498-531`）。zip 測試自帶 parser 驗 central directory／CRC／payload；TravelShare 測試用 FakeTravelShareGateway 模擬 conflicts、limitExceeded、zone 消失、purged、帳號切換，並直接檢查 state 檔與 Travel.store。
- 掃原始碼子字串的測試：`TravelShareSafetyTests.testLocalDeletionClearsTheFamilyCodeBeforeDeletingTravelData`、`testTripDeletionPathsGoThroughTheLedger`（`:1005-1024`）與 `TravelShareUITextTests` 讀 `.swift` 原文比對字串。它們能擋住「有人把刪旅行改回 `modelContext.delete(trip)`」這種回歸，但重新命名變數就會誤報／漏報，屬於脆弱守門，不是行為測試。
- 最該補的 3 個情境：
  1. **錄音收尾「驗不過 → 不刪原檔 → `.finalizeFailed`」的端到端測試**：目前只在驗證器層測「逾時保留檔案」（`DiaryAudioValidatorTests.swift:149`），`stopRecording` 這條路徑沒有注入點讓驗證器失敗，等於 1.11 blocker 的核心承諾沒有服務層測試。建議給 `DiaryRecorderService` 一個可注入的 validator closure。
  2. **`resetState`／`wipeSharedZoneIfOwner` 落在 `modelActor.apply` 進行中**（F-Q-1）：現有 `testResetStateDuringPullAbortsCycleWithoutPushingDeletes`（`TravelShareEngineTests.swift:1058`）只覆蓋 apply 之前中止；需要在 apply 內部掛 hook 驗證「本機清空後不得有雲端記錄落地」。
  3. **單張 asset 永久下載失敗**（F-Q-2）：`testPullKeepsPendingDownloadWhenAssetFetchFails`（`:340`）只驗「保留到下輪」，沒有驗連續多輪的行為與 `pendingDownloadCount` 是否會歸零。

---

## 讀過的檔案與行數範圍

全文閱讀：
- `KidHabitTracker/Services/DiaryRecorderService.swift` 1-958
- `KidHabitTracker/Services/DiaryAudioValidator.swift` 1-126
- `KidHabitTracker/Services/DiaryExportService.swift` 1-863
- `KidHabitTracker/Models/DiaryEntry.swift` 1-103
- `KidHabitTracker/Services/ModelStoreLayout.swift` 1-137
- `KidHabitTracker/Services/TravelShare/TravelShareEngine.swift` 1-1416
- `KidHabitTracker/Services/TravelShare/TravelShareGateway.swift` 1-817
- `KidHabitTracker/Services/TravelShare/TravelShareCodec.swift` 1-460
- `KidHabitTracker/Services/TravelShare/TravelShareModelActor.swift` 1-335
- `KidHabitTracker/Services/TravelShare/TravelShareTypes.swift` 1-334
- `KidHabitTracker/Services/TravelShare/TravelShareDiff.swift` 1-260
- `KidHabitTracker/Services/TravelShare/TravelShareState.swift` 1-226
- `KidHabitTracker/Services/LegacyTravelMigration.swift` 1-697
- `KidHabitTracker/Services/TravelTripSaver.swift` 1-95、`TravelDraftEditing.swift` 1-39、`TravelCoverResolver.swift` 1-51、`TravelGeocoder.swift` 1-191、`TravelPhotoRemoval.swift` 1-229、`TravelThumbnailCache.swift` 1-168、`TravelPhotoMetadata.swift` 1-194、`TravelImportService.swift` 1-237、`TravelPlaceClustering.swift` 1-174
- `KidHabitTracker/Models/TravelTrip.swift` 1-141、`TravelPlace.swift` 1-164、`TravelPhoto.swift` 1-55
- `KidHabitTracker/Services/GrowthStandardsService.swift` 1-274、`Models/GrowthRecord.swift` 1-64
- `KidHabitTracker/Resources/GrowthStandards/who_lms_boys.json`、`who_lms_girls.json`（以 python 讀結構：2,025 列、0–6938.04 天、wt 10 歲後為 null）

部分閱讀（含 grep 定位）：
- `Views/Child/DiaryRecordView.swift` 20-160、236-270、405-470；`DiaryComposeView.swift` 150-200、276-312、370-480；`DiaryListView.swift` 55-100、340-505；`DiaryDetailView.swift` 280-330 與結構 grep
- `Views/Parent/DiaryExportView.swift` 95-112、278-380
- `Services/SnapshotSchema.swift` 296-312、482-498 與 Diary／Travel／Growth 關鍵字 grep
- `Views/Parent/GrowthTrackingView.swift` 355-372、870-905、990-1065、1760-1835 與範圍／百分位／刪除 grep；`Models/Enums.swift` 8-30；`Models/UserProfile.swift` 關係與 birthDate／gender grep
- `Views/Parent/Travel/TravelTripDetailView.swift` 50-70、350-390；`TravelPlaceCardView.swift` 596-660；`TravelTripFormSheet.swift` 1015-1100；`TravelThumbnailLoader.swift` 20-60；`TravelMemoryView.swift` 與其他 Travel views 以 updatedAt／geocode／save／poke grep
- `Views/Parent/SettingsView.swift` 1655-1720 與 wipe／reset grep；`App/ContentView.swift`／`KidHabitTrackerApp.swift` 接線 grep；`Info.plist` 45-56；`project.yml` 95-102
- `PRIVACY_POLICY_1.17_DRAFT.md` 隱私承諾相關行（18-48、80-87、104-116）
- 測試：`KidHabitTrackerTests/` 31 個相關檔案的 `func test` 清單；細讀 `TravelShareSafetyTests.swift` 245-330、1005-1036，`DiaryExportServiceTests.swift` 126-235、614-629，`DiaryRecorderServiceTests.swift` 498-560，`DiaryAudioValidatorTests.swift` 188-219，`GrowthStandardsTests.swift` 87-170，`LegacyTravelMigrationTests.swift` 369-483，`FakeTravelShareGateway.swift` 介面 grep
