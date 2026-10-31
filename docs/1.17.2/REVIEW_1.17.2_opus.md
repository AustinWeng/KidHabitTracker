<!-- 1.17.2 同步另案的 fresh Opus 5.5 唯讀審查（2026-10-31，範圍 5ca1dea..3d64ed8）。原檔在該 session 的暫存區，此為入 repo 的副本。P1-1 的修正與 P3 處置見 SYNC_REVIEW_2026-10-30.md 第五節與 PR #10 說明。 -->

結論：有阻擋級要先修——P1 一條（觸發面窄，修法一行加一支測試），其餘是 P2 一條、P3 九條；修完 P1 即可合併，P2 可列已知待辦但規格 §4.4 I3 的說法要改。

審查範圍：worktree `scratchpad/kht-fu`，`git diff 5ca1dea..3d64ed8`（40 檔，+3,513／−216）。行號以 3d64ed8 為準。只讀；沒有跑 xcodebuild 或測試。全量結果採用指揮官補給的數字（1,702 個、1,701 過、1 略過、0 失敗），所以下面每條的「測試」欄寫的是缺哪支測試，或哪支既有測試被改寬。

縮寫：`SVC`＝`KidHabitTracker/Services/CloudKitSyncService.swift`，`FC/`＝`KidHabitTracker/Services/FamilyCloud/`，`規格`＝`SYNC_1.17_SPEC.md`。

---

## 發現

### P1-1　兄弟裝置「離開／只清除這台」只寫了告別、沒刪掉記錄時，upAt 規則會把還沒套用的事件丟掉（F2）

- **等級**：P1（會掉星星；觸發面窄）
- **位置**：`SVC:2180-2190`（`pruneSiblingResolvedMemberOutbox`），呼叫點在 `SVC:1461`；`FC/MemberRecordStore.swift:1068-1078`（告別寫入）；`FC/MemberOutboxNotices.swift:42-53`（規則的前提）
- **問題**：C2 成立的前提是「記錄上的事件只會因為有了結局而消失」，但告別寫入破壞了這個前提。B2 走 `retire(.leaving)` 時，告別寫入會清掉 `starEventsJSON`，卻**保留 `activation`**：`clearedFields` 只列了 dataJSON、contentHash、starEventsJSON，`saveMemberRecord` 是套在快取的 base 上寫的。接著刪除如果失敗（要排進重試佇列），或剛好在兩個 await 之間被殺，記錄就以 `left` 狀態留在伺服器上。B1 再開 App 時：
  1. `locateMine` 拿到 `.mine(left 記錄)`，這一路沒有任何地方判斷 `left`。
  2. activation 裡仍有 B1 的代號，所以 §6 閘門照樣通過。
  3. 這時 `recordedIds` 是空的，所有「上傳超過 90 天、還不在 A／已決定」的事件都被當成兄弟裝置處理過，從 outbox 移除；顯示值同時少掉這些星星。

  在 T1 拓撲（建立者久未開）裡，或事件卡在 held、needsConfirmation、refusedAtCapacity 超過 90 天時，這些事件其實**還沒有結局**，結果就是遺失。B1 不必閒置，只要 B2 留下 left 記錄、B1 跑一輪就會發生。設計第 1 節 (g) 說「重建記錄 → deviceTag 不在新的 activation → 走不到」，但 left 記錄並沒有被重建，這個推論不涵蓋它。修法前 B1 會把這些事件聯集回記錄，所以這是本輪新增的遺失路徑。
- **測試**：缺一支情境或單元測試：記錄是 `state=left`、沒有事件、activation 仍含這台的代號時，上傳超過 90 天、還沒有結局的事件要**留在 outbox**，並照常重新送上記錄。
- **建議修法**：`pruneSiblingResolvedMemberOutbox` 只在 `existing.state` 是 active 或 idle 時才套規則，遇到 `left`（或任何不是這兩種的狀態）一律不做。規格 §3.1 6b 與 F2 補一句「記錄是 left 時不套」。

### P2-1　共用成員記錄被兄弟裝置刪掉之後，閒置的另一台經 §6 重新啟用，會把已套用、A 又已修剪的事件重送（X1 的另一條路）；規格 I3 改寫成「只有兩條路」，說得太滿

- **等級**：P2（重複加星，但不是這一輪引入，也沒有變嚴重；降一級的理由是殘留沒有列出、規格的說法與實際不符）
- **位置**：`FC/MemberRecordStore.swift:1079-1080`（`retire` 刪掉同一個 Apple ID 共用的記錄）；`FC/CreatorEventPins.swift:58-60`（missing 照樣 `.keep`，記錄不在就沒有東西可保留）；`FC/MemberActivationFlow.swift:857-858`、`:238-256`（§6 的 `ownOutboxEvents` 加上 `activationEvents` 只過濾 A／已決定）；`規格:605`
- **問題**：
  1. B1 送出 e，建立者套用 e。
  2. B2 看到 e 已在 A，把它從記錄上拿掉，之後 B2「只清除這台」，告別並成功刪除共用記錄。
  3. 記錄不在了，C1 沒有東西可保留，A 在第 121 天把 e 剪掉。
  4. B1（閒置超過 120 天）回來，`existing == nil`：upAt 規則被 guard 擋掉，而且在這裡套也不安全（見 P1-1）。B1 需要 §6 重新檢視，`activationEvents` 把 outbox 裡的 e 重新寫上記錄，建立者第二次套用。

  規格 `:605` 現在寫「事件要再次被送到建立者面前只有兩條路」，這條第三條路沒有寫進去。
- **測試**：沒有任何測試涵蓋「兄弟裝置離開、刪掉共用記錄」之後另一台的行為。這不是被改寬的測試，是缺口。
- **建議修法**：這一輪先在規格 §4.4 I3 與 §9 F1 列成殘留，並修正「只有兩條路」的說法。根本修法另案處理：成員「離開／只清除這台」時，如果 `activation.reviewedByDevice` 裡還有別台，只移除自己的代號，不清空、也不刪除共用記錄。P1-1 的 left 記錄也是同一個根因。

### P3-1　§6 啟用不套上傳視窗：積壓約 3,500 筆以上時，啟用寫入一定 too-large，這台會永遠停在「等檢視」

- **位置**：`FC/MemberActivationFlow.swift:777-806`；`規格:264`（§2.4 只寫了「照舊整批寫」）
- **問題**：`plan` 不開視窗，§6 的記錄又不帶 dataJSON，所以要超過約 3,500 筆才會超過 1 MB。超過時丟 `recordWriteFailed("too-large")`，畫面變成 `.failed`；記錄器照樣在記事件（`keepsRecordingWhileAwaitingRecord`），積壓只會越來越大，每次重試都失敗。資料不會掉（`dropped` 只在寫入成功後才算），但這台永遠傳不上去。A 的報告說和 1.17.1 相同，這點成立，但規格 F13 現在寫「成員記錄有上傳視窗，正常情況碰不到」，沒有把 §6 這個例外寫進去。
- **測試**：沒有 §6 加上 G4（1 MB 上限）的測試。
- **建議修法**：§6 也開視窗，但 `dropped` 改用 `activationEvents` 的完整結果來扣（被延後的不算捨棄），⑥ 的 `refreshKeptStars` 一樣比完整集合。這一輪不改的話，至少在 F13 的殘留補上這一句。

### P3-2　`.suspend` 長期成立的後果沒有寫進規格 §9

- **位置**：`FC/CreatorEventPins.swift:51-62`；`規格:605`（只寫了「整輪不修剪」）、`規格:1132`
- **問題**：active 成員超過 20 位時（`maxFetchTargets`，名單上限是 40），或某位 active 成員的讀取一直失敗時，A 永遠不修剪。大約一年後會碰到 8,000 筆上限，之後全家的新事件都變成 refusedAtCapacity。這些事件留在記錄上把視窗佔滿，等於全家的星星同步永久停住。畫面上只有同步實驗室看得到 `pins=suspend`。A 的報告第 7 節第 4 點列了這件事，但規格 §9 沒有。
- **測試**：這是殘留，不需要補測試；`pins=suspend` 的診斷字串也沒有測試釘住。
- **建議修法**：在 §9（F1 或 F13）列成殘留。可選：`.suspend` 連續 N 天時，在建立者狀態卡出一句提示。

### P3-3　降版的說明不準：被視窗延後、只在封存檔裡的事件，降版之後會遺失，不是「記錄上的那一份還在」

- **位置**：`規格:1121`（F2 緩解欄的殘留）；`FC/StarEventOutbox.swift:20-31`
- **問題**：
  - 封存檔裡有一部分 committed 事件**從沒上傳過**，它們被視窗延後了。舊 build 只讀熱檔，看不到它們，也就永遠不會送出；顯示值同時變少。
  - 降版期間如果做了「離開／只清除這台」，舊 build 只會刪熱檔，封存檔成了孤兒。之後升版、再用同一個代碼加入時，這些舊事件會被讀回來重送。
  - 兩件事都只有 TestFlight 降版才會遇到。
- **測試**：只是文件問題。
- **建議修法**：F2 的殘留改成「降版 build 看不到封存檔：已上傳的仍在記錄上，被視窗延後的那部分會遺失；降版期間清除會留下孤兒封存檔」。

### P3-4　永遠沒有結局的事件累積到 512 KB 以上時，同一個 Apple ID 的新事件全部送不出去；比 1.17.1 早卡住

- **位置**：`FC/MemberRecordStore.swift:854-899`（`uploadWindow`：記錄上已有的一律帶上、超過預算就 break）、`:929-937`（`unchanged` 比的是視窗之後的 id）；`規格:1121`
- **問題**：例如指向已永久刪除小孩的 held 事件，記錄每 30 天會重寫，所以它們永遠不會過期，一直佔著視窗。超過 `uploadEventBytesCap` 之後，每一輪都是 noChange，新事件從此只留在本機。1.17.1 要到整筆 1 MB 才卡住，現在 512 KB 的事件就卡住了。規格把 H4-4 的殘留寫成「大小由視窗框住」，沒有說會擋住新事件。
- **測試**：缺一支「記錄上有約 1,800 筆 held（小孩已刪）事件、outbox 有新事件」的單元測試，用來釘住目前的行為（或修法後的行為）。
- **建議修法**：殘留補一句「會擋住同一個 Apple ID 的新事件」。可選：視窗至少替新事件保留一小段預算（例如 32 KB），記錄上已有的事件超過預算時照樣全部帶上，但新事件也能前進。

### P3-5　缺測試：被視窗延後、沒送上記錄的事件不可以記到 upAt

- **位置**：`SVC:1555-1558`（`markUploaded` 取的是 `saved` 或 `existing` 上的事件）
- **問題**：目前的實作是對的，只標記真的在記錄上的 id。但 upAt 正是「90 天後可以丟」的開關：之後只要有人把它改成標記整個 outbox，從沒上傳過的事件 90 天後就會被丟掉（F2），現有測試抓不到。`testUploadedOutboxEventsRememberTheirFirstUploadTime` 只有兩筆事件，視窗沒有發揮作用。
- **測試**：補一支 MemberRouteTests：outbox 塞超過一窗的事件，寫入後斷言**只有**記錄上的那幾筆有 `upAt`，延後的那些是 nil。
- **建議修法**：只補測試。

### P3-6　視窗滿而 noChange 時，上傳狀態顯示「已是最新」，但 outbox 裡還有沒送出的事件

- **位置**：`SVC:1545`
- **問題**：`saved == nil` 時一律設成 `.upToDate`。以前 noChange 代表事件全部都在記錄上，現在可能只是視窗滿了。視窗會滿多半是因為建立者久未開，`memberCreatorQuiet` 大致會說明情況；但建立者有開、卻卡在 P3-4 那種情況時，畫面會誤導。
- **測試**：沒有。
- **建議修法**：如果完整事件裡有 id 不在記錄上，就設成 `.submittedWaitingForMerge`，或另外加一個「還有 N 筆排隊」的狀態。

### P3-7　P3-7 加了 `activated` 之後，開關關閉期間（或第一次發布成功之前）「只清除這台」不再盤點還沒發布的刪除紀錄

- **位置**：`FC/MemberDeparture.swift:66-69`；`KidHabitTracker/Views/Parent/SettingsView.swift:1415-1417`
- **問題**：`creatorReadiness` 會同時算 outbox 與 `PendingPublishJournal`。state-only 發布不會發布 journal，所以開關關閉時，journal 裡那幾筆刪除紀錄確實發不出去，現在會在沒有任何確認的情況下，連同 vault 一起被清掉。低風險報告只分析了星星事件那一半。
- **測試**：`testIsCreatorRouteIsFalseWhileTheSwitchIsOffSoClearingDoesNotAskAgain` 沒有涵蓋 journal。
- **建議修法**：`isCreatorRoute` 為 false 時仍讀一次 journal 筆數；有筆數就照舊問。或者在報告與規格裡註明這是刻意的取捨。

### P3-8　家長先移出、超過 120 天後又重新允許的成員，閒置裝置回來會重送已套用的事件

- **位置**：`FC/CreatorEventPins.swift:51`（只保留 active）
- **問題**：移出期間這位成員的記錄不保留，A 照天數修剪。如果他的裝置在移出與重新允許期間一直沒開（所以沒有走 `retire` 清掉 outbox），重新允許之後一開 App，outbox 的事件就會重送。這和 X1 同類，觸發面極窄。
- **測試**：沒有。
- **建議修法**：列成殘留即可。

### P3-9　舊版留下的 `expired` 事件沒有 upAt，X1-b 對它們仍然成立

- **位置**：`FC/StarEventOutbox.swift:344-355`（`markUploaded` 只處理 `events`）；`SVC:1464-1470`（目前世代的 `expired` 照樣送出）
- **問題**：1.17.0／1.17.1 第一輪的成員端曾把事件移進 `expired`（`[StarEvent]`，沒有地方放 upAt）。這些事件如果已經被兄弟裝置處理、A 又剪掉了，閒置的那一台回來仍會重送。數量有限，只有舊版留下的才有。
- **測試**：沒有。
- **建議修法**：列成殘留。或者升版第一輪把目前世代的 `expired` 搬回 `events`，讓它們也能記 upAt。

### P3-10　規格 §9 或 PR 已知待辦的缺漏（彙總）

設計第 7 節的五項都已經出現在規格裡（I3、§5.3、§3.2 (h)、F2、F13），沒有缺。下面這些是三份報告、或這次審查找到、但規格 §9 還沒有的：

1. P1-1、P2-1：兄弟裝置離開對共用記錄的影響。
2. P3-1：§6 不開視窗的後果。
3. P3-2：`.suspend` 長期成立的後果。
4. P3-3：降版遺失與孤兒封存檔。
5. P3-4：未決事件擋住新事件。
6. B 報告殘留第 4 點：L4 會讓刪除紀錄與橫幅變多（都是真刪除），規格 §3.2 (h) 沒有提。
7. 低風險報告的殘留（可以只放 PR 已知待辦）：
   - P3-8 跨裝置雙按還原、可能補星兩次（目前只寫在程式註解）。
   - P3-7「重新打開時 ext 剛好遺失、第一輪又寫入失敗」的邊角。
   - P3-6「指派比範本早、分開的另一輪被刪時，『指派會一起回來』的文案不成立」。
   - P3-3 剩下的邊角：格子被後一次發布剪掉後才到的全勤，δ 會多算。程式註解有寫，規格 `:550` 沒有。
8. 規格 §4.4 I3 的保留集合說明漏了「needsUpgrade 的 active 記錄，從記錄直接解出 id 補進來」，A 報告第 4 節第 3 點有寫。

---

## 看過、沒有問題的項目（覆蓋範圍）

### X1 C1（`FC/CreatorEventPins.swift:48-70`、`FC/FamilyRecordExtras.swift:242-251`、`:505-510`、`:580-586`、`FC/CreatorPublishPlanner.swift:751`）

- **`.suspend` 的條件涵蓋讀不到的每一種結果**：沒排進這一輪讀取（含 active 超過 20 位）、被略過（含 H4-3 單筆過大）、三個桶子都不在、`identityUnknown`，都會 `.suspend`。`missing` 照樣 `.keep` 是對的：記錄不在，就沒有事件可保留。
- **pending、removed、身分不符不會灌進 A**：它們在 `evaluate` 就被 `.skip`，不會進 `plan.candidates`。needsUpgrade 那條另外解 id 時也限定 active 名單、而且身分已經驗過，pending 灌不進 A。
- **保留集合沒有漏**：staleContent、alreadyAbsorbed、noContent、舊世代的事件都還在候選裡；`stoppedEarly` 的那一輪不會發布。
- **名單與批次讀的對應**：衝突重試時名單會換新、批次讀結果沿用第一次。這時如果多了沒讀過的 active 成員，會落到 `.suspend`（保守的方向）。
- **只有一個修剪點**：`prune` 只在 `CreatorPublishPlanner.swift:751` 呼叫；state-only 發布不剪 A，所以 X1 不會從那條路回來。
- **容量階梯**：縮短保留期那一階同樣會保留 pinned 的 id。
- **診斷**：`noteCreatorRound` 重算一次 pins，用的名單、批次讀、plan 都是同一份。

### X1 C2（`SVC:1455-1461`、`:1549-1558`、`:2180-2190`；`FC/MemberOutboxNotices.swift:42-72`）

- 五個條件（committed、有 upAt、超過 90 天、不在記錄上、不在 A／已決定）缺一不可，`isBeforeEpoch` 時回空集合。
- 記錄上有任何一筆事件解不開，這一輪就不套規則。
- **A 的偏離「沒寫時用 `existing` 補記 upAt」不會讓 upAt 變早**：`existing` 上的事件最晚在 `existing.modificationDate` 時已經在伺服器上，所以補記的 upAt 一定不早於真正第一次出現的時間，只會讓規則晚觸發。規則的正確性本來就不依賴 upAt 的精確值，只依賴「記錄上消失＝有結局」，這個前提的例外就是 P1-1。
- 寫入失敗（throw）時直接 return，不會補記。`appendPending` 重寫同一個 id 時會保留 upAt；`merged` 取兩份中最早的 upAt。

### X1 C3（`FC/CreatorEventPins.swift:79-95`、`FC/CreatorPublishPlanner.swift:624-626`、`:648-653`、`:668-669`、`:677-678`）

- 只補三種條件同時成立的 id：在保留集合裡、這一輪記錄上的 A／已決定已經沒有、鏡像的 epoch 和這一輪相同。
- 補回的那一份同時餵給 ledger、§4.8 的比對、決定記帳與寫出去的 ext。
- 鏡像只記成功寫出去過的 A，所以方向安全；也不會把真正已經過期的 id 補回來，因為不在記錄上的 id 本來就不在保留集合裡。

### H4-1（`FC/MemberRecordStore.swift:784-806`、`:825-922`）

- 記錄上已有的事件與它們的配對無條件帶上。新事件依 `at` 排序、配對同進，超過預算就 break，不跳著塞比較小的。
- idle 判定看的是完整事件；`unchanged` 比的是視窗之後的 id，視窗滿時是 noChange，不會每輪重寫。
- 30 天強制重寫沿用記錄上那一份；衝突重試時視窗會重算。
- `deferContent` 清掉 dataJSON 是安全的：1.17.0 起建立者對沒有 dataJSON 的記錄就走 `.eventsOnly(.noContent)`（`8522df1` 已經有這條），不會前進 absorbedTag，成員也不會被判成 idle。`content-deferred` 不會變成畫面文字（`MemberRecordProblem` 回 nil）。
- A 的偏離 #2（延後內容時多算最舊的那一組，避免新事件餓死）推得通。
- 只有成員路線開視窗是對的：§6 的 `dropped` 會把沒寫上去的當成捨棄，見 `FC/MemberActivationFlow.swift:805`。
- `MemberWriteInputs` 只有兩處建構點，不會有別的路徑漏開視窗。

### H4-2（`FC/StarEventOutbox.swift` 全檔）

- **兩個呼叫點的順序**：成員路線在 prune 之後、建立者路線在 expire 之後各 consolidate 一次，都在 `@MainActor` 上同步執行，記錄器的 append／commit 也在 MainActor，不會交錯造成覆寫遺失。
- **consolidate 的寫入順序**：先寫封存檔、再寫熱檔。兩個時點被殺（封存檔寫完、熱檔還沒寫；或任何一個檔寫到一半）都不會遺失，也不會重複。
- **合併讀取的優先規則**：同一個 id 時 committed 勝 pending，兩邊都是 committed 取熱檔那份，upAt 取最早的。
- **各操作碰哪個檔**：`discard`、`dropPending`、`appendPending`、`commit` 只碰熱檔；封存檔裡永遠不會有 pending。`remove`、`expire`、`markUploaded`、`clear` 都跨兩個檔；`clear` 先刪封存檔。
- **容量**：判斷用熱檔筆數加 `archivedCount`，這個值在 `updateBoth` 與 `consolidate` 都會校正。
- **升級與壞檔**：舊版單檔就是熱檔；壞檔改名留證也涵蓋封存檔。
- **兩個檔都會被清**：產品碼沒有任何地方直接讀寫 `<code>.json`；其他本機檔名（`.creator.json`、`.deletions.json`、`PreActivationBackup/`）都不會撞名，清除路徑全部走 `outbox.clear`。
- `StarEventRecorder.pendingEvents()`、建立者的 `creatorOutbox`、離開前盤點、L5、啟用流程讀的都是合併後的結果。

### H4-3（`FC/MemberRecordStore.swift:1305-1354`）

- 只在整批過大、而且這一批不只一筆時才逐筆讀。
- 單筆又過大只略過那一位；其他錯誤會把 `batch[offset...]` 加上之後的批次全部歸為略過，索引正確。
- 結果照樣歸進 found、missing、skipped 三個桶子。

### 6b（`FC/CreatorPublishPlanner.swift:500-506`、`:742-746`、`:826-834`）

- 只看 profile 種類的刪除紀錄。vaultRef 缺少或解不開時算「別台」，方向是多續帶。
- 兩個呼叫點各自讓 `recognized` 與 `carryable` 用同一份紀錄：建立者路線是已合併 journal、已修剪過的 `extras.deletionLog`；state-only 發布是共用的 `deletionLog` 變數。
- `context.deviceIdentifier` 和寫 vaultRef 時用的是同一個來源。
- 四支釘住 6b 的既有測試只改了說明文字，斷言沒變。

### L4 後半（`FC/CreatorDeletionDetector.swift:124-155`、`:198-237`、`:239-244`；`FC/DeletionVault.swift:259-279`；`FC/MemberMergeGate.swift:50-95`；`SVC:1766-1781`）

- 時鐘取三者最大值，日記只算在 preRound 那一份；`plan.chain[0]` 一定是 canonical，因為 `snapshot` 不是 optional。
- `locallyDeleted` 例外只在本機的標記本來就殺得掉實體時才略過，不會漏掉真刪除；本機標記比較舊時照常偵測。
- vault 的後備切片和 `entityClock` 對七種實體的查找完全對稱，所以「每輪中止」的死結不會出現；呼叫點也一定帶 `fallback:`。
- `NoOpDeletionDetector` 與舊簽名的 extension 都正確，原始碼比對的測試照樣過。

### 低風險五項

- **P3-3**：成員顯示值與建立者用的是同一份暫存器。
- **P3-6**：判斷表合理，暫存在不在由 vault 實際讀不讀得開決定。
- **P3-7**：只影響建立者分支；journal 的缺口見 P3-7 那條發現。
- **P3-8**：三條清除路徑都會經過 `clearLocalSyncState`。
- **P3-11**：建立者鏡像和 outbox 在同一個目錄，成員裝置一律顯示「最多 N 筆」。

### 合併縫

- 下面四個檔被兩條以上的分支改到，逐段比對過語意，各段都不相鄰、也沒有互相覆蓋：
  - `SVC`：A 的成員路線與建立者路線、B 的覆寫與偵測器參數。
  - `CreatorPublishPlanner.swift`：A 的 C3 與修剪、B 的 recognized。
  - `TimeTravelHarness.swift`：A 的 advance 與 age 系列、B 的 deviceId、switchTo、makeDevice、seed。
  - `SYNC_1.17_SPEC.md`。
- B 提到的三處過時註解已經在 ae642ef 改掉。
- 讀伺服器的工具 `bulkServerApplied` 和 `serverApplied` 並存，沒有撞名。
- pbxproj：新增的 8 個測試側檔案加上 `CreatorEventPins.swift`，每個檔正好一個 PBXBuildFile 和一個 Sources 條目，沒有重複。
- `deviceIdentifierOverride` 的宣告與使用都包在 `#if DEBUG` 裡。

### 相容性紅線

- 沒動 CloudKit schema、AppConfig、`FamilySnapshotData`（`SnapshotSchema.swift` 不在 diff 裡）。
- 成員記錄的 JSON 與 ext 的二進位格式不變。
- outbox 的 `up`、`archivedCount` 都是 optional，舊 build 會忽略。
- 1.17.0／1.17.1 建立者讀到較少事件、或沒有 dataJSON 的 active 記錄都能正常處理。

### 改掉的既有測試（都沒有放寬保護）

- `StarEventRecorderTests.testCapacityRefusesNewEventsInsteadOfDroppingOld`：改成注入上限 10，語意不變；預設值 50,000 另外由 `StarEventOutboxTierTests` 釘住。
- `StarEventLedgerTests`、`CreatorRouteTests`、`HeldChildDeletionTests`：只改說明文字。
- `MemberDepartureTests.testFamilyDeletedPageCountsUnmergedStarEvents`：刻意反轉成「最多 N 筆」，「0 筆不顯示」與「代碼空回 0」都還在。

### 骨架可信度

- **G1／G2**：天數以真實的現在為錨、跨過整天才推；建立者鏡像與 upAt 一起推；兩個 outbox 檔分開推，不會把封存檔複製進熱檔。
- **G6**：測試結束時一定清掉覆寫。
- **G8**：`deleteTemplateOnMember` 與 `TaskManagementView.deleteTemplates` 逐行一致。
- **「修前紅」量的是產品行為**：X1-a 是 A 修剪之後重送；X1-b 是兄弟裝置重送；H4 是 G4（真實的 1 MB 上限）擋下寫入；P3-2 是 outbox 上限 5,000；6b 是 C2 丟掉暫存；L4a 是 C2 那一輪讀不到成員，這在真實世界會發生；L4b 是漏記。
- 骨架與真實世界不同的兩處：
  - 成員兄弟裝置共用同一個識別碼（G6 預設 nil）。
  - `ageServer` 刻意不推刪除紀錄、名單、全勤暫存器的時間。

  目前的劇本都不靠這兩處，但之後寫「跨天的雙建立者」或「跨天的刪除」情境時要先補。

### 效能（不是阻擋）

積壓大時，每一輪會在 MainActor 上多次讀封存檔：remove、consolidate、各種讀取都會讀一次，`markUploaded` 每一輪還會重寫一次封存檔。5,000 筆左右（約 1.5 MB）不是問題；要到數萬筆才值得改成一次讀檔、多個動作共用。
