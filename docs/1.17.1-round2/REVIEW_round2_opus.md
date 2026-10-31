<!-- 1.17.1 第二輪 fresh Opus 審查報告（合併後 0d9c0d7：可合併、無本輪引入的 P1；P2 四條、X1、P3 十二條）。由審查 agent 在 2026-10-31 寫成，原檔在該 session 的暫存區，此為入 repo 的副本；處置見 `SYNC_REVIEW_2026-10-30.md` 第四節。行號以 0d9c0d7 為準。 -->

結論：可合併——本輪改動（`git diff 60a2566..ac95f7f`，加上只放文件的 0d9c0d7）沒有找到本輪引入的 P1；有 4 條 P2，建議送審前修好，或在 PR 說明的已知待辦裡寫明。另外找到 1 條既有的重複加星問題（X1，60a2566 就有、不是本輪造成），建議另開一案或列進已知待辦。

審查方式：只讀程式，沒有改檔、沒有跑 xcodebuild。行號是 HEAD 0d9c0d7 的行號。路徑省略 `KidHabitTracker/`，`FC/`＝`Services/FamilyCloud/`。測試結果用指揮官給的數字：全量 1,616 個，1,615 個通過、1 個略過、0 個失敗；TimeTravel 情境測試 12 支全綠。所以每條發現的「重現」欄改寫成「缺少哪個測試」。
本輪中途（f0ecfb0）修掉了我原本列為 P1 的一條：成員把事件移進 outbox 的 `expired` 之後，那一區永遠不清；D 又每輪把 `expired` 裡的事件送出去；等 A 修剪（120 天）之後，同一筆事件會被建立者再套用一次。現在只剩舊版資料的殘留，降成 P3-1。

---

## P2（行為錯誤或修法不完整，非本輪引入的阻擋）

**P2-1　§6.5 從掃描到 ④ 之間，建立者在舊世代卡按［套用］會重複加星**
- 位置：`FC/MemberActivationFlow.swift:620-660`。`activate` 用的 `serverBaseline`、`resolvedApplied`、`resolvedDecided` 都是 `prepare`／`loadContext`（:899-915）那一刻讀的，啟用之前沒有重讀。建立者那一側，`CloudKitSyncService.swift:1933` 把成員的舊世代事件也列在舊世代卡上，卡上有［套用］。
- 問題：B 讓 §6.5 把舊世代事件 K 折進新的保留事件 K′，同時建立者的舊世代卡也提供［套用］，同一筆星星有兩條救法。兩位家長同時操作時就會加兩次。順序是：成員掃描（K 不在 A）→ 家長停在 PIN／檢視畫面 → 建立者按［套用］，下一輪讀到仍帶 K 的成員記錄，K 進 A、canonical＋K → 成員按開始，用舊基準算出 K′＝K → 建立者再套用 K′。結果 canonical 多了 K。
- 缺少的測試：TimeTravel 劇本「換世代 → 成員 prepare 停在 locked → 建立者對成員的舊世代事件按［套用］並跑一輪 → 成員 unlock＋activate → 建立者合併」，斷言 canonical＝37＋K，不是 37＋2K。
- 建議修法：`activate` 一開始重讀 family 記錄；A／已決定集合或 B 的星星時鐘和 prepare 時不同，就回到 scanning 重新掃描（畫面寫「家庭資料剛更新，請再確認一次」），不要沿用舊基準算 K′。

**P2-2　F8 只修了一半：關閉期間建立者改了同一個小孩的星星，保留中的星星仍會丟，畫面卻說會補回**
- 位置：`Services/CloudKitSyncService.swift:724-741`、`:2374`；文案在 `Views/Parent/SettingsView.swift:3635`。
- 問題：關閉那一輪把本機設成「canonical＋自己還沒有結局的事件」，時鐘照 canonical，而且只在第一輪做（`state.activated`）。之後每一輪都走 1.16 的 LWW。建立者（1.16 路線）只要動一次同一個小孩的星星，canonical 時鐘就比較新，成員本機被蓋回 canonical，那些事件的效果就沒了。重開換世代時，舊世代事件不在 `retainedOwnEvents` 裡，`本機 − canonical`＝0，§6.5 折不回來，星星消失。`pausedKeptStars` 是從事件算的、不看本機值，所以設定頁照樣寫「有 N 顆保留中的星星，會在重新開啟後補回」，和實際結果不符。T2（建立者手機天天用）幾乎一定會遇到；T1 要剛好在關閉期間打開 iPad 加減星才會遇到。S1 報告把它歸成 M9 那類基線，但這一句文案是本輪新加的。60a2566 在關閉那一輪就會丟，所以這不是回歸。
- 缺少的測試：`testF8_switchOffThenReopenWithNewGeneration_keptStarsSurvive` 的變體：F8-2 之後讓建立者（legacy 路線）替同一個小孩 +1 並上傳，成員再跑一輪 legacy。斷言重開、§6.5 之後成員與 canonical 都是 43；同時斷言 `memberPausedKeptStars` 和本機實際多出的顆數一致。
- 建議修法：關閉期間每一輪 legacy 合併之後，對「這一輪被 canonical 蓋掉」的小孩（合併前本機值 ≠ 合併後本機值，且合併後等於 canonical）重新套用「canonical＋自己還沒有結局的事件」，時鐘照 canonical。如果這一版不修，至少把那一句承諾改成條件式，並寫進已知待辦。

**P2-3　E 補（f0ecfb0）會把 canonical 星星時鐘往回拉，時鐘不再單調，1.16／1.13 讀端會短暫跟不上**
- 位置：`FC/StarEventLedger.swift:845-857`；`FC/CreatorPublisher.swift:377-389`；`Services/CloudKitSyncService.swift:1841-1848`。
- 問題：只要 B 的時鐘在 serverNow 之後超過 5 分鐘，連值沒變的小孩也被拉回 serverNow；值有變的小孩，V 的時鐘也是 serverNow，不再是 `B＋1 秒`。1.16 端用 LWW：已經採用了未來時鐘的 1.16／1.13 裝置（1.17.0 的快錶建立者寫出來的值，它們都採用了）會判定本機比較新，不採用之後建立者發布的新值。最長落後 Δ（快錶的分鐘數到小時數）。同一個 Apple ID 的 1.16 兄弟裝置還會把舊值連同未來時鐘上傳回 family-<code>，觸發 §4.7「舊版覆寫」卡；家長選錯就會丟星。另外，建立者時鐘從快修回正常之後的第一輪，`load()` 還是舊偏差，`futureBase` 會把正常時鐘的 B 拉到過去 Δ，這一輪的變動同樣不被 1.16 端採用。§4.7 卡只比值、不比時鐘（`FC/CreatorPublishPlanner.swift:181-201`），所以只改時鐘的來回不會出假卡。1.17 成員有 ⑥a 和出處（`noteStarsMatchingCanonical`）兜底，會收斂。
- 回答指揮官的三個問題：
  - 不會形成每輪都補一輪的迴圈。`needsCorrection` 要求量到的偏差比存著的值大超過 5 分鐘，補的那一輪量完就把存的值更新成新值；量到的值只會因為網路延遲偏小。時鐘每輪快／正常來回跳時，最多每次跳變多補一輪，補的那一輪本身不會再觸發。
  - 「值沒變只改時鐘」對 1.16 的影響如上：讀端在 Δ 內停在舊值；同 Apple ID 的 1.16 兄弟會把時鐘推回未來，每輪來回，持續到真實時間超過那個未來時鐘。這段期間只是空轉，要等建立者真的改值時才會造成 §4.7 卡。
  - outbox 會不會無限成長，見 P3-2。
- 缺少的測試：建立者快 10 分鐘，加一台已經採用未來時鐘的 legacy（1.16 路線）裝置；拉回之後建立者再加 2 顆星，斷言 legacy 裝置下一輪採用新值，或明確斷言「Δ 內不採用」並寫成已知行為。另一支：偏差從 600 秒修回 0 的那一輪，斷言正常時鐘的 B 不被拉到過去。
- 建議修法：保持單調。值有變的小孩照舊 `max(serverNow, B＋1 秒)`；值沒變的小孩只拉回「這台自己上一輪用未量測時鐘寫出去的」時鐘，例如只在 `needsCorrection` 補的那一輪、而且只拉回比上一次發布的 serverNow 晚的。偏差從大變小的那一輪先清掉存的偏差、不拉回。

**P2-4　M12 讓沒有修改的成員被標成「久未同步」或「超過 60 天沒同步」，說明文字會誤導家長**
- 位置：`FC/FamilyRoster.swift:132-146`、`:238`、`:322`；`Views/Parent/FamilyMembersView.swift:271-279`；強制重寫只在 `FC/MemberRecordStore.swift:794` 有事件時才做。
- 問題：`lastSeenAt` 改成記錄的 modificationDate 之後，成員記錄只有在有變動、或有事件而且滿 30 天時才會重寫。天天開 App、但沒交任務也沒改內容的成員裝置（T2 小孩只看不點）滿 30 天就被標「久未同步」，滿 60 天被標「超過 60 天沒同步」，說明寫「請在那台打開點點任務同步一次」，但打開了記錄也不會重寫，標示永遠不會消失。資料不會出錯，但家長可能因此去移除成員。WHATS_NEW 沒寫這一項。
- 缺少的測試：記錄上沒有事件、`idle`、天天跑同步的成員，第 31 天和第 61 天看建立者名單上的標示（目前的 `testAReadableButLongUntouchedRecordShowsAsStaleContent` 只測了真的很久沒動的記錄）。
- 建議修法：成員記錄每 ≤ 25 天重寫一次（不管有沒有事件），或名單另記「最後一次讀到記錄」的時間；`.staleContent` 的說明只在那台真的有未合併的內容時才顯示。

---

## X1　既有、非本輪引入，但屬於重複加星：成員裝置閒置超過 120 天後回來，已套用的事件會被再套用一次
- 位置：`FC/MemberRecordStore.swift:728-742`（`mergeEvents` 把記錄上的事件連同 outbox 一起帶上，只用 A／已決定過濾）；`FC/MemberMergeGate.swift:279`、`:422`（建立者計齡用的是這一輪讀到的記錄 modificationDate）；A 在 `FC/CreatorPublishPlanner.swift:712` 修剪（120 天）。規格 `SYNC_1.17_SPEC.md:591` 主張「id 被修剪時，同一筆事件的年齡一定已經超過 90 天」，這個前提不成立。
- 情境：T2 小孩的 iPad 寫了含事件 e 的成員記錄之後就沒再開，建立者隔天套用 e（A 記 e）。iPad 在 120 天以後才打開：A 已經把 e 修剪掉，iPad 的 outbox 和舊記錄上都還有 e，於是 `mergeEvents` 留下 e、用新的 modificationDate 重寫記錄。建立者看到「新鮮」的 e，再套用一次；iPad 自己的 ⑥a 也會把 e 再算進顯示值。本輪的 D 和 f0ecfb0 沒有讓它變得更容易發生（舊版 outbox 雖然會過期，但記錄上那一份照樣會被送出），可是 D 的設計更依賴「年齡由記錄時間判」這件事。
- 缺少的測試：TimeTravel 劇本：成員第 0 天交任務並寫記錄 → 建立者第 1 天套用 → 成員一直不開，到第 125 天才打開跑一輪 → 建立者再跑一輪。斷言 canonical 只多 1 次δ。
- 建議修法（另案）：A 外面加一份比較長壽的「每位成員已套用到哪裡」的水位，例如每位成員的已套用 id 摘要或 `at` 上限；或者成員記錄每次被建立者吸收後，以 `absorbedTag` 為準，在成員端剪掉 `at` 早於上一次吸收時間的事件。

---

## P3（低）

| # | 位置 | 問題 | 建議 |
|---|---|---|---|
| P3-1 | `Services/CloudKitSyncService.swift:1448`、`:2401`；`FC/MemberActivationFlow.swift:796`；`FC/StarEventOutbox.swift:207` | f0ecfb0 之後成員不會再新增 `expired`，但舊版留下的 `expired`（目前世代）仍然每輪送出，而且 `remove(ids:)` 只清 `events`、永遠不清 `expired`。A 修剪 120 天之後會重送、重複套用。目前只有跑過 1.17.0 或 f0ecfb0 之前版本、而且事件放了超過 90 天的裝置才有，實際上大概沒有。缺少的測試：`expired` 裡有一筆已在 A 的事件，A 修剪後不該再出現在成員記錄上。 | `pruneResolvedMemberOutbox` 一併依 A／已決定清 `expired`，或升級後第一輪把目前世代的 `expired` 搬回 committed。 |
| P3-2 | `Services/CloudKitSyncService.swift:1321-1324`（f0ecfb0 拿掉成員的 expire）；`FC/StarEventOutbox.swift:166` | 指揮官問的「outbox 會不會無限成長」：會跟著「建立者多久沒合併」線性成長，另外再加上永遠不會有結局的事件（指向已永久刪除小孩的 held 事件、malformed）。上限 5,000 筆一到，`appendPending` 會丟 `atCapacity`，成員裝置上的加扣星直接失敗（「星星紀錄寫入失敗」）；每次加星都要整檔重寫加 fsync，成本也跟著長。以每天 10 筆算，大約 500 天會碰到上限，和 H4（記錄 1 MB）是同一個量級。H4 原本只會「記錄寫不進去」，現在多了一種「成員裝置不能加星」的失敗方式。 | 寫進 H4 的已知待辦。接近上限時，至少不要擋住本機加星（例如已經在記錄上的事件可以只留 id），或在成員設定頁先警告。 |
| P3-3 | `FC/StarEventLedger.swift:1021-1022` | H：窗口外的全勤日一律不看暫存器（`slot = nil`）。但建立者上次發布時那一格往往還在記錄的暫存器裡（暫存器以上次發布的時間修剪）。同一天的全勤金額在第一次套用之後被調高，δ 會算成整個金額，多加星。 | 暫存器裡有那一格就照常用（只是不寫回），沒有那一格才當一般事件。 |
| P3-4 | `Services/CloudKitSyncService.swift:1649-1655`（F9） | 建立者路線一律記 `StarSiblingWriters`。如果同 Apple ID 的兄弟裝置只靠私有庫鏡射（那台關了家庭同步、自己不寫 family-<code>），它的星星差異從此只剩［以家庭資料為準］可選，選了就丟。 | 這是 S4 有意識的取捨；把它寫進 ConfirmationCards 的說明和 PR 已知待辦。 |
| P3-5 | `FC/CreatorPublisher.swift:351-372`；`FC/MemberDeparture.swift:155-210` | `CreatorClockAheadBy.<code>` 在離開或清除時不會被清掉。重新加入同一個代碼後的第一次發布會用舊的偏差（後果同 P2-3 的「修回正常那一輪」）。 | `clearLocalSyncState` 一起清。 |
| P3-6 | `FC/RecentDeletions.swift:593-599` | M15：範本只是被家長停用（不是被刪），或範本的 vault 已經過期時，復原指派會被擋下，提示卻叫家長「先復原這個任務」，但那個任務復原不了。 | 只有在範本有 tombstone 而且 vault 裡還有那一筆時才擋。 |
| P3-7 | `Views/Parent/SettingsView.swift:1393-1407` | J：開關關閉之後 MemberSyncState 還在（role＝creator），`isCreatorRoute` 照樣是 true。關閉期間「只清除這台」會把效果已經用 1.16 上傳過的 outbox 事件算成「沒發布」，多問一次確認；註解寫「開關關閉時恆為 false」也不正確。 | 改註解；判定可以加上 `state.activated`。 |
| P3-8 | `FC/PreActivationStarRestore.swift:108-125` | F6 只擋得住「同一台、同一份備份按兩次」。熱修前 iPad 用 `import:` 匯入（隨機 id）、還沒發布時，手機又按還原，仍然會加兩次；只能靠新加的「家庭資料目前 N 顆」那一行提醒家長。另外 `restoredEventIds` 是全域的 key，永遠不清。 | 寫進已知待辦；清除這台時一併清掉這個 key。 |
| P3-9 | `KidHabitTrackerTests/FamilyCloud/TwoWaySyncScreenWiringTests.swift:250-253` | 040aff0 合併時拿掉了 `acknowledgeExpiredStarEvents()` 的接線斷言，但建立者 L2 的提示仍在用這一顆［知道了］，覆蓋率少了一角。 | 補回：斷言 `creatorExpiredStarEvents` 那一列呼叫 `acknowledgeExpiredStarEvents()`。 |
| P3-10 | `Views/Parent/SettingsView.swift:772` | 截圖用的假資料還在設 `memberExpiredStarEvents = 2`，這個值已經不顯示，截圖少了 D 的新提示。 | 改設 `memberCreatorQuiet`、`memberLateBonusEvents`。 |
| P3-11 | `Views/Launch/FamilyDeletedView.swift:244-249` | L5 算的是 committed 全部，包含已經套用、只是還沒被 prune 的事件，筆數會偏多。 | 有 extras 的話扣掉 A／已決定；沒有的話文案改成「最多 N 筆」。 |
| P3-12 | 文件 | (a) `SYNC_1.17_SPEC.md:542`、`:952`、`:1209` 仍寫「清空 outbox」，和同一節新加的那一句矛盾（C 已經不整檔清了）。(b) `:594`、`:605`、`:623` 仍寫「成員端 90 天過期、提示沒能傳回」，f0ecfb0 已經拿掉。(c) `:591` 的 I3 論證不成立（X1）。(d) `SYNC_REVIEW_2026-10-30.md:29` 以及 :65 起的各列處置還寫「第三波排入（可能做不完）」，檔頭要求合併後改成實際 commit，沒有改；L4 的後半（偵測時鐘只看 preRound）沒做，也沒標出來。(e) `SUBMISSION.md:12`「第三波另開分支」、`:28`「第二輪的實際數字待合併後補上」已經過時，現在可以填 1,616／1,615／1／0。(f) `WHATS_NEW_1.17.1.md` 沒寫 F9（建立者的 §4.8 卡少了［加進家庭］）、M12 的新標示，以及 S4 那一批，檔頭只寫 M3／M5／M12／M13 待決。 | 合併前一次改完。 |

---

## 改掉的既有測試：逐支判斷

- S1（A／B／C／D／E／H）：`testRetryKeeps…`、`testRetryWithAnotherRecordFailure…`、關閉開關的兩支（5→8、7→10）、`…TakeTheNextFreeIndex…`、④ 失敗後 37→42、「outbox 清空」兩支、D 的 `testOwnEventsOlderThan90Days…`、H 的兩支（10→13、11→14、`testBonusOlderThanTheRegisterWindowIsAppliedAsAGeneralEvent`）、E 的 `testUnexplainedIsDecidedByValueNotByClock`。全部是規格明令反轉的行為，沒有放寬原本要保護的東西。`CreatorPublishTests.testCommitSkips…` 把本機時鐘從「比 canonical 舊」改成「等於 canonical」，改的是測試的前置條件；「較舊時鐘也算無法解釋」由新的 ledger 測試覆蓋，可以接受。
- S2（7 支）：M5 的 heldUntil 幾支、M12 的 lastSeenAt 幾支、F5 的 dTot、F6 的字串與接線。都和修法一致。`testTombstoneOlderThanTheHoldIsStillHeldFromDetection` 反轉了舊規則，這是 M5 要的效果。
- S4（6 支）：F9 的確認卡測試照新設計反轉；journal 失敗那一支改成只佔住 `.deletions.json`，原本「日誌失敗就中止」的保護還在，另外補了 vault 失敗的測試；F14 兩支補上 unverifiable 快取，斷言本身沒動，沒有快取的路徑由新測試覆蓋。都沒有放寬。
- f0ecfb0：MemberRouteTests 兩支（expired／沒能傳回）照 D 的新設計反轉；骨架讓 save 當下就回伺服器時間，比舊骨架更接近真實的 CloudKit。653c501：骨架的刪小孩改走產品入口（confirmDelete），修正了骨架自己的假設，不算放寬。
- 040aff0 的合併解衝突：見 P3-9（少了一個斷言）。

---

## 看過、沒有問題的部分（覆蓋範圍）

- 合併縫：
  - `CloudKitSyncService` 成員路線的順序是 ① prune → ② 等升級 → M3 先判 removed → ③ mergeRemote → ⑤ 判定（C 的 `keepsRecordingWhileAwaitingRecord`）→ ⑥ 事件（D）→ ⑥a → L5 用的 `status`／`remote`。語意正確，沒有變數被提前或延後用到。
  - 建立者路線：M14 只讀的那一輪在 F9、I 的中和之前就 return；L4 的 vault 檢查在 journal 之前；E 的偏差在發布成功之後才量。
  - L4 不會因為不支援的 kind 而卡死：偵測器的 `entity(for:)` 和 `VaultPayloadBuilder.slice` 涵蓋同樣七種 kind、在同一份 preRound 上查同一個 id，`vaultRefs.count == detected.count` 只會因為寫檔失敗而不成立。
  - `MemberActivationFlow`：S1 的 A／B／C 和 S2 的 M13（`PreActivationBackup.clear`）、K（`ChildActivationEntry` 用同一個 `MemberActivationView`，協調器存在 `@State`，畫面重算不會重建）沒有互相踩到。
  - `StarEventLedger`／`MemberMergeGate`：D（`ignoresAcceptanceWindow`）、E（serverClock、`isUnexplained`）、H（stale bonus）、F13（`isBeforeEpoch`）、I（`neutralizationStars`，優先順序是本機 > B > vault）各改各的區段，沒有重疊。
- `Localizable.xcstrings`：新增 26 個 key，沒有重複；每一個都有 en 和 ja，而且是 translated。只拿掉 1 個舊 key（F5 舊文案），程式已經不再用它。我用腳本把 diff 裡新加的中文字面值對過一遍，都有對應的 key。
- `project.pbxproj`：TimeTravelHarness 和 TimeTravelSyncScenarioTests 各有一筆 PBXBuildFile、一筆 FileReference、一筆 group 項目，都在測試 target 的 Sources build phase 裡（和 StarSimulatorTests 同一個 phase），沒有重複。
- 阻擋項與高風險項確認修到了：
  - F1／H1：§6.5 會提供保留，淨差額不扣舊世代事件，K 用序號 n 避開已用過的 id，重跑不會多一筆。
  - B1：H 讓超過 7 天的全勤在兩端都照常套用。
  - F2：D 加上 f0ecfb0，事件不再進 `expired`，顯示值不套 90 天窗口。
  - F3／F11：保留事件在 ③ 之前寫進 outbox，寫不進去就中止；③b 立刻啟用記錄器；成員路線在等 ④ 的期間不停用記錄器；App 重開時由 `prime` 接回。
  - F4：E 加上 f0ecfb0，但要看 P2-3 的副作用。
  - H2：I 讓建立者刪小孩走 confirmDelete（vault＋journal），合併時用 B／vault 的值中和；全 repo 只剩這一個刪小孩的入口。
  - H3：J。F10：A。F5、F6（同一台）。M3、M5、M13、M14。
  - F14 三種情況：離線時讀 family 記錄就先失敗了，走不到 F14 這段；首次啟動先 await 讀一次 AppConfig，讀到才分流；kill switch 有讀到就照它關。讀不到才當關閉，不會開。
- 相容性紅線：
  - 沒有改 CloudKit schema 和 `FamilySnapshotData` 的欄位；minBuild 的比較方式不變（F14 只多了一道「從沒讀過就先讀」的閘門）。
  - 負的 dTot 在 1.17.0 也是同一套 ledger 程式處理（`+=` 之後才夾到 0）。
  - 1.17.0 建立者對 stale bonus 不會寫進已決定，1.17.1 之後仍然可以套用。
  - 名單 `lastSeenAt` 只有畫面在用。
  - §4.7 舊版覆寫只比值，只改時鐘不會出假卡。
- 視覺（C）：糖果貼紙／清爽繪本的縮圖上限 180 pt，大於手機最寬的 161 pt，所以手機上這兩種卡沒變。手繪塗鴉／經典簡約的四格在 iPhone 上確實改了（四格等寬平分），這是修手機上卡片被撐破的問題，屬於刻意的改動，不是誤動到既有版面。兩支新測試覆蓋手機寬度不受上限影響、iPad 不隨寬度長高、四格放得進 291 pt。
