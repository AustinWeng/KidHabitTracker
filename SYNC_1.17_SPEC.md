# 1.17 跨 Apple ID 雙向同步規格（定稿）

> 2026-09-19 定稿。依據：SYNC_1.17_DECISION.md（方案比較與建議）、workflow wf_c5da971c-e8a 的設計 B 與三位評審全文、FAMILY_DELETE_1.16_SPEC.md、TRAVEL_SHARE_1.16_SPEC.md、TWO_PHONE_TEST_1.16.md、Austin 2026-09-19 的決定，以及兩位審查員（data-safety、implementability）對草稿的審查。
>
> **行號慣例：** 本文引用的程式碼行號，除非另外註明，一律以 commit a407232 為準。分支 claude/1.17 目前的 HEAD 是 32b13b1，其中 3d55e5b（第 2 個 PR，同步前置）改了 CloudKitSyncService.swift、SettingsView.swift，並新增 FamilyUploadStatus.swift；這兩個既有檔案在 HEAD 的行號比 a407232 晚約 8 到 18 行（例如 deleteChild 在 a407232 是 SettingsView.swift:2018，在 HEAD 是 :2036）。註明「HEAD:」的指 32b13b1。「aa536eb:」指 1.13，「78dae68:」指 1.7.x 那一代的寫回程式。
>
> **Austin 2026-09-19 已確認：** §5.4 刪小孩延遲一天（24 小時）發布——採用；§3.4 核准短碼——**不做**；§6.3 單向期間只存在成員裝置上的小孩——照建議，留在那台、不同步，並提示可先匯出日記。

---

## 0. 決策摘要

1. **路線。** 1.17 做縮小範圍的 B：每位成員寫一筆自己建立的 FamilyMember 記錄，建立者 Apple ID 的 1.17 裝置合併後發布到 family-<code>。整套放在遠端開關後面，預設關閉；C（CKShare）不排時程。不動主容器 schema，FamilySync 不加索引。
2. **成員權限。** 成員除了「刪除整個家庭」以外什麼都能做，本規格沒有任何限制成員的機制。保險只有事後型的：建立者裝置保留可復原的刪除紀錄與逐筆刪除快照（§5.3）、接收端既有的兩段式刪小孩確認卡（§5.2）、以及 Austin 已確認採用的刪小孩 24 小時發布延遲（§5.4）。1.13 看到小孩刪除標記會串聯硬刪，日記救不回來，這是 B 上線後唯一無法完全緩解的風險（§5.5）。
3. **單向期間的舊修改。** 成員第一次啟用雙向時，在成員裝置上全螢幕列出（要家長 PIN），1.17 預設捨棄、不補送，捨棄前自動備份。捨棄只擋「捨棄當下那一版」，之後對同一個實體的新修改照常送出（§6，審查後改寫）。
4. **星星。** 改成有固定 id 的加扣星事件，建立者只套用一次，已套用 id 記在 family-<code> 的 `extAppliedStarEvents`。上傳的星星值一律等於「這一輪伺服器記錄解碼出來的 canonical 值＋這一輪新套用事件的總和」，絕不拿合併後的本機值當基準（§4.3、§4.4，審查兩位都指出的 must）。全勤獎勵改成「某天金額」的暫存器，不再用會相撞的固定 id（§4.2）。
5. **開關。** 遠端開關記錄 appconfig-v1 由 Austin 預先建立並驗證 creatorUserRecordID（先把 `__defaultOwner__` 換成實名再比對）。全家是否處於雙向，以建立者寫在 family-<code> 上的 `extSyncState` 為準，換世代只看 AppConfig 的 `generation`，不看各裝置自己觀察到的切換（§7）。
6. **最大的風險**（依嚴重度）：(a) 1.13 裝置收到成員發起的刪小孩會硬刪、日記無法復原；(b) 星星事件模型的正確性，要靠「以使用者動作為標準答案」的性質測試守住（§11.2）；(c) CloudKitSyncService 目前無法做行為測試，第 3 個 PR 必須先加雲端介面抽象（FamilyCloudGateway）。
7. **下一步。** 第 2 個 PR（同步前置）已在分支上提交為 3d55e5b。同步鏈接下來是：先量 FSXLS3UC5F 的 dataJSON 實際大小、做階段 0 的 Development 權限驗證（不是 PR），然後第一個要實作的 PR 是**第 3 個 PR「雲端介面抽象＋開關＋擴充欄位基礎」**。介面雙風格（第 1 個 PR）和同步鏈互不相依，可以平行做。階段 0 用 Console 能驗的部分已在 2026-09-19 完成（附錄 B），剩第 4、7 件要用模擬器與探測 App。

---

## 0.1 審查修正紀錄

收到 2 位審查：data-safety（以下簡稱 DS）與 implementability（簡稱 IM）。兩位對同一問題的意見合併成一條。每條註明是否採用、改在哪裡、理由。凡是審查員引用的程式碼，定稿前都已抽查，下表「查證」欄寫的是實際看到的內容。

### 採用（must）

| # | 來源 | 問題 | 處理 | 查證與理由 |
|---|---|---|---|---|
| M1 | DS-1、IM-1 | 草稿 I2 寫「V_{k-1} 經 mergeRemote 之後的值」當星星基準，建立者自己 outbox 的事件會加兩次 | 採用。§3.2 步驟 5、§4.3、§4.4 I2 改為：基準＝這一輪 serverRecord 解碼、尚未合併的 dataJSON 裡每個小孩的星星值；永遠不讀合併後的本機 store。加測試「建立者本機加 5 顆後立刻同步，canonical 只多 5 顆」 | PointsService.swift:45-48 加星時同時設 starsUpdatedAt＝Date()；SnapshotMergeService.swift:678-680 星星群組以時鐘最後寫入者勝、同分保留本機。兩者合起來，mergeRemote 之後本機值已含 outbox 事件，確實會重複 |
| M2 | DS-2、IM-11 | 成員新建、canonical 還沒有的小孩，星星群組沒有被中和，整組收下後再套用事件，重複加星 | 採用。§3.2 (g)：canonical 沒有的小孩一律中和成 0／0／distantPast；建立者本機 PendingChildDeletions 裡的小孩，中和成建立者本機值。性質測試加「成員新建小孩後加星」 | 草稿只寫「換成建立者本機的值」，新小孩沒有本機值可換 |
| M3 | DS-3、IM-2 | 全勤獎勵 `bonus:<child>:<day>`、`bonusadj:…:<新金額>` 同一天合法重複出現，第二次被 id 去重吞掉 | 採用，改成「某天金額暫存器」（§4.2）。**不採用 IM 建議的「從 bonusHistory 算當天序號」**，也不採用「每次隨機 UUID」，理由見右 | 查證：關掉全勤會呼叫 revokeOrAdjustTodayBonus、打開會再呼叫 checkDailyBonus（SettingsView.swift:1088、:1095；HEAD:1106、:1113），撤銷時 lastDailyBonusDate 設 nil（PointsService.swift:128），同一天可以再發。**序號法不可行**：removeBonusAward 會把當天那筆從 bonusHistory 刪掉（StreakRecord.swift:86-93），updateBonusAward 也是先刪再加（:96-99），所以「當天第幾次」數出來會重複。**隨機 UUID** 會讓兩台裝置同一天各發一次的全勤變成真的發兩次。暫存器法同時解決兩者 |
| M4 | IM-3 | 性質測試用事件 id 當標準答案，id 相撞時照樣通過 | 採用。§11.2 改為每個使用者動作另記「預期 δ」（這個動作在 1.16 單機上會讓星星變多少）當標準答案；模擬器直接呼叫正式的 StarEventLedger 與 SnapshotMergeService.merge | 測試不能拿被測的東西當標準答案 |
| M5 | DS-4、IM-4 | DiscardedEntityIds 是永久黑名單，收了共用實體與小孩 id，之後的合法修改永遠送不出去 | 採用，合併兩位的修法（§6.2）：共用實體（這台改過、這台刪掉的）不列名單，靠 canonicalWins 對齊就夠；只有「只有這台有」的實體列入，而且存成 (id, kind, 捨棄時的 updatedAt)，只擋 updatedAt 不晚於那一版的內容；星星不寫 id；「這台刪掉的」同時從 Family.tombstones 移除本機標記 | ChildSnap 巢狀包著 assignments 與 growthRecords（SnapshotMergeService.swift:319-330 在子樹內合併），排除小孩 id 等於排除整棵子樹；Family.tombstones 合併取聯集（:99-103），本機標記不移除就會一直存在 |
| M6 | IM-5 | 排程器每台自產的今日 pending 實例會被判成「只有這台有」而永久捨棄；canonicalWins 和「apply 永不刪實例」衝突 | 採用（§6.1、§6.2）：比對排除排程器產生、狀態仍是 pending 的實例，以及成就、連續天數等衍生資料；實例一律不刪，只把狀態欄位退回 canonical 對應實例的值 | TaskSchedulerService.swift:13-70 每台用新 UUID 建今日實例、跨裝置靠 mergeRank 與 id 去重；SnapshotMergeService.swift:1124 註明 apply 永不刪 TaskInstance |
| M7 | IM-6 | 讀自己建立的記錄時 creatorUserRecordID 是 `__defaultOwner__`，直接比對寫死的實名會讓 Austin 自己的裝置永遠判定開關關閉 | 採用。§2.4、§7.2：所有伺服器填的身分欄位先經 AppleIDRelation.resolvedName 解析；拿不到這台的 userRecordName 時，開關視為關閉，成員記錄只略過這一輪 | a407232:CloudKitSyncService.swift:733-738 的 pinCreator 已經這樣處理 |
| M8 | IM-7 | 「App Store build 不編入除錯覆寫」編譯期做不到：TestFlight 與 App Store 是同一個 Release 執行檔 | 採用。§7.3：改成執行期用 AppTransaction.shared 的 environment（.sandbox 或 .xcode）判斷，並加 userRecordName 允許名單 | repo 裡沒有任何 AppTransaction 或 appStoreReceiptURL 的使用；專案只有 Debug 與 Release 兩組態 |
| M9 | IM-8 | CloudKitSyncService 沒有可替換的雲端介面，規格列的行為測試寫不出來；CKRecord 不是 Sendable | 採用。第 3 個 PR 先加 FamilyCloudGateway（Sendable）、DTO 與 FakeFamilyCloudGateway（§11.1、§12）；放寬「既有測試不改任何斷言」為「行為等價、文字斷言語意照舊」 | a407232:CloudKitSyncService.swift:71-76 的 container 與 publicDB 是 private lazy；旅行共享已有 TravelShareGateway 的先例 |
| M10 | IM-9 | 階段 0 用 cktool import-schema 可能動到 Development 的救援資料 | 採用。§10.4 步驟 1 改為首選 Console 手動新增；用 cktool 時必須以完整 export 為底稿、只加不刪、先 validate-schema 存差異紀錄，由 Austin 親自確認 | Development 私有庫存著 4EE7QP 的救援資料 |
| M11 | DS-5、IM（should）§6.4 | 捨棄清單只在 UserDefaults，同一個成員 Apple ID 的第二台讀不到，會把第一台捨棄的內容送出 | 採用。§2.4 FamilyMember 新增 `discardedJSON` 與 `activation` 欄位，同 Apple ID 各台取聯集；選定的 recordName 也由記錄本身決定（第二台先查自己 Apple ID 的記錄） | — |
| M12 | DS-6 | 重算放在 §6 檢視之前，還沒啟用的成員星星每輪被靜默覆蓋；啟用前是否記錄事件沒寫 | 採用。§4.2、§4.3、§6：事件記錄與重算只在「這台已啟用（activatedAt 存在）而且 epoch＝extEpoch」後生效；啟用那一刻清空 outbox；未啟用的成員星星完全維持 1.16 行為 | — |
| M13 | DS-7 | 矩陣「1.13／1.16 建立者＋1.17 成員、開關開」寫成員照寫記錄、§6 延後，違反決定 3 | 採用。§8：沒有 extEpoch 或名單時，成員不寫記錄、不記事件，只顯示等待說明；名單出現後才進 §6 | 和草稿 §3.1 步驟 5 自相矛盾 |
| M14 | DS-8、IM（should）generation | 開關由各裝置自行判斷，同 Apple ID 兩台可能一開一關；離線再上線會各自換 epoch | 採用（§7.3）：AppConfig 加 `generation`；建立者把生效中的狀態與世代寫進 family-<code> 的 `extSyncState`，全家照這個走；只有 generation 變大才換 epoch。另外 1.17 只要記錄上有 extEpoch，寫入時一律維護 extDataHash 與 extStarsWritten。**DS 建議的「不論開關都一律記錄事件」不採用**，理由見「不採用」表 | — |
| M15 | DS-9、IM-10 | 衝突重試時步驟 4 已改本機，重做時偵測不到刪除，刪除紀錄與 vault 遺失；已保留或已復原的實體每輪被重判為新刪除 | 採用（§3.2 (h)、§5.3）：刪除偵測和「這一輪開始前的本機快照」比對，結果寫進本機持久的待發布日誌，每次寫入嘗試都併進 ext，寫入成功才清；新刪除要同時符合「標記會真的殺掉建立者本機實體」與「(id, kind, deletedAt) 沒有被決定過」 | a407232:SnapshotMergeService.swift:1077-1096 mergeRemote 立即 apply 並存檔；CloudKitSyncService.swift:344-351 衝突重做 |
| M16 | DS-10 | 「等家長確認」與「略過」的事件沒有資料位置，被略過的事件一直留在成員 outbox 與畫面上 | 採用（§2.3、§4.6）：新增 `extDecidedStarEvents`（id＋applied/skipped）；建立者各台保留本機 A 鏡像，ext 遺失時先聯集還原；確認卡預設［略過］並註明「可能已經套用過」；重算不把 ep≠extEpoch 的事件算進顯示值 | — |

### 採用（should）

| # | 來源 | 問題 | 處理 |
|---|---|---|---|
| S1 | DS-11 | 保留或復原後，成員舊記錄上的標記又被判成新刪除 | 併入 M15 |
| S2 | DS-12、IM-12 | 「成員自己後悔可用『保留』撤回」沒有程式碼支持 | 採用。刪掉這句，改成「請建立者在『最近刪除』撤銷」（§5.4）。查證：deleteChild 在發起端是 appendTombstone 後直接 modelContext.delete（SettingsView.swift:2021-2022；HEAD:2039-2040），發起端沒有兩段式卡片 |
| S3 | DS-13 | 上傳快照的 starsUpdatedAt 沒有前推，舊版裝置永遠不採用套用後的值 | 採用。V_k≠V_{k-1} 時，上傳與本機寫回都用 max(now, 舊時鐘＋1 秒)（§4.3） |
| S4 | DS-14、DS-23 | 建立者 Apple ID 上 1.16 裝置的星星變動，經鏡射被 1.17 重算蓋掉而偵測不到；建立者 outbox 只在本機 | 採用但修改做法：DS 建議「立刻轉成 legacy 事件」，會和同 Apple ID 的另一台 1.17 經鏡射帶來、還沒發布的星星衝突而重複加星。所以改成：無法解釋的本機星星差異先保留不覆蓋、等一個寬限期，寬限後仍無法解釋才出確認卡（§4.8）。清除或離開前先同步發布 outbox（§3.5） |
| S5 | DS-15 | 任務核准用 instanceId 當 src，跨裝置重複實例會變成真的重複加星 | 採用。src 改為 `asg:<assignmentId>:<日>:award`。查證：補救任務不走 awardPoints，而是 redeemPenalty（HEAD:ApprovalQueueView.swift:220-228），所以補救只用 `pen:<penaltyId>:makeup` |
| S6 | DS-16 | 60 天時效擋住整筆記錄，連事件也擋 | 採用。時效只套用在 dataJSON；成員記錄超過 30 天且仍有未決事件時強制重寫一次（§3.1、§3.2 (d)） |
| S7 | DS-17 | 時鐘夾限只夾上界、A 修剪與容量縮減破壞 I3 | 採用。事件記錄時 `at` 夾到 now＋1 天；年齡改用建立者第一次看到這筆事件的伺服器 modificationDate；A 上限到了停止接受新事件並提示，不修剪 90 天內的 id；縮短保留期時接受窗口同步縮短（§2.3、§4.4 I3） |
| S8 | DS-18 | 確認卡、vault 復原、匯入帶來的星星不是事件，下一輪被重算蓋掉 | 採用。所有人為調整都轉成事件：`adj:<uuid>`、`restore:<childId>:<vaultRef>`、`import:<uuid>`（§4.2） |
| S9 | DS-19、IM-20 | idle 與「內容沒變不寫」沒有可實作的定義；exportedAt 每次都不同；canonical 一變每位成員都重寫 300 KB | 採用，合併兩位：「有本機變更」＝mergeRemote(canonical) 回傳的 hasLocalOnlyContent 為真，或有未決事件，或有排除星星群組與時間戳後的內容差異；雜湊去掉 exportedAt，寫進記錄並和記錄上目前的值比（§3.1 步驟 6、7） |
| S10 | DS-20 | 只看釘選值，和記錄目前的 creatorUserRecordID 不一致時沒有人合併 | 採用。建立者路線要求 pinned＝自己而且 family-<code>.creatorUserRecordID（解析後）＝自己；不一致就停止雙向並顯示診斷（§2.2） |
| S11 | DS-21 | vault「30 天或 20 份」會提早輪替掉仍顯示［復原］的資料 | 採用。vault 改成以刪除為單位、只存被刪實體與相依資料、保留 30 天；vault 不在時［復原］反灰並說明（§5.3） |
| S12 | DS-22 | 開關關閉後成員畫面留著含待套用事件的「虛的星星」 | 採用。關閉時成員先把本機星星還原成最後讀到的 canonical 值，並顯示「有 N 筆星星變動暫停傳回」（§7.3） |
| S13 | IM-13 | Swift 6 隔離與 outbox 原子性沒寫 | 採用。PointsService 與 StarEventRecorder 標 @MainActor；outbox 在同一個主執行緒區段同步寫入並 fsync，失敗就不改星星；重算只在本機 store 存檔成功後執行（§4.2） |
| S14 | IM-14 | 關閉後再開啟若建立者沒看到切換就不會換 epoch；成員不會重跑 §6 | 併入 M14，並加 §6.5「換世代時的簡短檢視」 |
| S15 | IM-15 | 同 Apple ID 第二台不知道選定的 recordName | 併入 M11 |
| S16 | IM-16 | 每輪在主執行緒逐筆解碼、每位成員各 mergeRemote 一次，會卡頓 | 採用（§3.2 效能）。例外：刪除偵測仍然逐位成員保留結果 |
| S17 | IM-17 | PR 估計偏低、第 6 個 PR 太大 | 採用。PR 3 加 2 到 3 天、PR 6 拆成 6a／6b、canonicalWins 加 2 天、§6 全螢幕畫面放 PR 5；合計改為約 33 到 45 個工作天（§12） |
| S18 | IM-18 | dataJSON 實際大小沒量過 | 採用。PR 3 開工前用唯讀方式量（§2.3、§12） |
| S19 | IM-19 | 三機實測主線缺高風險情境 | 採用（§11.3 主線 13 到 18） |

### 採用（nit）

| # | 來源 | 處理 |
|---|---|---|
| N1 | DS-24 | §8 補「1.12 以前」列。查證：78dae68:CloudKitSyncService.swift:250-259 的 saveOverwriting 在 serverRecordChanged 時把自己的 allKeys 複製到伺服器記錄再存，ext* 保留，但 dataJSON 是舊格式，星星與標記會被整組蓋掉，由 §4.7 偵測。更正引用：1.13 的四個 key 在 aa536eb:CloudKitSyncService.swift:236-239（:235 是 `let record =`）；TravelShareEngine 的正確路徑是 Services/TravelShare/TravelShareEngine.swift:76 |
| N2 | DS-25 | 背景推播觸發的同步，前面也要檢查開關快取是否超過 1 小時（§7.3），runbook 註明最長等待時間 |
| N3 | DS-26 | absorbedTag 只寫給這一輪真的合併過的 active 成員（§3.2 步驟 6） |
| N4 | IM-21 | UUIDv5 用 CryptoKit 的 Insecure.SHA1 自己實作並附標準測試向量；同一個 id 以第一個被套用的 δ 為準（§4.2） |
| N5 | IM-22 | 成員路線新增獨立狀態「已送出，等建立家庭的手機合併」，不從 performSync 回傳值推斷（§3.1） |
| N6 | IM-23 | FamilyRecordExtras 的單元測試註明「只驗本機編解碼，伺服器行為以階段 0 為準」（§11.1） |
| N7 | IM-24 | userRecordName 在 App 生命週期內快取，收到 CKAccountChanged 清掉（§2.2） |
| N8 | IM missing | 階段 0 加驗：FamilyMember 沒有 `_world` 讀取時，CKQuerySubscription 與 familyCode 查詢是否正常；Production 的自訂安全角色成員不會隨 schema 部署帶過去，要另外指派（§10.1 第 7、8 件）。階段 0 後改用 Console 開發者模式建立，不設自訂角色（§7.2） |

### 不採用或部分不採用

| 來源 | 建議 | 決定與理由 |
|---|---|---|
| IM-2 | 全勤獎勵 src 用「當天第幾次」序號 | 不採用。removeBonusAward 會刪掉當天那筆（StreakRecord.swift:86-93），序號會重複，問題沒解決。改用暫存器（M3） |
| IM-2 | 全勤獎勵每次用隨機 UUID | 不採用。兩台裝置同一天各自發全勤時會變成真的發兩次；今天這種重複靠最後寫入者勝碰巧蓋掉，改成加法後會浮現 |
| DS-3 | 全勤改成本機遞增序號 `bonus:<child>:<day>:<seq>` | 不採用，理由同上（跨裝置重複發放）。採用 DS 提的另一個選項「暫存器」 |
| DS-8 (b) | 1.17 不論開關狀態，只要記錄上有 extEpoch 就一律記錄事件 | 部分不採用。維護 extDataHash 與 extStarsWritten 採用；「開關關閉也記錄事件」不採用，因為它和 M12（未啟用不記事件）衝突，而且關閉期間星星回到 1.16 的最後寫入者勝，事件的效果本來就不確定，重開時一律走換世代流程（§7.3）。DS-8 擔心的「同 Apple ID 兩台一開一關」改由 extSyncState 全家一致來解決 |
| DS-14 | 無法解釋的星星差額立刻轉成 `legacy:<uuid>` 事件 | 修改後採用（S4）。立刻轉換會把同 Apple ID 另一台 1.17 經鏡射帶來、尚未發布的事件效果再算一次，改成寬限期後出確認卡 |
| DS-5 | 「或者規定每台都各自跑完整 §6 才能寫」 | 不採用這個替代案，採用同一條的主案（捨棄清單寫進成員記錄）。每台各跑一次會讓家長對同一批修改被問多次 |
| IM-7 | 除錯覆寫只靠 AppTransaction 判斷 | 補強後採用：再加 userRecordName 允許名單，防止 sandbox 判斷在未來 iOS 行為改變時失效 |
| DS-9 | 「刪除偵測和本輪開始前快照比」或「持久日誌」二擇一 | 兩者都做：比對基準用本輪開始前快照，結果寫進持久日誌。前者保證偵測正確，後者保證 App 被殺掉時不遺失 |

---

## 0.2 發布範圍（Austin 2026-09-20 決定）

**1.17 介面與同步一起出**，不先出介面版。也就是說，雙風格（糖果貼紙／清爽繪本／經典簡約）、選人頁分排修正、同步前置，以及本規格的跨 Apple ID 雙向同步，全部在同一個版本送審。

- 時程：同步約 31 到 43 個工作天（§12），介面剩第 2、5 批與全矩陣截圖。關鍵路徑是同步，介面批次穿插進行。
- 送審前必做：App Store 商店截圖三語共 27 張**全部重拍**（介面改版後，舊截圖與實際畫面對不上）、What's New 三語、§11.3 的三機實測。
- 另一個選項「先出介面版、同步留 1.18」已評估後不採用。

---

## 1. 目標與非目標

### 1.1 目標

讓不同 Apple ID 的家長（以及用自己 Apple ID 的小孩 iPad）在 1.17 上做的修改，能傳回建立家庭的那個 Apple ID，再由建立者裝置發布給全家。整套機制放在遠端開關後面，預設關閉。等 1.17 普及之後，Austin 再從遠端打開，不用重新送審。

### 1.2 Austin 2026-09-19 的決定（本規格必須照做）

1. **路線採縮小範圍的 B。**
   - 每位成員各寫一筆自己建立的成員記錄。
   - 建立者 Apple ID 的 1.17 裝置讀取這些記錄、合併後發布到 family-<code>。
   - 整套機制放在遠端開關後面，預設關閉，等 1.17 普及再遠端打開。
   - C（CKShare 共享 zone）不排時程。
2. **成員權限：除了「刪除整個家庭」以外都可以做。**
   - 成員可以刪小孩、任務、獎勵、等級、成長紀錄與約定紀錄，也可以做所有新增和修改。
   - 本規格不設計任何「限制成員」的權限機制。
   - 不限制權限的保險：建立者裝置保留可復原的刪除紀錄（§5.3）；接收端 1.16 以上既有的兩段式刪小孩確認卡照舊（§5.2）；刪小孩發布前的延遲（§5.4，Austin 已確認採用）。
   - 1.13 客戶端看到小孩刪除標記會串聯硬刪，這個已知風險和處理方式寫在 §5.5。
3. **成員在單向期間做了、一直沒傳回去的舊修改：**
   - 啟用雙向時，在成員裝置上列出這些修改給家長看。
   - 1.17 預設捨棄，不補送。
   - 一定要明確告知，不能靜默捨棄（§6）。
4. **介面：** 同時支援「糖果貼紙」與「清爽繪本」兩種設計風格，規格在 DESIGN_1.17_STYLES.md（32b13b1），不在本文範圍，只在 §12 列為第 1 個 PR。

### 1.3 沿用 SYNC_1.17_DECISION.md 的建議

- **星星改成事件。** 每次加扣星都是一筆有 id 的事件，建立者只套用一次。已套用的 id 記在 family-<code> 的新欄位（§4）。不用設計 B 原本的吸收帳本，因為那個公式會重複加星（DECISION §七.1 的反例）。
- **不做成員之間互傳。** 只有一條路：成員寫給建立者，建立者再發布給全家。
- **寫哪一筆記錄，看釘住的建立者 Apple ID 決定。** 用 FamilyCreatorPin（FamilyMembership.swift:120-143），不看 familyRole；並且要和記錄目前的建立者一致（§2.2）。
- **已知成員用 recordID 直接讀，新成員靠查詢發現。** 查詢只用 FamilyMember.familyCode 的 QUERYABLE 索引，FamilySync 不加任何索引（稽核 A2）。
- **遠端開關要防冒名。** 讀取時驗證 creatorUserRecordID（§7）。
- **不動主容器（私有庫鏡射）的 schema。** 不新增 SwiftData model，也不新增或更改任何 @Model 欄位。
- **合併前要過一組關卡：**
  - 60 天時效（只對 dataJSON）；
  - 時鐘夾限；
  - 剝除旅行共享的四個欄位；
  - 合併前再呼叫一次 mayStillMerge；
  - 成員路線的 syncAndWait 一律回傳 false，不讓成員搶走旅行共享的 owner 選舉。

### 1.4 非目標（1.17 刻意不做）

| 不做的事 | 理由 |
|---|---|
| CKShare 共享 zone（方案 C） | 見 DECISION §一到三 |
| 把 FamilySync 的 `_icloud` 改回 Write | 9/19 事故的教訓；B 不需要 |
| 成員之間互傳 | 會多出「任務已通過、星星還沒加」的中間狀態，讀取量也會變成成員數的平方（DECISION §七.2） |
| 換家庭代碼、收回被移除成員的讀取權 | 公開庫是 `_world`＝Read，B 沒辦法收回讀取權；列入後續 |
| 把星星事件放進主 store | 會改動 Production 主容器的 schema（DECISION §七.5） |
| 補送單向期間的舊修改 | Austin 決定 3 |
| 限制成員的刪除權限 | Austin 決定 2 |
| 改動 1.13、1.16 或更早版本的行為 | 已上架，改不了；只能在 1.17 端相容 |
| 快照超過 1 MB 時改用 CKAsset | 目前量級用不到，列入後續（§2.3） |
| 推播訂閱（CKQuerySubscription）與建立者心跳 | Austin 2026-09-20 決定 1.17 先不做：要另開一個 App ID 才驗得了，代價大於效益。成員靠「回到前景時同步」，上線後看實際延遲再決定（原第 8 個 PR） |
| 成員在發起端自己撤回刪小孩 | 發起端是硬刪（§5.4），要做需另估範圍；1.17 改由建立者撤銷 |

---

## 2. 架構與資料模型

### 2.1 架構圖

```
                      公開庫（Production，iCloud.com.austinweng.KidHabitTracker）
 ┌──────────────────────────────────────────────────────────────────────────────┐
 │  FamilySync  family-<code>          （只有建立者 Apple ID 寫得動：_creator＝Write）│
 │     familyCode / dataJSON(v4) / updatedAt / deviceName     ← 1.13、1.16 只認這四個 │
 │     ext* 新欄位（§2.3）：同步狀態與世代、已套用／已決定的星星事件、全勤暫存器、   │
 │                         名單、刪除紀錄、寫入指紋                                 │
 │  FamilySync  family-<code>-tombstone（不變）                                     │
 │                                                                              │
 │  FamilyMember family-<code>-m-<成員 userRecordName>   （每位成員自己建立、自己寫）  │
 │     familyCode(QUERYABLE) / memberId / dataJSON / starEventsJSON /            │
 │     discardedJSON / activation / …                                            │
 │                                                                              │
 │  AppConfig   appconfig-v1          （只有 Austin 從 Console 建得了，§7）           │
 │     memberSyncEnabled / generation / minBuild / heldChildDeletionHours        │
 └──────────────────────────────────────────────────────────────────────────────┘
        ▲ 寫自己的成員記錄                  ▲ 讀：以 recordID 批次讀已知成員
        │ 讀 family-<code>                 │     新成員用 CKQuery(familyCode==) 發現
        │                                  │ 寫：條件寫入 family-<code>
 ┌──────┴───────┐  ┌──────────────┐  ┌─────┴───────────────────────────────┐
 │ 成員 A 1.17  │  │ 成員 B 1.17  │  │ 建立者 Apple ID 的 1.17 裝置          │
 │（媽媽 iPhone）│  │（小孩 iPad）  │  │  合併關卡 → 逐位合併 → 套用星星事件      │
 └──────────────┘  └──────────────┘  │  （基準＝伺服器 canonical 值）          │
        ▲                  ▲          │  → 條件寫回 → 成功後才改本機星星         │
        │                  │          └─────────────────────────────────────┘
        └──── 所有人（含 1.13、1.16）都只用兩個固定 recordID 讀 family-<code> ────┘

 所有 CloudKit 讀寫都經過 FamilyCloudGateway（Sendable 協定，只傳值型別 DTO），
 正式實作包 CKDatabase，測試用 FakeFamilyCloudGateway（§11.1）。

 同一個 Apple ID 的多台裝置之間：私有庫鏡射照舊（主容器 schema 不動）。
 成員之間不互傳：成員 A 的修改，要等建立者合併、發布之後，成員 B 才看得到。
```

### 2.2 這台裝置是哪個角色（決定寫哪一筆）

```
 全家雙向狀態不是 on（§7.3 的 effectiveOn 為假）  → 1.16 行為：寫 family-<code>，被拒就顯示 3d55e5b 的中性說明
 全家雙向狀態是 on：
   拿不到自己的 userRecordName                       → 這一輪什麼都不寫
   FamilyCreatorPin.pinned(code) 還沒有值             → 先讀一次 family-<code>，由 pinCreator 釘住
                                                       （a407232:CloudKitSyncService.swift:733-738），這一輪不寫成員記錄
   pinned == 自己，而且 family-<code> 的建立者（解析後）== 自己 → 建立者路線（§3.2），寫 family-<code>
   pinned != 自己，而且 family-<code> 的建立者 != 自己          → 成員路線（§3.1），只寫 family-<code>-m-<自己>
   兩者不一致（釘選值與記錄目前建立者不同）              → 停止雙向（行為同 1.16），設定頁顯示診斷：
                                                       「這個家庭的雲端資料建立者和這台記得的不同，雙向同步已暫停」
```

- 「解析後」指：伺服器回的 creatorUserRecordID 如果是 `__defaultOwner__`（CKCurrentUserDefaultName），先用 AppleIDRelation.resolvedName 換成這台的實名再比較（同 pinCreator 的做法）。
- 同一個 Apple ID 的第二台裝置用代碼加入時，familyRole 是 member，但它會走建立者路線。9/19 事故就是這種組合，所以一律看釘住的建立者，不看 familyRole。
- **1.17.4 起同一個 Apple ID 用代碼加入改為等鏡射**（第 2 項）：查代碼時用同一筆記錄判斷 Apple ID 關係（`lookupFamilyForJoin`；記錄的 creatorUserRecordID 回 `__defaultOwner__`＝自己，不必問身分）。同一個 Apple ID、而且這台「啟用 iCloud 同步」開著、主 store 以鏡射開起來 → **不建新 Family**：記下本機的 `PendingSameAppleIDJoin`（代碼、快照的小孩 id），顯示「『X』是用這個 Apple ID 建立的家庭，資料會由 iCloud 帶過來」的等待頁（不設逾時；［再等等］／［不等了，在這台建立一份］，後者確認之後照舊加入並提醒之後要到設定合併）。鏡射把家庭帶來、小孩 id 和快照有交集時接上：只寫代碼（不產生新代碼）、角色清成 unknown（同設定頁「重新連結原本的家庭」），之後照上表走建立者路線；小孩 id 沒有交集就不接，等待留著。同一個 Apple ID 但這台 iCloud 同步關著（沒有鏡射，不會重複）→ 照舊加入，加一句「之後不要在這台打開『啟用 iCloud 同步』」。不同 Apple ID、或拿不到關係（離線、沒登入、欄位缺）→ 照舊加入（fail-open）。按［加入家庭］時再數一次 store 裡的 Family：查詢之後鏡射先到了就不建，改走同一個接上。同一個 Apple ID 想以第二個家長名字加入的路因此不再有（產品沒有「新增家長」，那原本只是副作用）。
- 釘選值是「還沒釘才寫、之後不改」（FamilyMembership.swift:120-143 的 pinIfAbsent），和記錄目前真正的建立者可能不同（例如記錄曾被別的 Apple ID 重建，見 CloudKitSyncService.swift:600-620 repairForeignDeletion 的註解）。這時不猜，直接停止雙向，避免「被釘選的那台以為自己是建立者但寫不進去、真正能寫的那台走成員路線」而沒有人合併。
- userRecordName 在同一個 App 生命週期內快取；收到 `CKAccountChanged` 通知時清掉快取。
- 全家雙向狀態為 on 時，成員路線完全不嘗試寫 family-<code>，所以不會再出現 permissionFailure 紅字。

### 2.3 family-<code>（record type FamilySync）新增的欄位

dataJSON 維持 v4 FamilySnapshotData，不升版。原因是 1.13 和 1.16 會用 SnapshotVersionProbe.isFromNewerApp 擋住比自己新的版本（CloudKitSyncService.swift:22-25、:297），升版會讓舊版全部變成「需要更新」。新資料一律放在 CKRecord 的新欄位上，不放進 dataJSON。所有新欄位都是 Bytes 或 String，不設任何索引。

| 欄位 | 型別 | 內容 | 誰寫 | 大小估計 |
|---|---|---|---|---|
| `extSyncState` | Bytes | `{on: Bool, generation: Int64, decidedAt, offEpoch?}`。全家的雙向狀態與世代，由建立者依驗證過的 AppConfig（或本機除錯覆寫）寫入（§7.3）。`offEpoch`（實測前必修第二輪）：開關**由開轉關那一刻**記錄上的 extEpoch，只在關閉時有值、關閉期間的寫入沿用；由關轉開時用它確認「關閉之後換過世代」（§7.3「關閉後再次開啟」）。沒有值就不寫這個 key，舊版 1.17 解碼照常 | 1.17 建立者 | 小於 150 B |
| `extEpoch` | String | 這組擴充欄位的世代 UUID。第一次建立擴充欄位、偵測到擴充欄位遺失而重建、或 AppConfig generation 變大時，換一個新值（§4.6、§7.3） | 1.17 建立者 | 36 B |
| `extAppliedStarEvents` | Bytes | 已套用的星星事件 id 集合 A。二進位打包成 16 位元組 UUID 加 4 位元組的「建立者第一次看到的日子」（從 2026-01-01 起算的天數），依 id 排序。保留 120 天（§4.4 I3） | 1.17 建立者 | 每筆 20 B。估計每天 20 筆、120 天約 2,400 筆、48 KB；上限 8,000 筆、160 KB |
| `extDecidedStarEvents` | Bytes | 家長在確認卡上已決定的事件：id＋`applied` 或 `skipped`＋決定日。成員看到自己的事件出現在這裡就從 outbox 移除（§4.6） | 1.17 建立者 | 每筆 21 B，保留 120 天，通常少於 100 筆 |
| `extDailyBonus` | Bytes | 全勤獎勵暫存器：`{childId: {yyyyMMdd: {amount, opId}}}`，只保留最近 7 天（§4.2） | 1.17 建立者 | 每個小孩每天約 60 B，約 1 KB |
| `extRosterJSON` | Bytes | 成員名單：`{v:1, members:[{memberId, recordName, label, status: pending/active/removed, firstSeenAt, decidedAt, absorbedTag, lastMergedAt}]}` | 1.17 建立者 | 每位約 300 B，實際不到 3 KB |
| `extDeletionLogJSON` | Bytes | 最近 30 天由成員發起的刪除摘要：`[{kind, entityId, deletedAt, title, byMemberId, byLabel, publishedAt, vaultRef, decision}]`。只放摘要，不放被刪資料本身（§5.3） | 1.17 建立者 | 每筆約 220 B，上限 200 筆、44 KB |
| `extHeldTombstonesJSON` | Bytes | 延遲發布中的小孩刪除（§5.4，Austin 已確認採用） | 1.17 建立者 | 通常是 0 到 2 筆 |
| `extDataHash` | String | 1.17 寫入時算的 dataJSON SHA-256。讀取時若和實際 dataJSON 的雜湊不同，就知道上一次寫 dataJSON 的是舊版（§4.7） | 1.17 建立者（不論開關，只要記錄上有 extEpoch 就維護） | 64 B |
| `extStarsWritten` | Bytes | 1.17 寫入時每個小孩的 `{childId: [currentStars, totalStarsEarned, starsUpdatedAt]}`，用來偵測舊版覆寫星星（§4.7）。**也含等家長決定刪除（parked）的小孩**——不論是這台還是另一台建立者裝置 park 的：他不在 dataJSON 裡，這裡留著他最後的 canonical 星星群組當 §4.3 的基準（§4.7 最後一條；SYNC_PR6A_DESIGN.md §5.5） | 同上 | 每個小孩約 80 B |
| `extWriter` | String | `"<appVersion>(<build>)|<deviceIdentifier>"`，除錯用 | 1.17 建立者 | 小於 100 B |

**1 MB 上限估計。** CKRecord 單筆上限約 1 MB，不含 asset。
- **dataJSON 的實際大小（2026-09-19 已量，CloudKit Console 唯讀）**：`family-FSXLS3UC5F` 10.4 KB、`family-4EE7QP` 14.3 KB（快照只保留 30 筆任務實例）。約為 1 MB 上限的 1% 到 1.5%，大小不是瓶頸；3d55e5b 的 FamilySnapshotSizeCheck 在 700 KB 預警、1 MB 視為上限。成員記錄另計（§2.4），要等 PR5 有真實資料再量一次。
- 依結構推估：3 個小孩、30 天任務實例（每筆約 250 B，一天約 24 筆，共約 180 KB）、90 天兌換（約 20 KB）、範本與獎勵（約 20 KB），合計約 200 到 300 KB。加上擴充欄位上限約 260 KB，合計約 460 到 560 KB。
- 3d55e5b 的大小檢查在 700 KB 時警告。1.17 要把這個檢查改成算「整筆記錄」：dataJSON 加上所有 ext 欄位。
- 超過 900 KB 時，依序這樣處理：
  1. 刪除紀錄縮為 14 天；
  2. A 的保留期縮為 90 天，**同時**事件接受窗口縮為 60 天（保留期減 30 天，維持 I3 的安全邊界，§4.4）；
  3. 仍然超過時停止套用成員記錄，並在建立者的設定頁顯示診斷。
- A 到達上限 8,000 筆時，**不修剪 90 天內的 id**，改為停止接受新的成員事件（留在成員記錄裡，不遺失），並在建立者設定頁提示。
- 不自動縮短任務實例的保留視窗，因為會改變舊版看到的內容，要另外評估。

### 2.4 新 record type：FamilyMember

| 項目 | 規格 |
|---|---|
| recordName | `family-<code>-m-<userRecordName>`。如果這個名字已經被別的 Apple ID 搶先建立（驗證不通過），改用 `family-<code>-m-<userRecordName>-<8 碼亂數>`。同一個 Apple ID 的其他裝置不靠本機記憶：先用 recordID 讀預設名字，驗證不通過時用 familyCode 查詢，找 creator 是自己的那一筆 |
| 欄位 `familyCode` | String，**唯一**的 QUERYABLE 欄位 |
| 欄位 `memberId` | String，等於寫入者的 userRecordName |
| 欄位 `state` | String：`active`（帶內容）、`idle`（建立者已吸收，dataJSON 清空）、`left`（離開中，等刪除） |
| 欄位 `dataJSON` | Bytes，v4 快照。寫出前做三件事：用 `strippingTravelShare()`（SnapshotSchema.swift:331）剝掉旅行四欄；依 `discardedJSON` 排除被捨棄的版本（§6.2）；排除 PendingChildDeletions 中的小孩（既有匯出規則）。state 為 idle 或 left 時設為 nil |
| 欄位 `contentHash` | String，dataJSON 去掉 `exportedAt`（SnapshotSchema.swift:31、:382 每次匯出都設成 now）之後的 SHA-256。成員和「記錄上目前的值」比，不和這台上次寫的值比 |
| 欄位 `starEventsJSON` | Bytes，這個成員 Apple ID 還沒被套用或決定的星星事件（§4.1）。同一個 Apple ID 的多台裝置寫同一筆記錄，以事件 id 取聯集。每筆實測約 273–298 B（`MemberRecordCoder`：ISO8601＋sortedKeys）。1.17.2 起有**上傳視窗**（H4）：記錄上已有的事件一律帶上、永遠不丟；新的依 `at` 由舊到新、§4.9 的配對同進，事件 JSON ≤ 512,000 B、整筆（dataJSON＋事件＋其他欄位＋8 KB）≤ 900,000 B，放不下的留在本機 outbox、下一輪再送（建立者每一輪消化一窗）。光是 dataJSON 加上記錄上已有的事件就超過 900,000 B 時，這一輪不送 dataJSON／contentHash（診斷 `content-deferred`），記錄縮小之後再送。1.17.3（H4-4 3b）：記錄上已有的事件超過 512,000－32,000 B 時，新事件的上限改成「記錄上已有的＋32,000 B」（約 110 筆）——記錄上永遠沒有結局的事件佔滿預算時，同一個 Apple ID 的新星星仍送得出去；整筆 900,000 B 與內容延後規則不變；保留預算那一段在內容還放得下時照「帶內容」算、再留 4 KB 給下一輪的第一組，不會自己把內容擠成延後。所以視窗滿而建立者還沒來消化時，每一輪最多再多送 32 KB，直到帶著內容的整筆接近 900 KB 才停（之後 noChange）。視窗也套在 §6 啟用（含 §6.4／§6.5）那一次（1.17.3，審查 P3-1）；被視窗延後的事件留在 outbox，之後由 §3.1 步驟 7 送出；帶捨棄標記的舊世代扣星與它的配對一律帶上（和記錄上已有的同一條規則） |
| 欄位 `discardedJSON` | Bytes，§6 捨棄清單：`[{id, kind, discardedVersion}]`。同一個 Apple ID 的各台取聯集（§6.2、§6.4） |
| 欄位 `activation` | Bytes，`{activatedAt, generation, reviewedByDevice}`：這個 Apple ID 在這個代碼、這個世代上啟用雙向的時間 |
| 欄位 `epoch` | String，這位成員最後看到的 family-<code> `extEpoch` |
| 欄位 `baseCanonicalAt` | Date，這一版內容是以哪一版 family-<code> 的 modificationDate 為基礎（除錯用） |
| 欄位 `label` | String，成員自己取的暱稱，例如「媽媽的 iPhone」。不自動帶入裝置名稱或 Apple ID 名稱 |
| 欄位 `appVersion`、`schemaV` | String／Int64。schemaV＝1；看到比自己新的 schemaV 時，只略過這一位成員並提示更新 |
| 欄位 `updatedAt` | Date |
| 權限（Console 可以對每個 record type 分別設定） | `_world` 無；`_icloud` Read＋Create；`_creator` Write。比 FamilySync 的 `_world`＝Read 嚴格，未登入 iCloud 的人讀不到。查詢與訂閱在這個權限下能否運作，列為階段 0 第 7 件 |
| 索引 | 只有 `familyCode` 設 QUERYABLE。recordName 絕對不設 QUERYABLE，否則任何人都能列舉所有家庭 |
| 讀取時的驗證 | 三者必須一致：`record.creatorUserRecordID.recordName`（先把 `__defaultOwner__` 解析成這台的實名）、`memberId` 欄位、recordName 裡的 userRecordName（有亂數後綴時取前段）。拿不到這台的 userRecordName 時，這一輪略過自己的記錄。不一致就整筆忽略，並記錄診斷 |
| 大小 | 和 canonical 的 dataJSON 相當，約 200 到 300 KB，再加 starEventsJSON（每筆事件約 150 B，通常少於 100 筆）與 discardedJSON（每筆約 60 B）。穩定狀態下多數成員記錄是 idle，小於 2 KB |

### 2.5 新 record type：AppConfig（遠端開關，§7 詳述）

- recordName：`appconfig-v1`。
- 欄位：`memberSyncEnabled`（Int64，0 或 1）、`generation`（Int64，每次從關閉改成開啟，由 Austin 手動加 1）、`minBuild`（Int64，低於這個 build 的 1.17 不啟用）、`heldChildDeletionHours`（Int64，§5.4）、`note`（String）、`updatedAt`。
- 權限：`_world` Read；`_icloud` Read（**沒有** Create）；`_creator` Write。**不設自訂角色**：階段 0 實測，Austin 用 Console 開發者模式就建得了，建立者記成他的實名（附錄 B 的 D2；§7.1、§7.2 第 1 層）。

### 2.6 本機新增的狀態（UserDefaults 或 Application Support 檔案，依代碼區分，不進主 store，不鏡射）

| 名稱 | 存放位置 | 內容 |
|---|---|---|
| `MemberSyncState.<code>` | UserDefaults | 最後看到的 epoch 與 generation、這台是否已完成 §6 檢視（權威值在成員記錄的 `activation`） |
| `StarEventOutbox.<code>` | Application Support/SyncOutbox/<code>.json | 這台產生、還沒被套用或決定的星星事件（§4.1）。建立者與成員都有。寫入方式見 §4.2（同步寫入加 fsync） |
| `AppliedMirror.<code>` | Application Support，只在建立者裝置 | 最近一次成功寫出去的 A、已決定集合、全勤暫存器與 starsWritten（含其中哪幾筆是續帶的）的本機鏡像：ext 遺失時用來還原（§4.6）；也用來判斷記錄上既有的基準暫存這台上一輪認不認得（§4.7 最後一條） |
| `PendingPublishJournal.<code>` | Application Support，只在建立者裝置 | 已偵測、還沒成功寫進 extDeletionLogJSON 的刪除摘要與 vault 參照；寫入成功才清（§3.2 (h)） |
| `DecidedDeletions.<code>` | Application Support，只在建立者裝置 | 已經處理過的 (id, kind, deletedAt)，包括已保留、已復原、已撤銷，不再重複提示（§5.3） |
| `UnexplainedStars.<code>` | UserDefaults | 無法解釋的本機星星差異與第一次發現的時間（§4.8） |
| `DeletionVault/<code>/` | Application Support，只在建立者裝置 | 每筆成員刪除一個檔案，存被刪實體與相依資料，保留 30 天（§5.3） |
| `creatorDeviceLabel.<code>` | UserDefaults，只在建立者裝置 | 建立者替這台取的名字（設定頁「這台裝置的名稱」）；偵測到刪除時寫進摘要的 `vaultDeviceName`，沒取就不寫（§5.3，實測前必修 B） |
| `PreActivationBackup/` | Application Support，只在成員裝置 | §6 捨棄前的完整備份 |
| `PendingMemberRecordCleanup` | UserDefaults，跨家庭保留 | 還沒刪掉的自己的成員記錄 recordName 清單 |
| `AppConfigCache` | UserDefaults | 開關值、generation、讀取時間、驗證結果 |

### 2.7 和舊版讀寫時的相容性

**結論：** 舊版寫回 family-<code> 時只設四個欄位，新欄位會保留。這一點有程式碼證據，但還要在階段 0 實測。唯一會掉新欄位的情況，是舊版在 family-<code> 不存在時新建一筆記錄。

程式碼證據：

1. **1.16（a407232）的寫回路徑。**
   - 讀：`serverRecord = try await publicDB.record(for: recordID)`（CloudKitSyncService.swift:280）。
   - 寫：合併之後才重新匯出（:319-320），`let record = serverRecord ?? CKRecord(...)`（:328），只設 `familyCode`、`dataJSON`、`updatedAt`、`deviceName` 四個 key（:329-332），再呼叫 `publicDB.save(record)`（:335）。
   - 遇到 serverRecordChanged 時，改用 `ckError.serverRecord`（:344-351）重做。這筆伺服器記錄同樣帶著所有欄位。
   - 所以本機的 CKRecord 物件本來就帶著伺服器上的全部欄位，包括 1.17 寫的 ext*。
2. **1.13（aa536eb）的寫回路徑。** 同樣是 `let record = serverRecord ?? CKRecord(...)`（aa536eb:CloudKitSyncService.swift:235），然後設同樣四個 key（:236-239），再 save。
3. **1.12 以前（以 78dae68 為代表）。** saveOverwriting 遇到 serverRecordChanged 時，把自己的 allKeys 複製到伺服器記錄上再存（78dae68:CloudKitSyncService.swift:250-259），ext* 會保留。但它寫的是舊格式的 dataJSON，星星群組與刪除標記會被整組蓋掉；1.17 用 extDataHash 偵測到（§4.7）。
4. **儲存政策。** `CKDatabase.save(_:)` 使用 `.ifServerRecordUnchanged`。就算它上傳全部欄位，本機物件的 ext* 也是伺服器上的原值，所以兩種情況都會保留。列為階段 0 的第 4 件驗證。
5. **例外：新建記錄。**
   - `isNewRecord`（:327）時，舊版用全新的 CKRecord，ext* 會消失。
   - 1.16 只有在 mayCreateFamilyRecord 允許時才會新建（:629 起：新代碼第一次上傳，或建立者修復）。1.13 遇到 unknownItem 就直接新建。
   - 1.17 用 `extEpoch` 與本機 AppliedMirror 偵測並還原（§4.6），失效方向是安全的：成員全部退回 pending，無法還原的星星事件改成等家長確認（預設略過），不會重複加星。
6. **舊版讀不到成員記錄。** 1.13 和 1.16 只用兩個固定的 recordID 直接讀：`family-<code>` 與 `family-<code>-tombstone`（CloudKitSyncService.swift:277-281、:566 起；aa536eb 同樣如此），不查詢、也不列舉。FamilyMember 記錄的名字不同、型別不同，舊版完全看不到。
7. **舊版會吃進新的內容。** 建立者合併成員記錄後，dataJSON 的內容會改變，包括成員發起的刪除標記。1.13 對小孩標記會串聯硬刪（§5.5）。這是 B 唯一真正影響舊版的地方。

---

## 3. 流程

### 3.1 成員寫入（成員路線）

```
 performSync（全家雙向 on、pinned != 自己、記錄建立者 != 自己）
  1. 閘門：FamilySyncGate.allows、remoteDeletionStatus（:263-272）
     已刪除 → 刪自己的成員記錄（失敗就放進 PendingMemberRecordCleanup），顯示既有的「已被刪除」頁，return false
  2. 讀 family-<code>（讀不到或 unknownItem：沿用 1.16 行為，不寫任何東西）
     版本探測 isFromNewerApp → 需要更新，return false
     讀 ext*：extSyncState、名單中自己的 status、A、extDecidedStarEvents、extEpoch
     沒有 extEpoch 或沒有名單 → 建立者還不是 1.17：不寫記錄、不記事件，顯示等待說明（§8），return false
  3. mayStillMerge → mergeRemote(canonical)（照 1.16），記下回傳的 hasLocalOnlyContent
  4. 依名單狀態分流：
     removed  → 停止寫入，刪自己的記錄，顯示「你已被移出這個家庭」頁（保留離線副本或清除，都要 PIN；不自動清除）
     名單沒有自己 → 當成 pending
     pending／active → 繼續
  5. 讀自己 Apple ID 的成員記錄（§2.4 的找法；同一個 Apple ID 可能有別台裝置在寫）
     這個 Apple ID 在目前 generation 還沒有 activation，或這台還沒完成檢視
       → 走 §6（第一次）或 §6.5（換世代）的檢視，家長處理完才繼續；選「暫時不要」→ return false，星星維持 1.16 行為
  6. 已啟用（activation 存在、epoch == extEpoch）之後才做：
     a. 星星重算（§4.3）：本機值 ＝ canonical ＋ 待套用事件
     b. 星星事件：記錄上的事件 ∪ 本機 outbox，去掉已在 A 或 extDecidedStarEvents 的
        1.17.2（X1）：聯集之前，先把「上傳超過 90 天、自己的記錄上已經沒有、A 與 extDecidedStarEvents 也都沒有」的
        自己事件從 outbox 移除（同一個 Apple ID 的另一台已經看過它的結局；記錄上的事件有一筆解不開就這一輪不做；
        記錄的 state 不是 active 或 idle 時也不做——`left` 是兄弟裝置「離開／只清除這台」的告別寫入，事件清掉了、
        activation 還在，刪除失敗就會留在伺服器上，記錄上沒有事件不代表有結局）。
        「上傳」＝outbox 每筆記的 `upAt`：這筆事件第一次出現在伺服器上自己記錄裡的伺服器時間（只存本機 outbox）
     c. 內容：匯出本機快照（剝旅行四欄、依 discardedJSON 排除捨棄版本、排除 PendingChildDeletions 中的小孩、
        時間戳夾到 now＋5 分鐘）
     d. 「有本機變更」＝ hasLocalOnlyContent 為真，或和 canonical 有排除星星群組與時間戳後的內容差異
        沒有本機變更、沒有未決事件、而且名單中自己的 absorbedTag == 記錄目前的 recordChangeTag
          → state＝idle、dataJSON＝nil
  7. 算 contentHash（去掉 exportedAt）；要寫的事件是 6b 的上傳視窗（§2.4），idle 判定看的仍是完整的 6b 事件；
     和記錄上目前的 contentHash、事件集合（視窗之後）、discardedJSON 都一樣 → 不寫。
     例外：記錄距今超過 30 天、仍有未決事件 → 強制重寫一次（只更新 updatedAt），避免被建立者的 60 天時效擋掉
     否則條件寫入自己的記錄；serverRecordChanged → 重讀、聯集、重寫，最多 2 次（同 :90）
     1.17.3（審查 P2-A）：重寫時 activation 也以重讀到的那一版為底——同一個 Apple ID 其他台剛摘掉（離開）或剛加進來（§6.4）的
     代號照記錄上的；那一版已經不是這一代、或沒有這台的代號時這一輪不寫（下一輪照記錄重判 §6）。§6 的啟用寫入（§6.2 第 4 步）同理：
     重讀到的那一版是這一代就把這台的代號聯集進去，否則這一代只有這台。以前沿用讀到（或掃描）時的清單，剛離開的代號會被寫回去
     寫入成功的同一輪（沒有寫時用記錄上目前那一版），記錄上的事件在本機 outbox 補記 `upAt`（只填還沒有的）
     1.17.3（P2-1）：寫入成功、或沒有寫而記錄就是自己的那一筆時，把 PendingMemberRecordCleanup 裡同名的項目撤掉
     （這台又在用這筆記錄了，例如同一台離開後又用同一個代碼加回來；§3.5）
  8. 設定「已送出，等建立家庭的手機合併」狀態（獨立於 syncError 與上傳狀態，不從回傳值推斷）
     1.17.3：完整的 6b 事件裡有 id 不在寫完之後（沒寫就是目前那一版）的記錄上＝被上傳視窗延後，狀態改成
     「已送出一批，還有 N 筆在這台排隊」（寫了沒寫都一樣）；沒有延後的才分「已送出」（寫了）與「已是最新」（沒寫）
     return false（旅行共享 owner 選舉只認 family-<code> save 成功，Services/TravelShare/TravelShareEngine.swift:76）
```

**節流與重試。**
- 沿用既有機制：60 秒回前景節流（syncIfStale，:206-209），單一 in-flight 串行加 followUp（:154-213）。
- 成員記錄只在步驟 7 判定有差異時才寫，canonical 變動本身不會讓成員重寫（因為比的是「和 canonical 的差異」與「記錄上目前的值」）。
- 遇到 `requestRateLimited`、`zoneBusy`、`serviceUnavailable` 時，依 `CKErrorRetryAfterKey` 退避，沒有值就從 30 秒開始指數退避，上限 15 分鐘。
- 遇到 `limitExceeded`（記錄超過 1 MB）時不重試，在設定頁顯示「資料太大，無法傳回」的診斷。1.17.2 起成員記錄有上傳視窗（§2.4），正常情況碰不到；仍可能遇到的是舊版 1.17.x 兄弟裝置已經把記錄寫到接近 1 MB（記錄上已有的事件一律帶上，新版只能不再加）。建立者這一側，批次讀整批遇到 `limitExceeded` 而且不只一筆時，同一批改成一筆一筆讀（結果照樣歸進 found／missing／略過三個桶子）。
- 遇到 `quotaExceeded` 時，設定頁顯示「雲端暫時無法接收，已保留在這台」，本機資料不動。

### 3.2 建立者讀取、合併與發布（建立者路線）

```
 performSync（全家雙向 on、pinned == 自己、記錄建立者 == 自己）
  1. 閘門同 1.16（:263-272）
  2. 讀 family-<code>（serverRecord）→ 版本探測
     從 serverRecord 解碼 canonical，記下「基準星星值」B[child]（這一輪不再改變，§4.3）
     拍一份「本輪開始前的本機快照」（刪除偵測的比對基準，(h)）
     讀 ext*；檢查 extSyncState、extEpoch、extDataHash（§4.6、§4.7、§7.3）
     mayStillMerge → mergeRemote(canonical)（照 1.16）
  3. 讀成員記錄：
     a. 名單中 status＝active 或 pending 的成員：一次 CKFetchRecordsOperation 以 recordID 批次讀（強一致），每批最多 5 筆
        一輪最多讀 20 位：active 依「這台上次嘗試讀他的時間」由舊到新輪流（沒試過的最前面，同時間再比 lastSeenAt、
        memberId），pending 排在 active 後面——active ≤ 40 位時至多兩輪讀遍（1.17.3，審查 P3-2；以前只看 lastSeenAt，
        而它從 1.17.1 第二輪起是記錄的修改時間、讀了也不會變，記錄較舊的 20 位每輪佔滿名額，記錄常更新的成員永遠讀不到）。
        上次嘗試的時間是建立者本機狀態（`<code>.creator.json` 的 pins，發布成功才存），不進名單 JSON
        個別 unknownItem → 標記「記錄已不在」（成員離開或換了 Apple ID）
        recordChangeTag == 名單上的 absorbedTag，或 state == idle → 整筆跳過，不解碼
     b. 需要時跑發現查詢（§3.4）
     JSON 解碼與 SHA-256 在 nonisolated 函式背景執行
  4. 依成員記錄的 modificationDate 由舊到新，逐筆通過 MemberMergeGate：
     (a) 身分驗證（§2.4 三者一致）、名單 status＝active（pending 的只記「最後出現時間」，不合併）
     (b) schemaV／isFromNewerApp：比這台新 → 只略過這一位，提示更新
     (c) epoch 不等於 extEpoch → 內容照常合併，星星事件改為「等家長確認」（§4.6）
     (d) 時效：modificationDate 超過 60 天 → 略過這位成員的 dataJSON 並提示（tombstone 保留 180 天，Family.swift:223）；
         starEventsJSON 不受這條時效影響，照 §4.4 I3 的事件年齡規則處理
     (e) 時鐘夾限：快照裡所有時間戳（updatedAt、starsUpdatedAt、submittedAt、reviewedAt、tombstone.deletedAt…）
         夾到 record.modificationDate＋5 分鐘（SnapshotSchema.swift:176-320 約 20 個 Date 欄位，都是 let，
         每種巢狀型別要寫一個 with 函式重建）
     (f) 再剝一次旅行四欄
     (g) 星星群組中和，讓星星只走事件：
         - 建立者本機有這個小孩（含 PendingChildDeletions 中的）→ 換成建立者本機的值，starsUpdatedAt＝distantPast
         - 建立者本機沒有（成員新建的小孩）→ currentStars＝0、totalStarsEarned＝0、starsUpdatedAt＝distantPast
         mergeChild（SnapshotMergeService.swift:678-680）因此一定保留本機值或 0
     (h) 刪除偵測（結果先寫進 PendingPublishJournal，再動本機）：
         候選 ＝ 成員標記 − canonical 已有的標記
         新刪除 ＝ 候選中同時符合：
           · 這個標記真的會殺掉這一輪合併後的實體：實體在「本輪開始前的本機快照」或這一次讀到、還沒合併的
             canonical 裡（兩邊都沒有＝沒有東西可失去）；deletedAt 取整秒後 ≥ 本機（含這台的日記）、canonical、
             合併鏈上成員快照三者時鐘的最大值（小孩用 childActivityClock，日記只算本機那一份；
             同 SnapshotMergeService.swift:127-135 規則 2，鏈上任何一份比標記新，合併時實體就復活）。
             只在 canonical 有、而本機快照自己的標記就殺得掉的（這台已經刪了、還沒發布）不算——成員的標記沒有讓任何東西
             多消失。1.17.2（L4 後半）：以前只看本機快照——同一個 Apple ID 的另一台改過、還沒鏡射過來的實體會被記成
             假刪除（vault、journal、橫幅都有，實際上沒刪），只在 canonical 有的實體被成員刪掉則漏記（F3）。
             殘留：1.17.0／1.17.1 建立者照舊只看本機快照；衝突重試時第一次嘗試記下、第二次已不成立的 journal 項目
             不撤回（窗口只在同一輪內兩台同時寫）
           · (id, kind, deletedAt) 不在 DecidedDeletions、extDeletionLogJSON、延遲清單裡
         → 每筆新刪除寫一個 DeletionVault 檔與一筆摘要（§5.3）；vault 切片優先從本機快照切，本機沒有就從
           canonical 切（少一筆 vault 參照會讓這一輪中止，而且每一輪都會中止）
         → 小孩標記依 §5.4 決定立即合併或延遲
     (i) 再呼叫一次 mayStillMerge
     多位成員：先在純函式 merge(local:remote:) 依序疊好，最後只 apply 一次（(h) 的結果逐位保留）
  5. 星星事件：
     收集 active 成員記錄的事件 ＋ 本機 outbox，去掉已在 A 或 extDecidedStarEvents 的、ep ≠ extEpoch 的（改為等確認）
     V[child] ＝ B[child] ＋ Σ δ(e)（e ∈ 這一輪新套用的事件），全勤暫存器依 §4.2 算差額
     V ≠ B 的小孩：starsUpdatedAt ＝ max(now, B 的時鐘＋1 秒)；建立者時鐘偏差超過 5 分鐘時 now 改用伺服器時間的估計（§4.3）
     寫進「要上傳的快照」的星星群組——**這時還不改本機 store 的星星**
  6. 匯出快照並覆寫每個小孩的星星群組為 V，更新 ext*：
     A、extDecidedStarEvents、extDailyBonus、名單（只有這一輪真的合併過的 active 成員才更新 absorbedTag）、
     刪除紀錄（併入 PendingPublishJournal 的全部內容）、extDataHash、extStarsWritten、extSyncState
     和 dataJSON 一起條件寫入 family-<code>
     serverRecordChanged → 丟掉步驟 5 的計算，用較新的伺服器記錄從步驟 2 重做，最多 2 次；
       PendingPublishJournal 保留，下一次嘗試照樣併進 ext（本機已被第一次 mergeRemote 改過也不會漏記）
  7. 寫入成功之後：
     把 V 與同一個 starsUpdatedAt 寫進本機 store（§4.3）；清掉 outbox 中已套用的事件；
     更新 AppliedMirror；清空 PendingPublishJournal 中已寫出的項目
  8. return true（只有 family-<code> save 成功才回 true，syncAndWait 的語意不變，:218-235）
```

**節流、重試與效能。**
- 在既有的每一輪同步上，只多「1 次批次讀」和「10 分鐘最多 1 次查詢」，寫入仍然是 1 次。
- **1.17 不做推播訂閱**（Austin 2026-09-20 決定）。建立者只在回到前景、手動同步、以及既有的背景重新整理時機同步。原本的做法留作後續參考：訂閱 `CKQuerySubscription(FamilyMember, familyCode == code)` 的靜音推播，收到後嘗試背景同步，但系統不保證會執行。
- 批次讀遇到 `partialFailure` 時逐筆處理：unknownItem 視為記錄不在；其他錯誤就讓這位成員這一輪略過，下一輪再讀。
- 單次操作上限是 400 個 item 與 2 MB，成員記錄每筆約 300 KB，所以批次讀每次最多 5 筆，分批讀取。
- 效能：CloudKitSyncService 整個類別是 @MainActor（:47），mergeRemote 每次都重新 FamilySnapshotData(from: family)（SnapshotMergeService.swift:1084-1086）。所以解碼與雜湊移到背景、未變的記錄整筆跳過、多位成員疊好後只 apply 一次，避免回前景時卡頓。

### 3.3 成員讀取

成員只讀 family-<code>（1 次）和自己的成員記錄（1 次），**不讀其他成員**。其他成員的修改，要等建立者合併並發布之後才看得到。

成員端的延遲取決於兩件事：
- 建立者 Apple ID 的 1.17 裝置什麼時候回到前景，或在背景被喚醒；
- 成員自己什麼時候回到前景（60 秒節流）。

常見的延遲是幾分鐘到幾小時，設定頁要照實寫。

**1.17 不做**（Austin 2026-09-20 決定，連同推播訂閱一起延後）。原本的選做項目：建立者也寫一筆自己的 FamilyMember「發布心跳」記錄（state＝idle，只更新 updatedAt），成員就能用 FamilyMember.familyCode 訂閱推播，而不用在 FamilySync 加索引。延後的影響：成員看到別人的修改，要等自己下次打開 App，延遲從幾分鐘變成使用者自己決定；設定頁的說明要照實寫。

### 3.4 新成員發現與核准

- **什麼時候查。** 發現查詢是 `CKQuery(recordType: "FamilyMember", predicate: familyCode == code)`，resultsLimit 設 20。只在三種情況下跑：建立者打開設定頁的「家庭成員」、手動同步、距離上次查詢超過 10 分鐘。查詢是最終一致，新記錄可能要幾秒到一分鐘才查得到。
- **查到的人先等核准。** 名單中沒有的 memberId，一律加為 pending，不合併內容。
- **核准卡。** 建立者裝置的設定頁會出現：「『媽媽的 iPhone』想同步修改（首次出現：9/20 08:12）」，按鈕是［允許］與［不允許］，要輸入家長 PIN。
- **核准短碼（Austin 2026-09-19 決定不做；以下保留作為紀錄）。** 暱稱任何人都能取，只看暱稱沒有安全價值（DECISION §七.6）。做法：
  - 兩邊都顯示同一個 4 位數，算法是 `SHA256(memberId + code)` 的前 4 位。
  - 成員裝置的「等待建立者允許」頁與建立者的核准卡都顯示；家長當面比對。
  - memberId 是伺服器設定的 creatorUserRecordID，冒名者算出來的數字一定不同。不需要額外的狀態。
- **查詢結果太多。** 超過 20 筆時，只顯示「有很多不明的加入要求，家庭代碼可能外流」的提示。
- **同一個 Apple ID 的裝置** 直接走建立者路線，不會出現在名單上。
- **pending 期間。** 成員要先完成 §6 檢視才會寫記錄；pending 期間寫入的修改都留在成員記錄裡，核准後下一輪就會合併。星星事件也一樣，只是還沒套用（成員畫面上會照 §4.3 顯示）。
- **不允許的成員** 會被設為 status＝removed，流程同 §3.5。

### 3.5 成員離開、清除與記錄清理

| 情況 | 行為 |
|---|---|
| 成員自己「離開家庭」或「清除這台」（會走到 DeviceLocalWipe） | 先做一次同步把 outbox 送出；送不出去時，列出「還有 N 筆星星變動沒有傳回」並要家長確認才繼續（開關關閉期間這句改成「雙向同步暫停中，要等它恢復才傳得回去」，不說「先連上網路再試」，1.17.3）。1.17.3（審查 P2-1）：記錄上的 activation 還有同一個 Apple ID 其他裝置的代號時，只用條件寫入摘掉這台的代號並清空 dataJSON／contentHash（事件、捨棄清單、暱稱、epoch、state 都不動，記錄不刪），記錄留給那幾台繼續使用；這台是最後一台（activation 沒有值、空的、或只剩自己）才把記錄改成 state＝left（清 dataJSON、contentHash、starEventsJSON），再刪除記錄。activation 解不開（比這台新的格式）時只清內容、不刪、不改 activation。之後才清本機。摘代號或刪除失敗（例如離線、`serverRecordChanged` 重讀重算 2 次仍失敗）時，放進 PendingMemberRecordCleanup（項目記下 `mode`：nil＝刪除，`detach`＝離開／只清除這台），跨家庭保留，下次開 App 或回前景、iCloud 可用時重試：`detach` 項目以記錄名重讀、身分驗證是自己的才照上面的規則摘代號或告別＋刪除，記錄不在就移除項目；記錄名屬於這台目前的家庭代碼（同一台又加入同一個家庭）時跳過，由 §3.1 步驟 7 寫入成功時撤掉。被移出（§3.1 步驟 4）與整個家庭被刪除（§3.6）是整個 Apple ID 的事，照舊整筆告別＋刪除 |
| 建立者裝置「只清除這台」或離開 | 同樣先同步發布自己的 outbox（建立者寫入即套用）；失敗時列出未發布的星星變動並警告。DeletionVault、AppliedMirror、PendingPublishJournal 一起清掉（清之前如果 PendingPublishJournal 不是空的，也要警告）。1.17.3：這台走過建立者路線（role＝creator）就盤點；雙向沒有在這台啟用時（開關關閉期間、重新打開後第一次發布成功之前）outbox 不算（效果已照 1.16 上傳），journal 照算（state-only 發布不帶 journal，關閉期間送不出去）；開關關閉期間的確認框說「雙向同步暫停中，要等它恢復才發布得出去」，不說「先連上網路再試」 |
| 建立者移除成員 | 名單設為 status＝removed，隨 family-<code> 一起寫入。建立者之後忽略這位成員的記錄。被移除的 1.17 裝置下一輪會看到自己被移除：停止寫入、刪掉自己的記錄，並顯示「你已被移出這個家庭」頁 |
| 成員換 Apple ID、登出 iCloud、刪了 App | 舊記錄刪不掉，變成孤兒記錄。建立者批次讀取時發現記錄已經 30 天沒更新，就在名單上標成「久未同步」，由家長決定是否移除。孤兒記錄大多是 idle，不帶內容 |
| 讀取權 | 「移除」只是不再採納他的修改，並沒有收回讀取權：他仍然知道代碼，FamilySync 是 `_world`＝Read。這一點要在移除確認頁照實寫。換代碼列入後續版本 |

### 3.6 刪除整個家庭時的清理

- **誰能刪。** 只有建立者能刪，沿用 markRemoteAsDeleted 的順序：先寫標記，再刪 family-<code>，失敗就回滾（CloudKitSyncService.swift:414 起）。
- **擴充欄位不用另外清。** ext* 是 family-<code> 上的欄位，會跟著記錄一起消失。
- **成員記錄建立者刪不掉。** `_creator`＝Write 只屬於記錄的建立者。
- **每台 1.17 成員裝置要自己清。** 在 RemoteDeletionStatus 判定為 deletedByCreator 或 deletedUnverified 時（FamilyMembership.swift:390-409），先刪自己的成員記錄，失敗就放進清理佇列，再顯示既有的「已被刪除」頁。本機不自動清除（WP1）。
- **確認頁要改文案。** 建立者的刪除確認頁加一句：「其他家長手機上的點點任務下次開啟時，會刪除他們留在雲端的同步資料。」
- **沒再開 App 的成員** 會留下孤兒記錄，內容多半是 idle。Console 開發者模式在 Development 刪得掉別人建的記錄（附錄 B 的 D1），Production 還沒驗證，所以仍不當成固定的清理手段。
- **建立者本機檔案的清理。** DeletionVault、AppliedMirror、PendingPublishJournal、DecidedDeletions 在刪除整個家庭與「只清除這台」時一起清掉。

---

## 4. 星星事件

### 4.1 資料格式

```json
{
  "id": "5E1C…(UUID)",
  "src": "asg:<assignmentId>:20261002:award",
  "child": "<childId UUID>",
  "dCur": 5,
  "dTot": 5,
  "at": "2026-10-02T08:12:03Z",
  "ep": "<extEpoch>",
  "by": "<memberId 或 creator>"
}
```

全勤獎勵用暫存器事件，格式不同：

```json
{
  "id": "<隨機 UUID，每次操作一個>",
  "src": "bonusset:<childId>:20261002",
  "child": "<childId UUID>",
  "amount": 3,
  "at": "2026-10-02T20:01:00Z",
  "ep": "<extEpoch>",
  "by": "<memberId 或 creator>"
}
```

- `dCur` 和 `dTot` 分開記錄，因為兌換和扣星只動 currentStars。
- `at` 只用來做顯示與排序全勤暫存器，不參與一般事件的仲裁；記錄時如果 `at` 超過 now＋1 天，改成 now。
- 每筆約 150 B JSON。成員記錄的 starEventsJSON 只放還沒被套用或決定的事件，通常少於 100 筆。
- **`"discarded": true`（實測前必修第二輪）**：只出現在成員記錄上、成員在 §6 檢視（§6.5 換世代、§6.4 第二台）時捨棄的**扣星事件**（`rdm:<id>:spend`、`pen:<id>:apply`）。其餘欄位（含 id、`ep`）原樣，只在為真時寫這個 key。建立者把它當成「家長決定略過」結案（§4.9）。舊版 1.17 讀不懂這個 key，會把它當一般舊世代事件（等確認、預設略過），方向一樣安全。

### 4.2 id 產生與記錄

**一般事件：** `id = UUIDv5(namespace: 固定常數, name: src)`。Foundation 沒有 UUIDv5，用 CryptoKit 的 `Insecure.SHA1` 依 RFC 4122 自己實作，並附標準測試向量。只有「來源實體 id 加上冪等動作」才用固定 id：

| 星星變動點（a407232） | src | dCur／dTot |
|---|---|---|
| 一般任務核准或部分完成 PointsService.awardPoints（:25-49，有 `pointsAwarded == 0` 防重複；呼叫點 HEAD:ApprovalQueueView.swift:239、:298） | `asg:<assignmentId>:<實例的 yyyyMMdd>:award`（部分完成也用同一個 key） | ＋total／＋total |
| 補救任務核准 redeemPenalty（:172-181；補救不走 awardPoints，HEAD:ApprovalQueueView.swift:220-228） | `pen:<penaltyId>:makeup` | ＋giveBack／0 |
| 兌換 redeemReward（:54-72） | `rdm:<redemptionId>:spend` | −cost／0 |
| 兌換被拒退回 RewardManagementView.swift:159 | `rdm:<redemptionId>:refund` | ＋pointsSpent／0 |
| 扣星 applyPenalty（:155-163） | `pen:<penaltyId>:apply` | −actual／0 |
| 撤銷扣星 revokePenalty（:192-200） | `pen:<penaltyId>:revoke` | ＋refund／0 |
| 確認卡［改成 N］、［手動輸入］（§4.7、§4.8） | `adj:<隨機 UUID>` | 目標值－目前 canonical 值 |
| vault 復原小孩（§5.3）。**6b 起不寫出**：復原只走種子（暫存）、沒有種子先同步（B1，見 §5.3）；格式保留，套用端當一般事件、不特判 | `restore:<childId>:<vaultRef>` | 復原的星星－目前 canonical 值 |
| 匯入家庭資料帶來的星星差異 | `import:<隨機 UUID>` | 匯入後值－匯入前 canonical 值 |

- **為什麼任務用 assignment 加日期而不是 instanceId。** 每台裝置各自產生今日實例（TaskSchedulerService.swift:13-70），同一個指派的重複實例之後會被去重刪掉（:50-53）。以前重複核准靠星星整組最後寫入者勝碰巧蓋掉；改成加法後，用 instanceId 會讓兩筆都套用。改用 `assignmentId＋日期`，兩台核准同一天同一個指派只套用一次。
- **日期與時區。** `yyyyMMdd` 用實例 `date` 在記錄裝置 Calendar.current 下的日期（和去重程式碼一致）。跨時區的兩台裝置可能算出不同日期而各套用一次，這是已知限制，寫進 §9 F19。
- **同一個 id、兩台 δ 不同。** 例如連續天數加成不同（PointsService.swift:32-41 用本機的 effectiveStreak），或一台部分完成、一台完成。規則：以第一個被套用的 δ 為準；另一台的本機值會由 §4.3 的重算修正。性質測試把這條列為已知取捨。

**全勤獎勵（暫存器，取代草稿的 bonus／bonusadj）：**
- checkDailyBonus（:77-99）、revokeOrAdjustTodayBonus（:108-145）每次改變當天全勤金額時，都記一筆 `bonusset`，`amount` 是「這次操作之後，這個小孩當天的全勤金額」（撤銷就是 0）。
- 建立者套用時，對每個 (child, day) 取 `at`（夾限後）最新的一筆 bonusset 作為目標值 T，差額 δ＝T－extDailyBonus[child][day].amount，dCur 與 dTot 都加 δ，然後把暫存器設成 T。同一次寫入完成，符合 I2。
- 這樣「關掉又打開」「Stepper 3→4→3→4」「兩台同一天各發一次」都收斂成「當天的最終金額」，不會吞掉也不會重複。
- 夾到 0：套用後 currentStars 小於 0 時照 §4.3 夾到 0 並記錄。
- 暫存器只保留 7 天（以發布當下修剪）。超過 7 天的 bonusset 事件照常套用、不寫回暫存器（1.17.1 第二輪 H；以前直接視為已決定、不套用）：暫存器裡還有那一格（上次發布時留下的）就照常扣，沒有那一格才當一般事件、δ＝那一天最後一筆的金額（1.17.2 P3-3）；成員狀態卡提示「超過 7 天還沒合併」。

**記錄方式與隔離：**
- 在上表的變動點加一行 `StarEventRecorder.record(...)`，寫進本機 outbox。
- 只有在這台「已啟用」時才記錄：成員是 activation 存在而且 epoch＝extEpoch；建立者是 extSyncState.on 而且 extEpoch 存在。其他時候這行什麼都不做（未啟用的成員星星完全維持 1.16 行為）。
- 成員啟用（§6.2 第 4 步）與換世代（§6.5）時，outbox 只移除已在 A／已決定、或這一次沒有帶上記錄的事件，不整檔清空（1.17.1 第二輪 C；以前是「那一刻清空 outbox」，④ 失敗到重試之間的事件會跟著被清掉）。
- **Swift 6 隔離：** PointsService 目前是沒有隔離的 struct，用 `nonisolated(unsafe) static`（PointsService.swift:4-9），呼叫端都在 View 裡（HEAD:ApprovalQueueView.swift:226、239、298，RewardShopView.swift:173、424，AgreementSheetView.swift:410、517，SettingsView.swift:1106、1113、1143）。PointsService 與 StarEventRecorder 都標成 @MainActor；現有測試呼叫它們的地方也要一起加標註，列入第 4 個 PR。
- **原子性：** outbox 在同一個主執行緒區段裡同步寫入並 fsync。寫入失敗就不改星星，顯示錯誤。§4.3 的重算只在本機 store 存檔成功之後執行。這樣不會出現「星星改了、outbox 沒記」而被下一輪重算蓋掉的情況。
- 建立者裝置也記錄自己的事件，讓「建立者自己加的星」和「成員的事件」走同一套規則。

### 4.3 星星值怎麼算（1.17、已啟用時）

```
 建立者上傳（§3.2 步驟 5）：
   V[child] ＝ B[child] ＋ Σ δ(e)，e ∈ 這一輪新套用的事件
   B[child] ＝ 這一輪 serverRecord 解碼出來、還沒合併的 dataJSON 裡的星星值
   （永遠不讀 mergeRemote 之後的本機 store）

 所有已啟用的 1.17 裝置顯示與本機 store：
   currentStars     ＝ canonical.currentStars     ＋ Σ dCur(e)
   totalStarsEarned ＝ canonical.totalStarsEarned ＋ Σ dTot(e)
   e ∈ （本機 outbox ∪ 自己 Apple ID 的成員記錄 starEventsJSON）
       − A − extDecidedStarEvents − { ep ≠ extEpoch 的事件 }
   bonusset 事件以「目標值－extDailyBonus 目前值」計入
```

- **為什麼基準一定是伺服器值。** 本機加星會把 starsUpdatedAt 設成現在（PointsService.swift:48 等 8 處），所以本機星星時鐘一定比 canonical 新；mergeRemote(canonical) 依 SnapshotMergeService.swift:678-680 保留本機值，而本機值已經含 outbox 事件。若拿它當基準再加一次事件，就是重複加星。
- **每輪都重算。** 每一輪同步結束時重算一次，只有值不同時才寫回本機 store。寫回時的 starsUpdatedAt 用 canonical 的星星時鐘。例外：無法解釋的本機差異先不覆蓋（§4.8）。
- **上傳的星星時鐘前推。** V ≠ B 時，上傳快照的 starsUpdatedAt＝max(now, B 的時鐘＋1 秒)，本機寫回用同一個值。**建立者的星星時鐘在偏差超過 5 分鐘時用「本機 now − 量到的偏差」**（偏差＝送出寫入前的本機時間 − 伺服器記下的 modificationDate，每次成功發布後重量）；B 的時鐘落在這個估計值的未來超過 5 分鐘時，只抵銷偏差地拉回（不早於 B − 偏差），值沒變的小孩只改時鐘，所以**星星時鐘不再嚴格單調**；量到的偏差和用掉的差超過 5 分鐘（兩個方向）時同一次同步補一輪（1.17.1 第二輪 E、f0ecfb0、審查 P2-3）。代價：1.13／1.16 讀端在偏差 Δ 內可能暫不採用新值；時鐘修回正常那一輪靠補一輪處理，值沒變的小孩時鐘會停在過去直到下次改值（方向安全）。這樣 1.13、1.16 讀到新值時，會依最後寫入者勝採用它，建立者 Apple ID 上的舊裝置下次寫回也不會拿較新的本機時鐘把它蓋掉（除非它自己又改了星星，由 §4.7 偵測）。
- **本機加扣星的即時顯示。** PointsService 仍然直接改 currentStars，畫面立即更新。下一輪重算的結果和這個值相同，因為這筆事件已經在 outbox 裡。
- **先寫成功，再改本機。** 建立者的事件套用在「要上傳的快照」上，條件寫入成功之後，才把新值寫進本機 store。寫入失敗就什麼都不改，下一輪重算。
- **夾到 0。** 套用後如果 currentStars 會小於 0（例如兩邊同時兌換），就夾到 0，並把差額記進 `extDeletionLogJSON`（kind＝`starsClamped`），建立者裝置顯示「星星不足，已從 0 起算」的卡片。性質測試把夾到 0 列為明確例外。

### 4.4 「每筆事件只套用一次」的論證

**定義：**
- 設 family-<code> 的第 k 次成功寫入為 S_k，已套用集合為 A_k，星星值為 V_k。
- 成功寫入是線性序：條件寫入 `.ifServerRecordUnchanged` 保證 S_k 一定是基於 S_{k-1} 做出來的，而且同一版本只會有一個寫入成功。

**I1（A 單調）：A_k ⊇ A_{k-1}。**
- 1.17 寫入者從讀到的 A_{k-1} 出發，只新增；只修剪「建立者第一次看到的日子」超過 120 天的 id。
- 舊版寫入者不動這個欄位（§2.7）。
- 會讓 A 變空的只有「舊版新建記錄」，這時 extEpoch 也會消失，由 I4 與 §4.6 的本機鏡像還原處理。

**I2（套用與記帳在同一次寫入）：**
- V_k ＝ 從 S_{k-1} 解碼的星星值 ＋ Σ_{e ∈ A_k \ A_{k-1}} δe，而且 V_k 與 A_k 在同一次條件寫入裡寫出。
- 基準取自 S_{k-1} 本身，不取本機 store，所以建立者本機已含的 outbox 事件不會被算兩次。
- 寫入失敗時伺服器不變，本機 store 的星星也不變（§4.3）。沒有「已記帳、沒套用」或「已套用、沒記帳」的中間狀態。
- 舊版寫入者在 S_{k-1} 與 S_k 之間改了星星的情況，由 §4.7 處理，不在這條論證內。

**I3（不重套）：**
- e 只有在 e ∉ A_{k-1} 時才會進入 A_k \ A_{k-1}，而 A_{k-1} 讀自 S_k 所基於的同一個版本。由 I1，e 進入 A 之後不會再被套用。
- 修剪的例外靠時間窗口保證：
  - 事件年齡以「建立者第一次看到這筆事件時，成員記錄的伺服器 modificationDate」為準，不以成員給的 `at` 為準（`at` 可能被調快的時鐘拉到未來）。
  - 建立者只接受年齡 90 天以內的事件；A 的 id 保留 120 天（接受窗口仍然是 90／120 天）。
  - 1.17.2（X1）以前這裡寫「A 裡記的是建立者自己的時間，所以 id 被修剪時，同一筆事件的年齡一定已經超過 90 天」——不成立：成員記錄只要被重寫，伺服器時間就變新，閒置超過 120 天的成員裝置回來時會用新的修改時間把同一筆送回去。現在修剪的例外靠「**保留還在記錄上的 id**」：建立者只在這一輪讀到全部 active 成員記錄時才修剪 A／已決定，而且不修剪任何仍出現在那些記錄上的 id（active 有一位讀不到、超過一輪的讀取上限、或這台身分拿不到 → 整輪不修剪；pending 與身分不符的記錄不算；active 成員的記錄比這台新（needsUpgrade）時，關卡 (b) 整筆略過、事件不進候選，改成直接從那一筆記錄解出事件 id 補進保留集合）。正常路徑上，事件要再次被送到建立者面前只有兩條路：(i) 某一筆成員記錄帶著它——那它就還在 A 裡；(ii) 某台成員裝置的 outbox 帶著它，但記錄上已經沒有——那台裝置用 upAt 規則（§3.1 步驟 6b）判定為已有結局，不再送出。建立者自己的 outbox 90 天過期，短於 120 天。
  - 不在這兩條路裡、仍會重複套用的殘留（§9 F1）：(a) 舊版（1.17.0–1.17.2）成員裝置「離開／只清除這台」時仍會整筆告別＋刪除共用的成員記錄（佇列也只認名字）：A 沒有記錄可保留、照天數修剪；閒置的另一台超過 120 天回來（記錄不在，upAt 規則不適用）重新走 §6，`activationEvents` 把 outbox 裡已套用的事件重新寫上記錄，建立者再套用一次。1.17.3 起新版裝置離開時，`activation.reviewedByDevice` 裡還有別台代號就只摘掉自己的代號、清 dataJSON，事件與記錄都留著（§3.5），這條路只剩舊版離開會觸發；新版兄弟被迫重走 §6 時，§6 的上傳視窗（§2.4）讓它至少寫得進去。同一個 Apple ID 的裝置沒走離開就消失（重置、刪 App、Keychain 換值）時它的代號會殘留，最後一台真正的裝置離開只摘自己的代號，留下一筆清掉 dataJSON 的孤兒（F14，與 §3.5「換 Apple ID、刪 App」同級）。(b)（1.17.3 已修）家長先移出、超過 120 天後又重新允許的成員，裝置在那段期間一直沒開（沒走到清掉 outbox 的那一步），移出期間記錄不在保留集合、A 照天數修剪，重新允許後會重送。修法：家長的「允許」把重新允許中的成員（pending、名單上 `lastMergedAt` 有值＝以前 active 過）轉回 active 的那一次條件寫入裡，把這一輪讀到的那一版記錄上**已經超出接受窗口**、又不在 A／已決定的事件記成已決定（略過）；成員端照 I5 移除、不再送，並提示「家長略過了 N 筆」（舊版成員 build 也認得）。超出接受窗口的事件 ledger 本來就不會套用，記成略過只擋掉閒置裝置用新的修改時間把它們送回來；和沒閒置的裝置一致（移出時 `retire` 會清掉整個 outbox）。剩下的邊角：那一輪沒讀到他的記錄（待讀超過 20 位、讀取失敗）、或以前 active 時從沒合併過內容（`lastMergedAt` 是 nil）時不處理。(c)（1.17.3 已修）舊版 1.17.0／1.17.1 移進 `expired` 的事件沒有 upAt（`expired` 是 `[StarEvent]`）：成員路線在 §6 閘門之後、upAt 規則之前，把目前世代的 `expired` 搬回 committed，記錄上那一版已經有的以那一版的伺服器時間補記 upAt（其他世代的不動）；之後和一般事件一樣受 upAt 規則保護。剩下的邊角：升級前這台就已經閒置超過 120 天、記錄上已經沒有它的，搬回時沒有 upAt 可補，仍會重送。
  - 混版本（不能調 minBuild）：舊版 1.17.0／1.17.1 建立者裝置照天數修剪，新版裝置下一輪用本機鏡像（`AppliedMirror`，只記這台成功寫出去過的）把仍在記錄上、同一個 epoch 的 id 補回；在那之前若是舊版裝置先處理了閒置成員回來的那一輪，仍會重複套用。舊版成員兄弟裝置不記 upAt，X1 的兄弟情境在它們身上仍然存在。
  - 容量縮減時（§2.3），保留期與接受窗口一起縮，永遠維持「接受窗口＝保留期－30 天」。
  - A 到上限時停止接受新事件，不修剪窗口內的 id。
  - 1.17.3（審查 P3-2）：「這一輪讀到全部 active 成員記錄」不再是修剪的前提（active 超過一輪的讀取上限、或某一位的讀取長期失敗時，它可能永遠不成立，A 永遠不修剪、約一年到上限）。建立者本機記住每位 active 成員最近一次讀到時記錄上的事件 id——found 而且身分驗過才記（含 needsUpgrade 那一種），記錄不在記成空集合，被略過、沒排進來、身分不符的不變，不再是 active 的刪掉——這一輪沒讀到的 active 成員用記憶補保留集合；從沒讀到過的，第一次沒讀到起 30 天內照舊整輪不修剪，滿 30 天之後不再擋（lapsed：保留集合裡沒有他的 id）。這台身分拿不到時照舊整輪不修剪。正確性：A 裡的 id e 若還在某一筆 active 記錄 R_m 上，而 R_m 這一輪沒讀到——e 在上次讀到 R_m 時就在上面 → 記憶有它；e 是之後才寫上 R_m 的 → 成員裝置寫它時 e 若已在 A 會被 `mergeEvents` 濾掉，只可能是「寫上之後同一個 id 才從別處被套用」，輪流讀（§3.2 步驟 3a）之下 R_m 至多兩輪就會讀到、進候選。殘留：R_m 從那之後一直讀不到 120 天以上；從沒讀到過的成員 lapsed 之後，他記錄上若有別台建立者、或這台升級前自己套用過的 id（升級前沒有記憶）也可能重複（§9 F1）。全部是建立者本機狀態（`<code>.creator.json` 的 pins；降版會被舊 build 丟掉＝回到 1.17.2 行為），名單、ext、成員記錄都不動；同一個 Apple ID 的多台建立者各自輪流、各自記憶。
- 成員端（1.17.1 第二輪 D）：自己的事件不在成員端過期——一直留在 outbox 與成員記錄上、顯示值照算，直到出現在 A 或 extDecidedStarEvents。建立者久未同步時改成提示「建立家庭的裝置已超過 N 天沒同步，這台的 M 顆星星要等它打開 App 才會進家庭資料」（N ≥ 7 時總覽也出橫幅）。以前「超過 90 天就過期、提示沒能傳回」會讓建立者久未開時星星從成員畫面消失（F2）。

**I4（世代）：**
- 事件帶有產生時看到的 `ep`。extEpoch 改變，代表擴充欄位遺失後重建（§4.6）或開關換世代（§7.3），這時 A 可能遺失一部分，或事件效果不確定。
- ep ≠ 目前 extEpoch 的事件不自動套用，改為「等家長確認」，確認卡預設［略過］；重算時也不算進顯示值。
- 例外（實測前必修 C 第二輪）：兌換與約定的扣星／退回照 §4.9 配對——配對的另一筆已經有結局時跟著它（扣星跟著已套用的退回、退回跟著同一輪核准或收下的扣星、成員記的退回跟著扣星），不再單獨等確認；兩筆的淨額一定是 0。

**I5（不遺失、不懸空）：**
- 事件在被 A 或 extDecidedStarEvents 收錄之前，一直留在產生它的裝置 outbox，成員的也留在成員記錄裡。
- 成員只在看到 id 出現在 A 或 extDecidedStarEvents 之後才移除事件。
- 建立者的 outbox 只存在本機，但建立者寫入即套用，所以它只在「本機加星到下一次成功寫入」之間存在；清除或離開前先同步發布（§3.5）。
- 事件的結局只有五種：被套用；家長決定略過（有紀錄）；還在等確認（有卡片）；建立者自己 outbox 的事件超過 90 天而過期（有提示）；（1.17.3）指向已永久刪除小孩的成員事件，由建立者以略過結案（寫進 extDecidedStarEvents，判定條件見 §4.5 最後一列）。成員的事件自 1.17.1 第二輪 D 起不在成員端過期（見 I3）。不會靜默消失。

### 4.5 亂序、重放、衝突與被舊版覆寫的情境

| 情境 | 結果 | 依據 |
|---|---|---|
| 成員 A 的事件比成員 B 的晚產生，卻先被讀到 | 加法可交換，順序不影響結果；夾到 0 除外（已記錄並提示）；全勤暫存器取 `at` 最新者 | §4.2、§4.3 |
| 同一筆成員記錄被讀了兩次（重放） | 第二次時 id 已在 A，略過 | I3 |
| 建立者兩台 1.17 裝置同時套用同一批事件 | 只有一台的條件寫入成功；另一台收到 serverRecordChanged，從較新的記錄重算，那些 id 已在 A | I2、I3 |
| 寫入成功後、改本機之前 App 被殺掉 | 下一輪讀到的 canonical 已含這些事件，outbox 看到 id 在 A 就移除，重算結果正確 | §4.3 |
| 建立者本機加星後立刻同步 | 基準取伺服器值，自己的事件只加一次 | I2 |
| 成員新建小孩並在上面加星 | 建立者端把這個小孩的星星群組中和成 0，星星全部由事件決定 | §3.2 (g) |
| 成員同一個 Apple ID 有兩台 1.17 裝置 | 兩台各自有 outbox，寫同一筆成員記錄時以 id 聯集（衝突就重讀重寫）。鏡射帶來的星星值在沒有無法解釋的差異時，每輪被重算覆蓋 | §4.3、§4.8 |
| 快照裡同一個小孩 id 有兩筆以上（舊版跨家庭匯出、同一個 Apple ID 的重複資料） | 每台、每條路徑只取同一筆（1.17.4 D0，`ChildSnapCollapse`）：星星時鐘最新 → 累積較大 → 指派數較多 → 先出現的那一筆。套用在匯出（本機同 id 多列只匯出一列）、合併配對前（standard 與 canonicalWins）、伺服器快照解碼後（基準 B、§4.7 的 current、建立者合併一起吃）、`apply` 認領（同一個 id 只認領一次）。不刪任何本機列；canonical 下一輪就只剩一筆 | §6.4a |
| 建立者和成員都核准了同一天同一個指派 | 同一個 src，所以同一個 id，只套用一次 | §4.2 |
| 全勤獎勵同一天關掉又打開、或金額來回調 | 暫存器取最終金額，差額只算一次 | §4.2 |
| 建立者 Apple ID 上的舊版裝置用最後寫入者勝覆寫了星星群組 | extDataHash 與 extStarsWritten 偵測，出卡片讓家長確認；家長的選擇轉成 `adj:` 事件 | §4.7 |
| 舊版新建了 family-<code>，ext* 全部遺失 | 用 AppliedMirror 還原 A；無法還原的事件改為等確認（預設略過）；名單全部退回 pending | §4.6 |
| 開關關閉後又重新打開 | generation 變大 → 換新 extEpoch；舊世代事件在成員端依 §6.5 列出並捨棄，在建立者端列為等確認（預設略過）。建立者自己在關閉那一輪（或之後的 1.16 上傳）效果已經上傳的事件，同一次寫入已記進 A（§4.9「建立者裝置照 1.16 上傳時的結算」），不上卡、不再套一次 | §7.3、§4.9 |
| 事件指到的小孩已被刪除（或延遲刪除中） | 事件保留，不套用。小孩復原後照常套用——基準 B 從 `extStarsWritten` 留著的最後 canonical 值補回，不是從 0 起算（§4.7 最後一條）；小孩永久刪除時，建立者自己的事件在 90 天後過期（建立者 outbox 的過期在每一輪同步開頭做）；成員的事件（1.17.1 第二輪 D 起成員端不過期）由建立者以略過結案（1.17.3，H4-4）：合併後的匯出快照沒有他、不 parked（`PendingChildDeletions` ∪ vault 30 天內）也不在延遲清單、這一次要寫的刪除紀錄沒有他的 profile 紀錄、寫入之前記錄上的 `extStarsWritten` 沒有他、這一輪合併鏈上的成員快照都沒有他、profile 墓碑最新一筆已滿 90 天、這一輪 held 的事件沒有任何一筆指向他而且 `at` 晚於那一筆墓碑（審查 P3-2：有的話就是刪除之後還有裝置在替他記星星）——七個條件全部成立時，在和 A 同一次的條件寫入裡以 skipped 寫進 extDecidedStarEvents，成員看到就從 outbox 與記錄移除（1.17.0 起每一版都認得；1.17.0–1.17.2 成員會算進「家長略過了 N 筆」）。不可逆：小孩在刪除 90 天後才被成員卡片［保留］或因編輯而復活時，那段期間的星星不會回來；另外兩種情況只有第 7 條擋得住、而且要有人在那段期間替他記過星星：(a) 成員在 90 天內按了［保留］，但他的內容一直沒進合併鏈（記錄被事件塞滿而內容延後，或記錄超過 60 天沒更新只收事件），(b) 同一個 Apple ID 的另一台建立者把他 park 著、一直閒置（`extStarsWritten` 的續帶只撐到刪除紀錄的 30 天）——按了［保留］之後一顆星都沒記、或 park 的那台一直沒開，滿 90 天照樣結案。第 7 條比的是事件記錄時的 `at`：刪除前一刻在時鐘偏快的裝置上記的事件也可能晚於墓碑，方向是不結案（由 §2.4 的保留預算讓新事件照樣前進）。沒有墓碑（被 180 天修剪掉）的不結案；1.17.0–1.17.2 建立者不做這件事 | I5 |
| 成員送出的時間戳偏快 | `at` 記錄時夾到 now＋1 天、建立者端再夾到 modificationDate＋5 分鐘；年齡以伺服器時間為準 | I3 |

### 4.6 擴充欄位遺失的偵測與已決定事件

建立者讀到 family-<code> 時，依序檢查：

1. **有 dataJSON 但沒有 extEpoch。** 這是第一次啟用，或舊版新建了記錄。
   - 產生新的 extEpoch。
   - 如果本機 AppliedMirror 存在，先把鏡像裡的 A 與 extDecidedStarEvents 聯集回來（全勤暫存器只在伺服器上沒有 epoch 時還原；starsWritten 只補記錄上沒有的小孩、不看 epoch——parked 小孩的基準暫存才不會跟著 ext 一起消失，§4.7 最後一條），再寫出。
   - 如果這台曾經寫過 extEpoch，顯示「雲端的同步紀錄被舊版重建，成員需要重新允許；有 N 筆星星變動等你確認」。名單全部退回 pending。
2. **成員記錄的 epoch 不等於 extEpoch。** 這位成員的內容照常合併，但星星事件只列出來，不自動套用。
   - 家長在確認卡上逐筆或整批選［套用］或［略過］，**預設［略過］**，卡片註明「這些變動可能已經套用過，套用可能造成重複」。
   - 選［套用］時，把 id 加進 A 再套用；選［略過］時，把 id 以 skipped 寫進 extDecidedStarEvents。
   - 成員看到自己的事件出現在 A 或 extDecidedStarEvents，就從 outbox 與記錄移除；被略過的會在成員裝置顯示一次「家長略過了 N 筆星星變動」。

### 4.7 偵測舊版寫入者覆寫星星（extDataHash 與 extStarsWritten）

- 1.17 每次寫入 family-<code> 時（不論開關狀態，只要記錄上有 extEpoch），都把 dataJSON 的 SHA-256 記在 extDataHash，把每個小孩的星星群組記在 extStarsWritten。這樣同 Apple ID 上暫時處於關閉狀態的 1.17 寫入，不會被誤判成舊版。
- 讀取時如果 `SHA256(dataJSON) != extDataHash`，代表上一次寫 dataJSON 的是舊版（1.16、1.13 或 1.12 以前）。這一定是建立者 Apple ID 的舊裝置，因為不同 Apple ID 的舊版在 Create 權限下寫不進去。
- 偵測到之後逐一比對每個小孩：星星群組和 extStarsWritten 不同，就代表舊版改過星星，可能蓋掉了 1.17 剛套用的事件。確認卡內容：「建立家庭的 Apple ID 上有舊版裝置（裝置名稱：record.deviceName）改了『X』的星星：1.17 記錄的是 42，現在是 37。最近套用的變動有：…。［保留 37］［改成 42］［手動輸入］」。
- ［改成 42］與［手動輸入］都產生一筆 `adj:<uuid>` 事件（差額＝目標值－目前 canonical 值），走一般套用流程，不直接改值，否則下一輪重算會蓋掉。
- 建立者裝置的設定頁會列出「最近 30 天寫過這個家庭的舊版裝置」，並提示更新。
- **沿用 ≤1.7 的 `deviceName`（1.17.4 第 3 項 3a）**：≤1.7 冷啟動讀 family-<code>，`deviceName` 和自己的識別碼不同就跳「收到同步資料」，按［套用］是整份覆蓋本機（§8 建立者 Apple ID 表的 1.7 那一列），同一個 Apple ID 經私有庫鏡射把它的刪除帶進 1.17 那台。所以 1.17 讀到 family-<code> 時，若 dataJSON 的 `version ≤ 3`、`lastModifiedUserRecordID` 解析後＝這台的 Apple ID（`__defaultOwner__`，或建立者路線手上已有的實名）、`deviceName` 非空且不是這台的識別碼，就把那個識別碼存在本機 `LegacyAlertMimic.<code>`（只留最新一台；180 天沒再看到 v3 寫入就忘掉），之後寫 family-<code> 的 `deviceName` 改寫成它——1.7 就不會再跳提示。建立者路線與開關關閉的 1.16 路線都做（1.16 路線不問身分，只認 `__defaultOwner__`；指揮官決定，待 Austin 確認）。只動既有欄位 `deviceName` 的值：1.8 以後只寫不讀 `deviceName`，1.17 自己只拿它當這張卡上的裝置名稱與舊版寫入者清單的鍵（真正的舊版寫入仍靠雜湊偵測）；`extWriter`、刪除紀錄的 vaultRef、整個家庭的刪除標記照舊用這台真正的識別碼。學到之前、或那台重裝換了識別碼，仍可能跳——這張卡與舊版裝置清單加一句「舊版裝置若跳出『收到同步資料』，請按［略過］、不要按［套用］，並盡快更新到最新版」（3b）。不同 Apple ID 的 ≤1.7 成員寫不進 family-<code>（Create 權限），學不到它，它照舊跳提示，但它的［套用］只影響它自己的 Apple ID。
- **extStarsWritten 的第二個用途：等家長決定刪除的小孩的基準暫存**（第 6a 個 PR 驗收複驗發現）。被成員的標記判死、park 進 PendingChildDeletions 的小孩不匯出，之後 dataJSON 就沒有他；家長按［保留］那一輪他回到快照，若 B 沒有他，§4.3 的 V 會從 0 起算，他原本的星星整組遺失。所以建立者每次寫入時，除了快照裡的小孩，也把 **parked 小孩在 B 裡的星星群組**留在 extStarsWritten；讀取時 B ＝ dataJSON 的值 ∪ extStarsWritten 裡 dataJSON 沒有的小孩（dataJSON 有的一律以 dataJSON 為準）。暫存放在記錄上而不是本機，因為建立者 Apple ID 的另一台裝置也可能 park 同一個小孩、也可能是按［保留］的那一台。記錄上既有、這一輪不在快照也不在 parked 集合的暫存項目，看這台上一輪認不認得（AppliedMirror 裡自己寫出去、且不是續帶的小孩）：認得而現在沒有了：記錄上這個小孩的刪除紀錄指向這台的 vault（＝這台按了［刪除］，或這台偵測到的刪除，而 vault 已經過期），這一次寫入就丟掉；指向另一台、或沒有 vault 參照（＝刪除是另一台做、經私有庫鏡射過來的；1.17.2 6b），和不認得的一樣在紀錄的 30 天內續帶——以前一律丟，另一台之後按［保留］寫回時 B 沒有他，(g) 中和成 0；不認得＝另一台建立者裝置 park 的小孩（這台本機從沒有他，沒有東西可 park），原樣續帶並在 AppliedMirror 記成續帶——否則另一台只要在小孩建立到被刪除的整段期間沒同步過，它的下一輪就會把暫存洗掉。舊版重建把 ext 洗掉時由 AppliedMirror 一起還原（§4.6）。逐一比對時只看 dataJSON 有的小孩，暫存項目不會被誤判成「舊版改過」。PR6b 的 vault 復原（§5.3）用同一份基準。

### 4.8 無法解釋的本機星星差異（同 Apple ID 的舊版裝置或未發布的兄弟裝置）

**問題。** 建立者或成員 Apple ID 上的另一台裝置改了星星，經私有庫鏡射到這台。若它是 1.16 且還沒寫回 family-<code>，1.17 每輪重算會把它蓋掉，再經鏡射傳回 1.16，1.16 永遠寫不出不同的星星，§4.7 偵測不到。若它是同 Apple ID 的另一台 1.17，它的事件稍後就會發布，這時如果立刻把差額轉成事件，就會重複加星。

**規則：**
- 重算前比對：本機 starsUpdatedAt 比 canonical 新、而且本機值 ≠ canonical＋自己的待套用事件，就記為「無法解釋的差異」，記下發現時間，**這一輪不覆蓋這個小孩的星星**。
- 之後每輪重新比對。只要差異消失（兄弟 1.17 裝置發布了，canonical 追上），就清掉記錄。
- **清除條件是「差異消失」，不是「沒有待套用的事件」。** 第 4 個 PR 的驗收建議過「`canonical ＋ 待套用 == canonical` 就清掉旗標」，用來解掉下一條的殘留；這一條沒有採用：F18（同 Apple ID 的 1.16 裝置加扣的星星）正好就是「一筆待套用事件都沒有」的情況，照那條規則會直接拿 canonical 蓋掉 1.16 加的星星、再經鏡射傳回去，等於回到 §4.8 要解決的靜默遺失。殘留的旗標由寬限期後的確認卡收尾。
- **已知殘留（第 7 個 PR 收尾）**：這一輪淨變動為 0 時 `StarEventLedger.apply` 不前推星星時鐘（`.advanceWhenChanged` 只在值真的變了才推），所以「本機時鐘比 canonical 新」會一直成立，旗標自己翻不回來，只能靠確認卡收掉——純顯示落差（例如兩台同時兌換、canonical 夾到 0）也會出卡片。要讓它自己翻回來又不犧牲 F18，得知道本機那筆變動是誰寫的：第 7 個 PR 做卡片時一併記「這台自己最後一次寫進本機 store 的星星值」，本機值等於它＝差異是自己造成的，直接採用 canonical；不等於＝鏡射來的別台，照舊出卡片。
- 寬限期（30 分鐘，而且至少經過 2 輪成功讀取 family-<code>）後仍然存在，就出確認卡：「這台『X』的星星和家庭資料差 ＋3，可能是同一個 Apple ID 上的舊版裝置加扣的。［加進家庭］［以家庭資料為準］」。［加進家庭］產生 `adj:<uuid>` 事件；［以家庭資料為準］直接照 §4.3 覆蓋。
- 成員 Apple ID 上的 1.16 裝置（F18）用同一套規則降級處理：不再靜默遺失，改為家長確認。
- 代價：同 Apple ID 的兩台 1.17 之間，星星可能暫時顯示不同的值，最長到下一次發布或寬限期結束。這是已知取捨，寫進設定頁的說明。

### 4.9 扣星與退回的配對（實測前必修 C，2026-09-23 兩輪）

**不變式。** 被拒絕的兌換、被撤銷或補救的約定，扣星與退回兩筆事件的淨額**一定是 0**——兩筆一起套用或一起不套用，不論以什麼順序到達、在哪一輪被套用、有沒有換世代、家長按［套用］或［略過］。**唯一例外**是「開關關閉時代」的舊兌換：扣星當時照 1.16 直接寫進家庭資料、沒有扣星事件，它的退回照常套用，不可變成星星遺失。

**配對表**（`StarEventSource.pairedDebit(of:)`／`pairedCredits(of:)`，兩個方向逐字對稱；id 段原樣保留、不是 UUID 的不配對）：

| 扣星 | 退回 |
|---|---|
| `rdm:<id>:spend`（兌換） | `rdm:<id>:refund`（拒絕兌換） |
| `pen:<id>:apply`（記約定） | `pen:<id>:revoke`（撤銷）、`pen:<id>:makeup`（補救） |

**規則**（`StarEventLedger.apply` 的兩趟；A／批內重複／已決定三道照舊在最前面）。**第一趟：扣星看配對退回在這一輪之前的結局**（退回在這一批的結局反過來跟著扣星，所以只看 A 與已決定清單）：

| 配對退回之前的結局 | 扣星 |
|---|---|
| 任一筆已套用（在 A，或已決定清單是 applied；優先於略過） | 跟著套用，**不過世代檢查、不上卡** |
| 任一筆已被略過（已決定清單是 skipped、不在 A） | 跟著略過，以 skipped 記進已決定清單 |
| 都還沒有結局 | 有 `discarded` 標記（成員 §6 捨棄的，§4.1）而且家長沒在卡片上按過［套用］→ 略過並記下；其餘照一般規則（舊世代的等家長確認） |

**第二趟：退回看配對扣星在這一輪的結局**：

| 配對扣星 | 退回 |
|---|---|
| 已略過（已決定 skipped、不在 A；或這一輪才跟著配對規則略過） | 跟著略過，以 skipped 記進已決定清單 |
| 在這一批、這一輪沒有結局（等確認、小孩刪除中、過期、A 滿了） | 跟著等：不套用、不進 A、不記決定、不上卡 |
| 這一輪一起收下，或家長對它按過［套用］（已決定清單是 applied） | 跟著套用，**不過世代檢查** |
| 更早就照一般規則扣過（在 A，沒有 applied 決定） | 成員記的退回跟著套用、不過世代檢查；建立者記的退回照一般規則（舊世代的上卡，見下面的已知例外） |
| 哪裡都找不到 | 同一筆約定的另一筆退回已被略過 → 跟著略過；否則照常套用（開關關閉時代的例外，也涵蓋扣星還在別台裝置 outbox、之後才到的情況——那時由第一趟讓扣星跟著套用）。成員記的退回不過世代檢查；建立者記的舊世代退回照一般規則 |

呼叫端（建立者 planner，`CreatorPublishPlanner.recordDecisions`）把三種「跟著略過」（`StarApplyResult.pairSkipped`）在**同一次條件寫入**裡以 skipped 寫進 extDecidedStarEvents；家長在卡片上對一筆扣星按［略過］、而它這一輪跟著已套用的退回被套用時，不另記略過（A 裡有它就是套用過了）。第三輪（性質測試抓到的兩個缺口）再補兩種也不記：
- **跟著配對的另一筆、只是這一輪先保留的**（`StarApplyResult.followingPair`：扣星跟著已套用的退回、退回跟著同一輪收下或核准的扣星、成員記的退回，這一輪因為小孩刪除中、過期或 A 滿了而沒被收下）。家長按的是更早那一輪出的卡；記了略過就永遠擋住它，小孩復原後淨多 cost 顆（種子 1464、1559）。
- **更早就已經在 A 的**（另一台還掛著舊卡片，家長在那一台按了［略過］）。記了會把家長在另一台按過的 applied 蓋成 skipped，之後才到的建立者舊世代退回就找不到「扣星被核准過」，照下面的已知例外上卡，預設略過就淨少 cost 顆（排查種子 8095、8174、8831、11354）。

**為什麼成員記的退回不看世代。** 成員寫不進 family-<code>（`_icloud`＝Create），開關關閉期間也不上傳，成員的事件只可能經過帳本進家庭資料，沒有「效果已經照 1.16 進過家庭資料」的不確定。同一個 id 只要有一份是成員記的（成員與建立者都按了拒絕），就照成員的規則，免得同一個 id 一份上卡、一份被套用。例外待決定：建立者那一份的效果如果已經照 1.16 上傳過（關閉那一輪交代不出來、沒結算），照成員的規則自動套用就重複加（排查種子 3028，§9 F27 (e)）。

**已知例外（建立者的舊世代退回，F25；實測前必修第三輪重估後採用保守預設）。** 建立者裝置記的舊世代退回、而扣星更早就照一般規則扣過（沒被核准過、也不是同一輪收下）：**照舊上卡片讓家長決定（預設略過）**。第二輪時它多半是開關關閉那一輪還沒發布、已經照 1.16 上傳過的退回（§7.3「開啟變成關閉」：建立者的本機星星含 outbox 裡還沒發布的事件）。第三輪起，那一輪（以及建立者裝置其他照 1.16 上傳的時候）同一次寫入會把效果已經在上傳裡的事件記進 A（下面「建立者裝置照 1.16 上傳時的結算」）：這樣的退回、扣星都已在 A，不會上卡，主要來源消失了。剩下還會上卡的，只有這台的 1.16 上傳沒能結算它的情況：(1) 效果沒進過家庭資料：這台記下退回之後、到換世代之前一次上傳都沒成功（整段離線、每一輪都因覆寫未就緒整輪跳過），或那段期間小孩正等家長決定刪除、沒有上傳——照預設略過淨少那幾顆（家長按［套用］就對）；(2) 這台上傳過，但那個小孩的星星交代不出來（F27）——效果照 1.16 進了家庭資料，照預設略過才對（按［套用］會重複）；(3) 舊版重建記錄（F5、F29）或建立者修復新建記錄（F28）之後才到。仍然不自動套用：記錄上 (1) 和 (2) 長得一樣（都只有「扣星在 A、退回不在」），自動套用在 (2) 會重複加星，這正是建議一（§7.3「關閉後再次開啟」）要靠換世代擋住的東西，配對規則不能替它開後門。預設略過只會少、不會多，家長仍可在卡上按［套用］（主對話 2026-09-23 拍板採用保守預設）。同一類還有兩種邊角：同一筆約定的另一筆退回已經生效、扣星還沒到或跟著它套用，這一筆建立者的舊世代退回上卡被略過；同一個退回 id 另有成員記的一份（兩位家長都按了拒絕），在家長略過之後才送到，也被這個略過擋住（同一個退回，效果一樣可能已經照 1.16 上傳過）。性質測試把這一類計成 `lwwProtectedCredits`、在 (P2) 放行（第三輪起模擬器有關閉那一輪的 1.16 上傳：效果照 1.16 進了家庭資料的退回算已生效，略過它不算翻盤；放行的只剩效果沒經過任何一次上傳的，例如開著時加 generation 的換世代），條件收得很窄：略過的是退回、是家長（或收斂時的預設）按的、這一次寫入候選裡它的副本全是建立者的舊世代事件、扣星不是家長核准的、也不是和它同一輪收下的。

**三條路徑（第二輪修正）。**
1. **必須修**：扣星與退回都在舊世代，家長對扣星按［套用］→ 第一輪修正後退回在下一輪單獨上卡，按預設［略過］就少 cost 顆（驗收探針：兌換 6、約定 5，應為 10）。現在同一輪跟著套用；扣星在更早的輪次被核准、退回之後才到也一樣（已決定清單記著 applied）。
2. **殘留一**：退回比扣星先套用（家長在建立者手機拒絕兌換時，成員或另一台建立者裝置的扣星事件還沒到，配對找不到就照常退），之後扣星在舊世代卡被略過 → 淨多 cost 顆（第一輪 2,000 序列中 170 個序列、208 筆，當時列為已知殘留）。現在扣星跟著已套用的退回套用、不上卡，家長的［略過］蓋不掉。
3. **殘留二**：§6.5 換世代啟用時成員記錄以空的事件清單重寫，舊世代的扣星被丟掉、兌換內容卻已經合併進家庭資料；之後按拒絕，退回找不到配對就照常退 → 淨多 cost 顆。現在成員把舊世代的扣星加上 `discarded` 標記留在記錄上（§6.5），建立者以略過結案，退回跟著略過。

**殘留二選「留下略過的決定」而不是「另存配對資訊」。** 標記跟著事件本身走在既有的 starEventsJSON 裡：(1) 不必新增 CloudKit 欄位——Production schema 要先部署，忘了部署的話成員記錄整筆寫不進去；(2) 成員記錄本來就會帶著事件直到建立者給出結局（§4.4 I5），捨棄的決定不會在半路消失；(3) 建立者寫進 extDecidedStarEvents（保留 120 天）之後，之後才到的退回也找得到這個結局；(4) 只有真的存在過的扣星事件才會被標記，「開關關閉時代的舊兌換」沒有扣星事件，退回照常套用，不受影響。沒採用的兩種：只在捨棄清單記 id（拿不到事件本身，退回已經先套用時扣星無法跟著套用，而且要改合併關卡讓建立者讀捨棄清單）；建立者記住「上過卡、後來不見」的扣星（成員記錄某一輪讀取失敗也會「不見」，會被誤判成捨棄）。只標記扣星、不標記其他舊世代事件：任務核准的 id 由（指派, 日期）決定，對齊之後家長可能重新核准同一個實例，留下一筆略過會把新的那一次也擋掉；退回原樣留著、照上表跟著扣星走（標記成略過的話，扣星已經扣過的那一種會變成淨少星）。

**建立者裝置照 1.16 上傳時的結算（實測前必修第三輪，必修二）。** 建立者裝置照 1.16 路線上傳本機星星的每一種時候（開關關閉那一輪、關閉期間、低於 minBuild、拿不到身分或還沒釘住；路徑清單見 §7.3），本機星星已經含 outbox 裡還沒發布的事件（`PointsService` 直接改本機值），1.16 的最後寫入者勝把它們的效果寫進了 dataJSON，A 卻沒有它們。修正前：重開（換世代）後扣星上舊世代卡，拒絕的退回跟著扣星等、跟著略過——家長按［套用］（再扣一次）或［略過］都淨少 cost 顆（上一輪驗收探針：初值 10、兌換 4、R0 到 R4 停在 6）；低於 minBuild 則是升級後同一個世代把它們再套一次。現在：**同一次寫入**把「效果已經在這次上傳的星星裡」的事件記進 A（不帶 δ），和含有它們效果的 dataJSON 原子地一起寫出（`LegacyUploadSettlement`）。之後它們是「已套用」：不再套一次、不上舊世代卡，配對的退回照上表（扣星在 A、沒有 applied 決定）套用，淨額回到 0。

「效果在不在上傳裡」逐個小孩用數字驗證，不猜（U＝這次要上傳的星星，B＝這一筆記錄的伺服器基準，只看建立者記的、還沒結局的事件）：

| 驗證 | 對得上時 |
|---|---|
| U ＝ 帳本照一般規則算這台自己事件的值（目前世代的收下、舊世代的等確認、配對規則照走） | 收下的記進 A；配對規則略過的同一次寫入記成 skipped |
| U ＝ 同上、但這台自己的舊世代事件當成家長核准過的值（換世代之後這台還沒發布過，效果還在本機） | 同上 |
| U ＝ 上面任一種 ＋ 被配對規則扣住的扣退事件的 δ（扣星已被略過、或還在卡上等確認，這台卻按了拒絕） | 本機含了帳本這一輪不會套用的效果，照 1.16 上傳就是淨多：**上傳改成帳本的值**，寫入成功之後本機拿掉同一筆差額；扣住的事件先留在 outbox（下一輪本機不再含它的效果時照第一列記略過——同一次就記略過的話，寫入成功、改本機之前被殺掉，下一輪就沒有事件交代本機多出來的那一筆，又照 1.16 上傳成淨多） |
| 都對不上 | 這個小孩不結算、照 1.16 上傳（F27） |

A、已決定清單、全勤暫存器三個欄位任何一個在這一筆記錄上解不開，一筆都不結算（寫回去會把解不開的原值洗成空的）。成員記的事件不看（成員的事件只經過帳本進家庭資料）。outbox 本身不刪（§7.3「開啟變成關閉：不刪任何東西」），下一次建立者路線看到它們在 A 才照 §4.4 I5 移除。

**例外與已知限制（清單）。**

| 項目 | 情況 | 方向 |
|---|---|---|
| 唯一例外 | 開關關閉時代的舊兌換：扣星照 1.16 直接進了家庭資料、沒有扣星事件，它的退回照常套用 | 不是遺失、也不是多給 |
| F25 | 建立者的舊世代退回上卡、預設略過（剩下的三種來源見上面「已知例外」） | 只會少；家長可按［套用］ |
| F26 | 舊版重建 ext ＋ 還原那一台的鏡像沒有扣星的略過決定 ＋ 成員已照那個決定移除扣星 | 淨多（雙重事故，極低） |
| F27 | 建立者裝置照 1.16 上傳時，某個小孩的星星交代不出來（不結算） | 兩個方向都有；第三輪性質測試看到淨多的路徑不只一種，見 §9 |
| F28 | 建立者修復新建記錄時 outbox 還有沒發布的事件（新記錄沒有 ext 可寫） | 只會少 |
| F29 | 結算之後、這台下一次建立者路線之前，舊版重建了記錄（鏡像還沒有這幾筆） | 只會少（雙重事故） |

**已知限制。** 舊版重建把 ext 洗掉的同時，還原那一台的鏡像沒有扣星的略過決定、而成員已經照那個決定把扣星從記錄移除（和 F24 同類的雙重事故）→ 之後成員記的退回找不到扣星就照常退，淨多 cost 顆（F26）。另有 F30（§9；0f09c2f 獨立驗收找到、之前就有的缺口）：扣星還在舊世代卡上時關掉開關，關閉期間家長拒絕同一筆兌換（記錄器停著，沒有退回事件），換世代重開後照預設略過，淨多 cost 顆；延到開啟雙向的下一版修（§13）。**2026-09-25：已修（eeb2975），見 §9 F30。**

---

## 5. 刪除

### 5.1 成員可以刪一切（家庭本身除外）：傳播方式

```
 成員裝置（1.17）                          建立者裝置（1.17）                           其他裝置
 ───────────────                          ───────────────                           ──────────
 照既有 UI 刪任務／獎勵／等級／成長／約定／小孩
   → 本機照既有規則刪（寫 tombstone）
   → 成員記錄的 dataJSON 帶著 tombstone
                        ──讀──>  MemberMergeGate (h)：
                                 候選 ＝ 成員標記 − canonical 標記
                                 新刪除 ＝ 會殺掉本輪前本機實體、且未決定過的候選
                                 ├ 先寫 PendingPublishJournal（持久）
                                 ├ 每筆寫一個 DeletionVault 檔
                                 ├ 小孩：§5.4（延遲或立即）
                                 └ mergeRemote → 標記併入 Family.tombstones
                                   → 匯出到 canonical（摘要同次寫進 extDeletionLogJSON）
                                                          ─────發布────>  1.17／1.16：照既有規則套用
                                                                          小孩 → 兩段式確認卡（§5.2）
                                                                          1.13：小孩 → 串聯硬刪（§5.5）
```

- **成員端完全沿用現有的刪除 UI 和規則。** 1.17 不新增任何限制。
- **舊的刪除標記不算新刪除。** 成員快照帶著從 canonical 繼承來的標記，也可能帶著建立者已經［保留］或［復原］過的舊標記；只有「會真的殺掉建立者本機實體、而且沒被決定過」的才算新刪除（§3.2 (h)）。
- **刪除後又編輯會讓實體復活，這條規則照舊。** 實體的 updatedAt 比標記新就會復活（SnapshotMergeService.swift 規則 2，:120-134）。復原刪除就是靠這條規則（§5.3）。
- **成員不能刪除整個家庭。** 成員沒有入口（FamilyDeletionOptions），伺服器端也有 `_creator`＝Write 擋著；成員記錄裡也沒有任何欄位能表達「刪除家庭」。

### 5.2 接收端既有的兩段式小孩刪除（1.16 以上，照舊）

- 小孩的刪除標記在 1.16 以上的裝置上，不會直接刪除小孩：合併會把小孩放進 PendingChildDeletions（SnapshotMergeService.swift:1077-1096），家長總覽會出現 PendingChildDeletionCard，家長選［保留］或［刪除］（FAMILY_DELETE_1.16_SPEC.md §15.2）。
- 建立者裝置合併成員發起的刪小孩時，走的也是同一條路：小孩放進 PendingChildDeletions、出現卡片，匯出時排除這個小孩。
- 建立者如果選［保留］，小孩的 updatedAt 會變成晚於標記，下一輪發布到 canonical 後，全家（包括 1.13）依規則 2 復活這個小孩。這筆 (id, kind, deletedAt) 同時寫進 DecidedDeletions，成員舊記錄上的同一個標記不會再被判成新刪除。刪除端的成員下一輪讀 canonical 時，也會拿回這個小孩。
- 卡片文案沿用「另一台裝置刪除了『X』」，口吻中性。1.17 可以補一行「由『媽媽的 iPhone』發起」，暱稱取自名單。
- 注意：發起刪除的那台成員裝置沒有這張卡片，因為發起端是直接硬刪（§5.4）。

### 5.3 建立者的可復原刪除紀錄

**資料：**
- `DeletionVault/<code>/<ISO 時間>-<kind>-<entityId>.json`：每筆成員刪除一個檔案，只存被刪的實體與它的相依資料（小孩則是完整 ChildSnap：指派、成長紀錄、30 天任務實例、90 天兌換，以及當時的星星群組）。只存在建立者裝置本機，不鏡射、不上傳，保留 30 天。
- `extDeletionLogJSON`：摘要，放在 family-<code> 上，讓建立者 Apple ID 的每台 1.17 裝置都看得到清單。每筆的 `vaultRef` 記錄存放完整資料的裝置名稱與檔名；`decision` 記錄已保留、已復原、已撤銷。
  - 裝置名稱（實測前必修 B，2026-09-23）：`vaultRef` 的裝置部分是 per-install 識別碼（比對鍵）；給人看的名字另存 `vaultDeviceName`，值是建立者在那台設定頁「這台裝置的名稱」自己取的（本機 `creatorDeviceLabel.<code>`，比照成員暱稱：上限 40 字、不自動帶入裝置名稱或 Apple ID 名稱），**沒取就不寫**，讀的那台顯示「另一台家長裝置」。不寫 `UIDevice.name`（iOS 16 起沒有 entitlement 只回「iPhone」，而且這一欄 `_world` 可讀）。名字在偵測那一刻寫進摘要，之後改名只影響之後的紀錄；journal 把 `vaultRef` 換成另一台時名字跟著換。舊資料已寫的名字照常顯示。
- 隱私取捨：被刪資料的完整內容不放上公開庫，因為那會讓刪掉的資料在 `_world` 可讀的記錄上多留 30 天。摘要只有種類、標題、時間和暱稱。
- 例外（F23，Austin 2026-09-22 接受）：等家長決定的小孩，星星三個數字會留在 `extStarsWritten` 直到決定為止，這是 §4.3 基準暫存的必要條件（PR6a 8810ce3、a557d0e）。
- 範圍延長（Austin 2026-09-23 確認 PR6b 設計 §11 第 1 件）：按［刪除］後暫存再留 30 天（與 vault 同壽命），換來 30 天內復原時基準不從 0 起算。同時確認：§6.4 到期時重蓋標記時間戳（活動不靜默撤銷，只有家長按［撤銷］才算）、§6.1 `heldChildDeletionHours` 缺席＝24（Console 建 appconfig-v1 時明確填 24）、§8 的最小清單與橫幅在 6b 先出、打磨留 PR7。
- 範圍延長（1.17.2 6b）：同一個期限延伸到同一個 Apple ID **沒有 vault 的另一台建立者**——刪除經私有庫鏡射過來時，那一台也續帶暫存到刪除紀錄的 30 天期限（§4.7 最後一條），不再一發布就丟掉（以前它一丟，之後成員按［保留］在那台合併時小孩從 0 起算）。範圍和上一條相同：只有三個數字，期限以刪除紀錄的 `deletedAt` 起算 30 天。殘留：1.17.0／1.17.1 的建立者裝置仍會把暫存丟掉。

**UI：** 位置在設定頁的「家庭成員」下方，入口叫「最近刪除（30 天）」。

```
 最近刪除
 ┌──────────────────────────────────────────────────────┐
 │ 任務「刷牙」  由 媽媽的 iPhone 刪除 · 10/02 08:12       [復原] │
 │ 獎勵「看卡通 30 分」 由 小倢的 iPad 刪除 · 10/01 19:40   [復原] │
 │ 小孩「沛沛」 由 媽媽的 iPhone 刪除 · 延遲發布中（剩 18 小時） [撤銷] │
 │ 成長紀錄 2 筆  由 媽媽的 iPhone 刪除 · 09/30          [復原] │
 │ 約定「晚睡」 由 媽媽的 iPhone 刪除 · 09/12   [復原]（反灰：完整資料不在這台） │
 └──────────────────────────────────────────────────────┘
 完整資料存在「Austin 的 iPhone」。在其他裝置上只能看清單。
```

- **［復原］的做法。**
  - 從 vault 取出這個實體的快照，本機重建或更新，updatedAt 設為 `max(now, 標記時間＋1 秒)`，再觸發同步。
  - 依規則 2，實體會在全家復活，標記會被丟掉。1.13 已經硬刪的等級、成長紀錄和約定紀錄，也會從 canonical 拿回來。
  - 復原會影響星星時（例如復原小孩），星星只以「這台鏡像裡的暫存」（＝記錄上的 B[X]，§5.4／設計 §5.5）
    當種子重建——不直接寫值、**也不記事件**。鏡像沒有他的暫存 → 整個復原不做、提示「請先完成一次同步
    再復原」；同步一輪會把記錄上的暫存（parked ∪ vault 30 天內）續帶回鏡像，種子就有了。
    **不以 `restore:` 事件補差額**（6b 驗收 B1）：「這台鏡像沒有」≠「記錄上沒有」——另一台建立者裝置
    可能已發布他的暫存（這台從 park 起條件寫入一直失敗時鏡像就是舊的），差額事件下一輪會和暫存相加、
    同一批星星算兩次（F1）。真的沒有任何暫存（F24 雙重事故）則持續提示先同步——失效方向安全：
    多按一次同步、極端下復原不了，但絕不雙算。
  - 這筆 (id, kind, deletedAt) 寫進 DecidedDeletions 與摘要的 `decision`，之後成員舊記錄上的同一個標記不再提示。
  - 需要家長 PIN。
- **vault 不在這台或已過期：** ［復原］反灰，並說明「完整資料存在『Austin 的 iPhone』」或「已超過 30 天」。
- **小孩的復原。** 已經確認刪除的小孩，從 vault 取出 ChildSnap 重建後走同樣的規則 2。日記不在快照裡，救不回來，卡片上要寫明。延遲發布中的小孩刪除用的是［撤銷］（§5.4）。
- **這份紀錄不做什麼。** 它不擋成員的刪除，也不需要建立者核准才生效（Austin 決定 2）。它只是事後的保險。
- **刪除的通知。** 每次合併到成員發起的新刪除，建立者裝置顯示一次橫幅：「媽媽的 iPhone 刪除了 2 項，可在『最近刪除』復原」。已決定過的不再顯示。這取代設計 B 的「超過 5 筆且超過 20% 才暫緩」門檻。

### 5.4 刪小孩的發布延遲（Austin 2026-09-19 確認採用：延遲一天，這是延遲，不是限制）

**要解決的問題。** 小孩標記一發布到 canonical，1.13 裝置下一輪就會硬刪（§5.5），沒有撤回的機會。

**提議的做法：**
- 建立者合併到成員發起的小孩標記時，先不併入 Family.tombstones，而是放進 `extHeldTombstonesJSON`，期限是 `heldChildDeletionHours`（預設 24 小時）。
- 在這段期間：
  - 建立者裝置的小孩照常顯示，「最近刪除」裡顯示［撤銷］和剩餘時間。
  - 建立者按［撤銷］：從延遲清單移除，把小孩的 updatedAt 設為晚於標記，寫進 DecidedDeletions。成員下一輪讀 canonical 時會拿回這個小孩（規則 2）。
  - **成員自己後悔：請建立者在「最近刪除」按［撤銷］。** 發起端的成員裝置在刪的時候已經在本機硬刪了小孩（SettingsView.swift:2021-2022：appendTombstone 後 modelContext.delete），沒有可以保留的本機副本，也沒有兩段式卡片。成員端「撤回我的刪除」（移除本機標記、從 canonical 重建小孩，日記救不回來）不在 1.17 範圍，要做需另估。
- 期限到了，不需要任何人確認，就自動把標記併入合併，之後走 §5.2 的正常流程。

**為什麼不能只延遲 canonical 匯出。**
- Family.tombstonesData 在主 store 裡，會經由私有庫鏡射，傳到建立者 Apple ID 的其他裝置，包括 1.13 的舊 iPad（Family.swift:43-47）。1.13 合併時會把本機標記和遠端標記取聯集，照樣會硬刪。
- 所以延遲期間，標記必須放在 Family 之外（ext 欄位加上建立者本機），不能寫進 Family.tombstones。

**成本與取捨。**
- 實作約 1 天。代價是其他家長要晚 24 小時才看到小孩被刪。
- Austin 如果認為延遲也算限制，就把 `heldChildDeletionHours` 設成 0，行為退回立即發布，§5.5 的風險則全部保留。

### 5.5 1.13 串聯硬刪的已知風險與處理

**風險（程式碼證實）。**
- 1.13 的合併把「輸給標記的本機小孩」直接硬刪，並串聯刪除指派、任務實例、連續天數、成就和兌換。證據是 aa536eb:KidHabitTracker/Services/SnapshotMergeService.swift:23-24 的註解。
- 1.16 已經改成兩段式（目前的 SnapshotMergeService.swift:23-27），但 1.13 已上架，改不了。
- B 上線之後，成員發起的刪小孩會經由 canonical 傳到 1.13 裝置。受影響的舊裝置有兩種：
  - 建立者 Apple ID 上沒更新的舊裝置，可以從 extDataHash 偵測到；
  - 不同 Apple ID 的 1.13 成員。它們寫不進來，建立者看不到。

**會遺失什麼。**
- 那台 1.13 裝置上這個小孩的全部本機資料。
- 其中日記（錄音與照片）不在快照裡，其他裝置沒有副本，**救不回來**。
- 其他資料在復原後，可以從 canonical 拿回快照範圍內的部分：30 天任務實例、90 天兌換、全部成長紀錄與指派。

**緩解，依生效順序：**
1. **開關預設關閉，先讓 1.17 普及。** 打開之前，看 App Store Connect 上 1.13 的使用比例。
2. **成員端的刪小孩確認頁加一段警語**，不限制操作：「家裡如果有還沒更新到 1.16 以上的裝置，那台裝置會立刻永久刪除這個小孩的紀錄，包括日記，無法復原。」確認仍然需要家長 PIN（既有流程）。
3. **§5.4 的延遲**（Austin 已確認採用）。
4. **建立者裝置主動提示。** 偵測到建立者 Apple ID 上有舊版寫入者時，「最近刪除」和延遲卡片都會加上「『舊 iPad』仍是舊版，發布後會硬刪」的提示。
5. **事後可以復原**（§5.3）。復原後，1.13 裝置也會依規則 2 拿回小孩；只有日記救不回來。
6. **更新說明與 App 內文案**：「請把家裡所有裝置更新到最新版」。

---

## 6. 單向期間的舊修改

### 6.1 偵測

**時機。** 成員裝置第一次在這個代碼、這個世代上啟用雙向：全家雙向狀態 on、這台走成員路線、建立者已是 1.17（有 extEpoch 與名單）、這個 Apple ID 在目前 generation 沒有 activation 或這台還沒完成檢視。在 §3.1 步驟 3（合併 canonical）之後、步驟 6（記錄事件與寫成員記錄）之前做。沒有完成這一步之前，這台不記錄事件、不重算星星、不寫成員記錄。

**做法。** 把「本機匯出的快照」和「剛讀到的 canonical」比對，分成四類：

| 類別 | 判定 | 例子 |
|---|---|---|
| 只有這台有 | 本機實體的 id 不在 canonical 裡，canonical 也沒有它的刪除標記 | 單向期間新增的任務範本、獎勵、成長紀錄、兌換、約定 |
| 這台改得比較新 | 同一個 id，本機的 updatedAt 比 canonical 新，而且內容不同 | 改了任務名稱、點數；審核了某個實例 |
| 這台刪了、別人還在 | 本機的標記不在 canonical，而 canonical 裡這個實體還活著 | 單向期間在這台刪掉的任務 |
| 星星不同 | 本機的星星群組和 canonical 不同 | 單向期間在這台加扣的星 |

**不列入比對的東西（避免誤捨棄）：**
- 排程器自動產生、狀態仍是 pending 的任務實例（TaskSchedulerService.swift:13-70 每台各自以新 UUID 產生；建立者當天還沒開 App 時 canonical 沒有這筆）。不列出、不捨棄，所以啟用當天小孩在這台完成今日任務，照常傳得回去。
- 衍生資料：成就、連續天數（StreakRecord）這類由其他資料重算的東西。
- 旅行共享四欄。

**任務實例的特別規則：** 實例以 (assignmentId, 日期) 對應，不只看 id。已經被推進過狀態（送出、通過、退回）的本機實例：
- canonical 有同一個 (assignment, 日期) 的實例 → 歸入「這台改過」；
- canonical 沒有 → 歸入「只有這台有」。

剛做完的 mergeRemote 已經依 1.16 的規則合併過，所以「本機比較新」的那一邊，在本機仍然是本機的值。上面比對的就是從來沒有傳出去的部分。

### 6.2 列出與捨棄

畫面：全螢幕，進入前要輸入家長 PIN。

```
 ┌────────────────────────────────────────────────────────┐
 │  開始雙向同步之前                                          │
 │                                                        │
 │  這台裝置在之前只能單向同步的期間，有 12 項修改沒有傳給建立家庭的  │
 │  那支手機。1.17 不會補送這些修改：開始雙向同步後，這台會改成和   │
 │  家庭的共同資料一致，下面這些修改會從這台移除。                  │
 │                                                        │
 │  ▸ 只有這台有（5）  任務「收玩具」、獎勵「公園」…                │
 │  ▸ 這台改過（4）    任務「刷牙」點數 2 → 3 …                   │
 │  ▸ 這台刪掉的（2）  獎勵「冰淇淋」（在其他裝置還在）…             │
 │  ▸ 星星（1）       小倢：這台 42 顆，家庭資料 37 顆              │
 │                                                        │
 │  移除前會自動存一份備份檔，可以在「設定 → 匯出家庭資料」找到。     │
 │  開始之後，你在這台做的新修改都會正常傳回。                      │
 │                                                        │
 │  [ 先匯出備份 ]           [ 我知道了，開始雙向同步 ]            │
 │                     [ 暫時不要，維持單向 ]                     │
 └────────────────────────────────────────────────────────┘
```

**文案要點：**
- 開頭就寫「不會補送」和「會從這台移除」，不能只寫「不會同步」。
- 列出筆數與前幾個名稱，每類都可以展開成完整清單。星星要寫出兩個數字。
- 明寫「開始之後的新修改都會正常傳回」，避免家長以為之後改這些項目也送不出去。
- 「暫時不要」會讓這台維持 1.16 的單向行為（不寫成員記錄、不記事件），之後可以從設定頁重新進入這個畫面。

**「開始雙向同步」的動作：**
0. 按「開始」前重讀家庭記錄，版本變了就重新掃描（1.17.1 第二輪審查 P2-1）：recordChangeTag 和掃描時記下的不同，就重新讀脈絡並重新掃描（重算淨差額與保留事件）。要捨棄的項目變了 → 回到清單讓家長再看一次；只有星星數字變了 → 直接開始。避免建立者在家長停在這一頁時套用了舊世代的保留事件 K，成員又用舊基準把同一筆折成 K′，重複加星。
1. 自動把本機完整快照存成備份檔，用既有的匯出格式，存在 Application Support/PreActivationBackup/<code>-<日期>.json，設定頁可以分享這個檔案。
2. 建立捨棄清單，**只收「只有這台有」的實體**，存成 `(id, kind, discardedVersion＝捨棄當下的 updatedAt)`：
   - 「這台改過」與「這台刪掉的」是全家共用的實體，**不列入清單**；第 3 步 canonicalWins 對齊後，本機已經回到 canonical 的值，之後的新修改自然照常送出。
   - 星星不寫任何 id（第 3 步直接對齊）。
   - 小孩不在這個清單的自動範圍（§6.3）。
3. 用一次「canonical 全勝」的套用，讓本機對齊 canonical（SnapshotMergeService 新增 `.canonicalWins` 選項，只在這裡用）：
   - 「只有這台有」的任務範本、獎勵與指派，照 tombstone 輸家的既有處理方式改成停用（isActive＝false）；等級、成長紀錄、約定、兌換照既有規則硬刪。
   - 「這台改過」的實體，改回 canonical 的值。
   - 「這台刪掉的」實體，從 canonical 重建，**並從 Family.tombstones 移除這台的那筆本機標記**；否則標記會在下一輪合併又把它殺掉。
   - 任務實例一律不刪（維持 SnapshotMergeService.swift:1124 的不變式）：有 canonical 對應的，把狀態、pointsAwarded、reviewedAt 等欄位退回 canonical 對應實例的值；沒有對應、已推進狀態的，保留在本機但列入捨棄清單（不送出）。
   - 星星設為 canonical 的值（家長選「保留這台多出的星星」時另記一筆保留事件，§6.5）；outbox 只移除已有結局的事件，不整檔清空（1.17.1 第二輪 C）。
4. 寫出成員記錄：`discardedJSON`（與記錄上既有的聯集）、`activation`（activatedAt、目前 generation）、`epoch`＝目前的 extEpoch。這一點之後的修改才會被記錄和送出。1.17.3（審查 P3-1）：這一次寫入也套上傳視窗（§2.4）——積壓超過一窗時只寫一窗，被視窗延後的事件留在 outbox，之後由 §3.1 步驟 7 送出；帶捨棄標記的舊世代扣星與它的配對一律帶上。outbox 只移除規則捨棄的事件：以「寫上去的（沒寫就是記錄上目前那一版）∪ 這台 outbox」照 `activationEvents` 重算完整集合，不在裡面的才移除（和視窗無關）；顯示值也照這一份完整集合重算。這一次寫入不記 `upAt`（只由步驟 7 對記錄上的事件補記）。

**捨棄清單怎麼擋：** 匯出成員快照時，實體若在清單裡、而且目前的 updatedAt ≤ discardedVersion，就不匯出；updatedAt 較新（捨棄之後又被家長改過），就照常匯出。這樣捨棄只擋「捨棄當下那一版」，不會永久封鎖。

**安全網：** 就算第 3 步沒有完全對齊（例如 apply 中途失敗），捨棄清單也保證被捨棄的那一版不會出現在成員記錄裡。

### 6.3 例外：只存在這台的小孩（Austin 2026-09-19 確認照建議做）

單向期間在成員裝置上新增的小孩，可能已經有日記（錄音與照片）。日記不在快照裡，如果照第 3 步刪除，日記會串聯消失，救不回來。

建議做法：
- 「只有這台有」的小孩不自動移除，在畫面上獨立成一區：「『小寶』只在這台。1.17 不會把他送到其他裝置；他會留在這台，但不會同步。你也可以先匯出他的日記，再刪除。」
- 這個小孩以 `(id, profile, discardedVersion)` 放進捨棄清單，但**不套用 updatedAt 放行規則**（kind＝profile 永久排除），因為排除一個小孩等於排除整棵子樹（ChildSnap 巢狀包著指派與成長紀錄，SnapshotMergeService.swift:319-330），放行一次就會把整個小孩送出去。
- 這個小孩上產生的星星事件不記錄（小孩不同步）。
- 替代方案：把「只有這台有的小孩」當成唯一的例外，允許送出。這違反決定 3 的「預設捨棄」，所以不採用；Austin 2026-09-19 確認照建議做（§6.3）。

### 6.4 同一個成員 Apple ID 有多台裝置

- **捨棄清單與啟用狀態放在成員記錄上**（`discardedJSON`、`activation`），同一個 Apple ID 的各台都讀得到，不依賴 UserDefaults。
- **第二台仍然要比對自己的差異。** 第二台本機可能經由鏡射帶著第一台被捨棄的東西，也可能有自己的差異：
  - 差異如果全部落在記錄上的捨棄清單（id 相同、版本不晚於 discardedVersion），或已被第一台的 canonicalWins 對齊，就不再顯示。
  - 有新的差異才顯示簡短版畫面（同 §6.2 的格式，只列新差異），確認後把新捨棄項目聯集進 `discardedJSON`。
  - 第二台完成之前不記事件、不寫記錄。
- **星星** 在第二台完成檢視後依 §4.3 重算。

### 6.4a 同一個 Apple ID 的重複資料（1.17.4）

同一個 Apple ID 的裝置用代碼加入、私有庫鏡射、舊版「套用」，會讓這台 store 裡同一個家庭有多個 Family 列、同一個小孩 id 有多列（各自掛著任務紀錄、兌換、日記）。

- **主家庭**（D1）：App 與畫面一律用 `primary`——有成員列的優先 → `createdAt` 最早 → id 字串最小。空殼 Family（鏡射途中、或合併後清空的）永遠不會被選來同步。
- **快照同 id 只取一筆**（D0）：見 §4.5「快照裡同一個小孩 id 有兩筆以上」。
- **偵測**（D2）：小孩 id 有交集的 Family 併成一群；群裡超過一個 Family，或同一個 id 有多列，總覽出橫幅、「設定 → 小孩管理」出合併卡。同名不同 id 只出資訊卡，不合併。
- **合併**（家長按［合併］＋PIN；群組裡任一份的 PIN 都接受，合併後以保留那一份的名稱與 PIN 為準）：
  - 保留的 Family＝主家庭規則；保留的小孩列＝`createdAt` 最早 → `updatedAt` 最早 → 有照片 → 名字；全部相同就不選、不刪。
  - 動手前寫一份本機備份（和 §6 啟用前的備份同一個目錄，離開或只清除這台時一起清掉）。
  - 第一階段（一次存檔）只搬關係、合併欄位：Family 的成員、範本、獎勵、等級改指保留 Family，刪除標記取聯集；小孩名字等整組取 `updatedAt` 新者、照片非 nil 勝、星星群組預設取星星時鐘最新那一列（家長改選時走「校正星星」，記錄器啟用時記 `adj:` 事件）；任務、補救、兌換、成長、約定、徽章、連續天數、日記改指保留列，同 id 的葉節點依既有合併規則收成一筆，**日記只搬不刪**。空了的列（輸家小孩列、同 id 指派、範本、獎勵、Family）只拿掉關係、記進本機日誌。
  - **同 id 合併絕不寫 `.profile` 刪除標記**（標記以 (id, kind) 為鍵，寫了就連保留列一起判死）；小孩 id 沒變，事件、刪除偵測、vault、延遲發布都不受影響。
  - 第二階段：這台觀察到一次開始時間晚於第一階段的成功鏡射匯出、再過 10 分鐘（鏡射沒開就立刻），只刪日誌裡、而且再確認一次沒有任何關係、同 id 的保留列還在的列；有東西的不刪，接回家庭讓偵測重新找到。本機旗標 `duplicateMerge.phaseTwoEnabled`（預設開）可以整個關掉第二階段。
- 其他 Apple ID 的裝置本來每個 id 就只有一列，canonical 從兩筆變一筆不構成刪除，什麼都不用做。

### 6.5 換世代時的簡短檢視（開關關閉後再開啟）

- AppConfig 的 generation 變大後，建立者寫入新的 extEpoch 與 extSyncState.generation（§7.3）。
- 成員看到記錄上的 activation.generation 比目前舊，就重跑簡短版 §6：只列兩類——星星差異（含舊世代 outbox 裡還沒套用的事件），以及關閉期間這台做了、沒有傳回去的修改。
- 同樣預設捨棄、明確告知、自動備份；確認後更新 activation.generation、epoch；outbox 只移除已有結局或這一次沒帶上記錄的事件（1.17.1 第二輪 C 起不整檔清空）。
- **加 generation 會作廢成員所有尚未套用的事件；1.17.1 起成員會在 §6.5 以一筆保留事件把差額折回**（1.17.1 第二輪 B；關閉期間建立家庭的裝置（1.16 行為）若也改了同一位小孩的星星，以家庭資料為準，那幾顆不會折回——既有限制，審查 P2-2）：「保留這台多出的星星」在 §6.2／§6.4／§6.5 都提供，差額＝本機 − canonical − 啟用後仍留在記錄上的這台自己的事件（`MemberActivationPlanner.keepLocalStarEvents`）；被捨棄的舊世代事件（含舊的保留事件、名單 pending 期間累積的事件）不扣，它們的效果折進新的那一筆。開關關閉那一輪成員也不再把自己還沒有結局的事件退掉（§7.3），重開後才折得回來。outbox 自 1.17.1 第二輪 C 起只移除這一次沒有帶上記錄的事件，不再整檔清空。
- **捨棄時留下配對資訊（實測前必修第二輪，殘留二）。** 這一次寫進成員記錄的事件＝（記錄上既有的 ∪ 這台 outbox 的）扣掉已在 A／已決定的，再依下表處理（`MemberActivationPlanner.activationEvents`，§6.2 第一次啟用與 §6.4 第二台同一套）：

  | 事件 | 寫進成員記錄 |
  |---|---|
  | `ep` ＝ 目前世代（同一個 Apple ID 另一台已經送出的） | 原樣（不是這一次要捨棄的東西；以前的「空事件清單」會把它們一起清掉） |
  | 舊世代的扣星（`rdm:<id>:spend`、`pen:<id>:apply`） | 加上 `discarded` 標記：建立者以略過結案，之後按「拒絕」記的退回跟著略過（§4.9） |
  | 舊世代的退回（`rdm:<id>:refund`、`pen:<id>:revoke`／`makeup`） | 原樣：跟著它的扣星走（扣星扣過或找不到 → 照常退；扣星被略過 → 略過） |
  | 其他舊世代事件 | 照舊不送 |
  | 指到 §6.3 只在這台的小孩的事件（捨棄清單裡 `kind = profile` 的，不分世代、不分種類；先於上面四列判斷） | 一筆都不送：他不同步、啟用之後記錄器也不替他記；送出去建立者那邊沒有這個小孩，只會以 heldForMissingChild 一直留在記錄上 |

  outbox 只移除規則捨棄的事件（上表「照舊不送」與只在這台的小孩的；1.17.1 第二輪 C 起不整檔清空，1.17.3 起以完整集合重算、和上傳視窗無關，§6.2 第 4 步），帶上記錄的與被視窗延後的都留著，由成員記錄與 outbox 帶著走、直到建立者給出結局（§4.4 I5）。畫面上「這台有 N 筆星星變動還沒傳回去，這些也不會補送」的 N 只算真的會被捨棄的（還沒有結局，而且不是會照常送出的退回、不是退回已經生效而會跟著套用的扣星）；只在這台的小孩的事件不送，還沒有結局的都算進 N。

---

## 7. 遠端開關

### 7.1 記錄位置與內容

- 公開庫（Production）的 `AppConfig` 型別，recordName 是 `appconfig-v1`，欄位見 §2.5。
- **建立順序：** 在 1.17 送審之前，由 Austin 用 Console 開發者模式建好這筆記錄（見下一點；不要用 Act as iCloud Account，那樣建不了），並設 `memberSyncEnabled`＝0、`generation`＝0。先建好，名字就不會被別人搶走。
- **建立工具（階段 0 已決定，附錄 B 的 D2）：** 用 CloudKit Console 的**開發者模式**（不按「Act as iCloud Account」）建立。開發者模式不受安全角色限制，記錄的 creatorUserRecordID 是 Austin 的實名 `_1095e3d78c9d7b880c11aa725ed5f173`。之後開、關開關也用開發者模式修改，最後修改者同樣記成 Austin（附錄 B 的 D4）。「Act as iCloud Account」反而建不了，因為 `_icloud` 沒有 Create（附錄 B 的 M2）。Production 的 Console 能否同樣用開發者模式建立公開庫記錄，在送審前建立這筆記錄時順便確認；不行就走 §7.2 第 1 層的退路。

### 7.2 防冒名驗證（三層）

1. **權限。** AppConfig 型別的 `_world` 與 `_icloud` 都只有 Read，`_creator` 有 Write，**不需要自訂角色**。階段 0 實測（附錄 B）：一般 iCloud 使用者（含 Austin 自己的帳號）建立時被拒；Austin 用 Console 開發者模式可以建立與修改，建立者與最後修改者都記成 Austin 的實名（D2、D4）。記錄預先建好之後名字不會被搶，之後只有 Austin 改得動。
   **退路**（只在 Production 的開發者模式建不了公開庫記錄時使用）：
   - 在 Development 暫時給 AppConfig 的 `_icloud` Create，部署到 Production；用 Austin 的帳號（Act as iCloud Account）建好 `appconfig-v1`；再取消 Create，再部署一次。
   - Production 的權限只能從 Development 部署過去（1.16 上架時改 FamilySync 權限也是這樣做的），所以開放期間是兩次部署之間的幾分鐘，不是「立刻收回」。
   - 這段期間如果被別人搶先建立，App 會因為第 2 層驗證不通過而把它當作不存在，開關維持關閉，這是安全的。補救方式是在送出 1.17 build 之前，把 App 內寫死的名字改成 `appconfig-v2` 再建一次。build 已經送出才發現，這一版的開關就打不開，要等下一版。
2. **用戶端驗證。** 讀到記錄後，先把 `record.creatorUserRecordID?.recordName` 經 AppleIDRelation.resolvedName 解析（是 `__defaultOwner__` 時換成這台的實名；Austin 自己的裝置讀自己建的記錄，伺服器就會回 `__defaultOwner__`），再和 App 內寫死的 Austin userRecordName 比對。同一個 Apple ID 在 Development 與 Production 的 userRecordName 相同（附錄 B 第 6 件），App 內寫死同一個值 `_1095e3d78c9d7b880c11aa725ed5f173` 即可。拿不到這台的 userRecordName 而 creator 是 `__defaultOwner__` 時，當作關閉（fail-closed）。不符合也當作關閉，並記錄診斷。
3. **最後修改者。** `lastModifiedUserRecordID` 同樣先解析再比對。`_creator`＝Write 已經保證了這一點，這裡是多一道保險。

### 7.3 讀取、全家一致的狀態與切換

**全家一致的狀態。** 開關不是各裝置各自判斷，而是分兩段：

```
 AppConfig（Austin 設定）
     │ 建立者裝置讀取並驗證（快取 ≤ 1 小時才算「新鮮」）
     ▼
 family-<code>.extSyncState = {on, generation}   ← 只有建立者寫，全家共同依據
     │
     ├─ 建立者 Apple ID 的其他 1.17 裝置：照 extSyncState 走
     └─ 成員 1.17 裝置：照 extSyncState 走

 effectiveOn（每台） ＝ extSyncState.on
                      且 這台的 build ≥ minBuild
                      且 這台沒有讀到「驗證通過而且 memberSyncEnabled＝0」的新鮮 AppConfig
```

- **建立者什麼時候改 extSyncState：** 只有在自己手上的 AppConfig 讀取是新鮮而且驗證通過時，才依 AppConfig 寫 on／off 與 generation。讀取失敗或過期，就不改，沿用記錄上的值。
- **關閉要快：** 任何一台讀到驗證通過的 `memberSyncEnabled＝0`，自己就立即視為關閉，不必等建立者（kill switch）。
- **開啟要一致：** 成員不會因為自己讀到 AppConfig＝1 就自行開啟，一定要等建立者把 extSyncState.on 寫成 true，避免建立者還沒更新時成員先開始寫。
- **換世代只看 generation：** 建立者看到 AppConfig.generation 大於 extSyncState.generation，才換新的 extEpoch。裝置離線多久、看到幾次切換都不影響 epoch。
- **由關轉開一定要換過世代（實測前必修第二輪，建議一；程式強制）：** 開關由開轉關時，建立者在 extSyncState 記下那一刻的 extEpoch（`offEpoch`，§2.3）。之後要由關轉開時，如果關閉之後 extEpoch 沒換過（`offEpoch` 等於現在的 extEpoch）、這一次也沒把 generation 加大，建立者**不寫開**（開關維持關閉），同步實驗室顯示「要先在 Console 把 generation 加 1」。原因：關閉那一輪建立者照 1.16 上傳的本機星星已經含 outbox 裡還沒發布的事件；不換世代就重開，那些事件仍是目前世代，會被再套用一次（重複加星）。覆寫與 AppConfig 兩條路同一條規則；覆寫＝開被擋下時，這一台的 effectiveOn 也當成關閉（否則這台會照覆寫走建立者路線，用沒換過的 epoch 把 outbox 再套一次）。**覆寫的重開防護只擋建立者裝置**（實測前必修第三輪，必修一）：釘住的建立者＝這台、而且記錄的建立者＝這台（會走建立者路線的那一種；同步閘門不多任何非同步等待，身分用事先讀好的那一份，讀不到＝不擋）。成員選強制開啟時，不論家庭記錄是不是關、有沒有換世代，都照原本的成員路線走（記錄器開著、照常寫成員記錄）——成員的事件只經過帳本進家庭資料，要擋的「重複套用」不會發生在成員身上。上一輪連成員也擋，實測腳本段 10 的 B 從 10-1 起就回到 1.16、10-2 的兌換記不到事件。「要先加 generation」的紅字也只在建立者裝置出現（AppConfig 那一條本來就只有建立者寫得了開關）。在關閉期間先把 generation 加 1（那一次寫入就換世代，實測腳本 10-5）、之後再重開，重開那一次不再換（10-6）。記錄上的關閉狀態沒有 `offEpoch`（舊資料）→ 不知道關閉之後換過沒有，保守地要求重開那一次就加大 generation。順帶擋住另一種重開：另一台建立者裝置手上的 AppConfig 快取還在一小時內、內容卻是改成 0 之前的「開」，它不能把剛被 kill switch 關掉的開關寫回開。
- **建立者裝置照 1.16 路線上傳時的結算（實測前必修第三輪，必修二；規則見 §4.9）。** 建立者裝置照 1.16 路線上傳、outbox 非空的每一條路徑：

  | 路徑 | 這次寫入之後的記錄 | 處理 |
  |---|---|---|
  | 開關關閉那一輪（state-only 寫出「關」：kill switch 或覆寫＝關） | 關 | 同一次寫入結算；交代不出來的小孩照 1.16 上傳、不結算——之後重開一定換過世代（上一條），沒結算的事件變成舊世代、上卡、預設略過 |
  | 關閉期間的每一輪（只帶雜湊與星星群組的寫入） | 關 | 同上。前一輪是別台建立者裝置寫的「關」、這台離線時兌換的，就在這裡結算 |
  | 關閉期間換世代（10-5：state-only 只改 generation） | 關、這一次換了 epoch | 同上；這台自己的舊世代事件（換世代之前記的、效果還在本機）由 §4.9 表的第二種驗證認得 |
  | 由關轉開的 state-only（AppConfig＝1、這台 effectiveOn 仍是假的那一輪） | 開；這一次、或關閉期間已經換過世代（上一條） | 同上：這台在關閉之前記的事件一定是舊世代，沒結算的上卡、預設略過 |
  | 低於 minBuild（驗收建議一；記錄器先停） | 開、同一個世代 | 上傳**完全**交代得出來（每個小孩都＝伺服器基準＋這台自己的事件）→ 同一次寫入結算、雜湊跟著更新，升級後不再套一次；否則整次不結算、**不更新雜湊**，留給 §4.7 在下一輪標出來（升級後同一個世代會自動套用沒結算的事件，所以不能「只結算一部分又更新雜湊」讓它無聲通過）。**這台沒有待結算事件時也一樣**：上傳有同一個 Apple ID 另一台鏡射進來的變動（事件還在那一台的 outbox）就不更新雜湊——以前這一種照樣更新，那一台升級後照同一個世代把自己的事件再套一次，沒有卡片（第三輪性質測試抓到；判斷在 `LegacyUploadSettlement.writePlan`，性質測試呼叫同一個） |
  | 拿不到身分、還沒釘住（`.waitingForIdentity`／`.waitingForPin`，記錄器還開著） | 開、同一個世代 | 同上一列。以前這一種一律不更新雜湊、交給 §4.7（事件在下一輪建立者路線再套一次，靠卡片收拾）；現在完全交代得出來時直接結算。這台沒有待結算的事件時照舊不更新雜湊 |
  | 覆寫未就緒、整輪跳過 | — | 不上傳，outbox 原樣，沒有東西要結算 |
  | 建立者修復新建記錄（`mayCreateFamilyRecord`） | 新記錄、沒有 ext | 沒有地方寫，不結算（F28） |
  | 釘選不符（`.haltedPinMismatch`），這台正好是記錄的建立者 | 看記錄 | 依記錄是關或開，照上面對應的那一列 |

  寫在同一次條件寫入裡：衝突重試用較新的記錄整份重算；寫入失敗什麼都沒寫。沒有一條路徑用「本機標記、之後補進 A」：標記和補寫之間 canonical 可能被別台的 1.16 最後寫入者勝改掉，補進 A 就把沒在 canonical 的扣星記成已套用、退回跟著套用（淨多）。
- **不論 effectiveOn，** 1.17 寫入 family-<code> 時只要記錄上有 extEpoch，一律維護 extDataHash 與 extStarsWritten（§4.7），避免把暫時關閉的 1.17 誤判成舊版。例外見上表：寫完之後記錄仍是開（或記錄器還在記）、上傳的星星交代不出來時不更新，留給 §4.7 在下一輪標出來。

| 情況 | 行為 |
|---|---|
| 讀取時機 | App 冷啟動；每次回前景時快取超過 1 小時；背景推播觸發的同步開始前，快取超過 1 小時也先重讀 |
| 讀取失敗（離線等） | 建立者：不改 extSyncState。所有裝置：沿用 extSyncState。從來沒讀成功過、而且記錄上沒有 extSyncState → 關閉 |
| 驗證不通過 | 這筆 AppConfig 視為不存在（不能拿來開，也不能拿來關），記錄診斷 |
| 關閉變成開啟 | 建立者寫 extSyncState.on＝true；第一次時建立 extEpoch 和空名單。成員下一輪進 §6（第一次）或 §6.5（換世代）。成員出現在名單上時都是 pending，要建立者核准 |
| 開啟變成關閉 | 所有 1.17 裝置下一輪停止讀寫成員記錄、停止記錄與套用星星事件，行為回到 1.16。**成員先把本機星星還原成最後讀到的 canonical 值**（避免含待套用事件的「虛的星星」被拿去兌換），並顯示「雙向同步暫停中，有 N 筆星星變動暫停傳回」。**不刪任何東西**：成員記錄、outbox、ext* 都留著。建立者這一輪照 1.16 上傳時，同一次寫入把 outbox 裡效果已在上傳的事件記進 A（上面的結算；outbox 本身照樣不刪） |
| 關閉後再次開啟 | Austin 把 generation 加 1 再設 memberSyncEnabled＝1。建立者換新 extEpoch。舊世代事件不自動套用：成員裝置依 §6.5 列出並捨棄；建立者裝置收到舊世代事件列為等確認，預設略過（兌換與約定的扣星／退回照 §4.9 配對，淨額一定是 0）。原因是關閉期間 1.16 的星星最後寫入者勝已經讓這些事件的效果變得不確定。**沒把 generation 加 1 的話程式不會重開**（上面「由關轉開一定要換過世代」），覆寫也一樣 |
| `minBuild` | 低於這個 build 的 1.17 一律當作關閉。用來擋掉有 bug 的 build。建立者裝置低於 minBuild 時照 1.16 上傳、記錄仍是開：上傳完全交代得出來就同一次寫入結算 outbox（升級後不再套一次），否則不結算、不更新雜湊，留給 §4.7（上面的結算） |
| 本機除錯覆寫 | 放在設定頁的隱藏選單，要家長 PIN。**執行期判斷**：只有 `AppTransaction.shared` 的 environment 是 `.sandbox`（TestFlight）或 `.xcode`（Debug）時才顯示；而且只有這台的 userRecordName 在寫死的允許名單（Austin 與測試帳號）內才生效。TestFlight 與 App Store 用同一個 Release 執行檔，編譯期條件做不到區分。覆寫只影響這台的 effectiveOn 與「建立者寫 extSyncState 時採用的值」，限 Austin 的家庭試跑。接線規則見下方「本機除錯覆寫的接線」 |

**本機除錯覆寫的接線（實測前必修 A，2026-09-23；第二輪補齊）：**
1. **讀法。** 同步閘門（`noteFamilySyncGate`）是同步函式、不多任何 await（F15），覆寫值要過的兩道閘（環境＋允許名單）所需的 `AppTransaction` 環境與這台的 userRecordName **事先讀好放在記憶體**：冷啟動、回前景、打開同步實驗室時各讀一次，只有存過覆寫值的裝置才讀（App Store 使用者一次都不讀）；同步那一輪開始時發現還沒讀到，先等這一次讀完再進閘門。App Store 環境（production）存下的覆寫值一律無效，連身分都不問。
2. **讀不到就整輪不做。** 存了覆寫、環境或身分卻讀不到（AppTransaction 失敗或回 unverified、沒登入 iCloud、離線）＝這一輪判斷不了開關：不寫開關、不停用記錄器、不合併、不上傳（照「沒有覆寫」走的話，試跑中的家庭會被這一輪照 AppConfig＝0 寫成關）。**設定頁同步卡顯示原因**（讀不到安裝資訊／讀不到 Apple ID）與［清除開關覆寫］（家長 PIN；這種情況下同步實驗室的入口也過不了，這是唯一的出口）；清除＝同步實驗室選回「跟隨遠端開關」，下一輪照 AppConfig 與家庭記錄走。閘門判斷得了的那一輪自動收掉提示。**清除的後果（實測前必修第三輪）**：這台是建立家庭的裝置、而 AppConfig 是新鮮可信的 0 → 下一輪把家庭記錄寫成關；之後要再「強制開啟」，重開防護要求關閉之後換過世代，必須先在 Console 把 generation 加 1。同步卡在［清除開關覆寫］按鈕上方照實寫這一句（三語）。
3. **覆寫決定建立者要寫的開關。** 覆寫＝開：`{on: true, generation}`，generation 依序取驗證過的 AppConfig → 最後一次驗證過的值 → 記錄上的值 → 0；記錄上還沒有 extSyncState 也寫（第一次打開）。覆寫＝關：`{on: false, generation}`，**記錄上本來沒有 extSyncState 就不寫**（開關從沒開過的家庭一個位元都不多）。仍然只有「釘住的建立者＝自己，而且記錄的建立者＝自己」的裝置才寫。
4. **generation 只往上走。** 不論有沒有覆寫，寫出去的 generation 一律不小於記錄上的。
5. **由關轉開一定要換過世代**（上面的規則，覆寫＝開被擋下時這台的 effectiveOn 也當成關閉）。**只對建立者裝置**（實測前必修第三輪，必修一）；成員選強制開啟照原本的成員路線走。
6. **同步實驗室的診斷。** 「ext 那一行」＝這次開 App 最後一次讀到的 family-<code>：`ext on=… gen=… epoch=…`（epoch 前 8 碼；關閉中多帶 `offEpoch=…`），下一行是讀到的時間；分清「這次開 App 還沒讀到家庭記錄」「雲端沒有這個家庭的記錄」「記錄上沒有擴充欄位」。覆寫還沒就緒、整輪不做的那一輪也會更新這一行（記錄已經讀回來了）。重開被擋下時另有一行紅字說明（只在建立者裝置出現）。

### 7.4 退回步驟（runbook）

1. 用 CloudKit Console 的開發者模式（不按 Act as iCloud Account；Production → Public → AppConfig → appconfig-v1），把 `memberSyncEnabled` 改成 0。存檔後確認 Modified by 是 Austin 的 ID（階段 0 的 D4 在 Development 驗過）。cktool 寫入後最後修改者記成誰沒有驗證過，不要用。
2. 用一台 1.17 裝置冷啟動，確認設定頁顯示「雙向同步暫停中」。這一步驗證開關生效。
3. 回到前景的裝置最多 1 小時內停止（快取時間）；背景同步也會先檢查快取。沒有開 App 的裝置下次開啟時才停止，最長時間取決於使用者何時開 App。建立者下一次同步會把 extSyncState 寫成 off，之後即使某台讀不到 AppConfig，也會照 extSyncState 停止。
4. 如果問題是錯誤的合併已經發布（刪錯東西、星星錯）：
   - 在建立者裝置用「最近刪除」復原；
   - 星星用確認卡或手動調整（都會轉成 `adj:` 事件；開關已關時，改用 1.16 的一般調整）；
   - 需要時，用備份走既有的「匯入家庭資料」。匯入是合併，不是覆蓋，所以刪錯的東西救得回來，但加錯的星星要手動調整。
5. 修好之後推出新 build，把 `minBuild` 設成新 build，**把 generation 加 1**，再把開關打開。（加 generation 會作廢成員所有尚未套用的事件；1.17.1 起成員會在 §6.5 以一筆保留事件把差額折回，見 §6.5。）沒加的話建立者不會重開（§7.3「由關轉開一定要換過世代」），各台維持關閉；加了之後下一次建立者同步就換世代並重開。只調 minBuild、開關一直開著也可以：建立者裝置低於 minBuild 的那幾輪照 §7.3 的結算處理（完全交代得出來才結算，否則留給 §4.7 標出來）；同時把 generation 加 1 最保險——沒結算的事件在升級那一輪變成舊世代、上卡預設略過，不會在同一個世代被自動再套一次。**已知問題（0f09c2f 起，延到下一版處理，§13）：** 用「只調 minBuild、開關一直開著」的做法時，低於 minBuild 的期間建立者裝置的記錄器停著，一般的加扣星沒有事件；照 1.16 上傳時那個小孩的星星不等於伺服器基準，算交代不出來，照 §7.3 結算表「低於 minBuild」那一列不更新雜湊（8bc5538:CreatorPublishPlanner.swift:921-925、:1010-1018）。升級之後，新版裝置由 §4.7 出「舊版覆寫」卡，卡上說建立家庭的 Apple ID 上有舊版裝置改了星星，其實是這台自己的正常使用。例如低於 minBuild 期間加 2 顆，卡上是「1.17 記錄的是 10 顆，現在是 12 顆」，家長要按［保留 12］（保留現在的值）。拒絕兌換也會出卡（記錄 6 顆、現在 10 顆）：這時如果按［改成 6］，被拒的兌換淨額會變成 −4，所以也要按［保留 10］。c1b54cb 在記錄器停著時一定更新雜湊、不會出卡；0f09c2f 為了不讓同一個 Apple ID 另一台鏡射來的變動在同一個世代被無聲再套一次，改成不更新，代價就是這種假卡（0f09c2f 獨立驗收建議 2，本機實測資料夾 `~/DianDianTest117/REOPEN_VERDICT.md`）。下一版開啟雙向之前，要先設計新版端怎麼處理這種卡。
6. **退回不了的部分：**
   - 已發布到 canonical 並且被 1.13 硬刪的日記；
   - 公開庫上已經寫出的成員記錄（只有成員自己刪得掉）；
   - Production schema 新增的 record type 與欄位。schema 只能新增、不能刪除，但留著無害。

---

## 8. 混版本矩陣

欄位說明：「建立者」指建立者 Apple ID 上負責寫 family-<code> 的裝置版本；「成員」指另一個 Apple ID 的裝置版本。1.16 以前不讀開關，所以開關只影響 1.17。「開關開」指 AppConfig＝1。

| 建立者 | 成員 | 開關關 | 開關開 |
|---|---|---|---|
| 1.12 以前 | 任何 | 今天的行為：單向 | 同左。沒有 1.17 建立者，extSyncState 不會出現，1.17 成員不寫記錄 |
| 1.13 | 1.13 | 今天的行為：單向；成員寫回被拒；成員若寫刪除標記會觸發 1.13 自清（既有已知限制） | 同左 |
| 1.13 | 1.16 | 今天的行為：單向 | 同左 |
| 1.13 | 1.17 | 1.16 行為：單向，顯示 3d55e5b 的中性說明 | 仍是單向。成員從「沒有 extEpoch 或名單」判斷出這種情況：**不寫成員記錄、不記錄事件、不做 §6**，只顯示「建立家庭的那支手機更新後，才能開始雙向同步；開始前會先請你檢視這段期間的修改」 |
| 1.16 | 1.13 | 今天的行為 | 同左 |
| 1.16 | 1.16 | 今天的行為 | 同左 |
| 1.16 | 1.17 | 同 1.13＋1.17 | 同 1.13＋1.17 |
| 1.17 | 1.13 | 1.16 行為 | 1.17 建立者照常發布。1.13 成員寫回被拒，只能單向收到資料，包括其他 1.17 成員的修改。**會收到成員發起的小孩刪除，並且硬刪**（§5.5）。建立者看不到它 |
| 1.17 | 1.16 | 1.16 行為 | 1.16 成員單向收資料；收到小孩刪除時出現兩段式卡片；在它上面按「保留」只會在它自己那台復活（寫不回去） |
| 1.17 | 1.17 | 1.16 行為 | 雙向：成員完成 §6 並被核准後，修改在建立者合併後發布。星星依事件套用。刪除都可以復原（vault 在的話） |

**建立者 Apple ID 上同時有新舊裝置（同一個 Apple ID，經鏡射共用本機資料）：**

| 組合 | 開關開時的預期行為 |
|---|---|
| 1.17＋1.16 | 1.16 裝置照樣用最後寫入者勝讀寫 family-<code>，ext* 保留。它改了星星並寫回時，§4.7 偵測並出卡片；它改了星星但還沒寫回、先經鏡射到 1.17 時，§4.8 保留差異並在寬限期後出卡片。它不讀成員記錄，所以成員的修改只由 1.17 那台合併。1.16 若在記錄不存在時新建（只有建立者修復時才會），ext* 會遺失，由 §4.6 處理 |
| 1.17＋1.13 | 同上，另外有兩點。第一，1.13 會對任何刪除標記自清（既有已知限制，FAMILY_DELETE_1.16_SPEC.md §十一.1）。第二，成員發起的小孩刪除，會經由 canonical 或鏡射傳來的 Family.tombstones 讓它硬刪小孩（§5.4、§5.5）。建立者裝置會顯示「舊版裝置」提示 |
| 1.17＋1.12 以前 | 同 1.17＋1.13；它寫回時是舊格式 dataJSON，星星群組與刪除標記整組被蓋掉（78dae68:CloudKitSyncService.swift:250-259），由 §4.7 偵測 |
| 1.17＋1.7（≤1.7，1.17.4 補） | 開關開或關都一樣。1.7 每次編輯都盲寫 v3（沒有時鐘、ext* 保留）；1.17 同一輪把它合併進本機再發布，所以**公開記錄**的刪除標記與範圍內的實例、兌換會回來，星星由 §4.7 卡處理（開關關閉時沒有卡）。1.7 冷啟動時 `deviceName` 不是自己就跳「收到同步資料」，按［套用］＝整份覆蓋 `families.first`：等級全刪重插（新 UUID、沒有 builtinKey，1.17 以 builtinKey／order 收斂）、範本與獎勵全刪重插（id 保留；範本 cascade 帶走指派與實例）、快照沒有的小孩直接刪、星星直接寫不推時鐘。這些本機刪除經私有庫鏡射進 1.17 那台，**救不回來**：30 天以前的實例、90 天以前的兌換、已退役的範本與獎勵、parked 與「只在這台」的小孩（含日記）。1.17.4 起 1.17 學到它的識別碼之後沿用在 `deviceName`（§4.7 最後一條），它就不再跳提示；學到之前、它重裝換了識別碼、或同一個 Apple ID 有兩台以上的 ≤1.7（只壓得住最後寫入的那台）時仍可能跳 |
| 兩台 1.17 | 都照 extSyncState 走，不會一開一關。星星可能在兩台之間短暫不同，最長到下一次發布或 §4.8 的寬限期結束 |
| 只有 1.16 或更早 | 等同「1.16／1.13 建立者」那幾列 |

**成員 Apple ID 上同時有新舊裝置：**

| 組合 | 開關開時的預期行為 |
|---|---|
| 1.17＋1.16 | 1.17 那台寫成員記錄。1.16 那台的本機修改經由鏡射傳到 1.17 那台，1.17 那台再放進成員記錄送出，所以一般修改也會傳回去。1.16 那台的星星變動不會產生事件；它經由鏡射帶來的星星差異，由 §4.8 保留並在寬限期後出確認卡，不再靜默遺失。成員的 1.17 裝置提示「這個 Apple ID 上還有舊版裝置，請更新」 |
| 1.17＋1.13 | 同上 |
| 兩台 1.17 | 捨棄清單與啟用狀態共用成員記錄（§6.4）；事件以 id 聯集 |

---

## 9. 失敗模式與緩解

| # | 失敗模式 | 可能性 | 影響 | 緩解 |
|---|---|---|---|---|
| F1 | 星星重複加（事件套用了兩次） | 低 | 高 | 基準一律取伺服器值；同一次條件寫入同時寫套用結果與 A；先寫成功再改本機；新小孩中和成 0；全勤用暫存器；epoch 保護；vault 復原只走種子、不記差額事件（§5.3，6b 驗收 B1）；以使用者動作為標準答案的性質測試（§11.2）。1.17.2（X1）：A 修剪時保留還在 active 成員記錄上的 id、成員端 upAt 規則、新版建立者用鏡像補回舊版剪掉的 id（§4.4 I3）。殘留：舊版（1.17.0–1.17.2）兄弟裝置離開並刪掉共用記錄之後、閒置的另一台超過 120 天回來重走 §6 會重送（1.17.3 起新版離開時還有別台代號只摘自己的代號、不刪共用記錄，§3.5；舊版離開仍會刪）；移出超過 120 天又重新允許的成員閒置回來會重送（1.17.3 起轉回 active 那一次把超出接受窗口的舊事件記成略過，只剩那一輪沒讀到記錄、或以前從沒合併過內容的成員）；舊版留下的 `expired` 事件沒有 upAt（1.17.3 起搬回 committed 並補記，只剩升級前就已閒置超過 120 天的那幾筆）；舊版 1.17.0／1.17.1 建立者照天數修剪、舊版成員兄弟裝置不記 upAt（§4.4 I3）；1.17.3 `.suspend` 的記憶有空窗：成員在上次讀到之後才寫上、同一個 id 又剛好從別處被套用、接著那筆記錄連續讀不到 120 天以上，仍會重複套用一次；從沒讀到過的成員 30 天後 lapsed，他記錄上若有別台建立者、或這台升級到 1.17.3 之前自己套用過的 id（升級前沒有記憶），同樣可能重複 |
| F2 | 星星遺失（事件沒被套用或被吞掉） | 低到中 | 中 | outbox 與成員記錄保留到看見 A 或已決定為止；全勤不再用會相撞的 id；outbox 同步寫入，失敗就不改星星；90 天過期時提示；舊版覆寫由 §4.7、§4.8 偵測。1.17.2：成員記錄的上傳視窗讓記錄不會因超過 1 MB 而永久卡住（以前記錄停在舊版、90 天後全部過期）；outbox 拆成熱檔／封存檔（先寫封存檔再改熱檔，讀取合併去重、committed 優先），上限改成 50,000，加扣星不再因 5,000 筆而失敗；成員端唯一新增的移除規則（upAt，§3.1 步驟 6b）只在「上傳超過 90 天、記錄上與 A／已決定都沒有」時生效。upAt 規則只在自己的記錄是 active 或 idle 時套（`left` 告別記錄不套）。殘留：（1.17.3 已修，3a）指向已永久刪除小孩的成員事件由新版建立者以略過結案（六個條件全部成立，§4.5 最後一列），成員看到就移除，不再佔著上傳視窗；（1.17.3，3b）成員端的上傳視窗另外替新事件保留 32 KB：記錄上已有的事件吃滿事件預算時，同一個 Apple ID 的新事件每一輪仍送得出約 110 筆（§2.4；1.17.0–1.17.2 成員沒有保留預算，仍會卡住）。剩下：不可逆——小孩在刪除 90 天後才被成員卡片［保留］或因編輯而復活時，那段期間成員送出的星星不會回來；（審查 P3-2）成員在 90 天內按了［保留］、但他的內容一直沒進合併鏈（記錄被事件塞滿而內容延後、或超過 60 天沒更新），或同一個 Apple ID 的另一台建立者把小孩 park 著一直閒置（續帶只撐 30 天）時，只有「held 事件的 `at` 晚於墓碑就不結案」這一條擋得住——那段期間沒有人替他記過星星的，滿 90 天照樣結案、星星無法復原；1.17.0–1.17.2 建立者不結案（held 仍佔著記錄，新事件只能靠成員端的保留預算前進）；墓碑已被 180 天修剪的 held、malformed、沒人處理的舊世代確認卡不自動結案；1.17.0–1.17.2 成員會把這種結案算進「家長略過了 N 筆」；（1.17.3 已修）視窗滿而內容沒變（noChange）時，上傳狀態以前顯示「已是最新」，現在講出還在這台排隊的筆數（§3.1 步驟 8）；（1.17.3 已修，審查 P3-2）`.suspend` 長期成立：待讀清單改成依這台上次嘗試讀取的時間輪流（active ≤ 40 位兩輪讀遍，也修掉「記錄常更新的成員永遠排不進前 20、內容與事件永遠不合併」的餓死），這一輪沒讀到的 active 成員用建立者本機記憶當保留集合，從沒讀到過的 30 天後 lapsed、不再擋修剪（同步實驗室看得到 `pins=memory:<n>`／`pins=lapsed:<n>`／`pins=suspend(unread|no-identity)`）。剩下：1.17.2 建立者裝置照舊 suspend；降版 build 會丟掉本機狀態（回到 1.17.2 行為）；降版 build（只有 TestFlight 降得了）只讀熱檔：已上傳的事件還在記錄上，被視窗延後、只在封存檔裡的那部分會遺失（顯示值也少），降版期間「離開／只清除這台」只刪熱檔、封存檔成了孤兒，之後升版再用同一個代碼加入時會被讀回來重送 |
| F3 | 成員發起的刪除清掉大量內容（bug、誤操作） | 低到中 | 高 | 每筆刪除都有摘要、vault 與復原；建立者看到橫幅通知；只算會殺掉本機實體、未決定過的；衝突重試不漏記（持久日誌） |
| F4 | 成員刪小孩，1.13 裝置硬刪，日記消失 | 中（取決於 1.13 的比例） | 高，無法復原 | §5.5 的六項緩解；開關延後到 1.13 比例夠低時再打開；§5.4 延遲（已確認採用） |
| F5 | 舊版新建 family-<code>，ext* 遺失 | 低 | 中 | extEpoch 偵測；AppliedMirror 還原；名單退回 pending；無法還原的事件等確認、預設略過 |
| F6 | 時鐘偏差（小孩 iPad 把時間調快或調慢） | 中 | 中 | 建立者端把所有時間戳夾到 modificationDate＋5 分鐘；成員匯出時夾到 now＋5 分鐘；事件 `at` 夾到 now＋1 天、年齡以伺服器時間為準。偏慢的時鐘仍然會在最後寫入者勝時輸掉，這是已知限制。**建立者時鐘偏快**（1.17.1 第二輪 E、審查 P2-3，原審查 F4）：建立者的星星時鐘在偏差超過 5 分鐘時用「本機 now − 量到的偏差」，未來時鐘只抵銷偏差地拉回，不再嚴格單調（§4.3） |
| F7 | 很久沒開 App 的成員讓已刪除的資料復活 | 低 | 中 | dataJSON 60 天時效；成員每次寫之前都先合併 canonical |
| F8 | 建立者長時間離線，或建立者只有舊版裝置 | 高（更新期間普遍會發生） | 中 | 成員端依 extEpoch、名單和建立者心跳的新鮮度顯示提示；成員不先寫記錄、不先捨棄；更新說明寫清楚 |
| F9 | Production 忘了部署 FamilyMember.familyCode 的 QUERYABLE 索引 | 中 | 低到中 | 已知成員一律用 ID 讀取；查詢失敗時在設定頁顯示診斷；上架檢查清單附上 Production 的索引截圖 |
| F10 | 有人搶先用別人的名字建立成員記錄，或灌大量垃圾記錄（階段 0 實測 S7：搶名做得到） | 低 | 低 | 身分三者一致的驗證；改用亂數後綴；查詢筆數上限；建立者核准（短碼 Austin 決定不做，§3.4）；Austin 可用 Console 開發者模式刪除（附錄 B 的 D1；Development 已證實，Production 未驗） |
| F11 | 有人冒名建立開關記錄 | 低 | 高（可以替所有人打開開關） | `_icloud` 不給 Create（階段 0 實測一般使用者建不了）；驗證 creatorUserRecordID 與 lastModifiedUserRecordID（先解析 `__defaultOwner__`）；預先建立記錄；成員只照建立者寫的 extSyncState 開啟 |
| F12 | 成員搶走旅行共享的 owner | 低 | 高 | 寫入與合併兩端都剝除旅行四欄；成員路線的 syncAndWait 一律回 false；加測試 |
| F13 | 整筆記錄超過 1 MB | 低 | 高（整個家庭停擺） | PR 3 前實測大小；整筆大小檢查，700 KB 警告；900 KB 時依序縮短（保留期與接受窗口同步縮）；處理 limitExceeded。1.17.2：成員記錄有上傳視窗（事件 ≤ 512,000 B、整筆 ≤ 900,000 B，內容放不下就延後送），建立者批次讀整批太大時逐筆讀。1.17.3：§6 啟用（含 §6.4／§6.5）也套視窗，outbox 以「寫上去的 ∪ outbox」重算的完整集合只移除規則捨棄的（審查 P3-1）；記錄上已有的事件吃滿事件預算時新事件仍有 32 KB 保留（3b），保留的那段不把內容擠成延後。殘留：舊版 1.17.x 成員兄弟裝置照舊把全部事件寫上記錄；建立者久未開之後的大量積壓受 A 的 8,000 筆上限與 120 天保留期限制，消化會變慢；3b 的代價：視窗滿而建立者沒來消化時，成員每一輪多寫一次（最多 32 KB），直到帶內容的整筆接近 900 KB |
| F14 | 孤兒成員記錄以明文留在公開庫 | 中 | 中（隱私） | idle 縮減；離開時主動刪除並有重試佇列；FamilyMember 不開 `_world` 讀取；在隱私說明中寫明。1.17.3：同一個 Apple ID 還有別台時，離開／只清除這台只摘自己的代號、清 dataJSON，記錄留給那幾台（§3.5）。殘留：同一個 Apple ID 的裝置沒走離開就消失（重置、刪 App、Keychain 換值）時它的代號留在 activation 上，最後一台真正的裝置離開只摘自己的代號，留下一筆清掉 dataJSON 的孤兒（idle 等級；名單 30 天後顯示久未同步，家長可移出）；降版到 1.17.2 以前時，佇列裡的 detach 項目會被舊版當成刪除 |
| F15 | performSync 多了 await 之後的 @MainActor 重入 | 中 | 高 | 每一份成員記錄合併前都呼叫 mayStillMerge；沿用單一 in-flight；用 FakeFamilyCloudGateway 注入延遲做重入測試 |
| F16 | §6 的「canonical 全勝」套用誤刪了本機資料 | 低 | 高 | 動手前自動存備份檔；小孩不在自動移除範圍；排程器 pending 實例與衍生資料不列入；實例不刪；需要家長 PIN |
| F17 | 開關關閉又打開，事件被重複套用 | 低 | 高 | generation 變大才換 epoch；舊世代事件一律不自動套用、預設略過 |
| F18 | 成員或建立者 Apple ID 上的舊版裝置加扣的星星遺失 | 中 | 中 | §4.8 保留差異、寬限期後出確認卡；§4.7 偵測寫回；更新說明 |
| F19 | 跨時區的兩台裝置對同一個指派算出不同日期 | 低 | 低 | 已知限制：可能各套用一次；性質測試列為例外 |
| F20 | 捨棄清單永久擋住共用實體的新修改 | 已排除 | — | 清單只收「只有這台有」、帶版本，只擋捨棄當下那一版（§6.2） |
| F21 | 同 Apple ID 的兩台 1.17 開關狀態不一致 | 已排除 | — | 全家照 extSyncState；epoch 只隨 generation 換 |
| F22 | 知道家庭代碼的人搶先建立 `family-<code>-tombstone`（1.13 起就存在；階段 0 實測 S8 做得到） | 低 | 1.16 以上：低。家中有 1.13 裝置：高 | (1) 1.16 以上的裝置：家庭記錄還在時，不是釘住的建立者寫的標記一律忽略，不清資料（FamilyMembership.swift:390-407）。(2) 1.13 裝置看到任何標記就清空自己的本機資料（§8、FAMILY_DELETE_1.16_SPEC.md §十一），只能靠更新 App，或由 Austin 用 Console 開發者模式刪掉標記（附錄 B 的 D1；Development 已證實，Production 未驗）。(3) 建立者之後刪除整個家庭時，寫標記被拒仍會刪掉家庭記錄（CloudKitSyncService.swift:461-462，HEAD:493-494）；別的 Apple ID 的裝置顯示「這個家庭已被刪除」頁，由使用者自己選保留或清除。(4) 已知限制：建立者 Apple ID 的另一台裝置，如果本機還有這個家庭的資料（刪除還沒經鏡射同步過去），會把這種情況當成「別人寫的標記」，以建立者身分用本機資料重建家庭記錄（FamilyMembership.swift:467；CloudKitSyncService.swift:681，HEAD:713），被刪的家庭可能復活。1.17 可以考慮：標記被搶時先不刪家庭記錄，改在家庭記錄上寫一個「已刪除」欄位；家庭記錄只有建立者寫得了，別人偽造不了。代價有兩個：家庭記錄不刪，資料就留在公開庫，知道代碼的人仍讀得到，違背「刪除整個家庭」的目的；1.16 以前的裝置看不懂新欄位，會照常同步 |
| F23 | 被成員刪除、等家長決定（park）的小孩，其星星三欄暫存在 `extStarsWritten`（`_world` 可讀的公開記錄）直到家長決定；按［刪除］後再留 30 天（vault 壽命，Austin 2026-09-23 確認） | 一定發生 | 低（只有數字、沒有名字；該欄位本來就存所有小孩的星星數供 §4.7 用） | **Austin 2026-09-22 決定接受**。隱私說明照實寫 |
| F24 | 「舊版裝置重建雲端記錄（ext 全失）」與「下一個同步的建立者裝置沒有鏡像」同時發生時，parked 小孩的基準暫存遺失，保留後從 0 起算 | 極低（雙重事故） | 中（只會少不會多；§4.8 會出卡片） | **Austin 2026-09-22 決定接受為已知限制**，先不做「有鏡像時從鏡像補 B」；實測後若真的遇到再補（設計 SYNC_PR6A_DESIGN.md §5.5） |
| F25 | 建立者裝置記的舊世代退回、扣星更早就照一般規則扣過：照 §4.9 的已知例外上卡片、預設略過。第三輪（必修二）之後，主要來源（開關關閉那一輪照 1.16 上傳過的退回）已由結算記進 A、不再上卡；剩下三種：(1) 效果沒進過家庭資料（這台記下退回之後到換世代之前一次上傳都沒成功，或那段期間小孩正等家長決定刪除、沒有上傳）——照預設略過淨少那幾顆；(2) 這台上傳時那個小孩的星星交代不出來（F27）——效果已照 1.16 進了家庭資料，預設略過是對的；(3) 舊版重建或建立者修復新建記錄之後才到（F5、F28、F29） | 低 | 低（只會少不會多；家長可在卡上按［套用］） | **採用保守預設**（主對話 2026-09-23 拍板，不另問 Austin）：記錄上分不出 (1) 和 (2)，自動套用在 (2) 會重複加星。性質測試計數（`lwwProtectedCredits`）並在 (P2) 放行，條件見 §4.9；第三輪起模擬器有關閉那一輪的上傳，放行的只剩效果沒經過任何一次上傳的 |
| F26 | 舊版重建 ext ＋ 還原那一台的鏡像沒有扣星的略過決定 ＋ 成員已照那個決定移除扣星（雙重事故）：之後成員記的退回找不到扣星，照常退 | 極低 | 低（淨多那幾顆） | 已知限制（同 F24 的處理方式）；§4.9 |
| F27 | 建立者裝置照 1.16 路線上傳時，某個小孩的星星交代不出來（不等於伺服器基準＋這台自己的事件，也不是只多了帳本扣住的扣退效果，§4.9 的結算表）：同一個 Apple ID 的另一台鏡射來的變動、還沒 commit 的變動、舊世代與目前世代的效果混在一起 | 低（建立者 Apple ID 有兩台以上都在加扣星時較常見） | 記錄是關的那幾輪：那個小孩照 1.16 上傳、事件不結算，重開後上卡、預設略過——多半只會少（效果在 canonical 時預設略過正好）。**一種組合淨多**：這台的退回被帳本扣住（扣星還在卡上等確認、或已被略過）、退回的效果在本機、這個小孩又同時有交代不出來的變動 → 退回的效果照 1.16 進了家庭資料，之後退回跟著扣星略過（或兩筆一起套用又加一次）→ 淨多 cost 顆。記錄是開的那幾輪（低於 minBuild、拿不到身分、還沒釘住）：整次不結算、不更新雜湊，下一輪建立者路線由 §4.7 標出來（有卡片）。**第三輪性質測試（模擬關閉那一輪的 1.16 上傳；2,000 個序列）看到的比上面寫的廣**：(a) 沒結算的舊世代扣退**不一定上卡**——配對的另一筆生效時它照 §4.9 的兩趟規則跟著自動套用，效果第二次進家庭資料：扣星跟著已套用的退回＝淨少（416 次），退回跟著家長核准的扣星＝淨多（22 次）；(b) 同一組一筆的效果照 1.16 進了家庭資料、另一筆之後被略過（淨少 231、淨多 66 個群組）；(c) 本機裡重複的變動照 1.16 進了家庭資料（兩個 Apple ID 對同一件事各做一次；成員的拒絕在 §6.5 被 canonicalWins 收掉之後建立者又拒絕一次；本機的舊基準蓋掉較新的 canonical）：上傳值比出處多的 601、少的 135 個小孩；(d) 結算的數字碰巧對上別的東西（100 次）——記錄仍是開時它宣稱完全交代得出來而更新了雜湊，沒結算的事件之後在同一個世代被自動再套用，沒有卡片（1 次）。**排查種子 2001–22000（20,000 個序列）另有 2 個紅燈，都是 (L1) 淨多，模擬器沒有放行**：(e) 種子 3028：建立者-A 拒絕兌換、退回還在 A 的 outbox，A 的本機星星鏡射到 B，B 在關閉那一輪照 1.16 上傳（那個小孩交代不出來、不結算）；重開之後成員也拒絕同一筆兌換（同一個退回 id），照 §4.9「有一份是成員記的就照成員的規則」跟著已套用的扣星自動套用，淨多 10 顆。成員要到重開之後才拒絕，得 B 的上傳帶了 A 的星星、卻沒帶 A 的拒絕狀態（實際上是私有庫鏡射只到了一半；模擬器裡同一個 Apple ID 的本機星星立即共用、拒絕狀態卻要等 A 同步才看得到，比實際容易發生）。成員在那次上傳之前就拒絕的版本，重開後兩份都是舊世代，照 (a) 的退回那一種計數。(f) 種子 15434，屬於 (d)：低於 minBuild 那一輪 B 的結算拿自己一筆舊世代的 +9（效果在關閉那一輪就已經照 1.16 進了家庭資料，只是那個小孩當時交代不出來、沒結算，之後在卡上等家長決定）去對 A 鏡射來的 +9（同一個任務隔天由 A 核准），宣稱完全交代得出來而更新了雜湊，A 的那一筆之後在同一個世代再套用，淨多 9 顆、沒有卡片。模擬器偵測 (d) 只認「結算的事件效果不在這次上傳、之前也沒上傳過」，這一筆之前上傳過，所以沒認出來、照失敗算 | 已知限制：交代不出來就不猜。**淨多的路徑比原本估的多，要不要接受需要主對話決定**（性質測試把 (a)–(d) 計數放行，條件見 §11.2；(a) 的退回那一種要擋，得讓帳本知道這筆建立者退回是在某一次開關關閉之前記的——例如開關狀態記下最後一次關閉的時間，這種退回一律上卡、不跟著核准的扣星；尚未實作）。淨多那一種要三個條件同時成立（退回被扣住、記下退回之後到這次上傳之間沒有建立者路線發布過、小孩同時有交代不出來的變動）。想擋它得把扣住的退回也從交代不出來的小孩身上扣掉，但更常見的情況是退回在上一次建立者路線就已經從本機拿掉，那樣扣會變成淨少，所以沒做；實測後若遇到再評估。排查的 (e)(f) 當時待主對話決定、尚未實作（2026-09-25 已實作，見本格最後）：(e) 要擋，(a) 那條「記下最後一次關閉的時間」的規則也要蓋到同一個 id 有成員記的一份的情況（建立者那一份在關閉之前記的，整個 id 上卡，和 F25 裡家長略過之後才到的成員那一份一致；代價同 F25 (1)：效果其實沒上傳過時預設略過淨少）；(f) 要擋，記錄仍是開的那幾輪結算可以不拿舊世代事件去對數字（舊世代本來就上卡），對不上就整次留給 §4.7（多一張卡、少一次無聲重複）。主對話 2026-09-24 原本決定 (e)(f) 延到開啟雙向的下一版修（理由是 1.17 上架期間開關一律是關的）；**2026-09-25 範圍變更（1.17.0 以開關開啟送審）後改在 1.17.0 修，現況如下。** **(f) 已修**（528d72a）：記錄仍是開的那幾輪（低於 minBuild、拿不到身分、還沒釘住），`LegacyUploadSettlement.settle` 多一個必填參數 `recordStaysOn`，為真時只試一般假設、不拿這台自己的舊世代事件去對數字（CreatorPublishPlanner.swift:902-923）；對不上就整次交代不出來、不更新雜湊，下一輪由 §4.7 標出來（多一張卡、少一次無聲重複）。種子 15434 轉綠。**(e) 已修**（fb504ec）：extSyncState 的 JSON 多兩個 optional key（不新增 CloudKit 欄位）——`closedEpochs`（最近 5 次由開轉關那一刻的 epoch）與 `epochsSinceClose`（最後一次關閉之後才出現的 epoch，最多 64 筆）（FamilyRecordExtras.swift:267-288）；帳本第二趟：同一個退回 id 有一份是建立者在最後一次關閉之前記的（`SwitchCloseHistory.isBeforeLastClose`：它的 ep 不是關閉之後才出現的，StarEventLedger.swift:738-745），整個 id 照建立者的舊世代退回上卡、預設略過（同 F25），成員那幾份算批內重複；代價同 F25 (1)。和上面寫的「ep 在 closedEpochs 裡」不同：事件記下之後、關閉之前還可能開著換過世代，所以改看「是不是關閉之後才出現的 epoch」；上限原訂 8，排查種子 2983（重開之後開著換了約 20 次世代）把關閉之後記的退回誤判成關閉之前、上卡略過淨少，所以放寬到 64。這條規則在 2,000 個序列生效 156 批、排查 2001–22000 生效 1,643 批，擋下 94 次真實的重複加星；F25 型預設略過而淨少的卡片從 5,940 變 6,049。**(e) 的殘留：排查種子 3028 仍紅，記為已知限制（Austin 2026-09-25 決定，不改程式）。** 修好之後排查 2001–22000 只剩這 1 個紅燈（(L1)，淨多 10 顆）。*現象*：失敗的那一批（建立者-B 第 78 步）只有成員記的那一份退回——(L1) 的失敗訊息列出這一批的副本只有「成員 EP-A243DA52〔目前世代〕」；建立者-A 記的那一份一直在 A 的 outbox，從沒離開 A。(e) 的規則看的是建立者那一份，這一批裡沒有東西可看；B 手上也沒有任何資料分得出這種情況。*為什麼只有模擬器走得到*：這條路要 B 的 1.16 上傳帶了 A 拒絕之後的星星（退回的效果）、卻沒帶 A 的拒絕狀態（兌換還是「等確認」，成員才會在重開之後再拒絕一次）。模擬器裡同一個 Apple ID 的本機星星在各台之間立即共用，兌換狀態卻要等做的那一台同步才看得到——§11.2「沒有模擬的」已經承認這個「半鏡射」比實際寬鬆。實際上家長按「拒絕」是同一次存檔寫出兌換狀態 `.denied` 與小孩的 `currentStars`（RewardManagementView.swift:133-172 的 `handleRedemption`：:147 改狀態、:163 退星、:172 存檔），私有庫鏡射把同一次存檔的變動一起匯出；B 收到星星卻還沒收到拒絕狀態，只可能發生在鏡射分批到達的幾秒到幾分鐘之間（推論：CloudKit 鏡射沒有跨記錄的交易保證，所以不是零），而且還要剛好落在開關關閉那一輪、那個小孩剛好交代不出來、之後成員又拒絕同一筆兌換。*影響*：淨多 cost 顆、沒有卡片；要建立者的 Apple ID 有兩台 1.17 都在用、開關開過又關掉（kill switch）才走得到。*之後的方向*（不排進 1.17.0）：把模擬器改得更貼近實際——兄弟裝置的 1.16 上傳帶著某一筆退回的星星時，一併帶著那一筆兌換的退回（拒絕）狀態；改完重跑 2,000 個序列與排查 2001–22000，確認 3028 轉綠是因為那條不實際的序列不再產生，而不是規則改了。不採用「成員記的退回、扣星在最後一次關閉之前就生效過的一律上卡」的放寬：跨過關閉的一般拒絕會因此預設略過而淨少，違反 §4.9 的表。依據：本機實測資料夾 `~/DianDianTest117/TW_L1_REPORT.md`（「Why 3028 stays red」與 WP-C 兩段）。 |
| F28 | 建立者修復（`mayCreateFamilyRecord`：家庭記錄不見、這台是建立者）用本機新建記錄時 outbox 還有沒發布的事件：新記錄沒有 ext，沒有地方結算 | 極低 | 低（只會少不會多） | 已知限制。之後的建立者路線把它們當舊世代（新 epoch）上卡、預設略過：效果已在新記錄的 dataJSON 裡，預設略過正好；配對的退回跟著扣星等、跟著略過時淨少 |
| F29 | 1.16 路線結算之後、這台下一次建立者路線之前，舊版重建了家庭記錄（F5）：鏡像（`AppliedMirror`）只在建立者路線成功之後更新，沒有這幾筆結算 | 極低（雙重事故） | 低（只會少不會多） | 已知限制（同 F24 的處理方式）。還原後它們不在 A，outbox 裡的那幾筆變成舊世代、上卡預設略過（效果在重建後的 dataJSON 裡，預設略過正好）；配對的退回跟著扣星等、跟著略過時淨少 |
| F30 | 扣星還在舊世代卡上時關掉開關，關閉期間家長拒絕同一筆兌換，重開後照預設略過：回到 1.16 路線的那一輪把 `creatorPendingConfirmations` 清掉（8bc5538:CloudKitSyncService.swift:950），「拒絕」鈕反灰只看這個清單（8bc5538:RewardManagementView.swift:163-166，0f09c2f 是 :157-160），所以關閉期間不再反灰；關閉期間記錄器停著，拒絕退回的星星不會變成退回事件，照 1.16 上傳進家庭資料。之後換世代重開，同一張卡又出現，照預設［全部略過］，扣星沒有套用，退回的星星卻已經在家庭資料裡 | 低（要在開關開過又關掉的家庭、扣星還在卡上時按拒絕；原本寫「1.17 上架期間開關一律是關的，App Store 使用者走不到」——2026-09-25 起 1.17.0 開著送審，這句不再成立，但 F30 已修） | 低（淨多 cost 顆；卡片上看不出退回已經照 1.16 進了家庭資料，家長在卡上按［套用］會回到正確值） | **2026-09-25：已修（eeb2975）**——關閉期間仍保留還在舊世代卡上、或家長已略過而兌換還在等處理的扣星 id（持久清單 `RedemptionDenyHold.<代碼>`），「拒絕」照樣反灰並說明原因；以下是修之前的紀錄。**已知限制，延到開啟雙向的下一版修**（§13）。0f09c2f 獨立驗收找到、之前就有的缺口（本機實測資料夾 `~/DianDianTest117/REOPEN_VERDICT.md` 建議 1；第三輪模擬器報告 `~/DianDianTest117/REOPEN_SIM_REPORT.md` 已列為沒驗證的疑慮）。探針每一輪的家庭資料星星依序是：A 合併 B 的舊世代扣星之後 12（卡片 −3、拒絕反灰）；A 強制關閉之後仍是 12（卡片清掉、拒絕不再反灰）；關閉期間拒絕之後 15（沒有退回事件）；generation 加 1 重開之後 15（同一張卡又出現）；照預設略過之後仍是 15，正確是 12。按［套用］會回到 12。性質測試沒有模擬這條路徑（§11.2「沒有模擬的」：記錄器停用中的裝置不做兌換與拒絕）。實測腳本 §9 R0 第 4 步已寫明「開關關閉期間，不要按拒絕任何兌換」與原因（TWO_PHONE_TEST_1.17.md）。修法方向：關閉期間也保留舊世代卡上扣星的 id，讓「拒絕」照樣反灰（§13 第 7 項） |
| F31 | **成員裝置時鐘比伺服器快超過 5 分鐘時，建立者的「退回」會跑回待審核**（F6 的殘留；1.17 雙向開啟前的朋友情境追查 G2，探針證實門檻約快 303 秒起）。現象：小孩在成員裝置（例如 iPad）提交、建立者手機上的家長退回之後，成員裝置合併仍是「等家長檢查」；成員裝置下一次重寫成員記錄（例如小孩再交另一個任務）後，建立者手機的那一筆也翻回待審核、重新出現在審核清單。直到真實時間追上成員裝置的快錶才停。只影響退回；核准與星星不受影響。根因：建立者把成員快照的所有時間戳（含 `submittedAt`）夾到成員記錄的 `modificationDate＋300`（MemberMergeGate.swift:429-430 → `MemberSnapshotCodec.clampingTimestamps`），退回後家庭資料上的 `submittedAt` 是夾過的 J；成員本機仍是沒夾的 S。`SnapshotMergeService` 判斷「退回後重新提交」只比兩個 `submittedAt`（SnapshotMergeService.swift:1242-1245，晚一秒以上就算重新提交），S−J≥1 → 退回判輸。建立者下一輪用新的 modificationDate 夾出比 J 晚的值，同樣判成重新提交。反方向（建立者手機時鐘快、家長在成員裝置上退回）推論同理 | 低（要成員裝置關掉「自動設定」並把時間調快 5 分鐘以上） | 低–中（退回反覆出現，小孩以為還在等；星星不受影響） | **1.17.0 只提示**（WP-G）：成員路線寫入成員記錄成功時，用伺服器回來的 `modificationDate` 對本機開始寫入的時間（下一輪讀回同一版記錄時再量一次；不另外打網路，網路延遲只會讓估計偏小），快超過 300 秒（`MemberClockSkew`，門檻＝建立者夾限）就在設定頁同步卡提示「這台的時間比實際快約 N 分鐘，家長退回的任務可能會跑回待審核。請到「設定 → 一般 → 日期與時間」打開「自動設定」」（三語）。只有這一輪走成員路線才顯示；開關關閉、1.16 路線、建立者路線、時鐘正常都不顯示（`TwoWaySyncNoticesView.clockAheadMinutes`）。**不動 MemberMergeGate 的夾限、不動合併規則**。**1.17.1 正式修**：兩邊用同一把尺判斷「這個裁決審的是不是這一次提交」——成員端記住每個 `submittedAt` 第一次隨哪一次成員記錄上傳（伺服器 modificationDate＝M），合併時用 `min(S, M＋300)` 重現建立者的夾限再和 J 比；建立者端合併成員送來的裁決時做同樣的重現。不能放掉夾限（`submittedAt` 也是小孩刪除判定的活動時間、審核清單排序與早起徽章的輸入），也不能用「第一次看到裁決就讓裁決贏」（會吃掉從 pending 直接送出的新提交）。測試：`TwoAppleIDFriendScenarioTests` 的 `…_fastMemberClock_rejectionBouncesBackEndToEnd`（釘住彈回現況＋提示出現）、`…_rejectOnCreatorShowsRejectedOnMember`（時鐘正常不提示）、`…_switchOffKeepsItOneWay`（開關關閉不提示）、`testClockAheadNotice_thresholdAndRouteGate`（門檻與路線守門）；實測腳本 9B-4 |
| F32 | **同一個 Apple ID 的重複家庭資料**（1.17.4 另案三）。來源：同一個 Apple ID 的第二台用家庭代碼加入時新建一個 Family（小孩沿用快照 id），私有庫鏡射再把原本的 Family 帶來；鏡射途中 Family 先到、小孩還沒接上時 App 選到空殼跑同步又建一份；≤1.7 的「套用」在同樣的空窗再建一份。結果同一個小孩 id 有多列、家長清單多一個名字、快照裡同 id 兩筆時後蓋前（星星可能取到舊副本） | 中（同 Apple ID 兩台、其中一台用代碼加入、iCloud 同步開著就會） | 中（畫面重複、星星取錯副本；不丟列） | **1.17.4 起**：(1) 快照裡同一個小孩 id 只取一筆（`ChildSnapCollapse`：星星時鐘最新 → 累積較大 → 指派較多 → 先出現；匯出、合併配對、canonicalWins、伺服器快照解碼、apply 認領五處同一條規則，不刪任何列）；(2) 主家庭固定選「有成員、`createdAt` 最早」的那一份（`Array<Family>.primary`，取代 `families.first`），同步不再選到空殼；(3) 同一個 Apple ID、iCloud 同步開著時用代碼查到自己建立的家庭不再新建 Family，改等鏡射帶來後接上代碼（角色 unknown；iCloud 同步關著或拿不到 Apple ID 關係時照舊加入）；(4) 已經長出來的重複由家長在總覽橫幅／「設定 → 小孩管理」的合併卡確認後合併：先寫本機備份，第一階段只搬關係（指派、實例、兌換、成長、約定、徽章、連續天數改指向保留列；日記只搬不刪）並把輸家列從家庭拿掉，第二階段（刪已經空的列）**預設關閉**（本機旗標 `duplicateMerge.phaseTwoEnabled`，同步實驗室可開；開啟時等這台成功匯出到 iCloud 再過 10 分鐘才刪，刪前再確認八種關係全空、同 id 保留列仍在）；偵測器也認得「同 id、保留列在、`family == nil`、關係全空」的孤兒列；同 id **不寫 `.profile` 刪除標記**；合併前家長入口與選人頁的 PIN 也接受偵測群組裡任一份的密碼（排除仍是預設 PIN 的那份，一次錯誤比對 N 組算 N 次失敗）；目前身分那一列被（另一台）刪除時 App 回到選人頁；小孩模式四個畫面與家長端清單一律用 `liveRow`／`liveChildren`（過濾 `family != nil`、同 id 取 `preferredRow`）；星星預設採星星時鐘最新那一份，家長改選時走校正。設定頁同步診斷與同步實驗室顯示「這台有 N 份家庭資料；M 位小孩有重複」只讀列。**殘留**：第二階段刪空列在同一個 Apple ID 另一台還沒匯入第一階段搬移時的 cascade 順序、以及另一台正用著那一列時的刪除是否崩潰，都沒有實機驗證，所以預設關閉——關閉時輸家空列（`family == nil`）永遠留在 store，1.17.4 的清單看不到它，但同 Apple ID 的 1.17.0–1.17.3 與降版後的裝置（用 `allProfiles`）會看到；降版後合併日誌、旗標、等待狀態、學到的 1.7 識別碼都被忽略；主家庭不看家庭代碼，同一個 Apple ID 的私有庫若留著不相干的舊家庭（試用家庭、M5），`primary` 可能選到它，接上代碼後同步會把新家庭的 canonical 合併進舊家庭；合併前主家庭改成最早建立的那一份，用代碼加入時建的那一份暫時不在選人頁；合併卡 PIN 接受任一份的密碼、合併後以保留那一份的名稱與 PIN 為準，兩位家長名字都保留；1.17.0–1.17.3 的同 Apple ID 裝置在第二階段之前會看到等刪的空列（它們用 `allProfiles`）；守門只擋 1.17.4 以後的加入，建立者那台沒開 iCloud 同步時鏡射不來，使用者要按［不等了，在這台建立一份］之後再合併；同 Apple ID 以第二個家長名字加入的路不再有；快照同 id 多筆取哪一筆是規則決定（v3 沒時鐘時取累積較大），§4.7 卡兜底 |
| F33 | **建立者 Apple ID 上殘留 ≤1.7 的裝置**。1.7 只在 family-<code> 的 `deviceName` 不是自己時跳「收到同步資料／套用」，「套用」整份覆蓋：等級刪掉重插新 UUID、獎勵與範本刪掉重插（範本 cascade 帶走指派與實例、獎勵帶走兌換、已退役的不在快照就消失）、快照沒有的小孩直接刪、星星直接寫值沒有時鐘。公開記錄的部分 1.8 以上下一輪會從本機＋刪除標記還原；但同一個 Apple ID 上 1.7 在本機做的刪除經私有庫鏡射直接進新版那台的 store，30 天以前的實例、90 天以前的兌換、已退役的範本與獎勵、parked 與「只在這台」的小孩（含日記）救不回來 | 低（≤1.7 是 2026-07 以前的版本，iOS 自動更新關掉的裝置才會留著） | 高（歷史與日記遺失） | **1.17.4 起（3a）**：建立者路線與 1.16 路線讀到 v3（`version ≤ 3`）且最後寫入者是自己（建立者路線比實名，1.16 路線只認 `__defaultOwner__`）且 `deviceName` 非空、不是自己時，記下那台的識別碼（本機 `LegacyAlertMimic.<code>`，180 天沒再在記錄上看到那個識別碼就忘——v3 寫入、或記錄上的 `deviceName` 仍是學到的名字都算「看到」，只開來看不編輯的 1.7 不會被忘掉），之後寫 family-<code> 的 `deviceName` 沿用它，1.7 就不再跳「收到同步資料」、沒機會按「套用」；`extWriter`、vaultRef、整個家庭刪除標記照舊用真實識別碼。開關關閉的 1.16 路線也做（只動既有欄位的值；指揮官決定，待 Austin 確認）。**3b**：舊版裝置清單與 §4.7 卡提示「請按［略過］、不要按［套用］，並更新那台」。**殘留**：學到之前那台從沒在 1.17 之後寫過、重裝換了識別碼、同一個 Apple ID 有兩台以上的 ≤1.7（只壓得住最後寫入的那台）、兩台 1.17 建立者只有讀到那筆 v3 的那台學得到（值在本機）、1.16 路線只認 `__defaultOwner__`（是否成立沒實機驗證）——這些情況它仍會跳；不同 Apple ID 的 ≤1.7 成員照舊會跳（只影響它自己的 Apple ID）；學到之前已經按過的「套用」造成的本機刪除救不回來。1.7 的盲寫（v3、沒有時鐘）照舊 |
| F34 | **同名不同 id 的重複小孩**：只出資訊卡、不合併（事件 `child` 指向被併掉的 id 改不了，建立者會留成 `heldForMissingChild`、90 天後以略過結案，星星會丟；且必須寫 `.profile` 標記，其他 Apple ID 的 1.13 會串聯硬刪那一份含日記） | 低（要有不同 id 的來源，事故不是這種） | 中 | 家長只能自己刪掉其中一位，那一位的日記與歷史隨 cascade 刪除（卡上提醒先匯出日記）。另案候選：建立者本機與 `extDeletionLogJSON` 既有 JSON 內加「併入」對照表 |
| F35 | **合併工具的範本／獎勵只認 id 去重**（1.17.5 已修）。1.7 的快照不一定帶範本 id，同 Apple ID 的 iPad 用代碼加入時照標題新建範本，合併後每個範本兩份、同 id 的輸家也還掛在家庭裡；兩份各掛同一個小孩的指派，今天兩張卡 | 中（同事案例） | 低（顯示重複、可能多一份星星） | 1.17.5：先在各家庭內同 id 收斂，再跨來源家庭三層配對（id → builtinKey → 標題且 isActive 相同）；輸家 `family = nil`，範本／獎勵**id 不同的輸家加墓碑；快照合併時墓碑只殺自己的 id、不順著標題配對殺活著的列**（1.17.5 整理卡審查補修 P1：沒有墓碑時遠端舊快照會把輸家長回來；`SnapshotMergeService` 範本／獎勵段在 canonical 被判死而本機那列 id 不同且還活著時改用本機 id）；同小孩同範本、排程完全相等的 isActive 指派收成一筆（同 id 副本先收斂不加墓碑；id 不同的多的停用＋指派墓碑；實例逐筆搬）；清單套 `.live`；第二階段刪脫離家庭的空列、還掛著東西的接回主家庭。**已合併過的家庭用整理卡**（1.17.5 第二段：輸家空殼不再出合併卡，改由「設定 → 小孩管理」的整理卡在主家庭內用同一套規則去重） |
| F36 | **第二階段接回主家庭的範本／獎勵不再出合併卡**（1.17.5 接受） | 低 | 低（清單多一份） | 偵測器 `needsMerge` 只看 Family 與小孩；家長可手動封存那一份 |
| F37 | **同 id 指派搬實例後，同日兩筆已審核會被排程器收掉**（1.17.4 既有行為，1.17.5 不改）。合併時同 id 的兩份指派（`moveRelations` 與 1.17.5 的同 id 收斂）把實例全部搬到留下的那筆；兩份上各有一筆 id 不同、同一天、都已審核的實例時，搬完同一指派同日兩筆，`generateTodaysTasks` 的同指派同日分支會不分狀態刪掉非 canonical 那筆 | 低（要兩台同一天各自審核同一個任務） | 中（已發的星星對不到紀錄） | 另案候選：搬移時比照 1.17.5 `moveInstances` 逐筆判斷，或排程器的同指派同日分支只刪 pending |

---

## 10. 階段 0：在 Development 用第二個 Apple ID 驗證權限行為

### 10.1 要驗證的事

| # | 驗證項目 | 不成立的話 |
|---|---|---|
| 1 | 在 `_icloud`＝Create 下，第二個 Apple ID 能建立任意名稱的 FamilyMember 記錄 | 改設計：recordName 用伺服器配發的名字，靠查詢發現 |
| 2 | 建立者 Apple ID 改不動、也刪不掉成員建立的記錄 | 如果改得動，代表權限比預期寬，成員記錄可能被竄改，要重新評估 |
| 3 | 用 familyCode 查詢讀得到別人建立的記錄；recordName 不能被列舉 | 發現新成員要改成「成員把 recordName 寫進某個建立者讀得到的地方」 |
| 4 | 舊版（1.16）只寫四個欄位寫回時，ext* 會保留（2026-09-20 改為不實測，改採程式碼證據，見下方結果） | ext* 改放到獨立記錄；搶名問題改用 Console 開發者模式預先建立（§7.1） |
| 5 | 自訂安全角色能限制 AppConfig 的 Create，只有 Austin 建得了 | 退回只靠用戶端驗證 |
| 6（附帶） | Console 能不能刪除別人建立的公開記錄；userRecordName 在 Development 和 Production 是否相同；自己讀自己建的記錄時 creatorUserRecordID 是否為 `__defaultOwner__` | 影響孤兒記錄清理、§7.2 寫死的值與解析邏輯 |
| 7 | FamilyMember 在沒有 `_world` 讀取權限時，familyCode 查詢與 CKQuerySubscription 對已登入的其他 Apple ID 能正常運作（訂閱部分 Austin 2026-09-20 決定不做，只剩查詢，已證實） | 改成 `_world` Read（隱私降級，要寫進隱私說明），或放棄訂閱只靠回前景 |
| 8 | Production 的自訂安全角色成員不會隨 schema 部署帶過去；在 Production 指派 Austin 的步驟可行 | 改走「`_icloud` Create＋用戶端驗證」的退路 |

**結果（2026-09-19，詳見附錄 B）：**
- 第 1、2、3 件成立。
- 第 5、8 件改走更簡單的路，不需要自訂角色（§7.2 第 1 層）。Production 的 Console 開發者模式能否建立記錄，送審前建立 `appconfig-v1` 時確認。
- 第 6 件的三個問題：Development 的開發者模式刪得掉別人建的記錄（Production 未驗）；兩個環境的 userRecordName 相同；App 讀自己建的記錄時是否拿到 `__defaultOwner__`，要在做法 C 觀察。
- 第 7 件：查詢已證實可用。訂閱 1.17 不做（§1.4），所以做法 B 的探測 App 不用建了。
- **第 4 件不驗了**（Austin 2026-09-20 決定）。原因：做法 C 需要模擬器登入測試 Apple ID，而 Austin 無法建立新的免費帳號；用他自己的 Apple ID 在 Development 跑主 App，會把 9/19 事故後雲端只剩一份的舊家庭資料拉進模擬器，之後任何清除都會同步回雲端（§10.2 第三條）。改用三道防線，依據見 §2.7：
  1. **程式碼證據（強）**：1.16 與 1.13 的寫回都是 `let record = serverRecord ?? CKRecord(...)`，之後只設四個 key 再存（1.16：7eb4b8f:CloudKitSyncService.swift:328-335；1.13：aa536eb:CloudKitSyncService.swift:235-239）。PR3 之後這段搬進 gateway，語意不變：條件寫入只認「這一輪從伺服器讀回來的那一個 CKRecord 原件」，快取對不上時丟錯而不是靜默重建（FamilyCloud/FamilyCloudGateway.swift:142-163）。那個 CKRecord 是從伺服器抓下來的完整物件，沒被碰到的欄位會照樣存回去，所以 ext* 保留。衝突重試改用 `ckError.serverRecord`，同樣帶著全部欄位。
  2. **唯一會遺失的情況已經有對策**：serverRecord 是 nil、也就是舊版「新建」記錄時（只發生在建立者修復流程），ext* 會不見。這正是 §4.6 與 F5 處理的情境：1.17 看不到 extEpoch 就把名單退回 pending、用 AppliedMirror 還原，事件改為等家長確認。
  3. **上線後實測**：§11.3 第 12 步保留，但要有「建立者 Apple ID 上的 1.16 裝置」才做得了。Austin 目前沒有這種裝置（第二支手機是另一個 Apple ID，成員寫回本來就被拒），所以條件湊得出來再做。
  風險評估：三道防線都失效時，後果是成員名單與已套用事件清單遺失一輪，由 §4.6 偵測並要求家長確認，不會加錯或掉星星。

### 10.2 安全規則（9/19 事故的教訓）

- **絕對不在 Austin 的日常主手機上** 安裝 Debug build、切換 CloudKit 環境，或登入測試帳號。
- **Development 環境不能 reset。** 不跑 `cktool reset-schema`，也不按 Console 的 Reset Development Environment。舊家庭 4EE7QP 的資料只存在 Development iCloud 和 ~/DianDianRecovery-20260919。
- **Austin 的 Apple ID 不在 Development 裡跑主 App。** 建立者和成員**都用測試 Apple ID**，例如 test-creator 和 test-member。
- **測試用家庭代碼一律用 `ZZTEST` 開頭。**
- **動手前先備份。** 先用唯讀方式備份 Development 公開庫中相關型別的記錄，沿用 3e 的容器備份做法。

### 10.3 三種做法的比較

| 做法 | 能驗的項目 | 對真實資料的風險 | 步驟摘要 | 評估 |
|---|---|---|---|---|
| **A. CloudKit Console 的「Act as iCloud Account」，或 `xcrun cktool` 的使用者 token** | 1、2、3、5、6、8 | 最低：不需要任何裝置，也不碰任何私有庫 | Console → Development → Public → 用 test-creator 建立 `family-ZZTEST01`（四個欄位和一個 ext 欄位）→ 切換成 test-member，建立 `family-ZZTEST01-m-<member>` → 用 test-creator 修改或刪除它（預期被拒）→ 用 familyCode 查詢。cktool 支援哪些記錄子命令，要先用 `xcrun cktool --help` 確認 | **首選**，用在 1、2、3、5（2026-09-19 已執行，結果見附錄 B） |
| **B. 獨立 bundle id 的探測 App**（例如 com.austinweng.KidHabitTracker.probe，iCloud 容器指到同一個容器） | 1、2、3、5、7，可以寫成可重跑的腳本 | 低：探測 App 沒有 SwiftData、不開鏡射，只呼叫 publicCloudDatabase。但登入 Austin 的 Apple ID 仍然碰得到 Development 公開庫 | 在 Developer Portal 新建 App ID 並指派同一個容器 → 單檔 SwiftUI App → 只裝在模擬器或備用機上，並登入測試帳號 | 第 7 件（訂閱）需要真的 App，用這個做法；其餘在 A 做不到自動化時再用 |
| **C. 模擬器登入測試帳號，跑主 App 的 1.16 Debug build**（2026-09-20 取消，見 §10.1 結果） | 4（一定要跑真的 1.16 寫回程式碼） | 低：模擬器與 Austin 的手機完全隔離；登入測試帳號 | 從 1.16.0 (2) 的 tag 或 commit 50c575c 建出 Debug build → 模擬器 A 登入 test-creator，用代碼 ZZTEST01 建立家庭 → 用做法 A 在 family-ZZTEST01 加上 `extEpoch`、`extAppliedStarEvents` → 在模擬器 A 改一個任務，觸發同步 → 確認 ext 欄位還在、dataJSON 已更新 → 再測 serverRecordChanged 重試路徑 | **第 4 件一定要用這個做法**。1.13（aa536eb）如果還能建置，也跑一次；建不起來就記錄為「只有程式碼證據」 |

**不建議的做法：**
- 在實機上安裝 Debug build。
- 用 TestFlight 在 Production 驗證權限，這會在 Production 公開庫留下測試記錄，而且 Production 的 schema 只能新增、不能刪除。

### 10.4 步驟順序

1. **新增 Development schema（最保守的做法）。**
   - 首選：在 CloudKit Console 的 Development Schema 頁面手動新增 FamilyMember、AppConfig 兩個 record type 與 FamilySync 的 ext 欄位，在 UI 上設定權限與索引。不匯入任何檔案。
   - 如果一定要用 cktool：先 `export-schema` 存完整備份；匯入檔必須以這份完整匯出為底稿、只加不刪；匯入前先 `validate-schema` 並保存差異紀錄，確認沒有任何 CD_* 型別或欄位被移除或改型別。
   - 不論哪種做法，都由 Austin 親自確認差異後才動手。Development 本來就會在用戶端寫入新欄位時自動建立欄位（just-in-time），ext 欄位不一定需要預先建立。
2. 用做法 A 跑第 1、2、3、5、6、8 件，每一步都截圖或存下 JSON 輸出。（2026-09-19 已完成。證據是附錄 B 的逐項紀錄，Console 畫面沒有另存檔案。）
3. 做法 B 與做法 C 都取消：第 7 件的訂閱 1.17 不做（§1.4），第 4 件改用程式碼證據與 §4.6 的偵測（見 §10.1 結果）。
4. 把結果寫回本規格的附錄。任何一件不成立，就回頭改設計，不能直接往下做。
5. 清理：刪除 ZZTEST 開頭的測試記錄。建立者刪不掉的成員記錄，用成員帳號刪除。（2026-09-19 實際是用 Console 開發者模式刪除，見附錄 B 的 D1。）

---

## 11. 測試計畫

### 11.1 單元測試

**前提：雲端介面抽象（第 3 個 PR）。** CloudKitSyncService 目前直接持有 private lazy 的 container 與 publicDB（a407232:CloudKitSyncService.swift:71-76），是單例，現有同步相關測試都是比對原始碼文字（例如 SyncSafetyReviewTests.swift:381-395、FamilyLifecycleTests.swift:467-483）。所以先做：
- `FamilyCloudGateway`（Sendable 協定），方法只收發值型別 DTO：`FamilyRecordDTO`、`MemberRecordDTO`、`AppConfigDTO`，包含 recordChangeTag、creator、lastModifier、modificationDate 與各欄位。CKRecord 不是 Sendable，只在正式實作內部使用。
- `FakeFamilyCloudGateway`：能模擬 serverRecordChanged、partialFailure、unknownItem、寫入延遲（重入測試）、`__defaultOwner__` 回傳。
- CloudKitSyncService 用 init 注入 gateway，`shared` 仍用正式實作。FamilyRecordExtras、MemberMergeGate 只處理 DTO。
- 先例：旅行共享已有 TravelShareGateway: Sendable（TravelShare/TravelShareGateway.swift:97）與 FakeTravelShareGateway，TravelShareCodec.swift:6 註明跨 actor 只傳值型別 DTO。

| 範圍 | 測試 |
|---|---|
| `StarEventLedger`（純函式） | UUIDv5 標準測試向量；相同 src 得到相同 id；打包與解包 A；120 天修剪與「接受窗口＝保留期－30 天」；年齡以伺服器時間計；夾到 0；全勤暫存器（關掉再打開、3→4→3→4、兩台同日各發）；基準取伺服器值（建立者本機先加 5 顆再同步，canonical 只多 5 顆） |
| `StarEventRecorder` | 未啟用時不記錄；outbox 寫入失敗時星星不變；啟用與換世代時只移除已有結局的事件（1.17.1 第二輪 C 起不整檔清空） |
| `MemberMergeGate` | 身分三者一致（含 `__defaultOwner__`）；dataJSON 60 天時效但事件不受影響；時鐘夾限（每一種時間戳）；剝除旅行四欄；星星群組中和（本機有、本機沒有、PendingChildDeletions 中）；新刪除判定（會殺掉本機實體、未決定過）；偵測到刪除後遇到衝突重試，刪除紀錄只有 1 筆；保留或復原之後下一輪不再跳橫幅 |
| `FamilyRecordExtras` | ext* 編解碼；extDataHash 偵測；extEpoch 遺失偵測與 AppliedMirror 還原；extSyncState 的 generation 比較。**只驗本機編解碼；「舊版四欄寫回後伺服器保留 ext*」以階段 0 做法 C 的結果為準** |
| `FamilyRoster` | pending、active、removed 狀態機；超過 20 筆的處理；absorbedTag 只寫給這一輪合併過的 active 成員 |
| `AppConfigSwitch` | creator 是 `__defaultOwner__`、這台是 Austin → 通過；creator 是 `__defaultOwner__`、這台拿不到 userRecordName → 關閉；冒名 → 忽略；minBuild；kill switch 立即關閉；成員不因 AppConfig＝1 自行開啟；AppTransaction environment 與允許名單 |
| 角色分流 | pinned 與記錄建立者的四種組合（一致為自己、一致為別人、不一致、沒有值）；拿不到 userRecordName；同 Apple ID 第二台走建立者路線 |
| 成員路線 | syncAndWait 必定回 false；被移除後不寫入；家庭被刪除後刪自己的記錄；canonical 變動但本機沒變時不重寫；雜湊不含 exportedAt；建立者還不是 1.17 時不寫也不記事件；「已送出，等合併」狀態 |
| 刪除 | DeletionVault 逐筆保存與復原（復原後依規則 2 復活）；vault 不在時反灰；延遲小孩標記不進 Family.tombstones；期限到後照常合併 |
| §6 單向舊修改 | 四類差異的偵測；排程器 pending 實例與衍生資料不列入；啟用當天成員在這台完成今日任務，建立者收得到；canonicalWins 不刪實例；「這台刪掉的」移除本機標記；捨棄清單只擋舊版本、之後的修改照常送出；小孩例外；第二台讀記錄上的捨棄清單；換世代簡短版 |
| 既有測試 | MergeSemanticsTests、SnapshotMergeTests、FamilyLifecycleTests、FamilyMembershipTests、SyncSafetyReviewTests、TravelShareSafetyTests、FamilyUploadStatusTests 在開關關閉時全部通過。原始碼比對測試在注入 gateway 的重構之後會跟著調整，要求是「行為等價，而且文字斷言的語意照舊」，每一處修改都在 PR 說明中列出 |

### 11.2 性質測試（星星不重複、不遺失）

用一個模擬器，隨機產生執行序列。**模擬器直接呼叫正式的 StarEventLedger 與 SnapshotMergeService.merge，不另外實作公式。**

- **參與者：** 1 個建立者 Apple ID（2 台 1.17 裝置，加上可選的 1 台 1.16），2 到 3 個成員 Apple ID（每個 1 到 2 台裝置，裝置之間用鏡射模擬器共用本機值；可選 1 台 1.16）。
- **動作：** 在任一台裝置做任一種星星變動（§4.2 所有變動點，包括全勤關掉再打開、Stepper 來回調整、同一天同一個指派在兩台核准、跨裝置重複實例、成員新建小孩後加星）、同步、條件寫入衝突、App 在「寫入成功、改本機之前」被殺掉、重放舊的成員記錄、1.16 用最後寫入者勝覆寫、1.16 新建記錄、開關關閉與打開（generation 加 1）、建立者兩台其中一台讀不到 AppConfig、刪除與復原小孩、家長在確認卡上選［套用］或［略過］（卡片與決定是**每台建立者裝置各自的**，下一次那台發布時才寫入，和產品碼一樣）、成員裝置換世代後的 §6.5／§6.4 檢視（記錄照正式的 `MemberActivationPlanner.activationEvents` 重寫）。實測前必修第三輪（驗收建議二）加上**開關關閉與 minBuild 的真實路徑**：Austin 關開關（kill switch）或家長在建立者裝置選強制關閉，建立者寫「關」的那一輪 outbox 裡可能還有沒發布的事件（另有排程刻意製造），照產品碼的方式照 1.16 上傳本機星星（效果含在內），同一次寫入結算（正式的 `LegacyUploadSettlement.settle`／`apply(to:)`／`writePlan`）；之後各台陸續走 1.16 路線（記錄器停用、成員還原本機星星，關閉期間的變動沒有事件）、想重開時有時沒加 generation（重開防護擋下）、有時先加再開（關閉中換世代，或重開那一次換）、成員可以在關閉期間選強制開啟照成員路線記事件；Austin 把 minBuild 調到出廠 build 之上（記錄仍是開），各台之後陸續升級。這一輪走哪一條路線、寫不寫開關全部呼叫正式的 `AppConfigSwitch`。本機 store 的 §4.8 出處（`SelfWrittenStars`）與建立者寫回（比對「B＋這台自己的事件」）照產品碼，本機裡有什麼才會被上傳。
- **配對專用排程（實測前必修 C 第三輪）：** 隨機動作很少剛好排成「兌換→換世代→拒絕→家長按套用／略過→成員檢視」，所以另外有六種排程，一次做一串有目的的步驟（裝置、要不要同步、要不要換世代、家長怎麼按仍然隨機）：兌換後立刻拒絕、成員扣星延遲上傳（私有庫鏡射先到兄弟裝置、由它把內容寫上去，扣星事件還在做的那一台）、換世代夾在扣星與退回之間、家長對舊世代卡交錯按［套用］／［略過］、§6.5 換世代檢視、約定的補救與撤銷。拒絕／補救只能按在看得到、而且還沒看到被拒絕／補救過的兌換或約定上（`status == .requested`／`.active` 守門；狀態改變跟著同步傳到別的 Apple ID）。
- **標準答案：** 模擬器為每個使用者動作另外記一筆「動作序號＋預期 δ」，也就是這個動作在 1.16 單機上會讓本機星星變多少。**不拿事件 id 當標準答案。** 兌換與約定的扣星／退回不用逐筆的預期，改用**配對群組**（兌換開群組、拒絕掛上去：拒絕的是哪一筆兌換由動作本身記，不呼叫受測的配對函式），標準答案就是「被拒絕的兌換、被撤銷或補救的約定淨額 0」本身。
- **不變式，在所有裝置都同步到靜止之後檢查：**
  - (a) 每個小孩的 canonical currentStars ＝ 初始值 ＋ Σ 所有「預期要生效」的動作 δ，扣掉明確列出的例外：夾到 0、1.16 覆寫（有卡片）、家長略過、舊世代事件、同 id 兩台 δ 不同（以第一個套用者為準）、跨時區日期不同（F19）。totalStarsEarned 同理。
  - (b) 每個動作的結局只能是：已生效；列在上述例外之一，而且有對應的提示或卡片。
  - (c) 模擬器記錄每次套用，沒有任何動作被套用兩次。
  - (d) 所有已啟用的 1.17 裝置顯示的值都等於 canonical 加上它自己的待套用事件，或處於 §4.8 的「無法解釋差異」並有卡片。
  - (e) 在沒有 1.16 覆寫、沒有 generation 變動、沒有例外動作的序列中，(a) 不允許任何例外。
  - (P) 配對不變式（§4.9，實測前必修第三輪改寫，取代第二輪的 (p) 與 (b⁵)）：每一筆兌換或約定是一個群組（扣星＋它全部的退回），只能**全部套用或全部不套用**。
    - (P1) 群組的第一個結局要有使用者動作撐腰：第一筆被套用的是目前世代、家長在那台按過［套用］、或成員記的退回；第一筆被略過的是家長按過［略過］（含收斂時的預設）、或成員在 §6.5 捨棄的扣星。
    - (P2) 有了結局就不准翻盤，每一次寫入都檢查：「全部套用」的群組不准有一筆被記成略過——**第一輪的殘留（退回先套用、之後扣星被略過，淨多星）以前只計數、現在是失敗**；扣星生效、退回被略過（淨少星）也是失敗，唯一放行的是 F25（條件見 §4.9，計數）。「全部不套用」的群組不准有一筆被套用。
    - (P3) 收斂後群組完整：全部套用的每一筆都在 A、全部不套用的每一筆都有略過的決定紀錄（(P3')）、沒有一個群組一個結局都沒有（(P3⁰)，I5）。
    - (D) 已決定清單不可以把已經套用的事件記成略過（planner 自己的規則；(P) 的前哨）。
  - (L1)（實測前必修第三輪）效果已經照 1.16 上傳進了家庭資料（或由結算記進 A）的事件，帳本不准再套用一次。哪些動作的效果跟著上傳進了家庭資料，由模擬器自己記的**出處**（建立者 Apple ID 本機 store 裡每一筆還沒進 canonical 的變動）決定，不問結算。放行：家長在卡片上明確按［套用］（刻意再加一次）、淨額 0 的整組一起再套用、§9 F27 的已知限制（計數）。
  - (S)（同上）建立者照 1.16 上傳而且更新了雜湊時，**純粹的小孩**（上傳值＝伺服器基準＋這台自己的全部待結算事件、全部是這一次的世代、沒有別的東西）一定要照數字把每一筆都結算進 A。不純粹的小孩交代不出來是 F27，數字碰巧對上別的東西也只計數。
    - 負向對照（第三輪，2,000 個序列裡紅燈的序列數；每次還原後重新編譯、核對 sha256）：拿掉重開防護（`reopenNeedsNewGeneration` 一律回 false）142，全是 (L1)；結算不看這台自己的事件（一筆都不結算）300，全是 (S)，同時把 (S) 暫時關掉還有 100（(L1) 80、(P2) 20），結果層的檢查一樣抓得到；拿掉 `writePlan` 在沒有待結算事件時的修正 23，全是 (L1)。三組各自的單元測試（各 2 個）在突變下也都紅。
    - 家長決定怎麼寫進已決定清單，模擬器直接呼叫正式的 `CreatorPublishPlanner.recordDecisions`（以前抄了一份，planner 那一側改壞了照樣全綠）。三條修法在 2,000 個序列裡都要真的被走到（第三輪實測：(a) 退回跟著同一輪收下／核准的扣星 749 次、(b) 扣星跟著先生效的退回 4,121 次、(c) §6.5 捨棄的扣星以略過結案 21,195 次）。負向對照（2,000 個序列裡紅燈的序列數；括號內是第二輪的模擬器）：拿掉 (a) 439（21）、拿掉 (b) 1,231（304）、拿掉 (c) 1,395（0，當時沒有模擬 §6.5）；第三輪新修的兩條 planner 規則各 2 與 47，另有單元測試。「開關關閉時代的舊兌換」模擬器裡沒有（兌換一律由 1.17 記扣星事件），由單元測試把關。
- **沒有模擬的：** 記錄器停用中的裝置只做沒有事件的一般星星變動（不做兌換、約定、拒絕、補救、撤銷、全勤），「開關關閉時代的舊兌換」仍由單元測試把關；拿不到身分、還沒釘住的那一輪（記錄器還開著的 1.16 上傳）由 `CreatorRouteTests` 第 15 節把關；舊版重建與條件寫入衝突只在開關開著的期間製造。同一個 Apple ID 的本機星星在各台之間立即共用，兌換／約定的狀態（拒絕、補救）卻要等做的那一台同步（或排程指定鏡射）才看得到——比實際的私有庫鏡射寬鬆，會造出「上傳帶了星星、沒帶狀態」的序列（§9 F27 (e)；排查種子 3028 就是這種，已知限制。之後的方向是讓兄弟裝置的 1.16 上傳帶著退回的星星時一併帶著拒絕狀態）。
- **規模：** 每次 CI 跑 2,000 個隨機序列（約 43 秒；第三輪加上關閉那一輪的上傳與出處之前約 25 秒），每個序列 50 到 200 步，並固定種子讓失敗可以重現。**全部跑完才計數**：第二輪以前第三個失敗就停，負向對照的紅燈數被截在 3，驗收讀成「對 C 項不敏感」。驗收範圍以外的種子用 `TEST_RUNNER_STAR_PROPERTY_RANGE=起-迄` 排查（`testStarProperty_exploreRange`，預設略過）；第三輪排查種子 2001–22000：2 / 20,000 紅（(L1)，見 §9 F27 (e)(f)），約 421 秒。F27 (e)(f) 修好之後（fb504ec、528d72a）剩 1 / 20,000：種子 3028，記為已知限制（§9 F27 最後一段）。

### 11.3 三機實測腳本要點（TWO_PHONE_TEST_1.17.md，延伸 1.16 的格式）

**設備。**
- A：建立者 Apple ID，1.17。
- B：成員 Apple ID，1.17。
- C：第二個成員 Apple ID，1.17，或小孩 iPad。
- 選配 D：建立者 Apple ID 的 1.16 裝置。選配 E：B 的 Apple ID 上的第二台裝置（1.17 或 1.16）。
- 環境先用 Development 和測試 Apple ID，全部通過之後，才用 TestFlight 在 Production、只在 Austin 自己的家庭跑一次主線。

**主線（每一步都寫明預期的星星數字，也就是「預期要生效的動作」總和，並在 §11.4 的前後比對裡逐一核對）：**
1. 開關關閉：確認行為和 1.16 相同（重跑 1.16 的 2a 到 2f）。
2. 用本機除錯覆寫打開開關：B 第一次啟用時出現 §6 的畫面，捨棄後本機和 canonical 一致，備份檔存在；B 當天的 pending 今日任務沒有被列入。
3. 在 A 的核准卡輸入家長 PIN，核准 B。
4. B 新增任務、改獎勵、兌換，A 回到前景後合併，C 也拿到。B 修改一個單向期間被捨棄過的任務，確認這次修改傳得回去。
5. 同時加星：A、B、C 在同一分鐘各加星，全部同步後總數正確。A 加星後立刻手動同步，確認沒有重複。
6. B 刪任務：A 出現橫幅，並在「最近刪除」復原，全家的任務都回來；下一輪 A 不再跳橫幅。
7. B 刪小孩：A 顯示延遲卡片（§5.4）→ 撤銷；再刪一次、等到期（測試時把期限調成 5 分鐘）→ A 出現兩段式卡片 → 保留。
8. C（小孩 iPad）送出任務，B 審核通過，星星經 A 合併後正確，而且退回不會被蓋回。
9. 移除 C：C 顯示「已被移出」頁，C 的記錄被刪掉。
10. 關閉開關（B 的星星還原成 canonical、顯示暫停）→ 關閉期間在 B 加扣星 → generation 加 1 再打開：B 出現 §6.5 的簡短檢視，舊世代事件的處理符合 §7.3。
11. A 刪除整個家庭：B 和 C 的成員記錄被清掉，兩台都顯示「已被刪除」頁。
12. 混版本：D（1.16）寫回之後 ext* 仍在；D 改星星並寫回時 A 出現 §4.7 的卡片；D 改星星但先經鏡射到 A 時，A 在寬限期後出現 §4.8 的卡片。
13. 全勤獎勵：同一天在 B 關閉再打開全勤、再把金額 3→4→3→4，全部同步後星星等於最終金額。
14. 成員 Apple ID 的第二台：E 是 1.17 時，只出現新差異的簡短畫面；E 是 1.16 時，E 加的星在 B 上出現 §4.8 的卡片。
15. TestFlight 覆寫的執行期判斷：App Store 版（或模擬的 production environment）看不到隱藏選單；非允許名單的帳號覆寫無效。
16. A 在「寫入成功、改本機之前」被強制關閉（用除錯斷點或延遲注入），重開後星星正確、outbox 清乾淨。
17. A 的兩台 1.17 裝置一台離線超過 24 小時再上線：不換 epoch、不出現舊世代確認卡。
18. A 與 B 同時操作，觸發 family-<code> 寫入衝突，確認刪除紀錄沒有遺失。

**每一步都要記錄：** 哪台裝置、做了什麼、預期結果（含星星數字）、實際結果，外加截圖。

### 11.4 事前事後容器備份比對

沿用 1.16 的 3e 做法（TWO_PHONE_TEST_1.16.md）：

- 每一段實測之前，用唯讀方式匯出 family-<code>（包括 ext*）、所有 FamilyMember 記錄，以及每台裝置的「匯出家庭資料」JSON 作為基準。
- 每一段之後重新匯出，用腳本逐筆 diff。預期的變更要逐條列出；列表以外的任何差異都算失敗。
- 每一段都要單獨檢查四件事：星星總數（對照 §11.3 的預期數字）、刪除標記清單、旅行四欄、A 與 extDecidedStarEvents 的筆數。
- 在 Production（TestFlight）跑之前，額外把 Austin 真實家庭（FSXLS3UC5F）的 family-<code> 存一份唯讀備份。

---

## 12. 工作拆分

以下是建議的 PR 順序，每個 PR 都要 CI 綠燈、經過審查、合併之後才開下一個（第 1 個 PR 除外，它和同步鏈互不相依）。天數以「一人加 Claude 協作」估計，不含審查等待。

| # | PR | 範圍 | 主要檔案 | 估計 | 驗收標準 |
|---|---|---|---|---|---|
| 1 | 介面：選擇頁與雙風格 | 小孩 3 人以上分排顯示（a407232 已提交）；「糖果貼紙」與「清爽繪本」雙風格（DESIGN_1.17_STYLES.md，32b13b1）。**和同步鏈互不相依，可平行，不擋第 2 個 PR 以後** | ProfilePickerView.swift、主題相關檔案 | 依設計規格另估 | 見 DESIGN_1.17_STYLES.md |
| 2 | 同步前置（行為同 1.16） | 成員寫回被拒改中性說明、footer 改寫、家庭資料大小預警：**已提交為 3d55e5b**。尚未做：旅行「移除參與者」實測後改文案或隱藏（3d55e5b 沒有改 TravelShareDetailView.swift） | CloudKitSyncService.swift、SettingsView.swift、FamilyUploadStatus.swift、TravelShareDetailView.swift | 剩約 0.5 天 | 既有測試與 FamilyUploadStatusTests 通過 |
| — | 量測 | 唯讀量 FSXLS3UC5F 的 dataJSON 實際大小，寫回 §2.3 | — | 0.5 天 | 數字寫進規格 |
| — | 階段 0 | §10 的 8 件驗證，不改 App；schema 以 Console 手動新增為首選 | 驗證紀錄 | 2 到 3 天 | 8 件都有結論並記在附錄 B（第 5、8 件改為確認不需要自訂角色）；任何一件不成立就先改規格 |
| 3 | 雲端介面抽象、開關與擴充欄位基礎 | FamilyCloudGateway、DTO、FakeFamilyCloudGateway、CloudKitSyncService 改用注入；AppConfigSwitch（含 `__defaultOwner__` 解析、AppTransaction 判斷、允許名單）；FamilyRecordExtras（ext* 編解碼、保留、雜湊、epoch、extSyncState）；角色分流（開關關閉時完全不走新路徑）；userRecordName 快取 | 新檔 FamilyCloudGateway.swift、AppConfigSwitch.swift、FamilyRecordExtras.swift；CloudKitSyncService.swift；既有原始碼比對測試的語意等價調整 | 4 到 6 天 | 開關關閉時行為和 1.16 相同；ext* 與開關的單元測試；以 Fake 跑的第一批行為測試 |
| 4 | 星星事件核心 | StarEventLedger 純函式（含 UUIDv5、全勤暫存器）、StarEventRecorder（@MainActor、所有變動點接線、未啟用時什麼都不做）、outbox（同步寫入加 fsync）、§4.3 重算、§4.8 無法解釋差異、性質測試模擬器；PointsService 與既有測試加 @MainActor 標註 | 新檔 StarEventLedger.swift、StarEventOutbox.swift、StarSimulator（測試）；PointsService.swift、RewardManagementView.swift:159 | 5 到 6 天 | §11.2 的 2,000 個序列通過；開關關閉時星星行為和 1.16 相同 |
| 5 | 成員路線與 §6 | MemberRecordStore（寫、讀、驗證、idle、清理佇列、discardedJSON、activation）、成員路線的 performSync、§6 偵測與全螢幕畫面、§6.5 簡短版、離開與清理（含 outbox 先送出） | 新檔 MemberRecordStore.swift、MemberActivation.swift、MemberActivationView.swift；CloudKitSyncService.swift、DeviceLocalWipe.swift、FamilyMembership.swift | 5 到 6 天 | syncAndWait 回 false；被移除後不寫入；§6 的測試；刪除家庭後清理 |
| 5b | canonicalWins | SnapshotMergeService 的 `.canonicalWins` 模式（不刪實例、實例狀態退回、移除本機標記） | SnapshotMergeService.swift | 2 天 | §6 相關單元測試；既有合併測試不變 |
| 6a | 建立者路線：合併與星星 | 批次讀取、發現查詢、MemberMergeGate（時效、夾限、中和）、事件套用與先寫後改、AppliedMirror、extDecidedStarEvents、背景解碼與單次 apply、混版本與重入測試 | 新檔 MemberMergeGate.swift、FamilyRoster.swift；CloudKitSyncService.swift、SnapshotMergeService.swift | 5 到 6 天 | §11.1 相關項；重入測試；混版本單元模擬（1.16 四欄寫回、新建記錄） |
| 6b | 建立者路線：刪除與偵測 | 刪除偵測（本輪前快照、PendingPublishJournal、DecidedDeletions）、逐筆 DeletionVault、刪除紀錄、延遲小孩刪除（§5.4）、§4.6 與 §4.7 偵測 | 新檔 DeletionVault.swift、PendingPublishJournal.swift | 4 到 5 天 | 衝突重試不漏記；保留後不重複提示；§4.6、§4.7 測試 |
| 7 | 介面與文案 | 家庭成員區塊（核准、移除、久未同步）、最近刪除與復原、確認卡片（星星、舊版覆寫、無法解釋差異、舊世代事件）、等待與已被移出頁、「已送出，等合併」狀態、成員刪小孩警語、三語文案、隱私說明；**PR6a 驗收交接兩項**：(1) 發現查詢目前只接了 `.syncRound`，設定頁的手動同步與家庭成員頁要改走 `.manualSync`／`.memberScreen`（§3.4 說手動同步一定查，不受 10 分鐘節流）；(2) 「匯入家庭資料」匯進帶星星的小孩後，若下一輪同步前先加星，V 會從 0 起算（B 沒有他）——匯入路徑要立刻觸發一輪同步讓 B 先有這個小孩，或在匯入畫面說明；(3) ~~park 之後按［保留］那一輪 V 從 0 起算的同類缺口~~——**已由 6a/6b 落地的機制蓋掉，不需新增合併邏輯**（PR7 設計輪查核，見 SYNC_PR7_DESIGN.md §3.3）：B ＝ dataJSON ∪ extStarsWritten 暫存（8810ce3），park 中小孩的事件落 `heldForMissingChild`、不進 A（0d533a7），另一台裝置由續帶處理（a557d0e）；「按［保留］→ 暫存補回 → 事件同輪套用 V=暫存+δ」已有端對端測試釘住（CreatorRouteTests：25／35 一顆不差） | SettingsView.swift、新增的多個 View、PendingChildDeletionCard.swift、Localizable.xcstrings | 4 到 5 天 | 三語截圖；每個要家長 PIN 的地方都驗證；VoiceOver 可讀；§4.8 的旗標要能自己翻回來（記「自己最後寫進本機 store 的星星值」當出處：是自己寫的就採用 canonical，不是才出卡片），不能靠「沒有待套用事件」就清掉 |
| 8 | 即時性 | **1.17 不做**（Austin 2026-09-20 決定，§1.4）。原內容：建立者端的 CKQuerySubscription、建立者心跳記錄與成員訂閱 | — | 0 天（移出範圍） | — |
| 9 | 實測與上架準備 | TWO_PHONE_TEST_1.17.md（§11.3 的 18 步）、Production schema 部署、Production 權限與索引截圖、用 Console 開發者模式建立 appconfig-v1（§7.1）、更新說明 | 文件 | 4 到 5 天加上實機時間 | §11.3 與 §11.4 全部通過；Production 的權限與索引截圖；開關預設為 0 |

**合計：**
- 同步相關（第 2 個 PR 剩餘部分到第 9 個 PR，加上量測與階段 0）約 33 到 45 個工作天，大約 7 到 9 週。扣掉已移出範圍的第 8 個 PR（1 到 2 天）與已完成的階段 0 Console 部分，剩約 31 到 43 天。
- 比草稿多的地方：雲端介面抽象（2 到 3 天）、canonicalWins 單獨估（2 天）、第 6 個 PR 拆成兩個、全勤暫存器與 §4.8、實測步驟增加。
- 第 8 個 PR 已經移出範圍（§1.4）。§5.4 的延遲 Austin 已確認要做，不列為可砍項目。要再壓縮的話，只剩把 §6 的舊修改檢視畫面做簡化版這一條，會犧牲成員端的可讀性。

**上線順序：**
1. 送審 1.17，開關維持 0，用分階段發布。
2. 觀察 App Store Connect 上的版本分布，尤其 1.13 的比例（§5.5）。
3. 只在 Austin 的家庭用 TestFlight 的本機除錯覆寫試跑兩週（覆寫受 AppTransaction 判斷與允許名單保護）。
4. 把 `memberSyncEnabled` 改成 1、`generation` 加大（2026-09-24 起改在下一版做；generation 至少要設成多少、minBuild 怎麼設，見 §13）。
5. 觀察兩週，看使用者回報和 Console 的 Usage。

---

## 13. 開啟雙向前必做（下一版）

> **2026-09-25 現況（範圍變更：1.17.0 以開關開啟的狀態送審，不再有「下一版才打開」）**：下面七項的狀態——1 F27 (e)(f)：已修（fb504ec、528d72a），殘留排查種子 3028 記為已知限制（§9 F27）；2、7 F30：已修（eeb2975）；3 假舊版卡：採 runbook 做法——上架後一律先 kill switch，修好後「minBuild、generation 加 1、開」三個一起改，禁止「開關開著只調 minBuild」（SUBMISSION.md 1.17.0 節）；程式修正排 1.17.1；4 build 號：1.17.0 送審 build 是 4、之後永遠往上加、跨版本不歸 1，appconfig-v1 的 minBuild＝4（SUBMISSION.md 1.17.0 節）；5 審核備註 B 路線的承諾：不適用（B 版從未送出，改寫成開啟版，APPSTORE_REVIEW_NOTES.md）；6 性質測試計數：已做（1ada472）。本節以下與 §12「上線順序」是開關關閉送審時的寫法，保留作紀錄。
>
> 主對話 2026-09-24 決定：1.17 上架期間遠端開關一律是關的（appconfig-v1 的 `memberSyncEnabled`＝0），雙向同步等下一版才打開，打開時也用 minBuild 擋住 1.17.0。所以 §12「上線順序」第 4 步要等下一版上架之後才做，同一次在 appconfig-v1 設好三個值：`memberSyncEnabled` 改成 1；`minBuild` 設成下一版的 build 號（第 4 項）；`generation` 要比 Austin 家庭記錄上的大。照 TWO_PHONE_TEST_1.17.md 做完實測並收尾之後，appconfig-v1 與 FSXLS3UC5F 的家庭記錄都是 generation 1，而且記錄上的 offEpoch 等於 extEpoch；generation 不變大，這個家庭會被重開防護擋下、開不起來（AppConfigSwitch.swift:278-286），所以至少要設成 2（實測中照腳本 §9 R0 或 R7 多換過世代，就跟著再加；見腳本 §9「退回不了的部分」與 §10 第 4 項）。下面每一項都要在打開之前做完。
>
> 本節的程式碼行號以送審提交 8bc5538 為準。

**要先修的已知問題**

1. **F27 (e)(f)**（§9）：兩種淨多的路徑。修法方向已寫在 F27：(e) 建立者那一份在最後一次關閉之前記下的，整個 id 上卡；(f) 記錄仍是開的那幾輪，結算不拿舊世代事件去對數字，對不上就整次留給 §4.7。
2. **F30**（§9）：扣星還在舊世代卡上時關掉開關，關閉期間拒絕兌換，重開後照預設略過，淨多 cost 顆。修法見第 7 項。
3. **假舊版卡**（§7.4 第 5 步的已知問題）：低於 minBuild 的期間，建立者裝置自己的一般加扣星在上傳時交代不出來、不更新雜湊，升級後出「舊版覆寫」卡，目前只能靠家長按［保留］。要先設計新版端怎麼處理這種卡。

**發布與審核**

4. **build 號跨版本遞增，讓 minBuild 生效。** minBuild 比的是 CFBundleVersion 的整數（AppConfigSwitch.swift:43-45、:146-147），1.17.0 的 build 是 1（project.yml 的 `CURRENT_PROJECT_VERSION`）。專案慣例是換新版時 build 號歸 1（SUBMISSION.md 的 1.15.0、1.16.0 兩節），照舊的話下一版也是 1，minBuild 就沒辦法只擋 1.17.0。從下一版起 build 號跨版本一直往上加（下一版至少是 2），再把 minBuild 設成下一版的 build 號。
5. **審核備註 B 路線的承諾**（SUBMISSION.md 的 1.17.0 節）：1.17 的審核備註向審核員揭露雙向同步，並承諾開放給 App Store 使用者之前，先送審一版開啟狀態、審核員可以實際操作的版本。下一版要照這個承諾送審。

**測試與介面**

6. **性質測試對「只擋建立者」的負向對照不敏感**（0f09c2f 獨立驗收建議 3）：拿掉 AppConfigSwitch.swift:309 的 `isCreatorDevice` 條件（NC1），單元測試會紅（AppConfigSwitchTests.swift:681、:686；CreatorRouteTests.swift:1782-1802），2,000 個序列的性質測試卻 0 紅：「成員強制開啟照成員路線」的輪數從 800 掉到 288，但 StarSimulatorTests.swift:223 只要求大於 0。要另外計數「記錄是關、`offEpoch`＝epoch 時成員強制開啟」的輪數，並要求大於 0，讓 NC1 在性質測試也直接變紅。
7. **「關閉期間拒絕」的拒絕鈕判斷**（F30 的修法）：「拒絕」反灰只看 `creatorPendingConfirmations`（RewardManagementView.swift:163-166，經由 `RedemptionDenyGate.isBlocked`），回到 1.16 路線時這個清單被清掉（CloudKitSyncService.swift:950）。關閉期間也要保留舊世代卡上扣星的 id 給拒絕鈕判斷，讓「拒絕」照樣反灰。

---

## 附錄 A：程式碼依據索引（a407232，另註明者除外）

| 主題 | 位置 |
|---|---|
| 版本探測 | CloudKitSyncService.swift:22-25、:297 |
| container 與 publicDB 是 private lazy | CloudKitSyncService.swift:71-76 |
| 衝突重試上限 2 | CloudKitSyncService.swift:90 |
| 60 秒節流 | CloudKitSyncService.swift:206-209 |
| syncAndWait 只在 save 成功時回 true | CloudKitSyncService.swift:218-235；旅行選舉使用它：Services/TravelShare/TravelShareEngine.swift:76 |
| mayStillMerge | CloudKitSyncService.swift:239-245 |
| performSync 讀、合併、寫，四個 key | CloudKitSyncService.swift:255-362（合併後重新匯出 :319-320，寫入 :327-335，衝突 :344-351） |
| pinCreator 解析 `__defaultOwner__` | CloudKitSyncService.swift:733-738；currentUserRecordName :740-743 |
| 1.13 寫回只設四個 key | aa536eb:KidHabitTracker/Services/CloudKitSyncService.swift:235（`let record =`）、:236-239（四個 key） |
| 1.12 以前的 saveOverwriting | 78dae68:KidHabitTracker/Services/CloudKitSyncService.swift:250-259 |
| 刪除整個家庭 | CloudKitSyncService.swift:414 起 |
| 記錄改掛別的 Apple ID 的修復 | CloudKitSyncService.swift:600-620 |
| 釘住建立者 | FamilyMembership.swift:120-143 |
| 刪除標記的判定 | FamilyMembership.swift:365-409 |
| hasLocalOnlyContent | SnapshotMergeService.swift:13-16 |
| 標記聯集 | SnapshotMergeService.swift:99-103 |
| 規則 2（編輯晚於標記就復活） | SnapshotMergeService.swift:120-135 |
| 小孩子樹內合併 | SnapshotMergeService.swift:319-330 |
| 星星群組的最後寫入者勝 | SnapshotMergeService.swift:670-680 |
| 兩段式刪小孩、mergeRemote 立即 apply | SnapshotMergeService.swift:1077-1099；apply 永不刪 TaskInstance：:1124 |
| 1.13 硬刪小孩 | aa536eb:KidHabitTracker/Services/SnapshotMergeService.swift:23-24 |
| exportedAt 每次匯出設成 now | SnapshotSchema.swift:31、:382 |
| 剝除旅行四欄 | SnapshotSchema.swift:331 |
| 標記保留 180 天 | Family.swift:223 |
| 星星變動點 | PointsService.swift:45、66、90、124、137、159、176、195；RewardManagementView.swift:159 |
| 全勤獎勵的撤銷與再發 | PointsService.swift:77-99、:108-145（:128 清掉 lastDailyBonusDate）；SettingsView.swift:1088、:1095、:1125（HEAD:1106、:1113、:1143） |
| bonusHistory 的刪除與更新 | StreakRecord.swift:72-99 |
| 連續天數加成 | PointsService.swift:32-41 |
| 排程器每台自產今日實例與去重 | TaskSchedulerService.swift:13-70（同指派重複實例刪除 :50-53） |
| 補救任務不走 awardPoints | HEAD:ApprovalQueueView.swift:220-228；一般任務 :239、部分完成 :298 |
| 發起端刪小孩是硬刪 | SettingsView.swift:2018-2022（HEAD:2036-2040） |
| 設定頁 footer 與寫回被拒說明 | 3d55e5b（HEAD） |
| 旅行共享 gateway 先例 | TravelShare/TravelShareGateway.swift:97；TravelShareCodec.swift:6 |

## 附錄 B：階段 0 實測結果（2026-09-19，Development，CloudKit Console）

**做法。** 用 §10.3 的做法 A：CloudKit Console 的「Act as iCloud Account」切換兩個 Apple ID，只在 Development 公開庫，只用 `ZZTEST01` 開頭的記錄與 `appconfig-zztest`。沒有裝任何 App，也沒有碰任何私有庫。

**用語與編號。** 「開發者模式」指在 Console 不扮演任何 iCloud 帳號時，用開發者團隊的身分直接操作，D1 到 D4 都是這樣做的。編號的字母代表操作身分：M＝mchiao、S＝sunfly、D＝開發者模式，和 §0.1 審查紀錄的 M、S 編號無關。

**§10.2 的「動手前先備份」這次跳過了。** 這次只新增、刪除測試記錄，沒有改動任何既有記錄。

**和 §10.2 的差異（照實記錄）。** §10.2 要求建立者與成員都用測試 Apple ID。這次用的是 Austin 的 Apple ID（mchiao）與第二個 Apple ID（sunfly）。那條規則是為了不讓 Austin 的帳號在 Development 跑主 App、不讓主 App 經鏡射碰到真實資料。這次只在 Console 操作公開庫的 ZZTEST 記錄，沒有這個風險。

| 帳號 | userRecordName |
|---|---|
| mchiao（Austin，家庭建立者角色） | `_1095e3d78c9d7b880c11aa725ed5f173` |
| sunfly（第二個 Apple ID，成員角色） | `_0544601fc739392b1e7796165fef0e3f` |

**當時的 Development 權限。**
- `_world`：FamilySync Read、AppConfig Read；FamilyMember 沒有任何權限。
- `_icloud`：FamilySync Create；FamilyMember Create＋Read；AppConfig Read。
- `_creator`：三個型別都是 Write。
- 索引：FamilyMember 只有 `familyCode` 是 QUERYABLE。

**逐項結果。**

| # | 身分 | 動作 | 預期 | 實際 | 對應 §10.1 |
|---|---|---|---|---|---|
| M1 | mchiao | 建立 FamilySync `family-ZZTEST01` | 成功 | 成功；Console 的建立者顯示實名 `_1095e3d7…` | — |
| M2 | mchiao | 建立 AppConfig | 被拒 | 被拒：CREATE operation not permitted | 5 |
| S1 | sunfly | 建立 FamilyMember `family-ZZTEST01-m-_0544601f…` | 成功 | 成功 | 1 |
| S2 | sunfly | 用 familyCode＝ZZTEST01 查詢 FamilyMember | 查得到 | 查到 1 筆（自己的） | 3、7 的前半 |
| S3 | sunfly | 讀取 `family-ZZTEST01` | 讀得到 | 讀得到 | — |
| S4 | sunfly | 修改 `family-ZZTEST01` | 被拒 | 被拒：WRITE operation not permitted | — |
| S5 | sunfly | 刪除 `family-ZZTEST01` | 被拒 | 被拒。Console 只顯示籠統的刪除錯誤，但記錄還在，之後 M7 才刪掉 | — |
| S6 | sunfly | 建立 AppConfig | 被拒 | 被拒：CREATE operation not permitted | 5 |
| S7 | sunfly | 用 mchiao 的 ID 建立 `family-ZZTEST01-m-_1095e3d7…`（冒名） | 名字不受控，做得到 | **成功**，伺服器記下的建立者是 sunfly | 1（證實 §2.4 的三者一致驗證與亂數後綴是必要的） |
| S8 | sunfly | 替別人的家庭建立 `family-ZZTEST01-tombstone` | `_icloud` 有 Create，做得到 | **成功**，建立者是 sunfly。這筆的 familyCode 值誤填到 extEpoch 欄，不影響權限結論 | 見 §9 F22 |
| M3 | mchiao | 修改 sunfly 的成員記錄 | 被拒 | 被拒：WRITE operation not permitted | 2 |
| M4 | mchiao | 刪除 sunfly 的成員記錄 | 被拒 | 被拒。Console 只顯示籠統的刪除錯誤，但記錄還在，之後 D1 才刪掉 | 2 |
| M5 | mchiao | 用 familyCode 查詢 FamilyMember | 查得到別人建的 | 查到 2 筆（S1 與 S7） | 3 |
| M6 | mchiao | 改寫、刪除 sunfly 搶建的刪除標記 | 被拒 | 兩者都被拒 | F22 |
| M7 | mchiao | 刪除自己的 `family-ZZTEST01` | 成功 | 成功 | — |
| D1 | 開發者模式 | 刪除 sunfly 建的三筆記錄（兩筆成員記錄、一筆刪除標記） | 未知 | **成功** | 6 的前半：搶建記錄與孤兒記錄在 Development 有後台清理手段（Production 未驗） |
| D2 | 開發者模式 | 建立 AppConfig `appconfig-zztest` | 未知 | **成功**，建立者記成 `_1095e3d7…`（Austin） | 5、8：改走 §7.2 第 1 層的新做法 |
| D3 | 開發者模式 | 不加條件查詢 FamilyMember | 不能列舉 | 被拒：Field 'recordName' is not marked queryable | 3 的後半 |
| D4 | 開發者模式 | 重建 `appconfig-zztest`，再把 generation 從 1 改成 2 | 未知 | **成功**，最後修改者記成 `_1095e3d7…`（Austin） | §7.2 第 3 層：Austin 關閉開關時，驗證會通過 |

**各項結論。**
- **第 1 件成立**：成員可以建立任意名稱的成員記錄。冒名也建得起來（S7），所以 §2.4 的讀取驗證（建立者、memberId、名稱三者一致）與亂數後綴都必須實作。
- **第 2 件成立**：建立者改不動、也刪不掉成員建的記錄（M3、M4）。
- **第 3 件成立**：用 familyCode 查詢讀得到別人建的記錄（M5）；沒有 familyCode 時查不出任何記錄（D3）。
- **第 5、8 件改走更簡單的路**：不設自訂角色。`_icloud` 不給 Create，一般使用者建不了（M2、S6）；Austin 用 Console 開發者模式建立與修改，建立者與最後修改者都記成他的實名（D2、D4），用戶端照 §7.2 第 2、3 層比對。Production 的開發者模式能否建立，送審前建立 `appconfig-v1` 時確認。
- **第 6 件**：
  - 開發者模式刪得掉別人建的記錄（D1）。這只在 Development 證實；Production 刪不刪得掉別人的記錄還沒驗證。
  - 同一個 Apple ID 在 Development 與 Production 的 userRecordName 相同。依據：這次在 Development 扮演 mchiao 時是 `_1095e3d7…`；Production 的 family-4EE7QP 建立者也是 `_1095e3d7…`（FAMILY_DELETE_1.16_SPEC.md 第 29–30 行），2026-09-19 稍早已對照過是同一個 Apple ID。
  - Console 是網頁介面，它顯示的建立者不一定等於 iPhone 上的 App 讀到的值。App 讀自己建的記錄時通常拿到 `__defaultOwner__`，程式碼已經照兩種情況處理（AppleIDRelation.resolvedName，FamilyMembership.swift:103-110）。做法 C 跑模擬器時順便記錄實際值。
- **尚未驗證**：
  - 第 4 件（1.16 寫回時 ext* 是否保留）：要用做法 C，在模擬器跑 1.16 Debug build。
  - 第 7 件（沒有 `_world` 讀取權限時，查詢與 CKQuerySubscription 能否運作）：查詢部分已由 S2、M5 證實。訂閱 1.17 不做（Austin 2026-09-20 決定，§1.4），探測 App 不用建。

**清理。** 建立成功的測試記錄都已刪除：ZZTEST01 開頭的 4 筆，以及建了兩次的 `appconfig-zztest`。最後用名稱重新抓取這 5 個名字，全部查無記錄。Development 的 schema 與權限設定保留，PR 3 開發時要用。

