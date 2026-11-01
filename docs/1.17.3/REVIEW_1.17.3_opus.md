<!-- 1.17.3 同步另案二的 fresh Opus 5.5 唯讀審查（2026-10-31，範圍 e981ca1..67ad8fd）。原檔在該 session 的暫存區，此為入 repo 的副本。P2-A 與 P3 的處置見 SYNC_REVIEW_2026-10-30.md 第六節與 PR #12 說明。 -->

結論：可以合併，沒有 P1 阻擋級。建議合併前一起修 P2-A（衝突重試會把剛「摘代號」離開的兄弟代號寫回去），修法只動兩處 closure、可補一支單元測試。共 P1 0 條、P2 1 條、P3 6 條。

# 點點任務 1.17.3 同步另案二：唯讀審查（fresh Opus 5.5）

- 範圍：worktree `scratchpad/kht-fu2`，`git diff e981ca1..67ad8fd`（67ad8fd 與 cb98aaf 的程式、測試、規格逐位元組相同，已確認）。行號以 67ad8fd 為準。
- 縮寫：`SVC`＝`KidHabitTracker/Services/CloudKitSyncService.swift`；`FC/`＝`KidHabitTracker/Services/FamilyCloud/`；`KTT/`＝`KidHabitTrackerTests/FamilyCloud/`。
- 沒有跑 xcodebuild 或任何測試；以下全部是讀程式推出來的。最終 HEAD 的全量測試結果我沒看到，假設它和 2162618 那次一樣，只差 67ad8fd 已修好的那兩個斷言。

---

## 發現

### P2-A（高）衝突重試沿用掃描時的 activation：剛離開的兄弟代號會被寫回去，「只有最後一台才刪」因此失效

- 位置：
  - 成員路線：`SVC:1528-1541`。`store.save(plan:)` 的 replan closure 只換掉 `existing`、`recordName`、`events`、`discarded`。`next.activation` 仍是 `inputs.activation`，也就是這一輪讀到、還沒被兄弟改過的那一版。
  - §6：`FC/MemberActivationFlow.swift:756-760` 在 ④ 之前就用掃描時的 `existingRecord` 算好 activation。`:793-804` 的 closure 沒有重算。`recheckFamilyRecord`（`:671-686`）只比 family 記錄的 changeTag，成員記錄改了不會重讀。
- 情境：同一個 Apple ID 有 B1（iPad）、B2（舊 iPhone）、B3（新 iPhone）。
  1. B3 加入，§6 第二台檢視畫面開著。這時掃描讀到的 activation 是 [B1, B2]。
  2. 使用者到 B2 按「只清除這台」，detach 條件寫入成功，記錄變成 [B1]。
  3. 回到 B3 按「開始」，條件寫入遇到 serverRecordChanged。重讀拿到的 fresher 是 [B1]。
  4. 重算時用的仍是掃描那一版加上 B3，寫上去的是 [B1, B2, B3]，B2 的代號又回來了。

  換機是很常見的操作，而 §6 畫面的等待時間由使用者決定，可能好幾分鐘，所以這個時間窗口並不小。成員路線也有同樣的問題：B1 讀完記錄、還沒寫入之前，B2 完成了 detach。
- 後果：
  - 之後 B1、B3 都離開時，最後一台看到的還是 [B2, 自己]。它只會摘掉自己的代號、不刪記錄，留下一筆 state＝active 的孤兒。這筆記錄沒有 dataJSON，但還帶著事件、捨棄清單和暱稱，建立者的 C1 會永遠釘住上面的 id。
  - 這和設計第 7 節第 2 點的殘留是同一種結果，但那裡只把「裝置沒走離開就消失」列為代號殘留的來源，沒有列這條。目前也沒有任何地方會把這個代號再摘掉。
  - 同一個根因的反方向在 1.17.0 起就存在：重試會把剛完成 §6 的兄弟代號拿掉，那一台下一輪被迫重走 §6.4。修法可以一起處理。
- 缺少的測試：沒有任何測試讓 fresher 的 activation 和掃描時不同。
  - `MemberActivationTests.testActivationConflictRetryRecomputesTheFullSet` 的 newer 只改了事件。
  - `MemberRecordStoreTests.testDetachingRetireRereadsAndRecomputesOnConflict` 只測離開的那一方。
- 修法：兩個 closure 都改成以 fresher 的 activation 為底重算。
  - 成員路線：fresher 的 activation 仍含這台的代號、而且同世代時，`next.activation` 就用它。不符合時放棄這次寫入，交給下一輪。
  - §6：`secondDevice` 模式，或 fresher 是同世代時，用 `MemberActivation.decode(fresher?.activation)?.reviewed(adding: deviceTag)`。
  - 各補一支單元測試：fresher 少一個代號時，寫上去的也要少；fresher 多一個代號時，寫上去的要保留它。

### P3-1（低）3b 的 4 KB slack 讓記錄上的事件停在一個窄帶裡：內容照送，新事件卻送不出去

- 位置：`FC/MemberRecordStore.swift:933-951`（`effectiveCap`、`deferContent`、`reserveFits`）。
- 問題：當記錄上已有的 R 超過 512,000 B，而且 900,000−4,096 < D＋R＋g＋F ≤ 900,000 時（D＝dataJSON，g＝第一組新事件，F＝其他欄位加 8 KB 開銷）：
  - 內容不會延後；
  - `reserveFits` 永遠是 false；
  - 結果是 noChange，新事件一筆也送不出去。

  保留預算本身的累積就會停在這個帶裡，這正是 A 的「收斂到 noChange」：建立者回來消化之後就會恢復，不算 bug。真正會卡很久的只有一種情況：R 幾乎全是永久 held 的事件（舊版建立者，或 3a 還沒滿 90 天），而且 D 剛好落在這約 4 KB 寬的帶裡。D 每天都會變，一般會自己脫離。這和 3b 想解的「新事件永遠送不出」是同一個症狀，只是觸發面縮小到 4 KB 的帶。
- 缺少的測試：沒有一支釘住「R 全是 held、D 落在帶裡」時的行為。
- 修法：二選一。
  - 帶裡改成延後內容、送一組新事件，也就是 `reserveFits` 失敗時退回設計原式（內容延後）。
  - 或者在規格 §2.4 / §9 F2 寫明這個帶，並在同步實驗室加一個診斷代號（例如 `reserve-blocked`）。

### P3-2（低）3a 條件 5 只看這一輪的合併鏈：［保留］已經按了、但成員內容沒被合併時保護不到

- 位置：`FC/HeldEventResolution.swift:57-66`；`SVC:1896-1897`。
- 問題：條件 5 只看這一輪 `plan.chain` 裡的成員快照。正常情況下，成員按了［保留］之後，內容一合併就會讓小孩在 canonical 復活（`PendingChildDeletion.swift` 的 keep 會把 updatedAt 設成現在），條件 1 就擋住了。以下兩種情況擋不住：
  - 成員內容一直沒進合併鏈：記錄被事件塞滿而內容延後（剛好就是 H4-4 的情境；［保留］會把小孩的資料重新放回匯出，D 變大，更容易延後），或記錄超過 60 天 stale。小孩在第 10 天就被［保留］，到第 90 天他的 held 事件照樣以略過結案，事件無法復原。
  - 另一台建立者裝置把小孩 park 著：`extStarsWritten` 的續帶只撐到刪除紀錄的 30 天（`CreatorPublishPlanner.swift:470-492`）。那台若一直閒置，30 天後就只剩「墓碑 90 天」這一層保護。

  兩者觸發面都很小（前者需要被刪小孩自己的 held 事件就快塞滿整筆），但結果是不可逆的掉星星。設計第 7 節第 3 點的殘留只寫了「90 天後才被成員卡片［保留］」。
- 缺少的測試：沒有「成員已按［保留］但這一輪內容沒合併」的反例。
- 修法：多加一條便宜的保守條件——這一輪 held 的事件裡，只要有一筆 `at` 晚於這個小孩最新的 profile 墓碑，就代表還有裝置在用他，不結案（parked 狀態下畫面會隱藏小孩，正常不會產生新事件）。規格 §4.5 最後一列與 §9 F2 的殘留補上這兩種情況。

### P3-3（低）`plan.chain.dropFirst()` 假設合併鏈第一折一定是 canonical

- 位置：`SVC:1896-1897`（`:1794` 刪除偵測也用同一寫法，那是既有的）。
- 問題：`MemberMergeGate.fold` 只在 `canonical != nil` 時才把它放進第一折（`MemberMergeGate.swift` 的 `if let canonical { plan.chain.append(canonical) }`）。`state.decoded.snapshot` 是 nil 時，`dropFirst()` 丟掉的會是第一位成員的快照。3a 是不可逆的，這裡少算一位就少一層保護。實際上 canonical 是 nil、又有滿 90 天的墓碑，幾乎不可能同時成立。
- 修法：改成明確排除 canonical（例如 fold 回傳成員快照的 id 清單，或 `canonical == nil` 時不 drop）。

### P3-4（低）`APPSTORE_REVIEW_NOTES.md:121` 和新行為不一致

- 問題：這行寫「會刪除自己留在公開資料庫的成員記錄」，而且引用 App 內「關於家庭同步資料」頁說「照實寫明」。那一頁在這個 PR 已經改成「同一個 Apple ID 還有其他裝置在同步時，只移除這台的紀錄並清掉家庭資料內容」。審核說明與 App 內文字不一致，在 5.1.1(v)（資料刪除）這一條上容易被追問。
- 修法：在這個 PR 一起改成和隱私頁同一句（中英對照）。這是文件改動，不需要跑測試。

### P3-5（低）H4-4 劇本在 3b 之後少測了一條路徑

- 位置：`KTT/TimeTravelCreatorHousekeepingScenarioTests.swift:180-200`。
- 問題：67ad8fd 把預期改成「2,100 筆全部在結案前上了記錄」。改法正確，斷言也沒有放寬保護。但第 6 步「從沒上傳過的事件 → 送上去 → 第二次結案」現在變成空轉（`leftInOutbox` 必為空），這條路徑在情境層沒有覆蓋了。
- 修法：另加一個變體，把 bulk 數量加到保留預算飽和之後仍有剩（例如 3,500 筆以上），並斷言 `leftInOutbox` 非空、第二輪 `heldResolved` 大於 0。

### P3-6（低，文件）`.suspend` 的 lapsed 殘留描述少一個來源

- 位置：規格 §9 F1（`SYNC_1.17_SPEC.md:1132`）、§4.4 I3 新增那一行、`FC/CreatorEventPins.swift` 的 `decide` 說明。
- 問題：殘留寫的是「從沒讀到過的成員 lapsed 之後，他記錄上若有別台建立者套用過的 id 會重複」。「從沒讀到過」指的是升級到 1.17.3 之後這台沒有記憶，所以這台在升級前（1.17.2）套用過的 id 也算進去，不只是別台套用的。觸發條件和原本一樣是讀取長期失敗，機率不變。
- 修法：殘留那一句改成「別台建立者、或這台升級前套用過的 id」。

---

## 看過沒問題

### 1. 隱私與記錄生命週期（P2-1 detach）

- **`departure` 的五種輸入和設計逐條一致**：
  - 兩個代號：摘掉自己的。
  - 只剩自己、activation 是空陣列、沒有 activation：都走 `.retireWhole`。
  - activation 解不開：detach，但不寫 activation。
  - 自己本來就不在：照樣 detach，只清內容。
- **`clearedFields` 剛好是 dataJSON＋contentHash**，有單元測試釘死。detach 的 dto 只帶 familyCode、memberId、activation、updatedAt。`memberFields` 不寫 nil 欄位，所以 state、starEventsJSON、discardedJSON、label、epoch、schemaV 都原樣留著。不設 state 的理由（left 會停掉兄弟的 upAt 規則；idle 加上沒有事件會被整筆跳過）成立。
- **佇列 mode 的四種處置都有測試**（兩個代號、只剩自己、missing、屬於目前代碼就跳過），舊項目（沒有 mode）照舊直接刪。
  - 「屬於目前代碼就跳過」放在 `drainCleanupQueue`（`MemberRecordStore.swift:1323-1340`），`retryPendingMemberRecordCleanup` 本體沒有 familyCode，原始碼比對測試照樣成立。
  - 被跳過的項目在 `prefix(maxPerAttempt)` 之前就濾掉，不佔名額。
- **D5 撤佇列**：寫入或 noChange 都撤，對所有 mode 生效（`SVC:1555-1557`）。
- **最後一台刪不掉時佇列記 detach 的後果**：清理時多一次重讀與身分驗證。這段期間同一個 Apple ID 有別台加入的話，會改成只摘代號，比照舊直接刪安全。換 Apple ID 或登出 iCloud 時一樣卡住，和以前相同。降版時會被當成刪除，F14 已寫明。沒有隱私上的退步。
- **不認得的 mode 一律當 detach**：只有從未來版本降版才會遇到，方向是「少刪」，最壞留下一筆 F14 孤兒，可以接受。`enqueue` 保留先排進去的那個 mode，只在「被移出」與「離開」兩種項目交錯時才有影響，極少發生。
- **衝突重試以記錄名重讀，並要求 `isMine`**：亂數後綴名字、快取沒命中（`baseNotCachedMessage`）都會走這條；`unknownItem` 視為已經收乾淨。
- **混版本**：
  - 新版離開、留下新版、1.17.2 或 1.17.0／1.17.1 的兄弟：都是 detach。格式沒變，所有 1.17 版本都讀得懂。
  - 1.17.0–1.17.2 離開：照舊整筆刪除，已列為殘留。
  - 建立者不看 `reviewedByDevice`。active 但沒有 dataJSON 的記錄走 `.eventsOnly(.noContent)`，和設計 (d) 表一致。
- **D7 沒做**：detach 時盤點會把「已經在記錄上、之後仍會被套用」的事件也算成「清除之後就送不出去」。這屬於設計接受的「多問家長一次」，不會掉資料。

### 2. 星星不遺失、不重複

**§6 視窗**
- `activationEvents` 是逐筆規則，所以 `dropped`＝ownEvents 減完整集合，結果和不開視窗時逐筆相同；被視窗延後的事件一定在完整集合裡，不會被刪。
- 帶捨棄標記的舊世代扣星走 `recordedIds ∪ forced`，配對經 `group(of:)` 同進，有測試。
- §6 沒有呼叫 `markUploaded`（grep 只剩 `SVC:1572`）。
- A 列的殘留（重試之後 noChange 時用掃描那一版算顯示值）只會在「上一次寫入成功但回應掉了、記錄又沒有內容」時出現，只影響這一輪的 `refreshKeptStars`，下一輪 ⑥a 就補正。保留事件在 ④ 之前就算好了，沒有任何決策依賴這一刻的顯示值。

**3b**
- 記錄上已有的事件一律全帶，X1 C2 的前提沒有被破壞。
- 成員每輪多寫的次數約是 (900K−4K−D−F−512K)/32K。D 為 250 KB 時約 4 輪；內容延後時最多約 12 輪；每輪一次 ≤900 KB 的整筆寫入。每段建立者缺席期最多發生一次，之後 noChange。相對於成員平常每次內容變更就整筆重寫一次，這個增量很小，而且有上限。1.17.2 兄弟和舊版建立者都相容。

**3c**
- 只過濾提示筆數，移除照舊。`knownChildIds` 包含 park 中的小孩，所以 P3-8 的略過仍會算進提示，已經寫明。

**3a**
- 六個條件和設計一致，墓碑取最新一筆，只收成員寫的事件。
- 結案放在刪除紀錄合併、修剪之後，並以 `decision == nil` 保護，不會蓋掉 `recordDecisions` 或 P3-8 同一輪記的略過。
- 容量階梯每一階各自重算。
- 等扣星的退回會在下一輪跟著扣星的略過走配對規則，淨額 0。
- 已決定集合沒有容量上限，2,100 筆約 44 KB，仍在縮減階梯能處理的範圍內。

**`.suspend`**
- 記憶的更新規則：
  - found 而且身分驗過：更新記憶，含 needsUpgrade 那一種。
  - missing：記成空集合。
  - 被略過、沒排進來：記憶不變，用舊記憶。
  - 身分不符：記憶不變，也不算 unread，和 1.17.2 相同。
  - 不再是 active：記憶刪掉。
  - idle 記錄（policy none）會走 `.noContent` 或 `.staleContent` 的 note，所以也會有記憶，B 的情境一實測就是 `pins=memory:2`。
- lastAttemptedAt 以整秒存不影響輪流順序。副作用是 `state != pinState` 幾乎每輪都成立，有成員的家庭每輪寫一次檔；B 說的「沒變就不寫」實際只對沒有成員的家庭生效，成本可忽略。
- PinState 只在發布成功、commit 之後才存。`saveMirror`、`recordDecision`、`clearApprovals` 都是讀-改-寫整個檔，有測試釘住。
- 診斷改用這一輪 build 算的 `lastPinDecision`。

**低風險四項**
- P3-8：只動「轉回 active 那一次、那一版已超出接受窗口」的事件，這些事件這一輪本來就會判過期，記成略過不改變建立者的結果。有 `decided == nil` 保護，和 3a 不互蓋。
- P3-9：upAt 取記錄那一版的伺服器時間，只會比真正第一次上傳晚，是保守方向。而且只補記錄上真的有的那幾筆；搬回之後 upAt 規則不會立刻把它們刪掉。
- P3-6、P3-7 的接線和文案與行為一致。

### 3. 合併縫

- SVC ⑦：P3-6 和 D5 共用 `uploaded`、`onRecord`，upAt 補記沿用同一份。
- 建立者路線：B 的 pins 與 P3-8 的 `reallowedRecords` 各在自己的位置。
- planner：P3-8 在名單迴圈裡，3a 在刪除紀錄之後，語意不衝突。
- 規格 §4.4 I3 兩人的段落相鄰，§9 F1、F2、F13、F14 已補。
- pbxproj：`HeldEventResolution.swift` 在 App target；5 個新測試檔都在 test target，沒有重複（逐一解析 Sources build phase 確認）。
- xcstrings：新增 4 個 key，三語齊全（en、ja 用 `%1$lld`／`%2$@`）；舊的隱私頁 key 已移除。

### 4. 相容性紅線

- CloudKit schema、Production appconfig、`FamilySnapshotData`、`memberFields`、`FamilyRecordExtras`、`FamilyRosterPayload` 都不在 diff 裡；`FamilyRoster.swift` 只改了 `fetchTargets`。
- 本機新狀態降版時的後果都已寫進文件：佇列 mode 在 F14；`pins` 在 F2 與 §4.4 I3；outbox 沒有新增欄位。

### 5. 改掉的既有測試（逐支判斷）

**A**
- `testRecordedEventsAreAlwaysCarriedEvenOverTheBudget`：反轉的正是 3b 要改的行為，仍釘住「記錄上已有的全帶、最多一份保留預算、加的是最舊的那一批」。不算放寬。
- `testFullWindowWithoutChangesIsNoChange`：改成逐輪餵回去、20 輪內收斂到 noChange，每輪都斷言內容照送、整筆 ≤900 KB。比原本更嚴。
- `testUploadStateKeepsCountingEventsHeldBackByAFullWindow`：P3-6 要釘的「noChange 那一輪仍是排隊中」保留了。
- PR7 字串清單：舊 key 拿掉，新 key 由新測試釘住。
- 工具函式多帶參數：既有斷言一行都沒改。
- 接線測試：原始碼比對改成前段（`pruneResolvedMemberOutbox(code: code, extras: gate.extras,`），呼叫和 `gate.extras` 仍被釘住，放寬得很少。

**B**
- `CreatorRouteTests:1175`：換成新的兩個字串，「只在 ③a 讀一次」的語意不變。
- 其餘三處只改說明文字。

**低風險**
- `MemberDepartureTests` 兩支原始碼比對反轉的正是 P3-7 要改的行為，「送 → 盤點 → 問 → arm」的順序斷言保留。
- 第三支只改說明和失敗訊息。

### 6. 骨架可信度

- G11 不呼叫 `DeviceLocalWipe`：`retire()` 自己會清本機同步狀態，`asLeftDevice` 模擬真機離開後代碼已清，和正式路徑相同。
- G12：兩台各自有代號，成員路線和 §6 用的是同一個 `memberDeviceTag`。
- G14 多推成員記錄內容裡的墓碑**不是假綠**：正式環境裡那個墓碑本來就是真實的舊時間（成員確認卡片時是更晚的時間，3a 取最新一筆，只會更保守）。不推的話，失真的反而是骨架。
- G15 不寫 activation：建立者路線不讀它。
- 「修前紅」：P2-1 四支、§6、3a、`.suspend` 三支都是在產品碼停用或回退的狀態下實跑紅的，測的是產品行為，不是骨架。

### 7. 文案

- 隱私頁新句三語和 detach 的行為一致。「還有其他裝置在同步」對幽靈代號略寬，已列為殘留。
- 開關關閉期間的兩個確認框：判定和狀態卡「雙向同步暫停中」相同；按鈕只有「取消／仍要清除」，沒有「再試一次」，不會和新句子矛盾。
