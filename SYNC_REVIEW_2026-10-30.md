# 1.17.1 同步完整審查（2026-10-30）

> **審查目的**：Austin 2026-10-30 要求「做完整的同步 code review，無論 iPad 建立、手機加入，或反過來，都不能再出同步異常」。第一輪熱修（PR #9，`WHATS_NEW_1.17.1.md`、`HOTFIX_1.17.1_ANALYSIS.md`）只處理「第一次啟用時星星被對齊掉」；這份審查把同步的其他生命週期、混合版本、時鐘與時效路徑一次盤完。
> **基準**：commit `60a2566`（1.17.1 分支 HEAD，含第一輪熱修與 Codex 審查修正）。
> **審查者**：兩路 Fable 5.1，各自獨立。**唯讀程式碼分析，沒有改任何檔、沒有實機驗證**——每一條都是「從程式碼推出來的路徑」，不是「實測重現的缺陷」。
> - 第一路：兩種拓撲（T1＝iPad 建立、手機加入；T2＝手機建立、iPad 另一個 Apple ID 加入）× 生命週期的資料遺失／覆寫／重複路徑；編號 B／H／M／L，共 26 條。
> - 第二路：混合版本、同 Apple ID 多台、時鐘與時效、1.17.1 新碼生命週期；編號 F，共 14 條。
> **路徑慣例**：相對 `KidHabitTracker/`；`FC/`＝`Services/FamilyCloud/`；行號是 `60a2566` 的行號（第二輪修完之後會位移）。
> **本檔的結構**：第一節總表（40 條，附處置）；第二節兩份原報告原文；第三節測試缺口與情境矩陣（兩路合併去重）。處置欄已在第二輪合併後（2026-10-31，分支 `fix/1.17.1-keep-member-stars`）改成實際狀態與 commit；細節見 `docs/1.17.1-round2/` 的實作報告。合併後的 fresh Opus 審查見第四節。

---

## 第一節：總表

### 統計

| 嚴重度 | 第一路（B／H／M／L） | 第二路（F） | 合計 |
|---|---:|---:|---:|
| 阻擋 | 1（B1） | 1（F1） | **2** |
| 高 | 4（H1–H4） | 3（F2–F4） | **7** |
| 中 | 16（M1–M16） | 7（F5–F11） | **23** |
| 低 | 5（L1–L5） | 3（F12–F14） | **8** |
| 合計 | 26 | 14 | **40** |

| 處置 | 條數 | 編號 |
|---|---:|---|
| 第二輪已修（第一波＋第二波） | 19 | B1、H1、H2、H3、M1、M3、M5、M12、M13、F1、F2、F3、F4、F5、F6、F7、F8、F10、F11（F8 有一半留給審查 P2-2，見第四節） |
| 第二輪已修（由修法 D＋f0ecfb0 涵蓋） | 1 | M2（與 F2 同一現象：成員端不再過期事件、不再出「沒能傳回」） |
| 第三波已修 | 9 | F9、F13、F14、M14、M15、L2、L3、L4、L5（**L4 只修前半**：vault 寫入失敗中止該輪；「偵測時鐘只看 preRound」的後半沒做） |
| 已知待辦（另案，PR 說明列出） | 11 | H4、M4、M6、M7、M8、M9、M10、M11、M16、L1、F12（H4 已在 1.17.2 處理）|

### 怎麼讀處置欄

- **修法 A–L** 指 `IMPL_BRIEF_1.17.1_round2.md` 的節名（A 掃描差額、B 保留星星全模式、C 啟用順序與失敗處理、D 成員端顯示不套 90 天窗口、E 建立者時鐘前推、F 校正星星累積對稱、G 還原事件 id、H 全勤事件、I 建立者自刪小孩、J 只清除這台先送 outbox、K 小孩端啟用入口、L 小修一批），和發現編號 F1–F14 是兩個不同系列。
- **第一波**＝A、B、C、D、E、H；**第二波**＝F、G、I、J、K、L（L 含 F5、F6 與 M3、M5、M12、M13）。
- **第三波**＝第二輪之後另一位 agent 接著修的九項（分支 `fix/1.17.1-sync-round2c`，合併在 e910ce7）。
- 編號 B／H／M／L 開頭來自第一路，F 開頭來自第二路；表內依嚴重度排，同級依編號排。

### 發現總表

| # | 嚴重度 | 一句話 | 程式位置（照原報告） | 處置 |
|---|---|---|---|---|
| B1 | 阻擋 | 每日全勤獎勵事件在建立者超過 7 天沒開時被判 `staleBonus`：不套用、不上卡，成員顯示值也同一個過濾，第 8 天起手機上那天的全勤星靜默消失 | 記錄點 `Services/PointsService.swift:127,172,189`；過濾 `FC/StarEventLedger.swift:674`；cutoff 7 天 `FC/FamilyRecordExtras.swift:602`；顯示共用 `StarEventLedger.swift:820-824` | 已修：修法 H（第一波，c0b1a73） |
| F1 | 阻擋 | 成員保留事件 K 還在記錄上待套用時加 generation（或 kill switch 後重開）：§6.5 丟掉舊世代事件、canonicalWins 再對齊、清空 outbox、保留選項只在 firstTime 提供，星星第二次消失 | `FC/MemberActivationFlow.swift:220-224`、`:443`、`:526`、`:602-609`；`FC/CreatorPublishPlanner.swift:148-153`；`FC/FamilyRecordExtras.swift:216-229` | 已修：修法 B（第一波，2a2ad9c） |
| H1 | 高 | 名單 pending 數週、事件全未套用時換世代：§6.5 只留配對扣退、其餘舊世代事件整批丟，星星退回 canonical、outbox 清掉；世代變到家長做完 §6.5 之間記錄器停用，這段加扣星也被對齊掉 | `FC/MemberActivationFlow.swift:443`、`:220-224`、`:602`；`Services/SnapshotMergeService.swift:672`；停用 `Services/CloudKitSyncService.swift:1372` | 已修：修法 B（第一波，2a2ad9c） |
| H2 | 高 | 建立者在自己裝置刪小孩直接 tombstone＋硬刪、不經 PendingChildDeletions／vault／journal；成員按［保留］後建立者合併把星星中和成 0，小孩復活但 0 顆 | `Views/Parent/SettingsView.swift:1232-1233`；`Services/PendingChildDeletion.swift:114-133`；中和 `FC/MemberMergeGate.swift:437` → `FC/MemberRecordStore.swift:380-383`；續帶 `FC/CreatorPublishPlanner.swift:455-470` | 已修：修法 I（第二波，3aff043；時間旅行骨架入口 653c501） |
| H3 | 高 | 建立者裝置離線時有未發布事件，設定頁「只清除這台」直接清 outbox／vault／journal，無盤點、無警告 | `SettingsView.swift:1342-1364`；`FC/MemberDeparture.swift:134-138`；PendingPublishJournal 非空警告：未在程式碼找到 | 已修：修法 J（第二波，5a3e885） |
| H4 | 高 | 建立者數月不開，成員記錄上的事件只增不修剪，starEventsJSON 逼近 1 MB 後 `limitExceeded`，新事件只剩本機 outbox，90 天過期＝永久遺失 | `FC/MemberRecordStore.swift:728-742,746-797`；`FC/StarEventOutbox.swift:231-237`；診斷 `MemberRecordStore.swift:1022` | 已知待辦（需壓縮設計，另案） → **1.17.2 已處理**（第五節 H4） |
| F2 | 高 | 建立者 90 天不開：成員端以 `min(at, now)` 計齡，K 與一般事件進 `expired` 桶、顯示值退回 canonical，並出現「有 N 筆沒能傳回」假警報；建立者日後開啟時又照套，星星回來 | `Services/CloudKitSyncService.swift:2119-2126`、`:2185-2190`；`FC/StarEventOutbox.swift:96`、`:231-240`；`FC/MemberMergeGate.swift:399-400`；`FC/MemberRecordStore.swift:699`、`:793-796` | 已修：修法 D（第一波，3738423）＋成員事件不再移進 expired（f0ecfb0） |
| F3 | 高 | ③ 對齊後 ④ 寫記錄失敗、記錄器仍停用，小孩再賺的星星是無事件的直接改值；重試時 `alreadyRecorded` 含 K 不發新事件、③ 再對齊，這段新賺的星星永久遺失 | `FC/MemberActivationFlow.swift:274-277`、`:537-544`、`:526` | 已修：修法 A、C（第一波，af88be5、1d00b9d） |
| F4 | 高 | 建立者時鐘快 Δ：canonical 的 `starsUpdatedAt` 用建立者 wall clock 前推，成員本機加星後 ③ 被蓋回舊值；`isUnexplained` 要求本機時鐘 > canonical 永遠 false，§4.8 保護失效 | `FC/StarEventLedger.swift:807-810`、`:831-834`、`:600-607`；`Services/SnapshotMergeService.swift:942-944`；`CloudKitSyncService.swift:2145`；`FC/CreatorPublisher.swift:290` | 已修：修法 E（第一波，c83e262）＋量伺服器時鐘偏差同一輪拉回（f0ecfb0）＋雙向補一輪、只抵銷偏差（審查 P2-3，5c66c1d） |
| M1 | 中 | 小孩自己用的 iPad：§6 只掛 `ParentTabView`，家長不進家長區就永遠不啟用，小孩在 iPad 送出的任務永遠不寫記錄，小孩端無任何提示 | `Views/Parent/ParentTabView.swift:126-137`；`CloudKitSyncService.swift:1366-1374`；`memberNeedsActivationReview` 只在 `Views/Parent/*` | 已修：修法 K（第二波，78c84ca） |
| M2 | 中 | 手機 outbox 事件滿 90 天：成員端判過期、掉星並提示「N 筆沒能傳回」，建立者端以成員記錄 modificationDate 計齡仍照常套用，星星又回來（資料不遺失，但先掉星＋假警報） | `CloudKitSyncService.swift:2117,2008-2011`；`FC/MemberMergeGate.swift:399`；`Views/Parent/TwoWaySyncSettingsViews.swift:203-207` | 已修：修法 D 涵蓋（3738423、f0ecfb0；與 F2 同一現象） |
| M3 | 中 | 被移除的成員下一輪仍先 `mergeRemote(canonical)` 再判 removed，每輪單向吸收 canonical；頁面文案「之後不再和這個家庭同步」不實 | `CloudKitSyncService.swift:1303` vs `:1318`；`Views/Launch/RemovedFromFamilyView.swift:80,141` | 已修：修法 L（第二波，05137bb） |
| M4 | 中 | `deletedUnverified` 也算 `isDeleted` → 自動刪自己的成員記錄 → 家庭回來後 activation 消失 → 重做 §6 firstTime，canonicalWins 再對齊一次 | `Services/FamilyMembership.swift:385-387`；`CloudKitSyncService.swift:2273-2282,2533-2541` | 已知待辦（另案） |
| M5 | 中 | 24 小時延遲從成員標記時間起算；iPad 幾週後才開時偵測當下已到期 → immediate → 同輪進 `Family.tombstones`（鏡射到建立者 Apple ID 的 1.13 立即硬刪） | `FC/CreatorDeletionDetector.swift:241-242`；`SnapshotMergeService.swift:1531`；`CloudKitSyncService.swift:1656-1661` | 已修：修法 L（第二波，05137bb） |
| M6 | 中 | 成員 iPad 刪小孩 → 建立者 held → 小孩在手機交任務 → iPad 規則 2 復活並丟本機標記 → 到期 restamp 再判死 → iPad 看到發起者是自己的「另一台裝置刪除了」卡 | `SnapshotMergeService.swift:159-171,367-379,1531`；`CreatorDeletionDetector.swift:365-369` | 已知待辦（另案） |
| M7 | 中 | 成員本機刪除標記每次 `setTombstones` 剪 >180 天；iPad 超過 180 天沒合併 → 標記消失 → canonical 仍有實體 → 成員裝置復活自己刪過的範本／獎勵／成長紀錄 | `Models/Family.swift:223,261`；`MemberMergeGate.swift:143,409-411` | 已知待辦（另案） |
| M8 | 中 | 成員時鐘快 >5 分鐘：建立者在偏差內撤銷／保留／復原（updatedAt＝夾後＋1s），成員裝置實體再被自己的標記殺死；其標記落在 decided 容許窗被 strip，拿不回 | `PendingChildDeletion.swift:122,238`；`FC/RecentDeletions.swift:528`；`CreatorDeletionDetector.swift:350-360` | 已知待辦（另案） |
| M9 | 中 | 1.17.1 救不到的基線：成員路線 ③ 是 1.16 原樣 LWW，canonical 星星時鐘較新就整組蓋掉本機，備份在 ③ 之後才寫、`starDiffs` 也不列 | `CloudKitSyncService.swift:1303`；`SnapshotMergeService.swift:942-944`；`MemberActivationFlow.swift:519` | 已知待辦（1.16 既有 LWW 基線；建議文案說明，不在本輪） |
| M10 | 中 | 單向期間成員「花掉」星：local < canonical → `canKeepLocalStars` false；本機多出的兌換被硬刪、星星退回 canonical，兌換紀錄消失（獎勵已實際兌現） | `FC/LegacyChangeScanner.swift:59-66`；`SnapshotMergeService.swift:714-719` | 已知待辦（另案） |
| M11 | 中 | 兩支手機（兩個 Apple ID）單向期間都核准同一任務各 +δ，兩台 §6 各自保留，keep 事件 id 含 me，兩筆都套用 → 重複加星 | `MemberActivationFlow.swift:239-245,264-285` | 已知待辦（另案） |
| M12 | 中 | 建立者「久未同步」名單提示失效：`sawRecord` 把 lastSeenAt 設成讀到的 now 而非記錄 modificationDate；60 天 `.staleContent` 無任何 UI | `FC/FamilyRoster.swift:129`；`MemberMergeGate.swift:409-411` | 已修：修法 L（第二波，05137bb、45bc586）＋成員記錄 30 天沒更新就原樣重寫（審查 P2-4，b1626f2） |
| M13 | 中 | `PreActivationBackup/` 不在 `DeviceLocalWipe` 與 `clearLocalSyncState` 清單：清除／離開後明文家庭資料殘留，加入新家庭會列出舊家庭檔 | `MemberActivationFlow.swift:32-35`；`Services/DeviceLocalWipe.swift:155-158`；`MemberDeparture.swift:126-152` | 已修：修法 L（第二波，05137bb） |
| M14 | 中 | iPad 清除後重裝、同 Apple ID 用代碼重加：釘回自己走建立者路線、本機空 → `preRound` 空，成員帶來的刪小孩標記不偵測、不 vault、不延遲，直接發布 | `CloudKitSyncService.swift:631`；`CreatorDeletionDetector.swift:11-13,127` | 已修：第三波（66ec5e8） |
| M15 | 中 | 成員刪範本連帶指派：N+1 筆 vault；［復原］範本不復原指派；先復原指派會被 `reconcileAssignments` 立刻再停用、決定卻記 restored | `Views/Parent/TaskManagementView.swift:447-456`；`FC/DeletionVault.swift:365-367`；`Services/TaskSchedulerService.swift:178-180` | 已修：第三波（1030e56） |
| M16 | 中 | 待決小孩卡片放超過 90 天再［保留］：建立者自己 outbox 對該小孩的事件已過期 → 少算 | `CloudKitSyncService.swift:1497-1502`；`StarEventLedger.swift:667-668` | 已知待辦（另案） |
| F5 | 中 | 校正星星向上 +100（誤按）再向下 −100：currentStars 復原，`totalStarsEarned` 永久 +100（`dTot = max(0, dCur)`），等級永久跳升；還原星星同理 | `Services/PointsService.swift:222-223`、`:233`；`Views/Parent/StarCorrectionViews.swift:193`；`Models/UserProfile.swift:135` | 已修：修法 F、L（第二波，05137bb） |
| F6 | 中 | 熱修前的救援（iPad 匯入手機備份，`import:` 事件隨機 id）尚未發布時，手機又按「還原」（差額以本機現值算）→ 兩筆 +5 都套用 | `FC/PreActivationStarRestore.swift:128-130`；`FC/StarEventRecorder.swift:566-590` | 已修：修法 G、L（第二波，05137bb；只擋同一台同一份備份，跨裝置 `import:` 仍靠「家庭資料目前 N 顆」提醒，審查 P3-8） |
| F7 | 中 | 成員在未啟用狀態（等升級／等檢視／開關關閉／維持單向）校正或還原 → `.notRecording` 直接改值不記事件；之後走 §6.4／§6.5 被 canonicalWins 抹掉且無保留選項 | `FC/StarEventRecorder.swift:323`；`PointsService.swift:224-228`；`FC/MemberActivationFlow.swift:443` | 已修：修法 B（第一波，2a2ad9c） |
| F8 | 中 | kill switch 那一輪 `restoreMemberStarsAfterSwitchOff` 把保留事件 K 的星星整個退回 canonical，保留的星星再掉一次；重開必須換世代，進 F1 | `CloudKitSyncService.swift:689-692`、`:2225-2262`、`:1940-1950`；`FC/AppConfigSwitch.swift:278-287` | 已修一半：修法 B（第一波，2a2ad9c）；關閉期間建立者改了同一小孩星星仍會丟（審查 P2-2，改文案 12a739f，行為列已知待辦） |
| F9 | 中 | 同 Apple ID 兩台建立者：iPad 校正 +5 後立刻關 App，私有庫把 42 鏡射到 iPhone，§4.8 卡按［加進家庭］+5，iPad 之後發布又 +5 → 雙加 | `CloudKitSyncService.swift:1556-1558`、`:1170`；`FC/ConfirmationCards.swift:290-296`；`FC/CreatorPublisher.swift:290-305` | 已修：第三波（d4dcb06，建立者的 §4.8 卡只給［以家庭資料為準］） |
| F10 | 中 | 同 Apple ID 第二台成員（§6.4）掃描列「這台 42、家庭 37 → 開始後會變成 37 顆」且不給保留；按下去結果正確（`refreshKeptStars` 立刻回 42），但文案錯、家長會被嚇到 | `FC/MemberActivationFlow.swift:443`、`:670-673`；`Views/Parent/MemberActivationView.swift:495-498` | 已修：修法 A、B（第一波，af88be5、2a2ad9c） |
| F11 | 中 | ③ 成功、`persistKeepEvents` 寫 outbox 失敗（只記 log）、④ 又失敗 → K 兩處都沒有，下次 `prepare` 掃不到差異、自動啟用、不再提供保留 | `FC/MemberActivationFlow.swift:647-658`、`:480-481` | 已修：修法 C（第一波，1d00b9d） |
| L1 | 低 | 附錄 B 第 4 件「1.16 寫回只設四欄位、ext* 保留」仍標尚未驗證；I1（A 單調）全靠它；T1 的 iPad 若仍是 1.16 開一次就是這條路 | `SYNC_1.17_SPEC.md:1440`；`TWO_PHONE_TEST_1.17.md:765` | 已知待辦（需模擬器跑 1.16 build 實測一次） |
| L2 | 低 | 建立者 outbox 過期無提示（提示只在成員路線），只靠 §4.8 卡補救 | `CloudKitSyncService.swift:1280` vs `:1502` | 已修：第三波（2fd8301） |
| L3 | 低 | 被移除 → 重新允許：成員記錄已刪 → 重做 §6 firstTime，確認頁沒說 | `FC/FamilyRoster.swift:328`；`CloudKitSyncService.swift:1325` | 已修：第三波（41e484a） |
| L4 | 低 | `vault.save` 失敗只記診斷仍合併發布；detector 時鐘只看 preRound，canonical 第三方更新時多一筆假刪除紀錄 | `CloudKitSyncService.swift:1638-1640`；`CreatorDeletionDetector.swift:127-129` | **只修前半**：第三波（99b5321，vault 寫入失敗中止該輪並提示）；偵測時鐘只看 preRound 的後半沒做 → **1.17.2 已處理後半**（第五節 L4） |
| L5 | 低 | pending 期間成員刪除不生效、其他裝置照常，成員端無提示；整個家庭被刪時 FamilyDeletedView 有匯出但不顯示未合併事件數 | `MemberMergeGate.swift:382`；`Views/Launch/FamilyDeletedView.swift:207-235` | 已修：第三波（cdf6e42） |
| F12 | 低 | ledger 的 `expired` 桶不進 A、不進 decided；成員記錄保留並每 30 天重寫 → 事件幾乎永不真正過期，建立者端對它們沒有結局 | `FC/StarEventLedger.swift:663-666`；`CloudKitSyncService.swift:1817-1821` | 已知待辦（另案；與 F2 同一組的另一面） |
| F13 | 低 | 裝置時鐘誤設在 2026-01-01 之前：`ExtDay.day` 回 0，成員端 `min(at, now)` 計齡巨大 → 全部事件判過期不顯示 | `FC/FamilyRecordExtras.swift:417-421`；`FC/StarEventLedger.swift:612-615` | 已修：第三波（818b54f） |
| F14 | 低 | 從沒讀成功過 AppConfig（重裝、快取清掉）時 `minBuild ?? 0` 不檢查，低於 minBuild 的 build 第一輪可能以雙向路線跑 | `FC/AppConfigSwitch.swift:146-147` | 已修：第三波（06fc5bd） |

**第一路自己確認「守得住」的部分**（不列缺陷）：成員路線每條出口 `return false`（`:1264-1267`）；B 一律伺服器值、V 與 A 同一次寫入（`CreatorPublisher.swift:247-336`）；`recalculateLocalStars` 在成員時鐘快或慢於建立者兩個方向都收斂（`:2143-2190`）；保留事件冪等（`MemberActivationKeepStarsTests` 140,205,227）；§6.3 只在這台的小孩不碰（`SnapshotMergeService.swift:777`）；T2 久未開的 iPad 本機舊狀態不會翻回審核／兌換裁決。原文在第二節。

---

## 第二節：兩份原報告原文

> 兩份報告原文照貼，只有一處差異：標題層級各下調三級（`#`→`####`、`##`→`#####`），讓本檔的目錄結構不被打亂；表格、程式位置、數字、結論一字不改。行號都是 `60a2566`。

### 第一路原報告（`review_sync_topology.md`，Fable 5.1）

#### 1.17.1 同步審查 第一路：兩種拓撲 × 生命週期的資料遺失／覆寫／重複路徑

基準：`scratchpad/kht-review`（1.17.1 分支 HEAD，含熱修）。路徑省略 `KidHabitTracker/`；`FC/`＝`Services/FamilyCloud/`。唯讀分析，沒有實機驗證。
T1＝iPad 建立、手機加入（手機天天用、iPad 幾乎不開）；T2＝手機建立、iPad（另一個 Apple ID）加入、久久開一次。

**結論先講**：1.17.1 熱修修對了「第一次啟用時星星被對齊掉」這一條（`MemberActivationFlow.swift:539-544` 保留事件 id 可重現、建立者只套一次、`recalculateLocalStars` 收斂驗算成立）。但 T1 這種「建立者幾乎不開」的拓撲還有一條**阻擋級**與四條**高**：每日全勤星 7 天後靜默消失；換世代／第二台不給保留、名單 pending 期間累積的事件在換世代時整批丟；建立者自刪小孩後成員按保留會讓小孩星星歸 0；建立者「只清除這台」不先送 outbox；成員記錄事件無上限累積最終寫不進去。T2 最大的問題是小孩自己用的 iPad 沒有家長進家長區就永遠不會啟用。

##### 1. 發現清單

| # | 嚴重度 | 拓撲 | 情境步驟 | 程式路徑 | 建議修法 |
|---|---|---|---|---|---|
| B1 | 阻擋 | T1 | ① 家庭開「每日完成獎勵」② 手機（成員）每天全勤，記 `bonusSet` 事件 ③ iPad 超過 7 天沒開：事件 `day < bonusCutoff` → `staleBonus`，不套用、不上卡；成員顯示值走同一個過濾，第 8 天起手機上那天的全勤星也靜默消失 | 記錄點 `Services/PointsService.swift:127,172,189`；過濾 `FC/StarEventLedger.swift:674`、cutoff 7 天 `FC/FamilyRecordExtras.swift:602`；顯示共用 `StarEventLedger.swift:820-824`；`staleBonus` 全 repo 無任何提示（grep 只在 ledger 內） | 全勤事件超過暫存器窗口時改當一般 `general` 事件套用（以 amount 為 δ、以成員記錄 modificationDate 計齡），或至少成員狀態卡提示；補 ledger 測試「day 早於 cutoff 但 serverSeenAt 在 90 天內」 |
| H1 | 高 | 兩者（T1 最痛） | ① 成員名單 pending 數週，事件全未套用 ② Austin kill switch 後加 generation 重開（runbook §7.4 第 5 步每次都要加）③ 手機 §6.5：事件全是舊世代，只留配對扣退、其餘丟；`offersKeepLocalStars` 只在 firstTime；canonicalWins 把星星退回 canonical、清 outbox。另：世代變到家長做完 §6.5 之間記錄器已停用，這段加扣星無事件也一併被對齊掉 | `FC/MemberActivationFlow.swift:443`（只 firstTime）、`:220-224`（activationEvents 丟其餘舊世代）、`:602`（clear outbox）；`Services/SnapshotMergeService.swift:672`；停用 `Services/CloudKitSyncService.swift:1372` | §6.5／§6.4 也提供保留（金額＝本機 − canonical，排除記錄上已有事件的小孩以免雙算），或換世代時建立者端對「尚未套用的 pending 成員事件」沿用舊世代自動套用，不要求成員捨棄 |
| H2 | 高 | 兩者 | ① 建立者在自己裝置刪小孩：直接 tombstone＋硬刪，不經 PendingChildDeletions／vault／journal ② 1.17 成員兩段式卡片按［保留］寫回 ③ 建立者合併：(g) 本機沒有這小孩 → 星星中和成 0；B 無基準、`extStarsWritten` 不續帶（非 parked、不在 vault）→ 全家小孩復活但 0 顆 | `Views/Parent/SettingsView.swift:1232-1233`；`Services/PendingChildDeletion.swift:114-133`；中和 `FC/MemberMergeGate.swift:437` → `FC/MemberRecordStore.swift:380-383`；續帶只對 parked∪vault `FC/CreatorPublishPlanner.swift:455-470` | 建立者自刪小孩也寫 vault＋journal（decision＝deleted）並納入 `parkedChildIds` 30 天；(g) 對「本機沒有、但 B／暫存有」的小孩用 B 值中和 |
| H3 | 高 | 兩者（建立者裝置） | 建立者上次加星後離線、outbox 有未發布事件 → 設定頁「只清除這台」直接清 outbox／vault／journal，無盤點、無警告 | `SettingsView.swift:1342-1364`（只 `isMemberRoute` 做 readiness）；`FC/MemberDeparture.swift:134-138`；PendingPublishJournal 非空警告：未在程式碼找到 | 建立者分支補「先 `syncAndWait` → 列 outbox 未發布筆數＋journal 筆數 → 確認」 |
| H4 | 高 | T1 | ① 建立者數月不開，名單 pending ② 成員每輪 `plan` 事件＝記錄上的 ∪ outbox − A − decided，**不修剪**；outbox 90 天過期只動 outbox，記錄上的照留 ③ starEventsJSON 每天 +1.5–3 KB，連 dataJSON 逼近 1 MB → `limitExceeded`（"too-large"）後記錄停在舊版；新事件只剩本機 outbox，90 天後過期＝永久遺失 | `FC/MemberRecordStore.swift:728-742,746-797`；`FC/StarEventOutbox.swift:231-237`；診斷 `MemberRecordStore.swift:1022`；規格 §3.1 只寫「顯示診斷」 | 記錄超過約 500 KB 時成員端把同小孩同日的一般事件壓成一筆淨額事件（id 可重現）；設定頁與總覽強提示「建立家庭的裝置已 N 天沒合併」 → **1.17.2 已處理**（第五節 H4） |
| M1 | 中 | T2 | 小孩自己用的 iPad：§6 全螢幕只掛 `ParentTabView`、旗標只在 Parent 畫面使用；小孩端無任何提示 → 家長從不在 iPad 進家長區＝永遠 1.16 單向，小孩在 iPad 送出的任務永遠不寫記錄（每輪在 ⑤ return） | `Views/Parent/ParentTabView.swift:126-137`；`CloudKitSyncService.swift:1366-1374`；grep `memberNeedsActivationReview` 只在 `Views/Parent/*` | 小孩端總覽加一條「需要家長在這台完成一次設定」橫幅（點了進 PIN） |
| M2 | 中 | T1 | 手機 outbox 事件滿 90 天：成員端顯示用 `min(at, now)` 計齡 → 判過期不計、提示「N 筆沒能傳回」；建立者端用成員記錄 modificationDate（手機天天重寫＝永遠新鮮）→ 核准後照常套用，星星又回來。資料不遺失但手機先「掉星＋假警報」 | `CloudKitSyncService.swift:2117,2008-2011`；`FC/MemberMergeGate.swift:399`；`Views/Parent/TwoWaySyncSettingsViews.swift:203-207` | 成員端以「事件第一次寫進記錄的時間」計齡，或文案改「等建立家庭的裝置合併」 |
| M3 | 中 | 兩者 | 建立者移除成員：成員下一輪**先** `mergeRemote(canonical)` 再判 removed → 被移除後每輪仍單向吸收 canonical（含刪除標記；星星以 LWW 被蓋，recorder 已停無 recalc 保護）；頁面文案「之後不再和這個家庭同步」不實 | `CloudKitSyncService.swift:1303` vs `:1318`；`Views/Launch/RemovedFromFamilyView.swift:80,141` | removed 判定移到合併前，或照實寫 |
| M4 | 中 | 兩者 | `deletedUnverified`（1.13 成員搶寫標記、或建立者修復前空檔）也算 `isDeleted` → 自動刪自己的成員記錄 → 家庭回來後 activation 消失 → 重做 §6 firstTime → canonicalWins 再對齊一次、localOnly 再捨棄一次（星星因 firstTime 可再保留） | `Services/FamilyMembership.swift:385-387`；`CloudKitSyncService.swift:2273-2282,2533-2541` | `deletedUnverified` 只擋同步、不刪記錄；清理延到使用者在 FamilyDeletedView 選擇時 |
| M5 | 中 | T1 | 24 小時延遲從**成員標記時間**起算；iPad 幾週後才開 → 偵測時已到期 → immediate → 同輪進 `Family.tombstones`（鏡射到建立者 Apple ID 的 1.13 立即硬刪）＋發布 canonical；兩段式卡片才剛出現 | `FC/CreatorDeletionDetector.swift:241-242`；`SnapshotMergeService.swift:1531`；`CloudKitSyncService.swift:1656-1661` | 延遲改從建立者偵測時間起算（至少保留數小時） |
| M6 | 中 | T2 | 成員 iPad 刪小孩 → 建立者 held、strip 讓 canonical 保留小孩 → 小孩在手機交任務（活動時鐘 ≥ 標記）→ iPad 下一輪規則 2 復活並丟本機標記 → 到期 restamp 再判死 → iPad 看到「另一台裝置刪除了」卡（發起者是自己） | `SnapshotMergeService.swift:159-171,367-379,1531`；`CreatorDeletionDetector.swift:365-369` | 成員端對「本機標記尚未出現在 canonical」的小孩暫不套規則 2；卡片標明「由這台發起」 |
| M7 | 中 | T1 | 成員本機標記每次 `setTombstones` 剪 >180 天；iPad 超過 180 天沒合併 → 成員標記消失 → canonical 仍有實體 → 成員裝置復活自己刪過的範本／獎勵／成長紀錄 | `Models/Family.swift:223,261`；`MemberMergeGate.swift:143,409-411` | 修剪條件改「canonical 已含該標記或決定」 |
| M8 | 中 | 兩者 | 成員時鐘快 >5 分鐘：本機 deletedAt 未夾、建立者夾到 modificationDate＋5 分；建立者在偏差內［撤銷］／［保留］／［復原］（updatedAt＝夾後＋1s）→ 成員裝置實體再被自己標記殺死；其標記落在 decided 容許窗被 strip → 拿不回 | `PendingChildDeletion.swift:122,238`；`FC/RecentDeletions.swift:528`；`CreatorDeletionDetector.swift:350-360` | 復原／撤銷的 updatedAt 再加 clockSkewAllowance，或用 `memberClockAheadBy` 補償 |
| M9 | 中 | T1 | **1.17.1 救不到的基線**：成員路線 ③ 是 1.16 原樣 LWW，canonical 星星時鐘較新就整組蓋掉本機；備份在 ③ 之後才寫。iPad 曾在手機之後動過同一小孩的星（例如拒絕兌換、全勤）→ 手機單向期間加的星在 §6 之前就沒了、備份也沒有、`starDiffs` 也不列 | `CloudKitSyncService.swift:1303`；`SnapshotMergeService.swift:942-944`；`MemberActivationFlow.swift:519` | 屬 1.16 既有；§6 文案說明「只能保留這台時鐘較新的部分」；WHATS_NEW 寫明 |
| M10 | 中 | 兩者 | 單向期間成員「花掉」星：local < canonical → `canKeepLocalStars` false → total 不補；本機多出的兌換硬刪 → 星星退回 canonical（等於把花掉的退回）、兌換紀錄消失（獎勵已實際兌現） | `FC/LegacyChangeScanner.swift:59-66`；`SnapshotMergeService.swift:714-719` | 保留選項改成「保留淨額（含 total）＋保留本機兌換紀錄」或在畫面列出會被刪的兌換 |
| M11 | 中 | 兩者（≥2 成員） | 兩支手機（兩個 Apple ID）都用代碼加入、單向期間都核准同一任務各 +δ（1.16 無事件可去重）→ 兩台 §6 各自保留 → keep 事件 id 含 me，兩筆都套用 → 重複加星 | `MemberActivationFlow.swift:239-245,264-285` | 畫面對多成員家庭加警語；建立者端對同一小孩短時間內多筆 keep 事件出確認卡 |
| M12 | 中 | T1 | 建立者「久未同步」名單提示失效：`sawRecord` 把 lastSeenAt 設為讀到的 now 而非記錄 modificationDate；60 天 `.staleContent` 無任何 UI → 久未開的成員內容不再進 canonical，再開第一輪 mergeRemote 輸的部分消失 | `FC/FamilyRoster.swift:129`；`MemberMergeGate.swift:409-411` | `sawRecord` 傳記錄 modificationDate；家庭成員頁標出 staleContent |
| M13 | 中 | 兩者 | `PreActivationBackup/` 不在 DeviceLocalWipe 與 clearLocalSyncState 清單 → 清除／離開後明文家庭資料殘留；加入新家庭會列出舊家庭檔 | `MemberActivationFlow.swift:32-35`；`Services/DeviceLocalWipe.swift:155-158`；`MemberDeparture.swift:126-152` | 清除時一併刪，或確認頁說明 |
| M14 | 中 | T1 | iPad 清除後重裝、同 Apple ID 用代碼重加：釘回自己 → 建立者路線；本機空 → `preRound` 空 → 成員帶來的刪小孩標記不偵測、不 vault、不延遲，直接發布；AppliedMirror 已清 | `CloudKitSyncService.swift:631`；`CreatorDeletionDetector.swift:11-13,127` | 首輪建立者路線若本機 store 為空只讀不發布 |
| M15 | 中 | 兩者 | 成員刪範本連帶指派：N+1 筆 vault；［復原］範本不復原指派；先復原指派會被 `reconcileAssignments` 立刻再停用、決定卻記 restored | `Views/Parent/TaskManagementView.swift:447-456`；`FC/DeletionVault.swift:365-367`；`Services/TaskSchedulerService.swift:178-180` | 範本 slice 一併帶同輪刪除的指派 |
| M16 | 中 | 兩者 | 待決小孩卡片放超過 90 天再［保留］：建立者自己 outbox 對該小孩的事件已過期 → 少算 | `CloudKitSyncService.swift:1497-1502`；`StarEventLedger.swift:667-668` | parked 小孩的建立者 outbox 事件不計齡 |
| L1 | 低 | 兩者 | 附錄 B 第 4 件「1.16 寫回只設四欄位、ext* 保留」仍標**尚未驗證**；實測 §8 第 12 列「沒有這台」。I1（A 單調）全靠它；T1 的 iPad 若仍是 1.16 開一次就是這條路。依 CloudKit 語意（fetch 回的 CKRecord 存回只送改過的 key）應成立 | `SYNC_1.17_SPEC.md:1440`；`TWO_PHONE_TEST_1.17.md:765` | 模擬器跑 1.16 build 對 Development 記錄實測一次 |
| L2 | 低 | 建立者 | 建立者 outbox 過期無提示（提示只在成員路線）；只靠 §4.8 卡補救 | `CloudKitSyncService.swift:1280` vs `:1502` | 補建立者端提示 |
| L3 | 低 | 兩者 | 被移除 → 重新允許：成員記錄已刪 → 重做 §6 firstTime；確認頁沒說 | `FC/FamilyRoster.swift:328`；`CloudKitSyncService.swift:1325` | reallow 確認頁補一句 |
| L4 | 低 | 兩者 | `vault.save` 失敗只記診斷仍合併發布；detector 時鐘只看 preRound，canonical 第三方更新時多一筆假刪除紀錄 | `CloudKitSyncService.swift:1638-1640`；`CreatorDeletionDetector.swift:127-129` | vault 失敗同 journal 失敗處理 → **1.17.2 已處理後半**（第五節 L4） |
| L5 | 低 | 兩者 | pending 期間成員刪除不生效、其他裝置照常，成員端無提示；整個家庭被刪時 FamilyDeletedView 有匯出但不顯示未合併事件數 | `MemberMergeGate.swift:382`；`Views/Launch/FamilyDeletedView.swift:207-235` | 成員狀態卡與刪除頁補筆數 |

**已確認守得住（不列缺陷）**：成員路線每條出口 `return false`（`:1264-1267`）；B 一律伺服器值、V 與 A 同一次寫入（`CreatorPublisher.swift:247-336`）；`recalculateLocalStars` 在「成員時鐘快／慢於建立者」兩個方向都收斂（`:2143-2190`，驗算：local＝B＋e1＋e2 與 expected 相等）；保留事件冪等（`MemberActivationKeepStarsTests` 140,205,227）；§6.3 只在這台的小孩不碰（`SnapshotMergeService.swift:777`）；T2 久未開的 iPad 本機舊狀態不會翻回審核／兌換裁決、舊 outbox 已在 A 會被 prune（`:1276`）。

##### 2. 兩種拓撲對照

```
                 T1  iPad 建立者幾乎不開 / 手機成員天天用        T2  手機建立者天天開 / iPad 成員（小孩）久久開
 單向期間         手機加的星只在本機；iPad 之後動過同一小孩 →      iPad 上小孩送出的任務只在 iPad；手機核准不到
                 LWW 蓋掉手機（M9，備份也救不到）
 §6 第一次        家長天天在手機 → 一定走到 §6，1.17.1 保留可用    家長從不在 iPad 進家長區 → 永遠不啟用（M1）
 穩態             名單 pending 數週～數月：事件只累積（H4）、全勤     手機天天合併；iPad 開一次就追上；舊 outbox 已在 A
                 7 天作廢（B1）、90 天假警報（M2）
 換世代           pending 事件全是舊世代 → 整批丟、不給保留（H1）   事件多半已套用，H1 影響小
 刪除             24h 延遲實質失效（M5）；標記 180 天修剪（M7）      成員刪小孩來回翻轉（M6）
 久未開啟那台      iPad：本機舊但 canonical＝它自己最後發布 → 不會蓋；iPad：mergeRemote LWW canonical 新贏 → 安全；
                 要按允許＋PIN（總覽有橫幅）；若仍 1.16 走 L1         久未同步提示失效（M12）
 離開/清除        建立者「只清除這台」不送 outbox（H3）             成員離開流程完整；備份殘留（M13）
```
只在 T1 出現的（B1、H4、M2、M5、M7、M9、M14）全部源自同一件事：**建立者裝置是唯一的合併者，它不開就什麼都不會發生**，而成員端所有時效（7 天暫存器、90 天 outbox、180 天標記）都在它不開時照走。只在 T2 出現的（M1、M6）源自成員裝置是小孩在用、家長不在那台操作。兩者共通的（H1、H2、H3、M3、M4、M8、M10、M11）與拓撲無關，是流程缺口。

##### 3. 測試缺口（對照 `KidHabitTrackerTests/FamilyCloud/` 與 `TWO_PHONE_TEST_1.17.md`）

已有：`MemberActivationKeepStarsTests`（11 支，含冪等與重試）、`CanonicalWinsTests` 582-608、`TwoAppleIDFriendScenarioTests`（17 支，全部同日連續操作）、`StarSimulatorTests` 2,000 序列。缺口：
1. **時間流逝類全缺**：成員 `bonusSet` 超過 7 天才被建立者讀到（B1）；成員記錄 modificationDate 新、事件 `at` >90 天的兩端對照（M2）；成員標記 >180 天修剪後復活（M7）；記錄 >60 天 `.staleContent` 後 iPad 再開內容回流（M12）；卡片 >90 天後［保留］（M16）。`StarEventLedgerTests:1224,1244,1347` 只測單端純函式。
2. **換世代帶著 pending 事件**（H1）：`MemberActivationTests:296,333,385` 的素材是已套用或配對扣退，沒有「數十筆目前世代一般事件尚未套用時換世代」斷言星星值。
3. **建立者自刪小孩 → 成員保留 → 建立者合併後星星值**（H2）：所有刪小孩測試都是成員側 `appendTombstone`。
4. **建立者「只清除這台」**：`MemberDepartureTests:286` 只釘三條路都呼叫 `clearLocalSyncState`，無 outbox／journal 盤點（功能本身缺）。
5. **成員記錄事件累積到 limitExceeded**（H4）：無；`MemberRecordStoreTests` 無大小測試。
6. **兩位成員各自保留同一任務的星**（M11）、**單向期間成員花掉星再啟用**（M10）、**canonical 時鐘較新時 §6 前已被蓋**（M9，應至少有一支釘住現況）。
7. `MemberRouteTests:168` 未斷言 removed 那輪不再合併 canonical（M3）；`MemberRouteTests:1314-1395` 只測 deletedByCreator，無 unverified → 刪記錄 → 重做 §6（M4）。
8. 重裝後空 store 首輪建立者路線遇成員刪小孩標記（M14）；快錶成員 >5 分鐘＋快速撤銷／復原（M8）；成員端 held 來回翻轉（M6，`HeldChildDeletionTests` 只驗建立者端）。
9. 實測腳本：段 0–10 全在同一天；§2.2 明禁離開／清除／刪除；§8 表「9 移除成員」「11 刪除整個家庭」「12 建立者 Apple ID 上的 1.16」「14 成員第二台」都沒做；`HOTFIX_1.17.1_ANALYSIS.md:82` 的「要實測」未排入。

**建議的情境測試矩陣**（用 `FakeFamilyCloudGateway` 注入時鐘，不必實機）：
| 軸 | 值 |
|---|---|
| 拓撲 | T1（建立者路線在裝置 A、成員在 B，A 每 N 天才跑一輪）／T2（A 天天跑、B 每 N 天一輪） |
| 建立者缺席天數 N | 1、8（破 7 天暫存器）、61（破 60 天 dataJSON）、91（破 90 天 outbox）、181（破 180 天標記） |
| 成員每日動作 | 核准任務＋全勤、兌換、拒絕兌換、刪範本（連帶指派）、刪小孩、小孩新增 |
| 中途事件 | 無／kill switch＋加 generation／建立者自刪小孩／建立者清除這台／成員時鐘 +6 分鐘 |
| 斷言 | 每個小孩最終 canonical 星星＝使用者動作加總（夾 0 例外）；成員顯示值在每一輪都等於 canonical＋自己未套用事件；每筆刪除有 vault 或決定；無事件靜默消失（expired／skipped／staleBonus 都有提示計數） |
先跑 T1 × N=8 × 全勤、T1 × N=30 × 換世代、兩者 × 建立者自刪小孩這三組，分別對應 B1、H1、H2。

### 第二路原報告（`review_sync_versions_clock.md`，Fable 5.1）

#### 1.17.1 同步審查（第二路）：混合版本、同 Apple ID 多台、時鐘與時效、1.17.1 新碼生命週期

基準：`scratchpad/kht-review` HEAD（60a2566，1.17.1 分支）。路徑相對 `KidHabitTracker/`；`FC/`＝`Services/FamilyCloud/`。唯讀審查，未改任何檔、未實機驗證。

##### 1. 發現清單

| # | 嚴重度 | 面向 | 情境步驟 | 程式路徑 | 建議修法 |
|---|---|---|---|---|---|
| F1 | **阻擋** | 1.17.1 生命週期／換世代 | 成員第一次啟用選「保留」→ 保留事件 K 只在成員記錄上等建立者套用（iPad 沒開）→ Austin 依 runbook §7.4 加 generation（或 kill switch 後重開）→ 成員下一輪走 §6.5：`activationEvents` 把非配對的舊世代事件（含 `adj:`）丟掉、canonicalWins 再把 42 對齊成 37、outbox 清空、`offersKeepLocalStars` 只在 firstTime → 星星第二次消失，建立者端再也讀不到 K | `FC/MemberActivationFlow.swift:220-224`（只留 ep＝目前或配對）、`:443`（只 firstTime）、`:526`（canonicalWins）、`:602-609`（清 outbox）；`FC/CreatorPublishPlanner.swift:148-153`（rotate）；`FC/FamilyRecordExtras.swift:216-229` | §6.5／§6.4 檢視時，把記錄上尚未有結局的舊世代 keep 事件以新 epoch＋generation 重發一筆（同差額），或在 ledger 對成員記的 `adj:` 跳過 ep 檢查；並在 runbook 註明「加 generation 會作廢所有成員待套用事件」 |
| F2 | 高 | 時效 | 建立者 90 天不開 App：成員 ⑥a 用 `serverSeenAt = min(at, now)` 計齡 → K 與一般事件落入 `expired` 桶 → 顯示值退回 canonical（星星掉回 37）；outbox 也把它移進 expired；但記錄上事件仍在，成員每 30 天強制重寫會刷新 modificationDate → 建立者日後開啟時用記錄 modificationDate 計齡、照套 → 成員星星又回來；期間「有 N 筆沒能傳回」是假警報 | `Services/CloudKitSyncService.swift:2119-2126`、`:2185-2190`；`FC/StarEventOutbox.swift:96`、`:231-240`；`FC/MemberMergeGate.swift:399-400`；`FC/MemberRecordStore.swift:699`、`:793-796` | 成員端顯示值對「自己尚未有結局」的事件不套接受窗口（年齡只由建立者判），過期只用來顯示提示；文案改為「建立家庭的裝置已超過 N 天沒同步」 |
| F3 | 高 | 1.17.1 重試路徑 | ③ 對齊 42→37、K(+5) 進 outbox，④ 寫記錄失敗；記錄器仍停用，小孩再賺 +3（本機 40、無事件）；家長重進 §6：starDiff 40 vs 37，`alreadyRecorded` 含 K → 不發新事件，③ 再對齊成 37，最終 42——+3 永久遺失（文件自承） | `FC/MemberActivationFlow.swift:274-277`、`:537-544`、`:526` | K 已存在＝③ 曾成功，這次 `local − canonical` 全是新差額：另發一筆 token 含 attempt／now 的 `adj:`；或 ③ 成功後立刻 `StarEventRecorder.activate`，⑤ 不再整檔 clear |
| F4 | 高 | 時鐘 | 建立者時鐘快 Δ：V≠B 時 `starsUpdatedAt = max(now, B+1s)` 用建立者 wall clock → canonical 時鐘在成員「未來」→ (a) 成員本機加星後 ③ mergeRemote 以 canonical 較新而蓋回舊值，要到 ⑥a 才修（中間有 `locateMine` await）；(b) `isUnexplained` 要求本機時鐘 > canonical，永遠 false → §4.8／F18（成員或建立者 Apple ID 上 1.16 兄弟裝置鏡射來的星星）失去保護，被 ⑥a／publish 靜默覆寫。starsUpdatedAt 沒有任何夾限（夾限只有事件 `at` 與快照時間戳） | `FC/StarEventLedger.swift:807-810`、`:831-834`、`:600-607`；`Services/SnapshotMergeService.swift:942-944`；`CloudKitSyncService.swift:2145`；`FC/CreatorPublisher.swift:290` | 建立者前推時鐘改用伺服器時間（`record.modificationDate`＋1s）而非本機 now；`isUnexplained` 改為「本機值 ≠ 出處」判定、不比時鐘 |
| F5 | 中 | adjustStars | 校正向上 +100（誤按）再向下 −100：currentStars 復原，totalStarsEarned 永久 +100（`dTot = max(0, dCur)`、負值當 0）→ 等級永久跳升；還原星星同理 | `Services/PointsService.swift:222-223`、`:233`；`Views/Parent/StarCorrectionViews.swift:193`；`Models/UserProfile.swift:135` | 允許 dTot 為負、上限為「累積 − 目前」或本次校正剛加的量；畫面明示「累積星星會變成 N」 |
| F6 | 中 | 還原星星 | 熱修前給使用者的救援是「iPad 匯入手機備份」（`import:` 事件，隨機 id）；iPad 匯入尚未發布時手機又按「還原」（差額以本機現值算）→ 兩筆 +5 都套用 → 47 | `FC/PreActivationStarRestore.swift:128-130`；`FC/StarEventRecorder.swift:566-590` | 還原前先同步一輪並在確認視窗顯示「家庭資料目前 N 顆」；restore 事件 src 改由（備份檔名、childId）推導 UUIDv5，同一份備份只能補一次 |
| F7 | 中 | adjustStars／還原在未啟用狀態 | 成員在「等建立者升級／等檢視／開關關閉／選了維持單向」時校正或還原 → `.notRecording` 直接改值不記事件；之後若走 §6.4／§6.5（非 firstTime）被 canonicalWins 抹掉且無保留選項 | `FC/StarEventRecorder.swift:323`；`PointsService.swift:224-228`；`FC/MemberActivationFlow.swift:443` | 未啟用時校正／還原畫面提示「開始雙向同步後才會傳給全家」；§6.4／§6.5 也提供保留（與 F1 同一修法） |
| F8 | 中 | 開關關回去 | kill switch 那一輪 `restoreMemberStarsAfterSwitchOff`：K 的星星出處＝本機（⑥a 已記成自己寫的）→ `unaccounted` 為 0 → 整個退回 canonical，保留的星星再掉一次；outbox／記錄保留；重開必須換世代 → 進 F1。建立者端只結算自己 outbox 中效果已上傳的事件，成員記錄不讀 | `CloudKitSyncService.swift:689-692`、`:2225-2262`、`:1940-1950`；`FC/AppConfigSwitch.swift:278-287` | 與 F1 一併：重開時成員把關閉前未結局的事件（至少 keep／adj）以新世代重發；關閉提示列出金額 |
| F9 | 中 | 同 Apple ID 兩台建立者 | iPad（建立者 A）校正 +5 → 事件在 A outbox、A 立即關 App；私有庫把 42 鏡射到 iPhone（建立者 B）→ B publish：本機 42 ≠ ownExpected 37、時鐘較新、非自己寫 → 旗標，30 分鐘後 §4.8 卡；`StarSiblingWriters` 只在 `record.deviceName ≠ 自己` 時標記，A 從沒發布過就不知道有兄弟 → `addableDelta` 非 nil → 家長按［加進家庭］+5 → A 之後發布又 +5 | `CloudKitSyncService.swift:1556-1558`、`:1170`；`FC/ConfirmationCards.swift:290-296`；`FC/CreatorPublisher.swift:290-305` | 建立者路線用 AppliedMirror／私有庫看到的其他 deviceIdentifier 也當兄弟；或卡片在建立者路線預設只給［以家庭資料為準］ |
| F10 | 中 | 同 Apple ID 第二台成員（§6.4） | 第一台保留 42；第二台鏡射到 42 → 掃描列「這台 42、家庭 37 → 開始後會變成 37 顆」、不給保留；按下 canonicalWins→37，`refreshKeptStars` 因 `me` 相同、記錄上有 K 立刻回 42。結果正確但文案錯、家長會被嚇到 | `FC/MemberActivationFlow.swift:443`、`:670-673`；`Views/Parent/MemberActivationView.swift:495-498` | 第二台掃描時把記錄上既有 keep 事件的差額從 starDiffs 扣掉，或文案改「維持 42 顆（第一台已保留）」 |
| F11 | 中 | 寫入失敗 | ③ 成功、`persistKeepEvents` 寫 outbox 失敗（只記 log）、④ 又失敗 → K 兩處都沒有、本機已對齊 37 → 下次 `prepare` 掃不到差異、自動啟用、不再提供保留 → 只能靠備份還原 | `FC/MemberActivationFlow.swift:647-658`、`:480-481` | outbox 寫失敗視同備份失敗：中止啟用、回報錯誤，不進 ④ |
| F12 | 低 | 建立者端過期事件無結局 | ledger `expired` 桶不進 A、不進 decided；成員記錄保留它們並每 30 天重寫 → 幾乎永不真正過期（F2 另一面）；只有成員從此不開 App 才永遠不套用，而那時也無人看 | `FC/StarEventLedger.swift:663-666`；`CloudKitSyncService.swift:1817-1821`（只處理 needsConfirmation） | 建立者對 expired 記 decided＝skipped（給成員一個結局），兩端口徑統一 |
| F13 | 低 | 時鐘 | 裝置時鐘誤設在 2026-01-01 之前：`ExtDay.day` 回 0，成員端 `min(at, now)` 計齡 today−0 巨大 → 全部事件判過期不顯示 | `FC/FamilyRecordExtras.swift:417-421`；`FC/StarEventLedger.swift:612-615` | `ExtDay.day` 對 now < epochStart 時直接視為窗口內 |
| F14 | 低 | 遠端開關 | 從沒讀成功過 AppConfig（重裝、快取清掉）時 `minBuild ?? 0` 不檢查 → 低於 minBuild 的 build 第一輪可能以雙向路線跑（程式註解已標為判讀） | `FC/AppConfigSwitch.swift:146-147` | 沒讀過 AppConfig 時先讀一次再決定路線，或當關閉 |

**混合版本（無新發現，列為判定依據）**：1.16 建立者＋1.17 成員：成員 `effectiveOn` 為假 → `.legacy`（`FC/FamilySyncRoute.swift:42`），記錄器停用（`CloudKitSyncService.swift:1283-1286`），等待期間修改照 1.16 留在本機；建立者升級後第一次 §6 以 firstTime 掃描，等待期間的星星差可保留（正確）。1.17 建立者＋1.16／1.13 成員：快照 wire 版本自 1.8 起都是 v4（`Services/SnapshotSchema.swift:28`），ext* 全在 CKRecord 欄位不在 dataJSON，舊版讀得懂；1.13 收到成員發起的小孩 tombstone 會串聯硬刪，程式只有 24h held 延遲（`FC/AppConfigSwitch.swift:161`），無其他緩解＝規格 §5.5 已知。重裝：deviceTag 來自 Keychain 的 `syncDeviceId`（`CloudKitSyncService.swift:414-430`），重裝後仍同一台，不會誤判成第二台。

##### 2. 1.17.1 新碼判定

| 新碼 | 判定 | 理由 |
|---|---|---|
| 保留星星事件 ③b（`keepLocalStarEvents`／`persistKeepEvents`／④） | **有條件安全** | id 可重現、同 Apple ID 第二台能沿用、④ 失敗下一輪自動補寫都對；條件是「世代不變、不經 kill switch、建立者 90 天內套用」。違反任一條就回到星星遺失（F1、F2、F8），而 runbook 的例行動作正好會觸發 F1 |
| 重試沿用既有事件（Codex 修正） | **有問題** | 防止覆寫家長同意的 +5 是對的，但代價是重試前新賺的星星永久遺失（F3），而且 ③ 失敗與 ④ 失敗兩種重試被同一條規則處理；應區分 |
| `refreshKeptStars` ⑥ | 安全 | 基準限 `ServerBaseline`、時鐘照 canonical、存檔失敗 rollback；沒記 SelfWrittenStars 但下一輪 ⑥a 會補（`CloudKitSyncService.swift:2178-2181`） |
| `PointsService.adjustStars` | **有條件安全** | 先記事件後改值、dCur 夾到 ≥0、`.failed` 不改值、View 端 discard＋rollback 完整；三條路線（成員啟用＝待套用事件、建立者＝自己事件、未啟用＝直接改）皆如文件；問題在 dTot 只增不減的長期漂移（F5）與未啟用時的後續命運（F7） |
| `PreActivationStarRestore.apply` | **有條件安全** | 套用當下重算、任一失敗整批回捲、同一台重按為 no-op、兩份備份依序按只補差額；跨裝置（iPad 匯入＋手機還原）會雙加（F6）；備份清單只列本機檔，建立者裝置拿不到成員備份，只能走「匯入家庭資料」 |

##### 3. 測試缺口（對照 `KidHabitTrackerTests/FamilyCloud/`）

1. `MemberActivationKeepStarsTests`：缺「保留事件尚未套用 → 換世代（§6.5）／kill switch 後重開」的端對端，斷言 K 的去向與兩端星星（F1、F8）。`TwoAppleIDFriendScenarioTests:544` 有 reopen 腳本但沒有 keep 事件。
2. 缺「建立者 90 天不開」：`recalculateLocalStars` 對 K 在第 91 天的顯示值、`expired` 提示、建立者第 120 天開啟後是否套用、成員顯示是否回升（F2、F12）。
3. 缺重試路徑「④ 失敗後新賺星星」的斷言——文件稱已知限制，至少要有測試釘住行為或驗證修法（F3）。
4. 時鐘：既有只測成員時鐘快（`TwoAppleIDFriendScenarioTests:771`、`:853`）；缺「建立者時鐘快 Δ」對 ③ 暫時覆寫與 `isUnexplained` 失效的測試（F4）。
5. `PreActivationStarRestoreTests`：缺建立者路線（adjustStars 當自己事件 → publish → V）、缺「canonical 已含 import 事件後再還原」雙加情境（F6）、缺未啟用成員還原後走 §6.4／§6.5 的結局（F7）。
6. `StarEventRecorderTests` adjustStars：缺連續向上再向下校正的 totalStarsEarned 斷言（F5）。
7. `StarSimulator` 性質測試未涵蓋 `adj:`／keep 事件與 rotate 組合（grep 無 `adjustment(`），建議把 keep 事件與 generation rotate 加進模型，不變式「成員保留的差額最終進 canonical 或有家長可見的結局」。
8. 缺同 Apple ID 兩台建立者「一台校正後關 App」→ §4.8 卡 → ［加進家庭］雙加的測試（F9）。

---

## 第三節：測試缺口與情境矩陣（兩路合併去重）

> 來源：第一路 §3（九點缺口＋情境矩陣）、第二路 §3（八點缺口）。兩路指到同一件事的合併成一項，標明各自出處（「一路 N」＝第一路 §3 第 N 點，「二路 N」＝第二路 §3 第 N 點）與對應的發現編號。測試檔名與行號照原報告。

### 3.1 已有的測試（第一路列出）

`MemberActivationKeepStarsTests`（11 支，含冪等與重試）、`CanonicalWinsTests` 582-608、`TwoAppleIDFriendScenarioTests`（17 支，全部同日連續操作）、`StarSimulatorTests` 2,000 序列。第二路補充：`TwoAppleIDFriendScenarioTests:544` 有 reopen 腳本但沒有 keep 事件；時鐘面只測成員時鐘快（`TwoAppleIDFriendScenarioTests:771`、`:853`）。

### 3.2 缺口（合併後 12 組）

| 組 | 缺什麼 | 出處 | 對應發現 |
|---|---|---|---|
| T1 時間流逝 | 全缺。成員 `bonusSet` 超過 7 天才被建立者讀到；成員記錄 modificationDate 新、事件 `at` >90 天的兩端對照；成員標記 >180 天修剪後復活；記錄 >60 天 `.staleContent` 後 iPad 再開內容回流；卡片 >90 天後［保留］。`StarEventLedgerTests:1224,1244,1347` 只測單端純函式。另外：「建立者 90 天不開」——`recalculateLocalStars` 對 K 在第 91 天的顯示值、`expired` 提示、建立者第 120 天開啟後是否套用、成員顯示是否回升 | 一路 1、二路 2 | B1、M2、M7、M12、M16、F2、F12 |
| T2 換世代／kill switch 帶著未套用事件 | 沒有端對端。「數十筆目前世代一般事件尚未套用時換世代」斷言星星值（`MemberActivationTests:296,333,385` 的素材是已套用或配對扣退）；「保留事件尚未套用 → 換世代（§6.5）／kill switch 後重開」斷言 K 的去向與兩端星星。`StarSimulator` 性質測試也沒有涵蓋 `adj:`／keep 事件與 rotate 組合（grep 無 `adjustment(`），建議把 keep 事件與 generation rotate 加進模型，不變式＝成員保留的差額最終進 canonical 或有家長可見的結局 | 一路 2、二路 1、二路 7 | H1、F1、F8 |
| T3 建立者自刪小孩 | 建立者自刪小孩 → 成員保留 → 建立者合併後的星星值；現有所有刪小孩測試都是成員側 `appendTombstone` | 一路 3 | H2 |
| T4 離開與清除 | 建立者「只清除這台」：`MemberDepartureTests:286` 只釘三條路都呼叫 `clearLocalSyncState`，無 outbox／journal 盤點（功能本身缺） | 一路 4 | H3 |
| T5 容量 | 成員記錄事件累積到 `limitExceeded`；`MemberRecordStoreTests` 無大小測試 | 一路 5 | H4 |
| T6 多成員與單向期間 | 兩位成員各自保留同一任務的星；單向期間成員花掉星再啟用；canonical 時鐘較新時 §6 前已被蓋（應至少有一支釘住現況） | 一路 6 | M11、M10、M9 |
| T7 移除與驗證失敗 | `MemberRouteTests:168` 未斷言 removed 那輪不再合併 canonical；`MemberRouteTests:1314-1395` 只測 deletedByCreator，無 unverified → 刪記錄 → 重做 §6 | 一路 7 | M3、M4 |
| T8 重裝與刪除時鐘 | 重裝後空 store 首輪建立者路線遇成員刪小孩標記；快錶成員 >5 分鐘＋快速撤銷／復原；成員端 held 來回翻轉（`HeldChildDeletionTests` 只驗建立者端） | 一路 8 | M14、M8、M6 |
| T9 啟用重試路徑 | 「④ 失敗後新賺星星」的斷言——文件稱已知限制，至少要有測試釘住行為或驗證修法 | 二路 3 | F3 |
| T10 時鐘（建立者端） | 「建立者時鐘快 Δ」對 ③ 暫時覆寫與 `isUnexplained` 失效的測試 | 二路 4 | F4 |
| T11 校正與還原星星 | `PreActivationStarRestoreTests` 缺建立者路線（adjustStars 當自己事件 → publish → V）、缺「canonical 已含 import 事件後再還原」雙加情境、缺未啟用成員還原後走 §6.4／§6.5 的結局；`StarEventRecorderTests` adjustStars 缺連續向上再向下校正的 `totalStarsEarned` 斷言；缺同 Apple ID 兩台建立者「一台校正後關 App」→ §4.8 卡 →［加進家庭］雙加的測試 | 二路 5、6、8 | F5、F6、F7、F9 |
| T12 實測腳本 | 段 0–10 全在同一天；§2.2 明禁離開／清除／刪除；§8 表「9 移除成員」「11 刪除整個家庭」「12 建立者 Apple ID 上的 1.16」「14 成員第二台」都沒做；`HOTFIX_1.17.1_ANALYSIS.md:82` 的「要實測」未排入 | 一路 9 | L1（§8 第 12 列）；其餘是流程覆蓋缺口，原報告未對應單一發現編號 |

（T1–T11 是單元／情境測試缺口，T12 是實機實測缺口；二路 §3 的八點全部併入上列，一路 §3 的九點全部併入上列。）

### 3.3 建議的情境測試矩陣（第一路，原樣）

用 `FakeFamilyCloudGateway` 注入時鐘，不必實機。

| 軸 | 值 |
|---|---|
| 拓撲 | T1（建立者路線在裝置 A、成員在 B，A 每 N 天才跑一輪）／T2（A 天天跑、B 每 N 天一輪） |
| 建立者缺席天數 N | 1、8（破 7 天暫存器）、61（破 60 天 dataJSON）、91（破 90 天 outbox）、181（破 180 天標記） |
| 成員每日動作 | 核准任務＋全勤、兌換、拒絕兌換、刪範本（連帶指派）、刪小孩、小孩新增 |
| 中途事件 | 無／kill switch＋加 generation／建立者自刪小孩／建立者清除這台／成員時鐘 +6 分鐘 |
| 斷言 | 每個小孩最終 canonical 星星＝使用者動作加總（夾 0 例外）；成員顯示值在每一輪都等於 canonical＋自己未套用事件；每筆刪除有 vault 或決定；無事件靜默消失（expired／skipped／staleBonus 都有提示計數） |

先跑 T1 × N=8 × 全勤、T1 × N=30 × 換世代、兩者 × 建立者自刪小孩這三組，分別對應 B1、H1、H2。

### 3.4 矩陣補充建議（整理時依第二路缺口補上，非原報告內容）

上面矩陣的軸沒有涵蓋第二路指出的幾種情境，實作情境測試時建議把下列值加進對應的軸：

| 軸 | 建議補的值 | 出處 |
|---|---|---|
| 中途事件 | 保留事件 K 尚未套用時換世代／kill switch 後重開；建立者時鐘快 Δ；啟用 ④ 失敗後小孩新賺星星再重試 | 二路 1、3、4（F1、F8、F4、F3） |
| 建立者缺席天數 N | 91 天以上要同時斷言 `expired` 提示與建立者第 120 天開啟後的套用結果 | 二路 2（F2、F12） |
| 成員每日動作 | 校正星星（連續向上再向下）、還原備份星星（含 canonical 已含 import 事件後再還原）；未啟用成員的校正與還原 | 二路 5、6（F5、F6、F7） |
| 拓撲 | 同 Apple ID 兩台建立者，其中一台校正後立刻關 App | 二路 8（F9） |

### 3.5 這份審查沒有涵蓋的

- 兩路都是**唯讀程式碼分析**，沒有實機或模擬器重現；每一條在修之前都應先寫出重現測試，再修。
- 第二路對混合版本（1.16 建立者＋1.17 成員、1.17 建立者＋1.16／1.13 成員）判定為無新發現，依據在第二節第二路原文。1.13 收到成員發起的小孩 tombstone 會串聯硬刪、只有 24 小時 held 延遲這一點，是規格 §5.5 的已知限制。

---

## 第四節：fresh Opus 審查（2026-10-31）

> 合併後（0d9c0d7）由一位 fresh Opus 5.5 唯讀審查本輪改動，原文在 `docs/1.17.1-round2/REVIEW_round2_opus.md`。結論：**可合併、沒有本輪引入的 P1**；P2 四條、既有的重複加星一條（X1）、P3 十二條。下表是處置。

### P2（行為錯誤或修法不完整）

| # | 一句話 | 處置 |
|---|---|---|
| P2-1 | §6.5 從掃描到 ④ 之間，建立者在舊世代卡按［套用］，成員又用舊基準把同一筆折進保留事件 → 重複加星 | 已修（S1，dbb1c05）：按「開始」前重讀家庭記錄，版本變了就重新掃描；要捨棄的項目變了回到清單，只有星星數字變了直接開始 |
| P2-2 | F8 只修一半：開關關閉期間建立者改了同一個小孩的星星，保留中的星星仍會被 LWW 蓋掉，設定頁卻寫「會在重新開啟後補回」 | 改文案（S1，12a739f）：暫停期間不再承諾一定補回，改寫「如果建立家庭的裝置在這段期間也改了同一位小孩的星星，重新開啟時以家庭資料為準」；行為列已知待辦（1.16 既有 LWW 基線，同 M9） |
| P2-3 | E 補（f0ecfb0）把 canonical 星星時鐘往回拉，時鐘不再單調，1.16／1.13 讀端會短暫跟不上 | 已修（S1，5c66c1d）：偏差兩個方向都補一輪；拉回只抵銷量到的偏差、不早於「上一版時鐘 − 偏差」。時鐘修回正常那一輪靠雙向補一輪處理；值沒變的小孩時鐘會留在過去直到下次改值（方向安全：只會讓讀端本機較新的值先保留，不會讓新值被蓋掉） |
| P2-4 | M12 讓天天開 App、只是沒有修改的成員被標「久未同步」，打開也不會消失 | 已修（b1626f2）：成員記錄修改時間超過 30 天，開 App 一輪就原樣重寫一次（內容不動、只更新修改時間），文案維持「打開那台同步一次」 |

### 已知待辦（本輪不修，PR 說明列出）

| # | 一句話 | 位置（行號 0d9c0d7） |
|---|---|---|
| X1 | 既有、非本輪引入：成員裝置閒置超過 120 天後回來，A 已修剪的事件會被建立者再套用一次（I3 的「id 被修剪時年齡一定超過 90 天」前提不成立） | `FC/MemberRecordStore.swift:728-742`；`FC/MemberMergeGate.swift:279`、`:422`；`FC/CreatorPublishPlanner.swift:712`；`SYNC_1.17_SPEC.md:591` → **1.17.2 已處理**（第五節 X1） |
| P3-2 | 成員 outbox 跟著「建立者多久沒合併」線性成長，到 5,000 筆上限時成員裝置加扣星直接失敗（和 H4 同一量級） | `Services/CloudKitSyncService.swift:1321-1324`；`FC/StarEventOutbox.swift:166` → **1.17.2 已處理**（第五節 H4） |
| P3-3 | 窗口外的全勤日不看暫存器；同一天的全勤金額在第一次套用後被調高，δ 會算成整個金額 | `FC/StarEventLedger.swift:1021-1022` → 1.17.2 已處理（第五節） |
| P3-4 | F9 之後建立者路線一律記 `StarSiblingWriters`；只靠私有庫鏡射的兄弟裝置，差異只剩［以家庭資料為準］可選 | `Services/CloudKitSyncService.swift:1649-1655` |
| P3-6 | M15：範本只是停用或 vault 已過期時，復原指派被擋下，提示卻叫家長先復原那個任務 | `FC/RecentDeletions.swift:593-599` → 1.17.2 已處理（第五節） |
| P3-7 | J：開關關閉後 MemberSyncState 仍是 creator，關閉期間「只清除這台」會多問一次確認；註解「開關關閉時恆為 false」不正確 | `Views/Parent/SettingsView.swift:1393-1407` → 1.17.2 已處理（第五節） |
| P3-8 | F6 只擋同一台同一份備份；熱修前 iPad 用 `import:` 匯入、還沒發布時手機再還原仍會加兩次；`restoredEventIds` 是全域 key、永不清 | `FC/PreActivationStarRestore.swift:108-125` → 1.17.2 已處理（第五節） |
| P3-11 | L5 算的是 committed 全部（含已套用、還沒 prune 的），筆數偏多 | `Views/Launch/FamilyDeletedView.swift:244-249` → 1.17.2 已處理（第五節） |

### 本輪已處理的 P3

- P3-9（040aff0 合併時拿掉的 `acknowledgeExpiredStarEvents()` 接線斷言）、P3-10（截圖假資料改設 D 的新提示）：b1626f2。
- P3-12（文件）：規格「清空 outbox」與「成員端 90 天過期」改成 C／D 之後的行為、本檔處置欄改成實際狀態、SUBMISSION 1.17.1 的測試數字、What's New 第二輪草稿補 F9 與 M12：與本節同一個文件 commit。
- P3-1（outbox 的 expired 桶裡有了結局的事件一起清，A 修剪後不會被重送）：S1，f798e2b。
- P3-5（離開家庭、只清除這台、刪除整個家庭時一併清掉建立者量到的時鐘偏差）：S1，892a3f0。

---

## 五、1.17.2 另案處置（2026-10-31，分支 `fix/1.17.2-sync-followups`，疊在 PR #9 之上）

設計正本 `docs/1.17.2/DESIGN_sync_followups.md`，實作報告 `docs/1.17.2/IMPL_REPORT_1.17.2_A.md`、`_B.md`、`_low.md`，審查報告 `docs/1.17.2/REVIEW_1.17.2_opus.md`。

| # | 處置 | commit |
|---|---|---|
| X1 | 建立者修剪 A／已決定時保留仍在 active 成員記錄上的 id（讀不全整輪不剪，診斷 `pins=suspend`）；成員 outbox 記 `upAt`，上傳 >90 天、記錄上與 A 都沒有就當兄弟已處理；新版建立者用鏡像補回舊版剪掉的 id。規格 §4.4 I3 改寫 | `5b786c4` `b628adc` `1153480` `d983b4e` |
| H4＋P3-2 | 成員記錄上傳視窗（已在記錄上的全帶、新的由舊到新補到 512 KB／整筆 900 KB；只在成員路線，§6 啟用照舊整批）；outbox 熱檔／封存檔兩層、上限 50,000 可注入；建立者批次讀整批太大改逐筆。實測每筆事件 282 B | `6bc5fd6` `03b4f78` `df0d6ac` `d08e797` |
| 6b | 刪除紀錄 vaultRef 指向別台或沒有 → 當鏡射來的刪除，續帶到紀錄 30 天；只改兩處 `recognized:`，四支既有測試斷言未改。規格 §4.7、§5.3 改寫 | `b59e33d` `18c6640` |
| L4 後半 | 偵測器拿 canonical 與合併鏈，preRound ∪ canonical 找實體、時鐘取最大，`locallyDeleted` 例外；vault 切片 fallback 到 canonical。規格 §3.2 (h) 改寫。前半（vault 寫入失敗中止）1.17.1 已做 | `a3e890a` `8e7beab` `dec6967` `ab3dbfd` |
| P3-3 | 窗口外全勤日暫存器有那一格就照常扣、不寫回 | `a58dcf5` |
| P3-6 | 只在範本有刪除標記且 vault 還有才擋；其他情況給做得到的提示 | `ff046c8` |
| P3-7 | `isCreatorRoute` 加 activated；成員分支刻意不加，只改註解 | `787ffd0` `993f893` |
| P3-8 | 離開／清除／刪除家庭時清 `restoredEventIds`；跨裝置雙按仍靠提示 | `f96811b` |
| P3-11 | 有鏡像扣掉已套用，成員端一律「最多 N 筆」 | `b87fa34` |
| 殘留 | 混版本（舊建立者照舊修剪、丟暫存、只看 preRound；舊成員不記 upAt）、A 8,000 筆上限限制積壓消化、H4-4 永無結局事件、§6 啟用不套視窗、降版只讀熱檔、L4 衝突重試 journal 殘留、6b 鏡像補回。詳見設計第 7 節與 PR 說明 | — |

---

## 六、1.17.3 另案二處置（2026-10-31，分支 `fix/1.17.3-sync-followups-2`，接在 PR #10 之後）

設計正本 `docs/1.17.3/DESIGN_sync_followups_2.md`，實作報告 `docs/1.17.3/IMPL_REPORT_1.17.3_A.md`、`_B.md`、`_low.md`，審查報告 `docs/1.17.3/REVIEW_1.17.3_opus.md`。來源編號是 `docs/1.17.2/REVIEW_1.17.2_opus.md` 的 P2-1 與 P3。

| 來源 | 處置 | commit |
|---|---|---|
| P2-1（根本修法） | 兄弟成員裝置離開時，記錄上 activation 還有別台代號就只用條件寫入摘掉自己的代號、清 dataJSON／contentHash，不清事件、不改 state、不刪記錄；最後一台才告別＋刪除。離線佇列記「摘代號」、清理時重讀記錄再判；重新加入同一家庭時跳過並在寫入成功後撤掉。隱私頁三語改寫。同時消除 §6 誤捨棄內容、佇列誤刪兄弟記錄、已送出事件被清三個副作用。殘留：舊版（1.17.0–1.17.2）離開仍整筆刪；消失裝置的代號留成 idle 孤兒 | `168f7f4` `1ce1b77` `a2fb259` `9780329` `f906a2f` |
| P3-1（§6 啟用不開視窗） | 啟用寫入也套上傳視窗；`dropped` 用完整集合算、只刪規則捨棄的；捨棄標記的舊世代扣星與配對強制帶上；§6 不記 upAt | `c665dee` |
| P3-4（永無結局事件 H4-4） | 3a 建立者六條件＋墓碑 ≥ 90 天才把 held 成員事件記 skipped 結案（與 A 同次條件寫入，放在刪除紀錄合併修剪之後）；3b 成員視窗替新事件保留 32 KB（內容沒延後時整筆把內容算進去再留 4 KB）；3c 略過提示不算本機已不在的小孩。殘留：3a 不可逆、只在新版建立者生效；malformed 與沒人處理的舊世代確認卡不自動結案 | `191d6d3` `f2f0abb` `8d60ce3` `67ad8fd` |
| P3-2（`.suspend` 長期成立） | 待讀清單依本機上次嘗試時間輪流（兩輪讀遍 40 位，順便修掉 20 位以上時常更新成員永遠排不進前 20 的餓死）；本機記住每位 active 成員上次讀到的 id 當保留集合；從沒讀到過且連續 30 天讀不到才 lapsed 不再擋修剪；診斷 `pins=suspend(unread|no-identity)`／`memory:<n>`／`lapsed:<n>`。殘留：記憶空窗（上次讀到之後寫上、同 id 從別處套用、再連續讀不到 120 天） | `288af84` `e6a6b29` `1f5bc3d` |
| P3-6 | 視窗延後的事件反映在上傳狀態：「已送出一批，還有 N 筆在這台排隊」 | `0d69e64` |
| P3-9 | 舊版 expired 事件搬回 committed、記錄上已有的補記 upAt | `d321756` |
| P3-8 | 重新允許轉回 active 時把移出前超出接受窗口的舊事件記成略過 | `e417b74` |
| P3-7 副作用 | 關閉期間「只清除這台」恢復盤點 journal（outbox 仍只在雙向啟用時算）；關閉期間確認框改說要等雙向同步恢復 | `47a3044` `1e8b1f4` |
| 規格 | §2.4、§3.1、§3.2 步驟 3a、§3.5、§4.4 I3、§4.5、I5、§6.2、§6.5、§9 F1/F2/F13/F14 | `70409f3` `951aecd` `2855a9d` |
| 骨架 | G11 離開與清佇列、G12 兄弟各自代號、G13 addKid、G14 只推一個小孩的刪除時間（含成員記錄內容裡的墓碑）、G15 直接種 active 成員、G16 ageMirror 推 PinState | `168f7f4` `bb4157a` `9a5e691` `1f5bc3d` |
| fresh Opus 審查（`docs/1.17.3/REVIEW_1.17.3_opus.md`，0 P1／1 P2／6 P3） | P2-A 衝突重試以重讀到的 activation 為底（`5baba0c`）；P3-2 3a 第七個條件（`ddbbb39`）；P3-4 審核說明（`b1889bd`）；P3-5 H4-4 積壓變體（`a9bd2e6`）；P3-3、P3-6 只寫說明與殘留（`f36f0bc`、`666828c`）；P3-1 列殘留 | 見左 |
