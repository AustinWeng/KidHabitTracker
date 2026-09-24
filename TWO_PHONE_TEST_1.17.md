# 點點任務 1.17 三機實測腳本（TestFlight、Production、真實家庭 FSXLS3UC5F）
> **1.17.0 (3)（手繪塗鴉加回來當第四種風格、所有人預設手繪塗鴉）的同步程式與 (2) 相同，(3) 只做介面冒煙，不重跑本腳本。** 本腳本要在 (2) 上跑完：(3) 起已申請、等家長確認的獎勵點了不再受理（擋重複申請），10-4「再兌換一次」在 (3) 做不到；實測做完之前 A、B 不要裝 (3)（TestFlight 的自動更新先關掉）。依畫面風格而不同的四處（總覽的離開箭頭、累積星星、總覽的今日進度、獎勵卡的兌換按鈕）兩種都寫了，以畫面為準：(2) 沒選過風格時是小孩糖果貼紙、家長清爽繪本（1.16 選過經典簡約的家長是經典簡約，這幾處照手繪塗鴉那一種），(3) 沒選過時是手繪塗鴉（裝過 (1)／(2) 的手機，家長維持當時存下的清爽繪本）（2026-09-25 只做行內改寫，行數與行號都沒變）。
> **狀態：草稿，還沒有實機跑過。** 2026-09-23 由 Claude 依 SYNC_1.17_SPEC.md §11.3（18 步主線）與 §11.4（事前事後備份比對）改寫成 Austin 實際做得到的版本；同一天依獨立審查意見修訂；2026-09-24 對照最終程式再修訂一次（見下方兩則「修訂紀錄」）。
> **程式碼行號有兩種**：2026-09-24 改寫或新增的地方（修訂紀錄第一則列出的段落，主要是 §0、§0.1、§3.1、§3.3、§3.4 第 4 點、§4 P1／P2、段 10、§9、§10、附錄 C 補充）以**最終程式**為準＝提交 0f09c2f（分支 claude/1.17；c1b54cb 之後的「實測前必修第三輪」修正，獨立驗收 PASS），用 `git show 0f09c2f:<檔案>` 讀。介面分支 claude/1.17-ui25 合併進主線之後，它改到的檔行號會再位移：本腳本引用的有 `SettingsView.swift`、`RewardManagementView.swift`、`Localizable.xcstrings`；同步程式（`CloudKitSyncService.swift`、`SyncLabView.swift`、`Services/FamilyCloud/` 底下）那個分支沒有改。其餘段落仍以 ee5f005 為準，用 `git show ee5f005:<檔案>` 讀。畫面文字逐一對照 KidHabitTracker/Views/ 的原始碼與 `Localizable.xcstrings`（繁中介面）。標「推論」的地方是讀程式碼得到的預期，實測時以畫面為準。
> **全部步驟要在同一個日曆天內做完，建議早上 8 點前後開始。** 第 13 步的全勤、重交的任務與附錄 A 的帳本都以「今天」為準；跨過午夜，排程會產生新一天的任務、全勤換一天計算，後面的預期就對不上。早上開始還有一個好處：真實小孩今天的任務多半還沒做完，第 13 步的前提比較容易成立。
> 格式延伸自 TWO_PHONE_TEST_1.16.md：每一步寫裝置、操作（按鈕原文）、預期（含星星數字）、截圖、失敗時怎麼辦。
> 本檔放在 repo 根目錄，和 TWO_PHONE_TEST_1.16.md 並列。附錄 B 的摘要腳本另存為 repo 根目錄的 `TWO_PHONE_TEST_1.17_ddsummary.sh`（實測時複製成 `~/DianDianTest117/ddsummary.sh`，見附錄 B）。沒放進 repo 的驗收報告與紀錄，在本機實測資料夾 `~/DianDianTest117/`。

### 修訂紀錄（2026-09-24，對照最終程式）

**依據**：最終程式＝提交 0f09c2f「1.17 扣退配對第三輪必修：重開防護只擋建立者裝置，建立者 1.16 上傳的未發布事件記入 canonical」（c1b54cb 之後的「實測前必修第三輪」：重開防護只擋建立者、建立者照 1.16 上傳時的結算；獨立驗收 PASS，本機實測資料夾 `~/DianDianTest117/REOPEN_VERDICT.md`）。這一則撰寫時第三輪還沒提交；提交後獨立驗收逐一核對過，行號都對得上，只有 §3.3 兩處原本誤用 ee5f005 的行號，已改成 0f09c2f 的行號。上一輪驗收的兩項必須修都已修，段 10 的步驟順序與星星數字不用改，要改的是每一步看到的東西與出錯時的處理。下表的行號都是最終程式的行號。

| # | 改了什麼 | 在哪裡 | 程式依據 |
|---|---|---|---|
| 1 | **重開防護只擋建立者。** B 在 10-1 到 10-3 之間仍是強制開啟、仍走成員路線（記錄器開著、照常寫成員記錄），10-2 的兌換有 ep＝E1 的事件；B 的同步實驗室不會出現紅字 | 段 10 開頭、10-1、10-2、§9 共通原則 | `AppConfigSwitch.swift:295-313`（`isCreatorDevice` 為假就不擋）；`CloudKitSyncService.swift:808-820`、`:844-847`、`:864-875`；成員路線只看記錄上有沒有 epoch 與名單、不看 on：`:1184-1190`；測試 `CreatorRouteTests.testMemberForcedOnStaysOnTheMemberRouteWhileTheRecordIsClosed`（`CreatorRouteTests.swift:1766`） |
| 2 | **ext 那一行是「這一輪開始時」讀到的記錄。** A 自己改開關的那一輪，A 的 ext 那一行還是改之前的值，要再跑一輪才看得到；10-1、10-5、10-6、§9 R0、§10 第 2 項都補「再按一次立刻重讀開關」或【A 同步】 | §3.3、2-2、段 10、§9、§10 第 2 項 | `CloudKitSyncService.swift:800-803`（只在閘門開頭寫一次）；寫入成功之後沒有再更新它（`:735-751`） |
| 3 | **ext 那一行照實際字串改寫**：開啟時 `ext on=true gen=… epoch=…`，關閉中多一個 `offEpoch=…`，下一行「讀取時間：…」；另外三種一句話；這一台不能建立家庭記錄、又讀不到記錄時，這一行停在上一次的讀數 | §3.1、§3.3、§4 P5、§5 第 2 項、2-1、段 10、§9、§10 | `SyncLabView.swift:137-152`、`:197-208`；`FamilyRecordExtras.swift:284-327`；`CloudKitSyncService.swift:570-577`；`Localizable.xcstrings:31664`、`:33214`、`:33238`、`:33262` |
| 4 | **建立者沒換世代就重開會被擋**：同步實驗室的紅字與處理方式（10-6 的失敗時、新增 §9 R7）；［清除開關覆寫］之後如果家庭記錄被寫成關，要再強制開啟必須先在 Console 把 generation 加 1 | 10-1、10-6、§9 共通原則／R6／R7、§10 第 4 項 | `AppConfigSwitch.swift:263-266`、`:278-293`；`SyncLabView.swift:146-152`；`SettingsView.swift:1332-1337`、`:1438-1443`；`Localizable.xcstrings:33166`、`:33190` |
| 5 | **設定頁同步卡的覆寫未就緒紅字**（讀不到安裝資訊／讀不到 Apple ID）與［清除開關覆寫］：寫進 §3.4 第 4 點與新增的 §9 R6 | §2.1、§3.4、§9 R4／R6 | `CloudKitSyncService.swift:556-564`、`:600-605`、`:2652-2661`；`SettingsView.swift:868-879`、`:1325-1344`、`:1429-1443`；`AppConfigSwitch.swift:596-612`；`Localizable.xcstrings:33070`、`:33094`、`:33118`、`:33142`、`:33166` |
| 6 | **10-6 的「舊版裝置假警示」拿掉**：關閉期間 A 照 1.16 上傳時會維護 extDataHash 與 extStarsWritten（實測前必修 E），重開那一輪雜湊對得上；出現了就照 §9 R2 判斷 | 10-6、中途備份 5、§3.4 第 4 點、§9 R2、§10 第 5 項 | `CloudKitSyncService.swift:1782-1810`；`CreatorPublishPlanner.swift:798-813`、`:1010-1018`；`FamilyRecordExtras.swift:185-189` |
| 7 | **10-7 的「N 筆星星變動還沒傳回」**只算真的會被捨棄的，照本腳本的順序 N＝0、那一行不出現；原本的兩種寫法拿掉。也寫明照本腳本的順序不會有「星星」區 | 10-7 | `MemberActivationFlow.swift:227-258`、`:400-412`；`MemberActivationView.swift:193-208`；`CloudKitSyncService.swift:1174-1178`、`:1853-1863`；`LegacyChangeScanner.swift:226-233` |
| 8 | **兌換的「拒絕」**：扣星還在舊世代卡上時「拒絕」反灰；選了略過再拒絕，退回跟著略過、淨額 0（原本的 bug 已修）。腳本仍全程只按「同意」 | §0.1、§2.1、§2.2、10-6 | `RewardManagementView.swift:155-168`、`:296-320`；`StarEventLedger.swift:737-741`、`:854-866` |
| 9 | **關閉那一輪的結算**：A 寫出「關」的那一次寫入，把 A 的 outbox 裡還沒發布、效果已在上傳裡的星星變動記成已套用，重開後不上卡、不再套一次 | 段 10 開頭、§9 R0 | `CloudKitSyncService.swift:695-701`、`:1782-1810`；`CreatorPublishPlanner.swift:816-987`；測試 `CreatorRouteTests.swift:1842`、`:1852` |
| 10 | **P1**：TestFlight build 用最終合併後的主線（1.17.0 (1)），不是 ee5f005。**P2**：Development 已補齊 18 欄、Deploy 前 Diff View 要核對的項目、A2 索引另外部署；並記下 2026-09-23 22:04 已部署與當時 Diff View 的 5 行「−」。P3、P3b、§5 第 1 項跟著改 | §4、§5 | `project.yml:33-34`；本機實測資料夾 `~/DianDianTest117/` 的 `DEPLOY_1.17_REPORT.md`、`ASC_STATE_1.17.md` |
| 11 | **§0 第 1 點與 §0.1 的現況改成最終程式**：接線、版號、裝置名稱、扣退配對、extDataHash 都已解決；ee5f005 當時的證據保留追溯。§8 第 15 步那一列的「沒有同步流程測試」一併更新 | §0、§0.1、§8 | 見 §0.1 的「2026-09-24 現況」與附錄 C 補充 |
| 12 | **正式開啟時 generation 一定要設 2**：收尾後記錄上 offEpoch＝extEpoch＝E2，generation 不大於 1 就開不起來 | §0 第 5 點、§9 退回不了的部分、§10 第 4 項 | `AppConfigSwitch.swift:278-286` |
| 13 | **程式依據的整理**：附錄 C 加一張「最終程式依據」補充表；附錄 C 原表裡已經不成立的兩列（覆寫沒接、N＝原始筆數）加註；§3.3 的【A 同步】補最終程式的位置 | 附錄 C、§3.3 | 附錄 C 補充；`SettingsView.swift:2247-2257` |
| 14 | **定稿（依 0f09c2f 獨立驗收的「文件問題」四項）**：依據改成提交 0f09c2f；§3.3 兩處誤用 ee5f005 的行號改成 0f09c2f，並註明介面分支合併後 SettingsView 行號會再位移；§9 R0 第 4 步補上「開關關閉期間不要按拒絕」的原因與警告（段 10 開頭同步補一句）；§9 R2 寫明 `.waitingForIdentity` 那一輪什麼時候才會出舊版警示。定稿驗收後再補三處一致性：§2.1、§2.2 補「關閉期間不按拒絕」的例外；§2.3 補兩種不是緊急停止的紅字（R6、R7）；§3.3 與第 13 列的 `SettingsView.swift:2248-2256` 改成 `:2247-2257` | 開頭、本則「依據」、§2.1、§2.2、§2.3、§3.3、段 10 開頭、§9 R0／R2 | 本機實測資料夾 `~/DianDianTest117/REOPEN_VERDICT.md`「文件問題」與建議 1；`SettingsView.swift:2239-2267`、`:2441-2463`；`RewardManagementView.swift:157-160`；`CloudKitSyncService.swift:950`；`CreatorPublishPlanner.swift:1010-1018` |
| 15 | **已知限制補兩條**（延到下一版修，本腳本都走不到）：關閉期間拒絕兌換；低於 minBuild 時的假舊版卡 | §0.1 最後一段 | 本機實測資料夾 `~/DianDianTest117/REOPEN_VERDICT.md` 建議 1、2 |
| 16 | **測試員名單現況**：「Family」群組 2026-09-24 00:44 已清理到只剩 sunfly、公開連結已關 | §0.1 第 6 項、§4 P3b | 本機實測資料夾 `~/DianDianTest117/asc117/family_cleanup/write_log_3.json` |

**2026-09-24 沒動的地方**：段 1 到段 9、段 11 的步驟與預期（只改了 2-1、2-2 的 ext 寫法）；附錄 A 的帳本數字；附錄 B 與 `ddsummary.sh`（核對過：它查的 15 個 SwiftData 型別與 30 個屬性在最終程式的 `KidHabitTracker/Models/` 都還在，outbox 檔的 `epoch`／`events`／`expired`／`st` 格式也沒變，`StarEventOutbox.swift:24-68`；不用改）。

### 修訂紀錄（2026-09-23，依獨立審查意見逐條處理）

**必須改的 8 條**

| # | 審查意見 | 改了什麼 | 在哪裡 |
|---|---|---|---|
| 1 | 收尾要確認家庭記錄上的 extSyncState 已是 off，不能只看 AppConfig 快取 | kill switch 只在 AppConfig 快取新鮮（1 小時內）時有效（`AppConfigSwitch.swift:143-148`），過期後改看家庭記錄上的 on。§10 第 2 項改成兩台都看到 `ext on=false gen=1` 才算完成，10-1 之後也看一次；R0、R3 與任何中途停止都先用「強制關閉」，確認 ext 是 off 之後最後才改回「跟隨遠端開關」。判斷以同步實驗室新增的「ext 那一行」為準（開發線補，§0.1 第 1 項第 6 點） | §0.1、§3.3、10-1、10-3、10-5、§9 R0／R3／R4、§10 第 2 項 |
| 2 | R5「匯入家庭資料救得回刪錯的東西」不成立 | R5 改寫：匯入走一般合併，刪除標記取聯集、標記比資料新就刪（`SnapshotMergeService.swift:63-79`），測試前的匯出檔一定比刪除舊，救不回。能救的只有「最近刪除」復原、延遲中按「撤銷」、兩段式卡片按「保留」。§10 第 3 項 A 刪測試小孩是唯一沒有退路的一步，改成每按一次「刪除」前先截圖核對名字 | §2.1、§9 R1／R5、§10 第 3 項 |
| 3 | 第 13 步前提要兩條都成立 | 前提改成「現在還有沒完成的任務」而且「今天沒領過全勤」。後者用 8-2 前新做的中途備份 2，看 B 摘要的「全勤」區。原因：加減鈕與關閉只看今天領過沒（`PointsService.swift:155-201`），而且全勤日期會跨裝置同步（`SnapshotSchema.swift:195-196`） | §1.4、§2.1、8-2 前置、8-2、附錄 B |
| 4 | 補三次兩台備份 | 新增中途備份 2（8-2 之前）、中途備份 4（10-0 之前，加 Console 快照）、中途備份 5（10-8 之後）；原本段 8 的中途備份 2 改名中途備份 3 | §6、段 8、段 10、§11 |
| 5 | 備份要有成功判定與失敗退路 | §3.4 改寫：每次備份前先把 App 從多工畫面滑掉；拉完立刻跑摘要；成功＝摘要結束碼 0、第一行找得到 store、有家庭一列與 Angela、Patty 兩列。ddsummary 自動判斷 `--source "Library" --destination "$OUT/Library"` 有沒有多套一層 Library，兩種都讀。P4 拉不下來的退路：先做 App 內兩份匯出，裝完 TestFlight 再拉一次當基準 | §3.4、§4 P4、附錄 B |
| 6a | 改走 1.16 路線後卡片不會立刻回中性說明 | 已用 ee5f005 確認，行為有改變：回到 1.16 路線那一輪就收掉雙向畫面狀態（`CloudKitSyncService.swift:730-766`），但啟用過的成員接著一直顯示「雙向同步暫停中…」（`SettingsView.swift:1352-1360`），冷啟動後也一樣，**不會**回到中性說明。所以一律改看同步實驗室 `state:` 的 `activated=false` 與 ext 那一行。只有從沒啟用過的 B（例如 2-1 就停）才會回到中性說明 | 2-1、10-1、10-3、§9、§10 第 2 項 |
| 6b | E2 在 10-5 就出現 | A 在 10-5 按「立刻重讀開關」時，新鮮的 AppConfig generation 1 大於記錄上的 0，那一輪的開關寫入就換世代（`AppConfigSwitch.swift:184-199`、`FamilyRecordExtras.swift:216-230`、`CreatorPublishPlanner.swift:760-780`）。E2 的記錄與檢查移到 10-5；10-6 預期 epoch 不再變 | 10-5、10-6、段 10 的失敗時 |
| 6c | 「N 筆星星變動還沒傳回」的數字 | 兩種都寫，以修好後為準：修好後只算真正沒傳回的，照本腳本的順序是 0 筆、這一行不出現；現在的算法是 B outbox 的原始筆數（`MemberActivationFlow.swift:316`），審查估約 18。另外 ee5f005 的成員路線每一輪開頭已經會移除已套用或已決定的事件（`CloudKitSyncService.swift:991`、`:1574-1584`），照本腳本的順序原始筆數也應該是 0，這一點回報給開發線確認 | 10-7 |
| 6d | 10-7 的診斷 | 改成先在 Console 看 extEpoch 是不是 E2：是就按【B 同步】（或從設定頁進檢視）；不是就是 A 的接線沒生效 | 段 10 的失敗時 |
| 7 | §0.1 接線規格補三條 | 加上：冷啟動第一輪先讀好環境與身分快取，或閘門未算出時這一輪不寫開關、不停用記錄器；覆寫＝關而且記錄上本來沒有 extSyncState 時不寫；不寫出比記錄上小的 generation。另加同步實驗室的「ext 那一行」 | §0.1 第 1 項第 3–7 點 |
| 8 | 兌換請求只按「同意」 | §2.2 加一條：任何兌換請求都只按「同意」，不按「拒絕」（已確認的 bug：扣星事件被略過之後再拒絕會多退星，順序無關；開發線會修） | §2.2、段 3、10-6、10-8、§9 R0 |

**建議（都照做）**

| 建議 | 改了什麼 | 在哪裡 |
|---|---|---|
| 同一個日曆天、早上開始、總時間 6.5–7.5 小時 | 開頭寫明；時間表重排 | 開頭、§0 第 3 點、§5 第 12 項、§6 |
| §5 加「啟用 iCloud 同步」兩台都開 | 關著時「立即同步並檢查狀態」按不下去，家庭同步也整個停 | §5 第 4 項 |
| P1 的測試員名單改成開測前提 | 說明原因：Console 誤把 memberSyncEnabled 改成 1，會讓所有裝 TestFlight 的家庭打開雙向 | §0.1 第 6 項、§1.3、§2.1、§5 第 3 項 |
| 10-6 可能出現舊版裝置的假警示 | 事先註明；只有「舊版覆寫」的星星卡才照 R2 停 | 10-6、§9 R2 |
| 2-4 第 1 步之前先【A 同步】 | 手動同步才會強制跑新成員查詢 | 2-4 |
| ddsummary.sh | 加 `trap 'rm -rf "$TMP"' EXIT`；加全勤查詢；真實小孩逐人列出各狀態任務紀錄筆數、pointsAwarded 合計、各狀態兌換筆數；§10 第 5 項「預期不同」加上 B 的 `SyncOutbox/FSXLS3UC5F.json` | 附錄 B、§10 第 5 項 |
| 段 2 結束的「筆數完全相同」放寬 | B 帶來的今天待完成任務紀錄可能讓 A 暫時多幾筆，A 回前景後去重 | 段 2 結束 |
| R0 寫明先 A 後 B | 只有 A 寫家庭記錄，先停 A | §9 R0 |
| 段 11 第 5 步用 ee5f005 確認 | ee5f005 會自動跳出 §6 全螢幕；報告是空的就直接變成「這台已經開始雙向同步了。」，要按「好」 | 段 11 |
| 其他三處文字 | 「先匯出備份」改成先存到檔案、再從「檔案」App 傳到 Mac；「已復原／已撤銷／已保留」只顯示日期；延遲列 1 小時內顯示「剩 60 分鐘」或「剩 59 分鐘」 | 2-3、段 5、6-1、段 7、段 9 |

**依 ee5f005 讀程式碼時另外發現、一併修正的地方**（審查沒有提到）
- **1.16 路線上的【A 同步】不會同步家庭資料。** ee5f005 起「立即同步並檢查狀態」只在雙向路線上才順帶跑家庭同步（`SettingsView.swift:2196`，PR7 驗收建議 1；9abeaf8 是每次都跑）。段 1、關閉期間與收尾改用【重讀開關】（`SyncLabView.swift:123-133`，一定跑一輪）或回前景。§3.3 分路線寫。
- ee5f005 有成員暱稱：2-1 在 B 設「第二支手機」，之後 A 端的核准卡、刪除橫幅、「最近刪除」、兩段式卡片都顯示這個名字。
- ee5f005 的 §6 檢視會自動跳出全螢幕，接著自動要 PIN；關過一次之後這次開 App 不再自動跳，改從設定頁進去（2-3、10-7、段 11）。
- 10-3 只保留 ee5f005 的行為（星星還原成 12、顯示暫停提示）；TestFlight build 以 ee5f005 之後打包，9abeaf8 的舊行為不再列。
- 全文的程式碼行號改成 ee5f005；§8 引用的 57 個測試名稱都在 ee5f005 找得到。

**2026-09-23 加碼：核對附錄 B 與 ddsummary.sh 一致性（Claude，非獨立審查意見，任務範圍外的一致性檢查）**
- 附錄 B 內嵌的腳本落後實際 `ddsummary.sh`：「1.17 本機檔案」段落還停在舊版非遞迴 `for` 迴圈，抓不到 `SyncOutbox/DeletionVault/<代碼>/` 子資料夾裡的檔案（DeletionVault 的檔案路徑見 `DeletionVault.swift:7`），也就是段 5 結束（中途備份 1）預期「`SyncOutbox/DeletionVault/` 出現 1 個檔」這件事，舊版腳本其實偵測不到、永遠印「是空的」。已把附錄 B 同步成目前 `ddsummary.sh` 的 `show_files()` 遞迴版本，兩份逐行一致。
- 摘要欄位總覽段落（「摘要會列出：…」那一句）漏列「== 筆數」段的「任務紀錄（對不到小孩）」這一列健檢用計數，已補上。
- 逐項核對過欄位名稱／順序／格式與 ZFAMILY、ZUSERPROFILE、ZSTREAKRECORD、ZTASKINSTANCE、ZTASKASSIGNMENT、ZREWARDREDEMPTION、ZGROWTHRECORD、ZDIARYENTRY、ZPENALTYRECORD、ZTASKTEMPLATE、ZREWARD、ZLEVELDEFINITION、ZTRAVELTRIP/ZTRAVELPLACE/ZTRAVELPHOTO 對應的 SwiftData model（KidHabitTracker/Models/），以及 outbox JSON 的 `st`/`epoch`/`events`/`expired` 欄位對 `StarEventOutbox.swift`，其餘完全一致，沒有發現其他差異。

---

## 0. 結論

1. **接線已在最終程式補齊（2026-09-24 更新）。** ee5f005 時同步流程不讀「強制開啟」，按了沒有效果（當時的證據留在 §0.1）。最終程式已接好：同步閘門讀覆寫，覆寫也決定建立者寫出的開關與 generation（`CloudKitSyncService.swift:797-862`、`AppConfigSwitch.swift:230-270`）；冷啟動讀不到環境或身分時整輪不做，同步卡講得出原因（`CloudKitSyncService.swift:556-564`、`:600-605`）；同步實驗室有 ext 那一行（`SyncLabView.swift:137-152`）。另外加了只擋建立者的重開防護、關閉那一輪的結算（段 10 開頭）。開測前剩下要確認的是 §0.1 的 build 與測試員名單。
2. **18 步裡，兩支手機完整做得到 7 步，只能做一部分或改做變體的 5 步，做不到的 6 步。** 做不到的是第 11 步（會刪掉真實家庭）、第 12、14、17 步（缺第三台裝置）、第 16 步（TestFlight 版掛不了除錯器）、第 18 步（只有 A 寫得動家庭記錄，湊不出寫入衝突）。每一步都列了替代的單元測試名稱，見 §8。
3. **時間：實測當天約 6.5 到 7.5 小時，全部在同一天內做完**（不做選做的段 11 約 7 小時 10 分，全部做約 7 小時 30 分）。其中約 1 小時 20 分是延遲刪除的等待，已經把第 8、13 步與兩次中途備份排進這段等待。每次兩台備份（先滑掉 App、拉容器、跑摘要、重開 App 檢查）約 15 分鐘，全程 9 次。另外前一天要花約 1.5 到 2 小時準備（部署 schema、建 appconfig-v1、兩台改裝 TestFlight 並備份）。
4. **風險最高的是四個地方**：第 2 步（B 第一次啟用、A 第一次在真實記錄上寫擴充欄位）、第 7 步（成員刪小孩）、第 13 步（全勤獎勵開關會對所有小孩動作），以及收尾時 A 刪測試小孩（§10 第 3 項，全程唯一沒有退路的一步）。對策見 §2.1。
5. 測完會在 Production 留下三樣東西：family-FSXLS3UC5F 上的擴充欄位（收尾後是 extSyncState 關閉、generation 1、offEpoch＝extEpoch＝E2）、B 的一筆 FamilyMember 記錄、appconfig-v1 的 generation 變成 1（正式開啟時一定要設成 2，否則這個家庭的開關開不起來，§10 第 4 項）。三樣都無害，§10 逐項核對。

### 0.1 開測前的阻擋條件（沒解除就不要開始）

**2026-09-24 現況（最終程式）**：第 1、5 項已由開發線解除，第 2、3 項已在 2026-09-23 晚上完成；剩下第 4 項（上傳最終主線的 TestFlight build，§4 P1）與第 6 項（測試員名單：「Family」群組已在 2026-09-24 00:44 清理，開測前只要確認新 build 沒有加進「Family」）。表格的「現況」欄已更新；表格後面「第 1 項的證據」與「第 1 項需要的接線」是 ee5f005 當時的紀錄，保留追溯，每一點後面補上最終程式的位置。

| # | 條件 | 現況（2026-09-24，最終程式） | 沒解除會怎樣 | 誰處理 |
|---|---|---|---|---|
| 1 | 覆寫接進同步流程，含下方第 1 到 7 點（第 6 點是同步實驗室的「ext 那一行」） | ✅ 已接（adf211e「實測前必修 A」；c1b54cb 加上重開防護、未就緒原因與 ext 那一行的最終格式；第三輪修正 0f09c2f 把重開防護改成只擋建立者）。位置見下方每一點的「最終」 | 「強制開啟」沒效果，第 2 步以後全部做不了；沒有 ext 那一行，收尾與緊急停止確認不了家庭記錄是不是真的關了 | 開發線 |
| 2 | Production schema 部署：FamilyMember、AppConfig 兩個 record type，FamilySync 的 ext 欄位，FamilyMember.familyCode 的 QUERYABLE 索引，三個型別的權限 | ✅ 2026-09-23 22:04（台北）已部署，部署後讀回三個型別的欄位、索引、權限都符合預期（本機實測資料夾 `~/DianDianTest117/DEPLOY_1.17_REPORT.md` §3；§4 P2） | A 第一次寫擴充欄位就失敗，雲端共享卡出現紅字「雲端服務設定中，請稍後再試或聯絡開發者」 | Austin |
| 3 | Production 的 appconfig-v1 已用 Console 開發者模式建好：memberSyncEnabled＝0、generation＝0、minBuild＝0（或不大於 TestFlight build 號）、heldChildDeletionHours＝24 | ✅ 2026-09-23 22:10 已建：四個值如左，note 留空，Created By 與 Modified By 都是 `_1095e3d78c9d7b880c11aa725ed5f173`（和 `AppConfigSwitch.swift:34` 逐字相同；本機實測資料夾 `~/DianDianTest117/DEPLOY_1.17_REPORT.md` §4） | 清掉覆寫時沒有「驗證過的 0」可以把兩台拉回關閉；第 7、10 步要改的欄位不存在 | Austin |
| 4 | TestFlight build 用**最終合併後的主線**打包（1.17.0 (2)，§4 P1；(1) 真機當機、(3) 做不了 10-4，見第 2 行） | (2)（839c63a）2026-09-25 03:02 已上傳 TestFlight。2026-09-23 22:10 盤點時 TestFlight 還沒有任何 1.17 build（本機實測資料夾 `~/DianDianTest117/ASC_STATE_1.17.md`） | 本腳本的預期照最終程式寫，較舊的 build 對不上：ee5f005 的「強制開啟」根本沒有效果；c1b54cb 的 B 會在 10-1 就被重開防護擋回 1.16，段 10 從 10-1 起全部走樣 | 開發線 |
| 5 | 版本號改成 1.17.0 | ✅ `project.yml:33-34` 已是 `MARKETING_VERSION: "1.17.0"`、`CURRENT_PROJECT_VERSION: "1"`（adf211e） | 無法上傳 TestFlight | 開發線 |
| 6 | **TestFlight 測試員只有 Austin 的兩個 Apple ID（mchiao、sunfly）**，外部測試群組沒有加入這個 build | 內部群組「測試」會自動拿到每個 build。2026-09-23 22:10 盤點：外部群組「Family」另有 3 位測試員、開著不限人數的公開連結，目前沒有 1.17 build 拿不到；**上傳 1.17 時不要把它加進「Family」**（本機實測資料夾 `~/DianDianTest117/ASC_STATE_1.17.md`）。**2026-09-24 00:44 已清理**（Austin 授權，經 App Store Connect API）：「Family」移出那 3 位（只移出群組）、關閉公開連結，只剩 sunfly（本機實測資料夾 `~/DianDianTest117/asc117/family_cleanup/write_log_3.json`） | 第 7、10 步要在 Console 改 appconfig-v1。如果點錯欄位、誤把 memberSyncEnabled 改成 1，每一個裝了 TestFlight 1.17 的家庭，建立者下一輪都會把 extSyncState 寫成 on，整個家庭進入雙向（最終程式 `AppConfigSwitch.swift:247-258`）。測試員只有這兩個帳號，影響範圍就只有 FSXLS3UC5F | Austin（App Store Connect → TestFlight） |

**第 1 項的證據（ee5f005，歷史紀錄；最終程式已修，對應位置見下一段每一點的「最終」）：**
- `KidHabitTracker/Services/CloudKitSyncService.swift:656-690`（`noteFamilySyncGate`）：`AppConfigSwitch.effectiveOn(…, debugOverride: nil)`（:660-667），這是產品碼裡唯一的呼叫點。
- `CloudKitSyncService.swift:671-676`：`AppConfigSwitch.creatorStateWrite(…)` 只吃 AppConfig 快取，沒有覆寫參數。
- `DebugSwitchOverride.stored(environment:userRecordName:)`（`Services/FamilyCloud/AppConfigSwitch.swift:392-406`）只有測試在呼叫（`AppConfigSwitchTests.swift:200-231`）。
- `Views/Parent/SyncLabView.swift:84-87` 只是把選擇寫進 UserDefaults 的 `MemberSyncDebugOverride`。
- `SYNC_PR6A_DESIGN.md:540` 原本就寫「debugOverride 同時接上 DebugSwitchOverride.stored()」，沒有落實。

**第 1 項需要的接線（給開發線，依規格 §7.3 最後一列與審查意見；2026-09-24：七點都已做，「最終」後面是最終程式的位置）：**
1. `noteFamilySyncGate` 的 `debugOverride` 改傳 `DebugSwitchOverride.stored(…)`。這個函式刻意是同步的（不多任何 await，F15），所以 AppTransaction 的環境與這台的 userRecordName 要事先快取在記憶體（冷啟動、回前景、打開同步實驗室時各讀一次）。**最終**：閘門讀覆寫 `CloudKitSyncService.swift:797-828`（`debugOverrideReading()` 在 :798，交給 `effectiveOn` 在 :821-828）；環境與身分事先讀好放在記憶體 `:299-352`、`AppConfigSwitch.swift:575-601`。
2. 覆寫也要影響建立者寫進 `extSyncState` 的值。覆寫＝開時，目標是 `{on: true, generation: 驗證過的 AppConfig generation；沒有就用最後一次驗證過的值；再沒有就沿用記錄上的值或 0}`；覆寫＝關時，目標是 `{on: false, generation: 同樣的取法}`；沒有覆寫時維持現在的邏輯。仍然只有「釘住的建立者＝自己，而且記錄的建立者＝自己」的裝置才寫。**第 10 步的換世代完全靠這一條**：沒有它，generation 改了也不會換 epoch。**最終**：`AppConfigSwitch.swift:230-270`（有覆寫時 :241-246）；只有驗證過的建立者才寫 `CloudKitSyncService.swift:606-616`、`:663`；另外加了「由關轉開一定要換過世代」的重開防護，只擋建立者（:263-266、:278-313，段 10 開頭）。
3. **（審查新增）冷啟動的第一輪，不能在閘門還沒算出來時就做決定。** 做法二選一：第一輪同步之前先把環境與身分快取讀好；或者閘門還沒算出來（環境或身分快取還沒就緒）的那一輪，不寫開關、不停用記錄器、不做「開啟變關閉」的星星還原，最好整輪延後到閘門算出來再跑（這一輪如果照常走 1.16 上傳，A 的 extDataHash 會對不上，下一輪建立者路線就會出現舊版裝置的假警示，和 10-6 同一個原因）。原因：本腳本每次備份前都會把 App 滑掉，重開後第一輪如果當作「沒有覆寫」，A 會拿新鮮的 AppConfig＝0 把真實家庭的 extSyncState 寫成 off，B 會走「開啟變關閉」把星星還原、停用記錄器，那一輪之間加的星沒有事件。**最終**：兩個都做——同步那一輪先等讀取（`CloudKitSyncService.swift:556-564`），還是讀不到就整輪不做，並在設定頁同步卡顯示原因與［清除開關覆寫］（`:600-605`，處理見 §9 R6）。
4. **（審查新增）覆寫＝關、而且記錄上本來沒有 extSyncState 時不寫。** 和 `creatorStateWrite` 第 3 條（`AppConfigSwitch.swift:194-196`）同一個鐵則：開關從沒開過的家庭，1.16 的寫入序列一個位元都不多。**最終**：`AppConfigSwitch.swift:242`。
5. **（審查新增）不寫出比記錄上小的 generation。** 現在的 `creatorStateWrite` 只要不同就寫（`AppConfigSwitch.swift:197`），第 2 點「沿用記錄上的值或 0」的退路可能寫出比記錄小的值；下一輪讀到較大的 AppConfig generation 又會再換一次世代，全部待套用事件都變成舊世代。**最終**：`AppConfigSwitch.swift:245`、`:256`。
6. **（審查新增）同步實驗室加一行「最後一輪讀到的家庭記錄」：ext 的 on、generation、epoch**（例如 `ext on=false gen=1 epoch=1A2B3C4D`；記錄上沒有擴充欄位時寫明沒有）。本腳本在 2-1、2-2、10-1、10-3、10-5、10-6、§9、§10 用它確認家庭記錄的實際狀態，本文件簡稱「ext 那一行」。沒有這一行時的退路是在 Console 看 family-FSXLS3UC5F 的 extSyncState，但它是 Bytes 欄位，要複製內容交給 Claude 解碼，實測當天不實用。**最終**：`SyncLabView.swift:137-152`、`:197-208`；關閉中多帶 `offEpoch=`，下一行是讀取時間，而且是「這一輪開始時」讀到的記錄（格式與注意事項見 §3.3）。
7. 補測試：AppConfig＝0 加上覆寫開，建立者寫出 on＝true 與 extEpoch、成員走成員路線；覆寫關時建立者寫出 on＝false（記錄上本來沒有就不寫）；清掉覆寫而且 AppConfig＝0 是新鮮可信的，建立者寫出 on＝false；冷啟動閘門還沒就緒的那一輪不寫開關、不停用記錄器；generation 不倒退；App Store 環境時存下的覆寫值無效（既有的 `testStoredOverrideIsAlsoGatedByTheEnvironment` 已涵蓋閘門本身）。**最終**：`AppConfigSwitchTests.testReopeningWithoutANewGenerationIsBlockedOnBothPaths`（`AppConfigSwitchTests.swift:661`）、`testOverrideReadingIsNotReadyUntilEnvironmentAndIdentityAreKnown`（`:764`）；`CreatorRouteTests.swift:1637`、`:1678`、`:1720`、`:1766`、`:1809`（段 10 的順序、未就緒原因與清除、ext 那一行、成員不被擋、建立者被擋）。

**第 4 項：ee5f005 的 PR7 修正對本腳本的影響**（PR7 修正輪的獨立驗收（本機實測資料夾 `~/DianDianTest117/PR7FIX_VERDICT.md`）功能面全部通過，唯一必修是錄音測試的註解，不影響本腳本）

| 項目 | ee5f005 的行為 | 本腳本的處理 |
|---|---|---|
| 成員暱稱（必修 3） | 成員路線才出現「這台的暱稱」列（`SettingsView.swift:1085-1090`）；§6 畫面也有暱稱欄 | 2-1 在 B 設「第二支手機」。之後 A 的核准卡、刪除橫幅、「最近刪除」、兩段式卡片都寫這個名字（沒設時是「未命名的裝置」或「另一位家長」） |
| §6 自動跳出（必修 5） | 家長區會自動跳出全螢幕，接著自動要 PIN；關過一次（完成、暫時不要、稍後再說）這次開 App 就不再自動跳（`ParentTabView.swift:117-160`） | 2-3、10-7、段 11 都寫兩條路：自動跳出，或從設定頁的「開始檢視」鈕、「開始雙向同步（有修改要先檢視）」列進去 |
| §6 備份入口（必修 4） | 設定 → 資料管理 →「雙向同步前的備份」（有備份檔才出現），可以分享 | 仍以容器備份為主；需要時從這一頁分享 |
| 開關關閉時的還原與提示（必修 6） | 啟用過的成員第一次走回 1.16 路線時，把含待套用事件的星星還原成家庭資料；之後雲端共享卡一直顯示「雙向同步暫停中…」，不會回到中性說明 | 10-3 只寫這個行為；§10 第 2 項以 `state:` 與 ext 那一行判斷，不看卡片有沒有回到中性說明 |
| §4.8 旗標自己翻回來（必修 1） | 驗收通過 | 仍然全程不按［加進家庭］，照 §9 R2 處理 |
| 手動同步（PR7 驗收建議 1） | 「立即同步並檢查狀態」只在雙向路線上順帶跑家庭同步（`SettingsView.swift:2196`） | 【A 同步】／【B 同步】分路線寫（§3.3） |

**ee5f005 當時列的三個已知問題，最終程式都已修**（2026-09-24）：
- 兌換的扣星事件被家長略過之後再按「拒絕」會多退：退回現在跟著配對扣星的結局——扣星略過就一起略過、扣星還在卡上就一起等、扣星扣過才照常退（`StarEventLedger.swift:678-756`、`:854-873`）；扣星還在舊世代卡上時「拒絕」反灰（`RewardManagementView.swift:155-168`、`:296-320`）。本腳本仍全程只按「同意」（§2.2）。
- 關閉期間 A 用 1.16 路線寫家庭資料時不維護 extDataHash：現在只要記錄上有 extEpoch，1.16 那一段寫入就帶 extDataHash 與 extStarsWritten（`CloudKitSyncService.swift:1782-1810`、`CreatorPublishPlanner.swift:798-813`）。10-6 不再有舊版裝置的假警示。
- 刪除紀錄與 vault 記的裝置顯示名稱：改寫建立者在「設定 → 家長帳號共享 → 這台裝置的名稱」自己取的名字，沒取就不寫（`DeletionVault.swift:73-106`、`CloudKitSyncService.swift:1524-1532`）。這一列只在建立者路線出現（`SettingsView.swift:1099-1104`），本腳本不必設。

**最終程式仍留著、本腳本用操作避開的已知限制**（規格 §9，要不要接受由主對話決定）：
- F27（`SYNC_1.17_SPEC.md:1128`）：建立者裝置照 1.16 上傳時，某個小孩的星星交代不出來，那個小孩那一輪不結算；其中「建立者的退回被帳本扣住＋這個小孩同時有交代不出來的變動」會淨多。要三個條件同時成立。本腳本只有 A 一台建立者裝置、A 從不按「拒絕」、關閉期間（10-1 到 10-6）A 不動任何星星，走不到。
- F25（`SYNC_1.17_SPEC.md:1126`）：建立者裝置記的舊世代退回上卡、預設略過。同樣要 A 按過「拒絕」才會有，本腳本不會遇到。
- **關閉期間拒絕兌換**（0f09c2f 驗收新找到、之前就有的缺口，本機實測資料夾 `~/DianDianTest117/REOPEN_VERDICT.md` 建議 1；延到下一版修）：扣星還在舊世代卡上時關掉開關，關閉期間按「拒絕」，換世代重開後照預設略過會多出 cost 顆。本腳本全程只按「同意」，§9 R0 第 4 步另外明寫「開關關閉期間不要按拒絕」。
- **低於 minBuild 時的假舊版卡**（0f09c2f 造成，同一份驗收建議 2；延到下一版修）：低於 minBuild 期間建立者手機的一般加扣星，升級後會跳出假的「舊版覆寫」卡。本腳本全程不改 minBuild（維持 0），走不到。

### 0.2 備案（本腳本不採用，要 Austin 明確同意才能用）

如果覆寫接線來不及，可以在 1.17 上架前，把 Production 的 appconfig-v1 暫時改成 memberSyncEnabled＝1、generation＝1，走正式的開關路徑測。這樣不用改程式，而且比覆寫更接近正式上線的路徑。但它違反這次的前提「memberSyncEnabled 維持 0」，而且只有兩個條件同時成立時才安全：1.17 還沒上架（包括分階段發布），以及 TestFlight 測試員只有 Austin 的兩個 Apple ID（§0.1 第 6 項）。測完要立刻改回 0，正式開啟時 generation 要設成 2。

---

## 1. 前提

### 1.1 裝置

| 代號 | 裝置 | Apple ID | 家庭角色 | 測試時的版本 | 備註 |
|---|---|---|---|---|---|
| A | Austin 的主手機 | mchiao（`_1095e3d7…`） | 建立者，家庭代碼 FSXLS3UC5F | TestFlight 1.17.0 (N) | 現在是 App Store 1.16.0 (2)。前一天改裝 TestFlight，資料留在原本的容器 |
| B | 第二支手機 | sunfly（`_0544601f…`） | 成員（用代碼加入）；暱稱在 2-1 設成「第二支手機」 | TestFlight 1.17.0 (N) | 現在是 1.16.0 (2) |
| Mac | Mac 與模擬器 | 模擬器**不登入**任何 Apple ID | 不是家庭成員 | Debug build | 只做 CloudKit Console、devicectl 備份、單元測試與畫面檢查 |

規格要的 C（第二個成員 Apple ID 或小孩 iPad）、D（建立者 Apple ID 上的 1.16 裝置）、E（成員 Apple ID 上的第二台）都沒有。模擬器也當不了 C、D、E：
- Debug build 連的是 Development 環境（`KidHabitTracker.entitlements` 沒有指定 iCloud 容器環境），進不了 Production 裡的這個家庭。
- 模擬器登入 mchiao 或 sunfly，會把真實資料經私有庫鏡射拉進來，之後任何清除都會同步回去。這正是 9/19 事故的型態，所以不做。

### 1.2 為什麼只能在真實家庭上跑

- 規格 §11.3 要求「先在 Development 用測試 Apple ID 全部跑過，再用 TestFlight 在 Production 跑一次主線」。Austin 無法建立測試 Apple ID，第一段做不到。
- 用 Austin 自己的 Apple ID 在 Development 跑主 App 也不行（規格 §10.2）：Development 的 mchiao 私有庫存著 4EE7QP 的救援資料，雲端只剩這一份（另一份在 `~/DianDianRecovery-20260919`）。主 App 一登入就會把它拉進來，之後任何清除都會同步回雲端。主手機也絕對不能裝 Debug build。
- 所以唯一的做法是：兩台都裝 TestFlight 版（Production 環境），在 Austin 真實的家庭 FSXLS3UC5F 上，用規格 §7.3 的本機除錯覆寫，只替這個家庭打開雙向同步。每一步都動在真實資料上，所以每一段都要事前備份、事後比對，出事要有退回步驟（§9）。

### 1.3 為什麼其他家庭不受影響

```
                   Production 公開庫（iCloud.com.austinweng.KidHabitTracker）
 ┌────────────────────────────────────────────────────────────────────────────┐
 │ AppConfig  appconfig-v1   memberSyncEnabled＝0（全程不改）                      │
 │            → 所有沒有覆寫的 1.17 裝置：開關關閉，行為和 1.16 相同                   │
 │ FamilySync family-FSXLS3UC5F   extSyncState 只有 A 會寫，全庫只有這一筆會變成 on │
 │ FamilyMember family-FSXLS3UC5F-m-<sunfly>   B 自己建、自己寫，只有 B 刪得掉      │
 └────────────────────────────────────────────────────────────────────────────┘
          ▲ 條件寫入家庭記錄                         ▲ 只寫自己的成員記錄
          │ （建立者路線：合併 B、套用星星、發布）      │ （成員路線：從不寫家庭記錄）
 ┌────────┴───────────────────┐              ┌────────┴───────────────────┐
 │ A 主手機  mchiao  建立者      │  <── 讀 ──   │ B 第二支手機  sunfly  成員    │
 │ TestFlight 1.17（sandbox）   │   家庭記錄    │ TestFlight 1.17（sandbox）   │
 │ 同步實驗室：強制開啟           │              │ 同步實驗室：強制開啟           │
 └────────────────────────────┘              └────────────────────────────┘
   覆寫只在兩個條件同時成立時有效：環境是 sandbox（TestFlight）或 xcode（Debug），
   而且這台的帳號在允許名單（mchiao、sunfly）。App Store 版的環境是 production，
   看不到選單，存下的值也不算數。

 Mac：CloudKit Console（唯讀快照；只改 appconfig-v1 的兩個欄位）、devicectl 容器備份、
      模擬器（不登入 Apple ID；跑單元測試與畫面檢查；進不了這個家庭）
```

- memberSyncEnabled 全程維持 0。其他任何 1.17 裝置讀到的都是「驗證通過而且是 0」，effectiveOn＝false，行為和 1.16 相同（`AppConfigSwitch.swift:143-145`）。1.13 與 1.16 根本不讀這些欄位。
- 覆寫的兩道執行期閘門：`DebugSwitchOverride.isAvailable`（`AppConfigSwitch.swift:364-368`）與允許名單（:356-359）。存下的值在讀取端再過一次同樣的閘門（:392-406）。
- 全家是否雙向寫在 family-<code> 的 extSyncState，只有 family-FSXLS3UC5F 會被寫成 on。
- 測試中會暫時改 appconfig-v1 的兩個欄位：heldChildDeletionHours（24 改 1 再改回 24，第 7 步）與 generation（0 改 1，第 10 步）。這兩個欄位都不會打開任何家庭的開關，只影響已經處於雙向的家庭，也就是只有 FSXLS3UC5F。1.17 還沒上架，除了 TestFlight 版也沒有別的 1.17 裝置。測完 generation 停在 1，正式開啟時要設成 2。
- 改這兩個欄位時如果點錯、把 memberSyncEnabled 改成 1，裝了 TestFlight 1.17 的家庭都會被打開。§0.1 第 6 項（測試員只有 Austin 的兩個帳號）就是把這個風險限在 FSXLS3UC5F；每次改完也都要重新抓取、確認 memberSyncEnabled 仍是 0。

### 1.4 18 步對照表

| # | 規格內容（簡述） | 本次 | 在哪一段 |
|---|---|---|---|
| 1 | 開關關閉時和 1.16 相同（重跑 1.16 的 2a 到 2f） | 做（2a 到 2d；2e、2f 選做） | 段 1 |
| 2 | 覆寫打開，B 第一次啟用出現 §6 畫面 | 做 | 段 2 |
| 3 | A 在核准卡輸入 PIN 核准 B | 做 | 段 2 |
| 4 | B 新增、改獎勵、兌換，A 合併、C 也拿到；B 修改被捨棄過的項目 | 部分：沒有 C | 段 3 |
| 5 | A、B、C 同一分鐘加星；A 加星後立刻同步 | 部分：沒有 C | 段 4 |
| 6 | B 刪任務，A 出橫幅並在「最近刪除」復原 | 做 | 段 5 |
| 7 | B 刪小孩，A 延遲卡、撤銷；再刪一次、到期、兩段式卡、保留 | 做（到期縮成 1 小時） | 段 6、7、9 |
| 8 | C（小孩 iPad）送出、B 審核、退回不被蓋回 | 變體：由 A 扮小孩代替 C | 段 8 |
| 9 | 移除 C | 變體：移除 B 再重新允許（選做） | 段 11 |
| 10 | 關閉、關閉期間加扣星、generation 加 1 重開、§6.5 | 做（要改 Production 的 generation） | 段 10 |
| 11 | A 刪除整個家庭 | 做不到：會刪掉真實家庭 | §8 |
| 12 | D：建立者 Apple ID 上的 1.16 裝置 | 做不到：沒有 D | §8 |
| 13 | 全勤：關閉再打開、金額 3→4→3→4 | 做（前提兩條：真實小孩現在還有沒完成的任務，而且今天沒領過全勤） | 段 8 |
| 14 | E：成員 Apple ID 上的第二台 | 做不到：沒有 E | §8 |
| 15 | 覆寫的執行期判斷 | 部分：只驗得到「TestFlight＋允許名單看得到」；App Store 環境上架後補 | 段 8、§8 |
| 16 | A 在「寫入成功、改本機之前」被強制關閉 | 做不到：TestFlight 版掛不了除錯器 | §8 |
| 17 | A 的兩台 1.17 一台離線超過 24 小時 | 做不到：沒有第二台 mchiao 裝置 | §8 |
| 18 | A、B 同時操作觸發家庭記錄寫入衝突 | 做不到：只有 A 會寫家庭記錄 | §8 |

---

## 2. 風險評估

### 2.1 會動到真實資料的地方

| 風險 | 會動到什麼 | 可能性 | 事前 | 出事時 |
|---|---|---|---|---|
| **第 2 步起**：A 第一次在真實記錄上寫擴充欄位、合併 B 的成員記錄 | family-FSXLS3UC5F 的內容、A 本機 | 低 | 前一天與每段前後的容器備份、匯出家庭資料、Console 快照；每段後比對真實小孩的星星、逐人任務紀錄與兌換筆數；開 A 之前先確認 A 剛同步成功（避免把沒發布的本機修改變成「無法解釋差異」） | §9 R0 緊急停止。成員刪錯的用 A 的「最近刪除」復原、延遲中的按「撤銷」、等決定的按「保留」（§9 R1）。**匯入家庭資料救不回刪除**（§9 R5） |
| **第 2 步**：B 第一次啟用時，單向期間的修改被「canonical 全勝」移除 | B 本機（不影響 A） | 中：B 如果平常有另一位家長在用，一定會列出真實項目 | 開始前問清楚 B 平常有沒有人用；檢視畫面逐項看；App 自動存 PreActivationBackup，加上容器備份 | 按「暫時不要，維持單向」退出，B 覆寫改「強制關閉」，照 §10 第 2 項把兩台關好 |
| **第 7 步**：成員刪小孩 | 小孩與他的全部紀錄；按錯人時就是真實小孩 | 低 | 測試小孩名字刻意不同；確認框會寫出名字；延遲只有 1 小時，期間只按撤銷；到期後在卡片上只按保留 | A 的「最近刪除」撤銷或復原（完整資料存在 A）；只要沒人按「刪除」，日記就不會丟 |
| **第 13 步**：全勤獎勵開關 | 每一位小孩今天的全勤星星 | 中 | 兩個前提都要成立：① Angela、Patty 現在都還有沒完成的任務（打開時才不會替他們補發，`PointsService.swift:109-145`）；② 今天都還沒領過全勤（關閉與加減鈕只看今天領過沒、不管任務完成了沒，`PointsService.swift:155-201`；全勤日期會跨裝置同步，`SnapshotSchema.swift:195-196`）。② 用 8-2 前的中途備份 2 查 B 的摘要。記下 B 原本的設定，最後改回 | 真實小孩星星一變就緊急停止 |
| **收尾 §10 第 3 項**：A 刪測試小孩 | 被刪的小孩與他的全部紀錄；按錯人時就是真實小孩 | 低 | 每按一次「刪除」前先截圖確認框、核對名字 | **沒有退路**：A 自己刪的不會進「最近刪除」，匯入家庭資料也救不回 |
| 兌換請求按了「拒絕」 | 那位小孩的星星 | 低：原本多退的 bug 已修，退回跟著扣星的結局、淨額 0；扣星還在舊世代卡上時「拒絕」反灰（§0.1 最後一段）。例外：開關關閉期間卡片被清掉、「拒絕」不再反灰，這時按了，重開後照預設略過會多出 cost 顆（已知缺口，§9 R0 第 4 步） | 全程只按「同意」（§2.2；也避開規格 F27），關閉期間尤其不按 | 記錄數字，照 §9 R2；關閉期間按到的，照 §9 R0 第 4 步（先不要重開，截圖、備份交給 Claude） |
| 改 Production 的 appconfig-v1（第 7、10 步） | 所有處於雙向的家庭（目前只有這一個）；點錯欄位改到 memberSyncEnabled 時是所有裝 TestFlight 的家庭 | 低 | 只用開發者模式；每次改完重新抓取核對；§0.1 第 6 項 | 照 §10 改回；generation 記成 1 |
| 覆寫忘了關，或改回「跟隨」時家庭記錄仍是 on | A、B 在 AppConfig 快取過期（1 小時）後回到雙向 | 低，只影響這個家庭 | §10 第 2 項：兩台都看到 `ext on=false gen=1` 才改回「跟隨遠端開關」 | 改回「強制關閉」；改裝 App Store 版之後覆寫自動失效（環境閘門） |
| 每次備份前把 App 滑掉，重開後的第一輪同步 | 真實家庭的 extSyncState、B 的記錄器 | 低：讀不到環境或身分的那一輪整輪不做（`CloudKitSyncService.swift:556-564`、`:600-605`） | §3.4 第 4 步：重開後檢查 | 雙向期間 ext 那一行變成 `on=false`、或 B 出現「雙向同步暫停中」→ §9 R0；雲端共享卡出現「這台設定了同步實驗室的開關覆寫，但讀不到…」→ §9 R6（不是緊急停止） |
| A 從 App Store 1.16 換成 TestFlight 1.17 | A 本機 | 低：開關關閉時行為和 1.16 相同，不改主容器 schema | 先裝 B；A 裝之前完整備份，裝完比對 | 資料不對就停，**不要刪 App** |
| 假卡片或假警示（§0.1 最後一段） | 測試小孩的星星顯示、A 的設定頁 | 低：ee5f005 列的三個已知缺口都已修，照本腳本的順序沒有已知的假警示 | 附錄 A 的帳本；全程不按［加進家庭］ | 截圖，照 §9 R2 判斷 |
| 公開庫多一筆 B 的成員記錄 | 隱私 | 一定發生 | 內容和 family-<code>（`_world` 可讀）是同一份家庭資料；FamilyMember 沒有 `_world` 讀取權 | 留著，正式上線沿用 |
| 家裡還有其他登入 mchiao 或 sunfly、裝著點點任務的裝置（尤其 1.13） | 那台的本機資料；1.13 收到小孩刪除標記會硬刪 | 未知 | 開始前清點（§5 第 3 項） | 有的話先回報，再決定要不要開測 |

### 2.2 全程禁止

- A、B 都不按「刪除整個家庭」「只清除這台裝置」「離開家庭並清除這台裝置」「清除這台裝置的資料」。
- 任何卡片上都不按紅色「刪除」。唯一例外是 §10 清理時：A 刪「測試寶17」「測試寶17乙」，以及 B 上名字是這兩位的兩段式卡片。
- **任何兌換請求都只按「同意」，不按「拒絕」**（A「獎勵」tab 的「待處理兌換請求」）。原本的理由（扣星被略過之後再拒絕會多退）在最終程式已修：退回跟著配對扣星的結局，淨額 0（`StarEventLedger.swift:737-741`、`:854-866`），扣星還在舊世代卡上時「拒絕」反灰（`RewardManagementView.swift:155-168`）。仍然只按「同意」：少一條要核對的路，也避開建立者退回在關閉期間的已知限制 F27（§0.1 最後一段）。**開關關閉期間尤其不能按「拒絕」**：A 回到 1.16 路線後舊世代卡被清掉、「拒絕」不再反灰，按了之後重開照預設略過會多出 cost 顆（已知缺口，下一版修；§9 R0 第 4 步）。
- 不對 Angela、Patty 做任何會動星星的操作（審核、兌換、約定、補救任務）。
- 不按［加進家庭］。出現任何星星確認卡先截圖，照 §9 R2 處理。
- 不動旅行回憶；不切換「啟用 iCloud 同步」與旅行共享開關。
- 不刪 App；A 不裝 Debug build；模擬器不登入 mchiao 或 sunfly。
- Console 只做本文件列出的動作，一律用開發者模式，不按「Act as iCloud Account」；不按 Reset Development Environment。

### 2.3 看到這些就緊急停止（照 §9 R0）

- Angela、Patty 的星星、任務、成長紀錄、日記，任何一項和基準不同（摘要的「成員」「全勤」「真實小孩逐人明細」）。
- A 出現紅字，或出現「這個家庭已被刪除」頁、「你已被移出這個家庭」頁（A 不應該出現）。兩種紅字除外：雲端共享卡的覆寫未就緒紅字（「這台設定了同步實驗室的開關覆寫，但讀不到…」）照 §9 R6；同步實驗室的「要先把 generation 加 1」紅字照 §9 R7。兩者都不是緊急停止。
- A 出現任何真實小孩的刪除卡片、延遲橫幅或星星確認卡。
- 任何一步的星星比帳本多（重複加星，規格 F1）。
- 雙向期間（2-2 之後到 10-1 之前、10-6 之後到 §10 第 2 項之前），ext 那一行不是因為你的操作而變成 `on=false`，或 B 的雲端共享卡突然變成「雙向同步暫停中」（多半發生在冷啟動之後，代表 §0.1 第 1 項第 3 點沒做好）。

---

## 3. 記號、測試資料與固定操作

### 3.1 記號

- **A**＝主手機，**B**＝第二支手機，**Mac**＝Mac。
- **雲端共享卡**＝設定 →「家長帳號共享」區裡標題「雲端共享」的那張卡。
- **覆寫**＝同步實驗室裡的「本機開關覆寫」三選一：跟隨遠端開關／強制開啟／強制關閉。
- **ext 那一行**＝同步實驗室「診斷」的第一行：這次開 App 最後一輪**開始時**讀到的 family-FSXLS3UC5F。開啟時例如 `ext on=true gen=0 epoch=1A2B3C4D`，關閉中多一個 `offEpoch=…`（例如 `ext on=false gen=0 epoch=1A2B3C4D offEpoch=1A2B3C4D`），下一行是「讀取時間：…」。另外三種寫法、以及「A 改開關那一輪看不到自己寫的值」見 §3.3。
- **E1、E2**＝家庭記錄 `extEpoch` 的第一個值（2-2 寫出）與換世代後的值（10-5 寫出）。ext 那一行的 epoch、offEpoch 只印前 8 碼（`FamilyRecordExtras.swift:301-307`），下文寫成 `<E1>`、`<E2>`；和 Console 的 extEpoch 對前 8 碼。
- **第二支手機**＝B 的暱稱（2-1 設定）。沒設暱稱時，下文所有「第二支手機」在 A 上會顯示成「未命名的裝置」（核准卡、移除提示）或「另一位家長」（刪除橫幅、「最近刪除」）。
- **星星寫法**：「測試寶17 A＝4／B＝4」指兩台的目前星星；累積星星另外寫「累積 4」。
- **截圖**一律存到 Mac 的 `~/DianDianTest117/shots/`，檔名用「段-步-裝置-內容」，例如 `2-3-B-review.png`。

### 3.2 測試資料

| 名稱 | 種類 | 設定 | 用在哪一步 |
|---|---|---|---|
| 測試寶17 | 小孩 | A 建立 | 主要的測試小孩 |
| 測試寶17乙 | 小孩 | A 建立 | 第 7 步的刪除對象（要有不是 0 的星星，才驗得出基準暫存） |
| 測試獎勵17 | 獎勵 | A 建立，花費 2 | 第 1、4、10 步兌換 |
| 測試獎勵17b | 獎勵 | A 建立，花費 1 | 第 1 步 B 的單向刪除 |
| 任務17-1 | 任務 | 簡單 (1星)，指派給測試寶17，每天 | 第 1 步 A 通過 |
| 任務17-2 | 任務 | 普通 (2星)，測試寶17，每天 | 第 1 步 A 退回；第 6 步 B 刪除、A 復原；第 13 步重交通過 |
| 任務17-3 | 任務 | 困難 (3星)，測試寶17，每天 | 第 1 步 A 通過 |
| 任務17-4 | 任務 | 困難 (3星)，測試寶17，每天 | 第 5 步 A 通過 |
| 任務17-5 | 任務 | 普通 (2星)，測試寶17，每天 | 第 5 步 B 通過 |
| 任務17-6 | 任務 | 簡單 (1星)，測試寶17，每天 | 第 5 步 A 通過後立刻同步 |
| 任務17-7 | 任務 | 普通 (2星)，測試寶17，每天 | 第 8 步 B 通過 |
| 任務17-8 | 任務 | 簡單 (1星)，測試寶17，每天 | 第 8 步 B 退回；第 13 步重交通過 |
| 任務17乙-1 | 任務 | 困難 (3星)，測試寶17乙，每天 | 段 1 A 通過，讓乙有 3 顆 |
| 任務17-0、任務17乙-0 | 任務 | 普通 (2星)，兩位各一個 | **只有**在 A 或 B 的「每日完成獎勵」是開的時候才建；第 13 步以前一直不做，避免提前觸發全勤 |
| B單向任務17 | 任務 | B 在單向期間建立，簡單 (1星)，測試寶17乙 | 第 2 步被捨棄；第 4 步重新上架後要傳到 A |
| B新任務17 | 任務 | B 在第 4 步建立，普通 (2星)，測試寶17乙 | 第 4 步 |

B 建的兩個任務刻意指派給測試寶17乙，讓測試寶17 的「今天全部完成」只由 17-0 到 17-8 決定。測試小孩的名字都用「測試寶」開頭：摘要腳本用這個前綴把真實小孩和測試小孩分開。

### 3.3 固定操作

> 本節引用的程式行號是最終程式（提交 0f09c2f）的。**介面分支合併後 SettingsView 行號會再位移**（claude/1.17-ui25 改過 `SettingsView.swift`），到時以段落內容為準。

- **【進家長】**：「誰在使用？」→ 點下方的「家長管理」按鈕 → 輸入家長 PIN → 進「家長管理台」。
- **【切小孩 X】**：家長管理台的箭頭（離開家長模式；手繪塗鴉與經典簡約在左上角，糖果貼紙與清爽繪本在右上角）→「誰在使用？」→ 點 X。回家長：小孩畫面左上角的小房子圖示 →「誰在使用？」→【進家長】。
- **【小孩送出 T】**：小孩的「今天」→「今天的任務」找到 T → 按卡片右側的圓形勾勾，卡片變成沙漏（等爸媽確認）。
- **【通過 T】**：家長「審核」tab →「待審核」→ T 那一列按「通過」。
- **【退回 T】**：「審核」→ T 那一列按「退回」→「退回原因」填「測試退回」→ 右上「確定退回」。
- **【A 同步】／【B 同步】**：做法要看這台現在走哪一條路線（ee5f005 的行為；最終程式相同，「立即同步並檢查狀態」仍只在雙向路線上順帶跑家庭同步，`SettingsView.swift:2247-2257`）。

| 這台現在 | 怎麼做 |
|---|---|
| **雙向路線**：A 在 2-2 之後到 10-1 之前、10-6 之後到 §10 第 2 項之前；B 在 2-1 之後到 10-3 之前、10-7 之後到 §10 第 2 項之前（等待建立者、等檢視、被移出也算） | 設定 → 下捲到「iCloud 同步」→ 按「立即同步並檢查狀態」，等按鈕從「檢查中…」變回來。它會立刻跑一輪家庭同步，不受回前景 60 秒節流限制；A 另外會強制跑一次新成員查詢（`SettingsView.swift:2239-2267`；新成員查詢在 `:2252-2254`，家庭同步在 `:2255-2257`） |
| **1.16 路線**：段 1、2-1 與 2-2 之前、10-1 之後的 A、10-3 之後的 B、§9 R0 之後、§10 第 2 項之後 | 上面那顆按鈕在 1.16 路線上 **不跑家庭同步**（ee5f005 起如此，最終程式相同），只存檔、抓鏡射診斷（`SettingsView.swift:2255`：只在雙向路線上才順帶同步；ee5f005 是 `:2196`；9abeaf8 是每次都跑）。改用【重讀開關】，它一定會跑一輪同步（`SyncLabView.swift:123-133`）；不想開同步實驗室，就按 Home 回主畫面、等 60 秒以上再點回 App（回前景同步有 60 秒節流） |

- **【一輪來回】**（只在兩台都是雙向路線時用）：【B 同步】→ 等 10 秒 →【A 同步】→ 等 10 秒 →【B 同步】。

```
 B 做修改 ─【B 同步】→ B 的成員記錄 ─【A 同步】→ A 合併、套用星星、寫家庭記錄 ─【B 同步】→ B 看到結果
```

- **【同步實驗室】**：設定 → 最下面「關於與隱私」→ 連點「版本」那一列 7 次（`SettingsView.swift:2441-2463`，連點計數在 `:2455-2457`）→ 輸入家長 PIN（副標「開發者選項需要家長同意，請輸入家長 PIN。」）→ 出現「同步實驗室」。看完按右上「完成」。
  - 「本機開關覆寫」：跟隨遠端開關／強制開啟／強制關閉。
  - 「遠端開關狀態」：「可信」「不可信」「無法驗證」或「從未成功讀取」，下面是「讀取時間：日期 時間」與一行摘要，例如 `on=false gen=0 minBuild=0 heldHours=24`（這是 AppConfig 快取，不是家庭記錄；最終程式 `SyncLabView.swift:98-121`、`:184-193`）。
  - 「立刻重讀開關」：重讀 AppConfig 並立刻跑一輪同步（`SyncLabView.swift:123-133`）。
  - 「診斷」由上到下（2026-09-24 對照最終程式 `SyncLabView.swift:137-162`）：ext 那一行、它的「讀取時間：時:分:秒」、（只在建立者裝置、重開被擋時）一段紅字、`override:`、`state:`、`upload:`、`creatorRound:`、`memberRecord:`。
    - **ext 那一行**有四種寫法（`SyncLabView.swift:197-208`、`FamilyRecordExtras.swift:284-327`；三句中文的原文在 `Localizable.xcstrings:33214`、`:33238`、`:33262`）：
      - 讀到開關：開啟時 `ext on=true gen=0 epoch=1A2B3C4D`；關閉中多一個 `offEpoch=…`，例如 `ext on=false gen=0 epoch=1A2B3C4D offEpoch=1A2B3C4D`。epoch、offEpoch 都只留前 8 碼。offEpoch＝開關關閉那一刻的 epoch（`AppConfigSwitch.swift:289-293`）：**和 epoch 相同＝關閉之後還沒換過世代**，這時建立者重開會被擋（§9 R7）；**不同＝已經換過世代**，可以重開（10-5 之後）。
      - 「ext：記錄上沒有擴充欄位（開關從沒開過）」：讀到記錄，但上面沒有 extSyncState 也沒有 extEpoch（2-2 之前）。
      - 「ext：這次開 App 還沒讀到家庭記錄」：冷啟動之後第一輪還沒讀到。等一下，或按「立刻重讀開關」。
      - 「ext：雲端沒有這個家庭的記錄」：只有可以建立家庭記錄的那一台（A）在記錄不見時才看得到，本實測不應該出現；A 出現就截圖、照 §9 R0 停。
    - **ext 那一行的下一行「讀取時間：…」**是讀到那筆記錄的時間。兩個要注意的地方：
      1. **它是這一輪「開始時」讀到的記錄**（`CloudKitSyncService.swift:800-803`，在判斷開關與寫入之前），不包含這一輪自己寫出去的值（寫入成功之後不再更新，`:735-751`）。所以 A 改開關的那一輪（例如 10-1、10-5、R0 按「立刻重讀開關」），A 的 ext 那一行還是改之前的樣子，要**再跑一輪**才看得到自己寫的值：A 在 1.16 路線再按一次「立刻重讀開關」，在雙向路線按【A 同步】。B 不寫家庭記錄，A 寫完之後 B 跑一輪就看得到。
      2. **這一輪沒讀到記錄時，這一行停在上一次的讀數**：這一台不能建立家庭記錄（B 就是這種）而記錄又讀不到時，`performSync` 在閘門之前就返回（`CloudKitSyncService.swift:570-577`）；離線或讀取失敗（`:778-780`）、「啟用 iCloud 同步」關著（`:534-537`）也一樣。所以每次都要看讀取時間是不是剛剛。覆寫還沒就緒、整輪不做的那一輪，這一行照樣會更新（`:803` 在 `:804` 的判斷之前）。
    - **紅字**（只在建立者裝置出現：`SyncLabView.swift:146-152`、`CloudKitSyncService.swift:844-847`；原文 `Localizable.xcstrings:33190`）：「家庭記錄在開關關閉之後還沒換過世代，開關不會重新打開。要重新打開，先在 CloudKit Console 把 appconfig-v1 的 generation 加 1，再按「立刻重讀開關」。」處理見 §9 R7。B 不會出現這段紅字。
    - `override:`：同步閘門這一輪讀到的覆寫，`none`（跟隨遠端開關）、`on`、`off`，或 `not-ready`（存了覆寫、環境或身分還沒讀到，那一輪整輪不做，§9 R6）（`SyncLabView.swift:153-154`、`AppConfigSwitch.swift:558-565`）。
    - `state:` 是上一輪的角色與啟用狀態，例如 `role=member activated=true gen=0`。這台從沒走過雙向是 `-`；關閉之後 `role` 會留著、`activated` 變成 false（`SyncLabView.swift:210-214`、`StarEventRecorder.swift:469-481`）。
    - 建立者的 `creatorRound` 長這樣：`members=1/1 missing=0 skipped=0 applied=1 confirm=0 paired=0/0 held=0 unexplained=0 deletions=0 delayed=0 due=0 vaulted=0 attempts=1`（`paired`＝這一輪配對規則跟著略過的筆數／退回在等扣星的筆數，`CloudKitSyncService.swift:1713-1728`）。回到 1.16 路線之後這一行停在最後一輪建立者路線的值。
- **【重讀開關】**：【同步實驗室】→「立刻重讀開關」→ 確認讀取時間更新、摘要是預期的值 →「完成」。這一步一定會跑一輪家庭同步，所以也是 1.16 路線上的【A 同步】／【B 同步】。A 剛改過覆寫時，這一輪讀到的是改之前的記錄：要看 A 自己寫出去的值，再按一次「立刻重讀開關」（上面第 1 點）。
- **【看星星】**：設定 →「小孩管理」，每一列寫「等級名 · N 星」。累積星星在小孩的「我的」tab 統計區的「累積已獲得」（每種風格都有；糖果貼紙與清爽繪本的個人卡另有「累積 N 顆」）。

### 3.4 備份與比對（§11.4）

**【備份 A】／【備份 B】**（在 Mac 上，手機用線接好並解鎖；devicectl 是從手機往 Mac 複製，不會改手機上的東西；1.16 實測那次就是用 devicectl 拉 A 的容器，對 TestFlight 版也拉得下來）：

1. **先在手機上**：確認雲端共享卡不是「同步中…」，沒有開著 PIN 畫面、§6 檢視或任何確認框；然後從多工畫面把點點任務往上滑掉。這樣資料庫與偏好設定都會寫回檔案，拉下來的才是完整的一份。兩台都要備份時兩台都滑掉。
2. **在 Mac 上拉容器、立刻跑摘要**：

```zsh
xcrun devicectl list devices                     # 第一次先看兩支手機的 Identifier
D="<A 或 B 的 Identifier>"; X=A                   # 備份 B 時改 X=B
OUT=~/DianDianTest117/$(date +%Y%m%d-%H%M)-$X
mkdir -p "$OUT"
xcrun devicectl device copy from --device "$D" --domain-type appDataContainer \
  --domain-identifier com.austinweng.KidHabitTracker --source "Library" --destination "$OUT/Library"
xcrun devicectl device copy from --device "$D" --domain-type appDataContainer \
  --domain-identifier com.austinweng.KidHabitTracker --source "Documents" --destination "$OUT/Documents"
zsh ~/DianDianTest117/ddsummary.sh "$OUT" > "$OUT.summary.txt"; echo "摘要結束碼 $?"
sed -n '1,/^== 全勤/p' "$OUT.summary.txt"     # 印出容器版面、家庭、成員三段
```

3. **成功判定（每次都看；P4 的第一次最重要）**：
   - 摘要結束碼是 0。
   - 第一行是「== 容器版面：Library/Application Support」或「== 容器版面：Library/Library/Application Support」。後者代表 devicectl 把 `--destination "$OUT/Library"` 多套了一層 Library；ddsummary 兩種都讀得懂，之後每次都用同一個指令，版面就會一致，diff 也不會多一行。
   - 「家庭」下面剛好一列，「成員」裡有 Angela、Patty 各一列。
   - 結束碼是 2（找不到 store）、家庭那一列是空的、或沒有 Angela、Patty：這次沒拉成功。再拉一次；還是不行，前一天照 P4 的退路做，實測當天則停下來回報。
4. **重新打開 App。** 雙向期間（段 2 結束到 10-0、10-8 之後）的備份，重開後等第一輪同步完再看一次（ext 那一行如果還是「ext：這次開 App 還沒讀到家庭記錄」，再等一下或按「立刻重讀開關」）：A 的設定頁仍有「家庭成員」列、B 的雲端共享卡不是「雙向同步暫停中」、兩台 ext 那一行仍是 `on=true`（沒有 `offEpoch=`）。（2026-09-24 依最終程式改寫以下三點）
   - **雲端共享卡出現紅字**「這台設定了同步實驗室的開關覆寫，但讀不到 App 的安裝資訊（TestFlight 或 Xcode）…」或「…但讀不到這台的 Apple ID…」，下面有［清除開關覆寫］：這一台讀不到覆寫要的安裝環境或身分，這一輪**整輪沒同步**——沒寫開關、沒停記錄器、沒合併也沒上傳（`CloudKitSyncService.swift:556-564`、`:600-605`；`SettingsView.swift:1325-1344`）。不是緊急停止，**先不要按［清除開關覆寫］**，照 §9 R6 處理。
   - 沒有紅字、但上面三項任何一項不對：代表冷啟動那一輪把開關寫掉了。最終程式讀不到就整輪不做，照理不會發生 → §9 R0。
   - A 的設定頁多了「家裡有裝置還在使用舊版的點點任務」：最終程式冷啟動讀不到時不會照 1.16 上傳（上一點），關閉期間的 1.16 上傳也會維護 extDataHash，所以這不再是已知的冷啟動假警示 → 截圖，照 §9 R2 判斷。

**【摘要】與【比對】**（附錄 B 的腳本，只讀：先把資料庫複製到暫存資料夾再查，結束時自動刪掉暫存資料夾）：

```zsh
diff ~/DianDianTest117/<基準那一份>.summary.txt "$OUT.summary.txt"
```

摘要會列出：容器版面；家庭的全勤與扣星上限設定、刪除標記大小、旅行三欄；每位成員的目前與累積星星；**每位小孩上次領全勤的日期、顆數與「今天領過沒」**；**真實小孩（名字不是「測試寶」開頭）逐人的任務紀錄各狀態筆數與 pointsAwarded 合計、今天的任務紀錄、各狀態兌換筆數、成長紀錄／日記／約定筆數**；任務範本、獎勵、指派、任務紀錄、任務紀錄（對不到小孩，健檢用）、兌換、成長紀錄、日記、約定、等級的筆數；旅行、地點、照片數；1.17 的本機檔案（`SyncOutbox/`、`DeletionVault/`、`PreActivationBackup/`）與 outbox 的事件筆數；同步相關的偏好設定（`AppConfigCache`、`MemberSyncState.<代碼>` 等解成文字）。

**試跑紀錄（2026-09-23，只讀）**：用 `~/DianDianRecovery-20260919/` 底下 7 份真實備份跑過，全部結束碼 0、沒有錯誤訊息。12:49 基準的結果和 1.16 實測記下的基準一致（3 位成員星星 0、成長紀錄 2、範本 17、獎勵 9、旅行 3／3／3）；12:49 和 13:28 的 diff 正好是 1.16 實測留下的三處差異（刪除標記 0 變 196 bytes、範本 17 變 19、獎勵 9 變 10 其中 1 個已封存），真實小孩的逐人明細沒有差異；最完整的 restore_pull3 逐人明細合計 115 筆任務紀錄，和救援紀錄一致。另外用臨時建的合成容器驗過多套一層 Library 的版面、1.17 檔案與偏好設定的解碼、「今天領過全勤」的判斷；找不到 store 回傳 2、資料庫壞掉回傳 1，兩種情況暫存資料夾都有刪乾淨。試跑前後，48 個 store 與偏好設定檔的 SHA-1 完全相同。

**每一段都要單獨核對四件事（規格 §11.4）：**
1. 星星：測試小孩對照附錄 A 的帳本；Angela、Patty 的星星、「全勤」兩列與「真實小孩逐人明細」必須和基準完全相同。
2. 刪除標記：摘要裡家庭那一行的「刪除標記 bytes」只在有刪除的段落變大。
3. 旅行：旅行三欄（owner、url 長度、世代）與旅行三個筆數不變。
4. 已套用與已決定的星星事件筆數：不用 Austin 手動數。A 的 `SyncOutbox/FSXLS3UC5F.creator.json`（最近一次成功寫出的擴充欄位鏡像，含 epoch、已套用集合、已決定集合、全勤暫存器）會在每次備份裡，由 Claude 事後解碼、對照帳本；摘要另外印出兩台 outbox（`SyncOutbox/FSXLS3UC5F.json`）的事件筆數。

### 3.5 Console 快照（唯讀，Production）

用 Austin 已登入的 Chrome 打開 CloudKit Console → iCloud.com.austinweng.KidHabitTracker → **Production** → Public Database。只看、截圖，不按任何修改（§7 裡明列的三次 appconfig-v1 修改除外）。

| 看什麼 | 怎麼找 | 記下什麼 |
|---|---|---|
| 家庭記錄 | Records → FamilySync → recordName `family-FSXLS3UC5F` | Created By（應是 mchiao）、Modified By、Modified 時間；有沒有 ext 開頭的欄位；`extEpoch` 的值（字串，看得到）、`extWriter` 的值。`extSyncState` 是 Bytes 欄位，看不懂沒關係，以 ext 那一行為準 |
| 刪除標記 | FamilySync → `family-FSXLS3UC5F-tombstone` | 應該**不存在** |
| 成員記錄 | Records → FamilyMember → 查詢 `familyCode = FSXLS3UC5F` | 筆數；每筆的 recordName、Created By、`state`、`epoch`、`label`、`updatedAt` |
| 遠端開關 | Records → AppConfig → recordName `appconfig-v1` | 各欄位值（每次都確認 memberSyncEnabled＝0）、Created By 與 Modified By（都應是 `_1095e3d7…`） |
| Schema | Schema → Record Types、Indexes、Security Roles | 只在開始前截一次 |

---

## 4. 前一天的準備（約 1.5 到 2 小時，Austin 的部分）

| # | 誰 | 做什麼 | 完成的樣子 |
|---|---|---|---|
| P1 | 開發線 | 用**最終合併後的主線**打包，不是 ee5f005：含 adf211e 的覆寫接線與版號、c1b54cb 的重開防護與扣退配對、第三輪修正 0f09c2f 的「重開防護只擋建立者」與「建立者照 1.16 上傳時的結算」。版號 1.17.0 (2)（839c63a 的 `project.yml:33-34`；(1) 真機當機、(3) 做不了 10-4，都不能用）。用 testflight-上傳 skill 上傳；**不要把這個 build 加進外部群組「Family」**（§0.1 第 6 項）。記下 build 號 N：應該是 2，以 TestFlight 顯示的為準 | TestFlight 上有 1.17.0 (N)，開發線回報它是哪一個提交打包的 |
| P2 | Austin（Console，約 20 分）。**2026-09-23 22:04（台北）已部署**（本機實測資料夾 `~/DianDianTest117/DEPLOY_1.17_REPORT.md`） | 部署 Production schema。① **Development 先補齊**：2026-09-23 已在 Development 補齊 18 個欄位——FamilySync 的 extSyncState、extAppliedStarEvents、extDecidedStarEvents、extDailyBonus、extRosterJSON、extDeletionLogJSON、extHeldTombstonesJSON、extStarsWritten（Bytes）與 extDataHash、extWriter（String）；FamilyMember 的 contentHash、epoch、appVersion（String）、starEventsJSON、discardedJSON、activation（Bytes）、baseCanonicalAt（Date/Time）、schemaV（Int(64)），都沒有索引。完成後 FamilySync 15 欄、FamilyMember 14 欄、AppConfig 5 欄。② **Deploy 前在 Diff View 核對**：FamilySync 新增 11 行 ext 開頭的欄位（含 extEpoch）；FamilyMember 與 AppConfig 是整個新型別；FamilyMember.familyCode 有 QUERYABLE（recordName 沒有）；兩個新型別的權限照規格（FamilyMember `_world` 無、`_icloud` Read＋Create、`_creator` Write；AppConfig `_world` Read、`_icloud` Read、`_creator` Write；FamilySync 維持 `_world` Read、`_icloud` Create、`_creator` Write）；沒有任何刪除行。③ FamilySync 四個 1.16 舊欄位的自動索引（1.16 稽核 A2）**不在這次部署處理**，另外單獨部署。④ 部署後截圖 Record Types、Indexes、Security Roles。**實際部署時**：Diff View 出現 5 行「−」（`RECORD TYPE FamilySync (` 與四個舊欄位）。逐行重建證明是 FamilyMember 依字母排在 FamilySync 前面造成的文字對齊副作用：Changes 分頁沒有任何 Delete／Remove，部署後讀回四個舊欄位、10 條索引與三行權限都和部署前相同（報告 §0、§2.2、§3） | 截圖存好；實測當天開工時在 Production 看一眼 FamilySync 有 ext 欄位 |
| P3 | Austin（Console 開發者模式，約 10 分）。**2026-09-23 22:10 已建**（本機實測資料夾 `~/DianDianTest117/DEPLOY_1.17_REPORT.md` §4） | 建 appconfig-v1：memberSyncEnabled＝0、generation＝0、minBuild＝0、heldChildDeletionHours＝**24**（明確填，規格 §5.3）、note「1.17 remote switch」（實際建立時 note 留空，note 沒有程式作用）。**不要按 Act as iCloud Account**。Save 第一次常只捲動，要再按一次。存完用名字重新抓取，確認 Created By 與 Modified By 都是 `_1095e3d7…`（實際：兩者都是 `_1095e3d78c9d7b880c11aa725ed5f173`，和 `AppConfigSwitch.swift:34` 相同）。Production 的開發者模式如果建不了，停下來改走規格 §7.2 第 1 層的退路，實測延後 | 記錄存在，值正確；實測當天開工時用名字重新抓取一次，確認 memberSyncEnabled 仍是 0 |
| P3b | Austin（App Store Connect，約 5 分） | TestFlight → 內部群組「測試」與所有外部群組：拿得到 1.17.0 (N) 的只有 mchiao、sunfly 兩個帳號（§0.1 第 6 項）。外部群組「Family」2026-09-24 00:44 已清理到只剩 sunfly、公開連結已關（§0.1 第 6 項）：仍要確認 1.17.0 (N) **沒有**加進這個群組 | 名單截圖存好 |
| P4 | Austin（約 50 分） | **先 B 後 A，每一台都照 §3.4 備份。** ① B：把 App 滑掉 →【備份 B】（這時是 App Store 1.16.0 (2)）→ 照 §3.4 第 3 點判定成功。成功的話：B 在 TestFlight 安裝 1.17.0 (N) → 冷啟動 → 滑掉 →【備份 B】→ 和安裝前的摘要 diff：只有偏好設定區多出 `AppConfigCache` 這類 1.17 的 key，其餘完全相同；雲端共享卡是中性說明。② A：同樣先滑掉 →【備份 A】→ 判定成功 → A 在設定做「匯出家庭資料」（存到「檔案」，再從「檔案」App 分享到 Mac）與「日記備份」（分享 → AirDrop 到 Mac）→ A 在 TestFlight 安裝 1.17.0 (N)（TestFlight 會用 beta 版取代 App Store 版，資料留在同一個容器；**絕對不要先刪 App**）→ 冷啟動 → 滑掉 →【備份 A】→ 摘要和安裝前一致、家庭代碼仍是 FSXLS3UC5F、小孩仍是 Angela 與 Patty（如果看到 4EE7QP 或舊小孩，代表連到 Development，立刻停）、雲端共享卡有時間沒紅字。**拉不下來的退路**（App Store 版的容器拉不下來、或摘要判定失敗兩次）：那一台先在 App 內做「匯出家庭資料」與「日記備份」並存到 Mac，裝完 TestFlight、冷啟動、滑掉之後再拉一次，這一份當那一台的基準；這時比不出「安裝前後一致」，改由 Claude 拿匯出檔和安裝後的摘要對照 | 兩台都是 1.17.0 (N)，資料不變，摘要存好（成功時每台兩份，走退路時每台一份加兩個匯出檔） |
| P5 | Austin（約 10 分） | 兩台都進【同步實驗室】：看得到選單；覆寫是「跟隨遠端開關」；遠端開關狀態「可信」、摘要 `on=false gen=0 minBuild=0 heldHours=24`；`override: none`；`state:` 是 `-`；ext 那一行是「ext：記錄上沒有擴充欄位（開關從沒開過）」，下一行的讀取時間是剛剛（是「ext：這次開 App 還沒讀到家庭記錄」就按「立刻重讀開關」再看） | 兩台一致 |

裝完 1.17 之後，這一晚家裡照常使用。覆寫還沒開，行為和 1.16 相同。

---

## 5. 開始前檢查清單（實測當天，約 40 分鐘）

- [ ] 1. §0.1 第 1 到 6 項都已解除；兩台設定 → 關於與隱私 →「版本」都是 1.17.0 (N)，N 是 P1 用最終合併後的主線打包的 build，而且 N＝2（不能是 3：10-4 在 (3) 做不到，見第 2 行）。
- [ ] 2. 開關預設關：兩台【同步實驗室】的覆寫都是「跟隨遠端開關」，遠端開關狀態「可信」，摘要 `on=false gen=0 minBuild=0 heldHours=24`，ext 那一行是「ext：記錄上沒有擴充欄位（開關從沒開過）」而且讀取時間是剛剛。A 如果是「無法驗證」，代表拿不到自己的 userRecordName，先冷啟動再看一次；還是一樣就停。
- [ ] 3. TestFlight 測試員名單仍只有 mchiao、sunfly（P3b）。清點裝置：除了 A、B，沒有其他登入 mchiao 或 sunfly、裝著點點任務的裝置（iPad、舊手機）。有的話先回報：它會變成 D 或 E，也會被測試影響。
- [ ] 4. 兩台都開「設定 → 一般 → 日期與時間 → 自動設定」、同一時區；連 Wi-Fi；iCloud 已登入；關閉低耗電模式。**點點任務設定頁的「啟用 iCloud 同步」兩台都是開的**：關著的話「立即同步並檢查狀態」按不下去（`SettingsView.swift:1899`），家庭同步也整個停（`CloudKitSyncService.swift:336-339`）。摘要的偏好設定區會印 `iCloudSyncEnabled`，沒有這個 key 就是預設的開。
- [ ] 5. A 的雲端共享卡有時間、沒紅字；B 是中性說明「你是用家庭代碼加入的家長。建立家庭的裝置所做的變更會同步到這台；在這台做的修改目前只保存在這台裝置。」A 按一次【A 同步】（這時是 1.16 路線，照 §3.3 用【重讀開關】）。
- [ ] 6. 記下真實小孩基準：Angela、Patty 的目前與累積星星；A 與 B 各自的「每日完成獎勵」開關與顆數（設定 → 獎勵設定；**這個設定不跨 Apple ID 同步**，快照只帶扣星上限，`SnapshotSchema.swift:65-66`、`:600-603`，兩台可能不同）；兩台總覽的今日進度裡 Angela、Patty 是否已全部完成（第 13 步的前提之一；手繪塗鴉與經典簡約是每個小孩一張列卡「已通過 N · 待審核 N · 共 N」，糖果貼紙與清爽繪本是「今天的進度」區的小卡「完成 N 個」「還有 N 個」）。
- [ ] 7. B 平常有沒有另一位家長在用。有的話先讓他知道：第 2 步會把 B 在單向期間做的、沒有傳回 A 的修改從 B 移除（有備份）。
- [ ] 8. 備份：【備份 A】【備份 B】（照 §3.4，先滑掉 App）→ 摘要存成 `base-A.summary.txt`、`base-B.summary.txt`；看 B 摘要的「全勤」區，記下 Angela、Patty 今天領過沒；A「匯出家庭資料」「日記備份」、B「匯出家庭資料」存到 Mac；記下旅行回憶的趟數與照片數。
- [ ] 9. Console 快照（§3.5 全部）：預期 family-FSXLS3UC5F 沒有 ext 欄位、沒有 tombstone、FamilyMember 查詢 0 筆、appconfig-v1 值正確。
- [ ] 10. 家人：測試期間小孩不要用 A、B。
- [ ] 11. Mac：建好 `~/DianDianTest117/shots/`，放好 `ddsummary.sh`（從 repo 根目錄的 `TWO_PHONE_TEST_1.17_ddsummary.sh` 複製），Chrome 已登入 Console，準備一個計時器（第 7 步要計 60 分鐘）。
- [ ] 12. 時間：現在是早上，照 §6 估到結束不會超過傍晚，更不會跨過午夜。

---

## 6. 時間表（一口氣跑完的順序）

```
 時間  段        內容                                                          規格步驟
 0:00 ─ 段 0 ─── 開始前檢查、兩台備份（滑掉 App、拉容器、跑摘要）、Console 快照     —
 0:40 ─ 段 1 ─── 開關關閉＝1.16；建測試資料；B 做單向修改；段末兩台備份            1
 1:25 ─ 段 2 ─── B 先開、設暱稱；A 開；B 的 §6 檢視；A 核准 B；段末備份＋Console    2、3
 2:10 ─ 段 3 ─── B 的新增、改獎勵、兌換傳回 A                                    4
 2:25 ─ 段 4 ─── 同一分鐘加星；加星後立刻同步                                     5
 2:40 ─ 段 5 ─── B 刪任務、A 復原；中途備份 1                                     6
 3:10 ─ 段 6 ─── Console 延遲改 1 小時；B 刪乙、A 撤銷                             7 前半
 3:25 ─ 段 7 ─── B 再刪乙，開始計時 60 分鐘（T）                                   7 中段
 3:30 ═ 段 8 ═══ 等待中：8-1；中途備份 2（第 13 步前提）；8-2 全勤；8-3；中途備份 3   8、13、15
 4:50 ─ 段 9 ─── 到期、A 兩段式卡按保留；延遲改回 24                               7 後半
 5:05 ─ 段 10 ── 中途備份 4＋Console；關閉、關閉期間修改、generation 加 1、重開；    10
                 中途備份 5
 6:25 ─ 段 11 ── 移除 B 再重新允許（選做）                                         9 變體
 6:45 ─ 收尾 ─── §10：關覆寫（兩台 ext 都是 off 才改回跟隨）、清測試資料、最終備份比對  —
 7:30   結束（不做段 11 約 7:10）
```

**兩個長期限怎麼處理：**
- **24 小時的刪小孩延遲**：把 appconfig-v1 的 heldChildDeletionHours 暫時改成 1。最小單位是小時；改成 0 會變成立即發布，走不到「延遲到期」那條路（`HeldChildDeletionTests.testZeroHoursPublishesImmediately`），所以用 1。到期時間從 B 按刪除的那一刻算起，不是 A 偵測到的時間（`CreatorDeletionDetector.swift:240-241`），而且到期後要 A 再跑一輪同步才會處理。改時數之後兩台都要【重讀開關】，已經在延遲中的那一筆不受影響。
- 段 8 會做到 T＋80 分鐘左右。過了 T＋60 之後，A 的任何一輪同步都可能先處理到期、在總覽出現兩段式卡片：**先不要按**，做完段 8 再到段 9 處理。
- **§4.8 的 30 分鐘寬限期**：程式寫死 30 分鐘而且至少兩輪成功讀取（`StarEventLedger.swift:720-723`），沒有縮短的方法。這次用不到：會用到它的第 12、14 步都做不到。中途如果跳出這種卡片，照 §9 R2。
- 如果之後想在實機上縮短這兩個期限，建議在同步實驗室加「測試用短期限」（只在 sandbox 加允許名單時生效）。要改程式，這次不做。
- 不想改 Production 的 AppConfig：第 7 步前半照做（24 小時延遲也能撤銷），7b、7c（段 7、段 9）記為跳過。24 小時的延遲一定會跨日，和「同一天做完」衝突，所以不再建議改到隔天做。段 8 照做，總時間少約 20 分鐘。

---

## 7. 主線

### 段 0：開始前檢查

照 §5 做完。之後每一段開始時，確認兩台都在前景、網路正常。

### 段 1：第 1 步，開關關閉時和 1.16 相同

兩台的覆寫都是「跟隨遠端開關」，AppConfig＝0，所以兩台都走 1.16 路線；這一段的【A 同步】／【B 同步】都照 §3.3 用【重讀開關】或回前景。這一段同時建立測試資料，並在 B 上做四件單向修改，讓第 2 步的檢視畫面有東西可以看。

#### 1-1 建立測試資料（對應 1.16 的 2a、2b）

- **裝置**：A 做，B 看。
- **操作**：
  1. A【進家長】→ 設定 →「小孩管理」→「新增小孩」→ 小孩名字「測試寶17」→ 右上「新增」。再新增「測試寶17乙」。
  2. A「獎勵」tab → 右上「＋」→ 獎勵名稱「測試獎勵17」、花費 2 → 右上「建立」。再建「測試獎勵17b」、花費 1。
  3. A「任務」tab → 右上「＋」→ 上方選「自訂任務」→ 填「任務名稱」、選「難度」、「指派給」、「排程」選「每天」→ 右上「建立」。依 §3.2 建 9 筆（加上條件式的 17-0、17乙-0）。「指派給」的預設是「請選擇」，每一筆都要確認選對小孩。
  4. 【A 同步】，再【B 同步】（1.16 路線：【重讀開關】）。
- **預期**：B 的「誰在使用？」出現測試寶17、測試寶17乙；B 的任務 tab 有兩位測試寶的任務，獎勵 tab 有兩個測試獎勵。A 的雲端共享卡有時間、沒紅字；B 的雲端共享卡是中性說明（不是紅字）。
- **星星**：測試寶17 A＝0／B＝0；測試寶17乙 A＝0／B＝0；Angela、Patty＝基準。
- **截圖**：B 的任務 tab；B 的雲端共享卡。
- **失敗時**：B 等 2 分鐘、冷啟動兩次仍沒有 → 看 A 的雲端共享卡。紅字「雲端服務設定中…」代表 Production schema 有問題 → 整個實測停止。

#### 1-2 審核（對應 2c）

- **裝置**：A 做，B 看。
- **操作**：
  1. A【切小孩 測試寶17乙】→【小孩送出 任務17乙-1】→ 回家長 →【通過 任務17乙-1】。
  2. A【切小孩 測試寶17】→ 送出任務17-1、17-2、17-3 → 回家長 →【通過 任務17-1】、【通過 任務17-3】、【退回 任務17-2】。
  3. 【A 同步】，1 分鐘後再一次；【B 同步】（都是 1.16 路線）。
- **預期**：任務17-2 在兩台都是退回（小孩畫面顯示「再試試」），A 同步兩次後仍是退回，沒有變回待審核（1.16 WP2 §15.1）。
- **星星**：測試寶17 A＝4／B＝4（累積 4）；測試寶17乙 A＝3／B＝3（累積 3）；Angela、Patty＝基準。
- **截圖**：B 的小孩管理。
- **失敗時**：A 上的 17-2 變回待審核 → 1.16 已修的問題回歸，記錄後停。

#### 1-3 B 的單向修改（對應 2d，也是第 2 步的材料）

- **裝置**：B 做，A 看。
- **操作**（全部在 B）：
  1. 「獎勵」tab → 點「測試獎勵17」→「編輯獎勵」→ 花費改成 4 →「儲存」。（檢視畫面會列在「這台改過」）
  2. 「獎勵」tab →「測試獎勵17b」左滑刪除 → 確認「將從獎勵目錄移除「測試獎勵17b」，小孩將無法再兌換。」→「刪除獎勵」。（「這台刪掉的」）
  3. 「任務」tab →「＋」→「自訂任務」→「B單向任務17」、簡單 (1星)、指派給測試寶17乙、每天 →「建立」。（「只有這台有」）
  4. 【切小孩 測試寶17】→「獎勵」→ 點「測試獎勵17」那張卡（糖果貼紙與清爽繪本的卡上寫「我要換」；手繪塗鴉的卡沒有這個字，整張卡都能點）→「確定要兌換嗎？」→「兌換」。（「只有這台有」的兌換與「星星」差異）
  5. 回家長 →【B 同步】；A【A 同步】（都是 1.16 路線）。
- **預期**：A 完全看不到這四件事：測試獎勵17 花費仍是 2、測試獎勵17b 還在、沒有 B單向任務17、沒有兌換請求。B 沒有任何提示框，雲端共享卡仍是中性說明。
- **星星**：測試寶17 A＝4／B＝0；測試寶17乙 3／3；Angela、Patty＝基準。
- **截圖**：B 的雲端共享卡；A 的獎勵 tab。
- **失敗時**：A 看到其中任何一件 → 代表權限不是 Create，或覆寫意外生效（看兩台同步實驗室）→ 停。

#### 1-4（選做，預設不做）1.16 的 2e 改名衝突與 2f 刪小孩

開關關閉時這兩條路徑的程式和 1.16 相同，9/19 實測已通過，也有測試釘住（`CreatorRouteTests.testSwitchOffKeepsTheExact116CallSequence`、`MemberRouteTests.testSwitchOffKeepsTheExact116CallSequence`、`CloudKitSyncServiceBehaviourTests.testSwitchOffNeverTouchesAnyOfTheNewRecordTypes`）。2f 如果在 B 按「保留」，會在 B 留下一位只在 B 的小孩，第 2 步它會變成「只在這台的小孩」一直留在 B。一定要做 2f 的話，另建「測試寶17丙」當對象，B 的卡片上按「刪除」而不是「保留」。

**段 1 結束**：【備份 A】【備份 B】（照 §3.4）→【摘要】→ 和基準比。預期差異：多兩位小孩（成員區、全勤區各多兩列）、2 個獎勵、10 筆左右的範本與指派、今天的任務紀錄；B 另外多一筆兌換、少一個啟用中的獎勵、多一個範本與指派。Angela、Patty（含「真實小孩逐人明細」）與其他筆數不變。

### 段 2：第 2、3 步，打開雙向、§6 檢視、核准

#### 2-1 B 先開（驗證「建立者還不是 1.17 雙向」時成員會等），順便設暱稱

- **裝置**：B。
- **操作**：
  1. 【同步實驗室】→ 覆寫選「強制開啟」→「立刻重讀開關」→「完成」→【B 同步】（B 這時已走成員路線，按鈕會跑同步）。
  2. 設定 →「家長帳號共享」區多出的「這台的暱稱」→ 輸入「第二支手機」→「儲存」。
- **預期**：雲端共享卡變成「建立家庭的那支手機更新到最新版後，才能開始雙向同步；開始前會先請你檢視這段期間的修改。」「這台的暱稱」列的副標是「第二支手機」。B 不寫任何成員記錄（Console：FamilyMember 查詢仍是 0 筆）。同步實驗室 `state:` 仍是 `-`，`override: on`，ext 那一行是「ext：記錄上沒有擴充欄位（開關從沒開過）」，沒有紅字。注意：這段等待期間 B 連 A 的更新都不會合併（`CloudKitSyncService.swift:997-1002` 在合併前就返回），所以 2-2 要接著馬上做。
- **截圖**：B 的雲端共享卡；「這台的暱稱」列。
- **失敗時**：仍是中性說明「你是用家庭代碼加入的家長…」、也沒有「這台的暱稱」列 → 覆寫沒生效（§0.1 第 1 項沒解）→ B 覆寫改回「跟隨遠端開關」（這時記錄上還沒有擴充欄位，直接改回是安全的），整個實測停止。

#### 2-2 A 開（建立者第一次寫擴充欄位）

- **裝置**：A。
- **前提**：A 的雲端共享卡剛同步過、沒有紅字，而且之後沒有再動任何星星。這樣 A 本機和家庭資料完全一致，不會被判成「無法解釋差異」。
- **操作**：【同步實驗室】→「強制開啟」→「立刻重讀開關」→「完成」→【A 同步】（A 這時已走建立者路線，按鈕會跑同步）。
- **預期**：A 的雲端共享卡有新時間、沒有紅字。設定「家長帳號共享」區多出一列「家庭成員」（副標「成員 0 位」，要等 B 寫出記錄後才會變成「等待允許 1 位」）。同步實驗室：`state:` 是 `role=creator activated=true gen=0`，ext 那一行是 `ext on=true gen=0 epoch=<8 碼>`（沒有 `offEpoch=`）。注意 ext 那一行是每一輪開始時讀到的記錄：剛按完「立刻重讀開關」時它還是「ext：記錄上沒有擴充欄位（開關從沒開過）」（那一輪讀到的是 A 寫出擴充欄位之前的記錄），按完【A 同步】才會是 `on=true`（§3.3）。Console：family-FSXLS3UC5F 多了 `extEpoch`（一串 UUID，抄下來，記為 E1，前 8 碼應和 ext 那一行相同）與 `extWriter`（`1.17.0(N)|…`），Modified By 仍是 mchiao。
- **星星**：四位小孩都不變：測試寶17 A＝4、乙＝3、Angela、Patty＝基準。
- **截圖**：A 的家長帳號共享區；Console 的家庭記錄頁；A 的同步實驗室診斷。
- **失敗時**：
  - 紅字「雲端服務設定中，請稍後再試或聯絡開發者」→ Production schema 沒部署完整 → A 覆寫改「強制關閉」→【重讀開關】兩次（第二次才讀得到 A 自己寫的值）→ ext 那一行是「ext：記錄上沒有擴充欄位（開關從沒開過）」（A 根本沒寫出去；覆寫＝關而記錄上沒有開關時不寫，最終程式 `AppConfigSwitch.swift:242`）或 `on=false … offEpoch=…` 之後，才改回「跟隨遠端開關」；B 同樣先「強制關閉」再改回；停止。
  - 出現「這個家庭的雲端資料建立者和這台記得的不同，雙向同步已暫停。」→ 釘選和記錄建立者不一致 → 停，回報。
  - 真實小孩的星星變了 → §9 R0。

#### 2-3 B 的 §6 檢視（規格第 2 步）

- **裝置**：B。
- **操作**：
  1. B 在設定頁按【B 同步】。ee5f005 會直接跳出全螢幕的檢視畫面（`ParentTabView.swift:117-160`），畫面先寫「正在比對這台和家庭的資料…」，接著自動跳出家長 PIN（副標「開始雙向同步會改動這台的資料，請輸入家長 PIN。」）。**沒有自動跳出時**（例如這次開 App 已經關過一次檢視畫面），雲端共享卡會寫「這台有修改需要家長檢視後才能開始雙向同步。」，按下面的「開始檢視」；或按家長帳號共享區的「開始雙向同步（有修改要先檢視）」。
  2. 輸入家長 PIN。如果 PIN 畫面被關掉，檢視畫面會寫「這台裝置有一些修改沒有傳給建立家庭的那支手機。請家長輸入 PIN，看看有哪些。」，按「輸入家長 PIN」。
- **預期畫面**（標題「開始雙向同步之前」，推論）：
  - 開頭：「這台裝置在之前只能單向同步的期間，有 N 項修改沒有傳給建立家庭的那支手機。1.17 不會補送這些修改：開始雙向同步後，這台會改成和家庭的共同資料一致，下面這些修改會從這台移除。」
  - 至少包含：「只有這台有」裡的「B單向任務17」（範本與指派）與兌換「測試獎勵17」；「這台改過」裡的獎勵「測試獎勵17」；「這台刪掉的」裡的獎勵「測試獎勵17b」；「星星（1）」寫「測試寶17：這台 0 顆，家庭資料 4 顆」。
  - 下方有「給這台取個暱稱」，輸入框已經是「第二支手機」。
  - 不應該出現：今天排程自動產生、還沒做的任務（規格 §6.1）。
- **按下去之前，逐項看清單。** 只要有任何一項不是測試資料（例如 Angela、Patty 的審核、兌換、星星，真實的任務、獎勵或成長紀錄）：
  - 先按「先匯出備份」→ 存到「檔案」（例如「我的 iPhone」）→ 再打開「檔案」App，把這個檔案分享（AirDrop）到 Mac。
  - 能接受 B 上這些單向修改被移除（它們本來就沒傳到 A）→ 繼續。
  - 不能接受 → 按「暫時不要，維持單向」。B 覆寫改「強制關閉」，照 §10 第 2 項把兩台關好（A 已經寫過擴充欄位，兩台都要看到 ext 那一行是 `on=false` 才改回跟隨），整個實測停在這裡。B 會維持 1.16 行為，A 不受影響。
- **操作**：按「我知道了，開始雙向同步」。
- **預期**：「正在存備份、把這台對齊家庭資料…」→「這台已經開始雙向同步了。」，加上「備份檔：FSXLS3UC5F-….json」（抄下檔名）與「移除前會自動存一份備份檔，可以在「設定 → 資料管理 → 雙向同步前的備份」找到。」→「好」。之後 B 上：測試獎勵17 花費回到 2；測試獎勵17b 回來；兌換紀錄消失；「B單向任務17」從任務 tab 消失，出現在設定 → 資料管理 →「已封存的任務與獎勵」。雲端共享卡：「已把這台的修改送到雲端，等建立家庭的手機上的家長允許後才會開始合併。」同步實驗室 `state:` 是 `role=member activated=true gen=0`。Console：FamilyMember 查詢出現 1 筆 `family-FSXLS3UC5F-m-_0544601f…`，建立者 sunfly，label「第二支手機」。
- **星星**：測試寶17 A＝4／B＝4；乙 3／3；Angela、Patty 在 B 上等於 A 的值（B 單向期間若改過真實小孩的星星，這裡會被拉回 A 的值）。
- **截圖**：檢視畫面整頁（可能要捲動拍多張）；完成畫面（含備份檔名）；B 的雲端共享卡。
- **失敗時**：
  - 停在「再試一次／稍後再說」→ 按「稍後再說」，記下畫面文字，照 §9 R3 停止（B 先「強制關閉」，A 也「強制關閉」，兩台 ext 那一行都是 `on=false` 之後才改回「跟隨遠端開關」）。備份沒寫成功時整個動作會中止，B 本機一個位元都不動（`MemberActivationFlow.swift:355-356`）。
  - 完成後 B 的數字不對（例如測試寶17 不是 4）→ 記錄、【備份 B】，比對後再決定要不要繼續。

#### 2-4 A 核准 B（規格第 3 步）

- **裝置**：A 做，B 看。
- **操作**：
  1. A 先按一次【A 同步】。手動同步會強制跑新成員查詢；自動的查詢有 10 分鐘節流，B 剛寫出的記錄可能還沒被查到。
  2. A：設定 → 家長帳號共享 →「家庭成員」（副標「成員 0 位・等待允許 1 位」，右邊橘色圓點）→ 進頁面。
  3. 卡片寫「「第二支手機」想同步修改」、「首次出現：日期時間」、「允許之後，這位成員就能修改與刪除全家的資料（家庭本身除外）。」（沒設暱稱時是「未命名的裝置」）
  4. 按「允許」→ PIN（「允許「第二支手機」加入同步需要家長同意，請輸入家長 PIN。」）→【A 同步】→【B 同步】。
- **預期**：A 的家庭成員頁「已允許的成員」下出現這台，先是「還沒合併過」，下一輪變成「上次合併：…」；設定列副標「成員 1 位」。B 的雲端共享卡：「這台的修改都已送出，和家庭資料一致（時間）。」或「已送出，等建立家庭的手機合併（時間）。合併通常在幾分鐘到幾小時內完成。」
- **星星**：測試寶17 A＝4／B＝4；乙 3／3；Angela、Patty＝基準。
- **截圖**：A 的核准卡；允許後的家庭成員頁；B 的雲端共享卡；A 的同步實驗室診斷。
- **失敗時**：
  - 按過【A 同步】、等 1 分鐘、離開再進「家庭成員」頁仍沒有卡片 → 查詢是最終一致，再按一次【A 同步】、再等 1 分鐘。頁尾出現「找不到新成員：雲端查詢暫時失敗。」→ FamilyMember.familyCode 的索引沒部署（規格 F9）→ 停。
  - 按了允許，卡片一直顯示「這個決定還沒送出，下次同步時會再試一次。」→【A 同步】再試；三次都不行 → 停。

**段 2 結束**：【備份 A】【備份 B】（照 §3.4）＋摘要＋ Console 快照（家庭記錄的 extEpoch＝E1、成員記錄的 state、epoch、label、updatedAt）。重點：
- A 的真實小孩（含「全勤」「真實小孩逐人明細」）和段 1 後完全相同，A 這一段只多寫了擴充欄位。
- 筆數：A 第一次合併 B 的記錄時，B 自己排程產生的今天待完成任務紀錄可能跟著進來，讓 A 的「任務紀錄」暫時多幾筆（同一個指派、同一天的兩筆）；A 回前景時會去重，下一次備份應該就回到正常。除了今天的任務紀錄，其他筆數要和段 1 後相同。
- B 的 `PreActivationBackup/` 出現 1 個檔、`SyncOutbox/FSXLS3UC5F.json` 出現（摘要的事件筆數 committed 0）。
- 這是第一次在雙向期間把 App 滑掉重開，一定要做 §3.4 第 4 點的檢查：A 仍有「家庭成員」列、B 不是「雙向同步暫停中」、兩台 ext 那一行仍是 `on=true`。

### 段 3：第 4 步，B 的修改傳回 A；捨棄過的項目再改照常送出

- **裝置**：B 做，A 看。
- **操作**：
  1. B「任務」→「＋」→「自訂任務」→「B新任務17」、普通 (2星)、指派給測試寶17乙、每天 →「建立」。
  2. B「獎勵」→「測試獎勵17」→「編輯獎勵」→ 花費 2 改成 3 →「儲存」。
  3. B 設定 → 資料管理 →「已封存的任務與獎勵」→ 任務範本「B單向任務17」→「重新上架」。再到「任務」→「＋」→「選用範本」→ 選「B單向任務17」→ 指派給測試寶17乙、每天 →「建立」。
  4. B【切小孩 測試寶17】→「獎勵」→ 點「測試獎勵17」那張卡（糖果貼紙與清爽繪本的卡上是「我要換」）→「兌換」（3 顆）→ 回家長 →【B 同步】。
  5. A【A 同步】，看任務 tab、獎勵 tab、總覽。
- **預期（A）**：
  - 測試寶17乙的區塊多了「B新任務17」與「B單向任務17」。「B單向任務17」會到 A，是因為重新上架把它的更新時間推到捨棄之後，捨棄清單只擋捨棄當下那一版（規格 §6.2）。
  - 測試獎勵17 花費 3。
  - 總覽橫幅「1 個獎勵兌換待處理」；獎勵 tab 的「待處理兌換請求」有「測試寶17 · 3 星」。
  - 同步實驗室（可選）：`creatorRound` 有 `members=1/1`、`applied=1`。
- **接著**：A 在「待處理兌換請求」按「同意」（不動星星；**不要按「拒絕」**，§2.2）→【一輪來回】。B 上這筆兌換也變成已處理。
- **C 的部分**：「C 也拿到」做不到，見 §8。
- **星星**：測試寶17 A＝1／B＝1（累積 4）；乙 3／3；Angela、Patty＝基準。
- **截圖**：A 的任務 tab（乙的區塊）；A 的待處理兌換請求；A 的同步實驗室診斷。
- **失敗時**：
  - A 看不到 B 的修改 →【一輪來回】兩次。仍沒有 → 看 A 的 `creatorRound`（`members=0/1` 代表這輪沒合併 B；`skipped=1` 代表 B 的記錄被略過）與 B 的 `memberRecord` 診斷，截圖後停。
  - 其他都到了、只有「B單向任務17」沒到 → 捨棄清單變成永久黑名單（規格 F20）→ 記錄為失敗，可以繼續後面的步驟。
  - 星星變成 −2、4 或其他 → 記錄兩台的數字與診斷。

### 段 4：第 5 步，同時加星與加星後立刻同步

#### 5-1 同一分鐘各加星

- **裝置**：A、B。
- **操作**：
  1. A【切小孩 測試寶17】→ 送出任務17-4、17-5 → 回家長 →【A 同步】。B【B 同步】→「審核」tab 應看到「任務17-5」待審核。
  2. 約好一個整分（看狀態列時鐘，例如 10:30）：A 在「審核」按任務17-4「通過」；B 同一分鐘在「審核」按任務17-5「通過」。
  3. 【一輪來回】兩次。
- **預期**：兩台一致。A 的 `creatorRound` 兩輪合計 `applied=2`（可能一輪 2，也可能兩輪各 1）。
- **星星**：測試寶17 A＝6／B＝6（累積 9）。
- **截圖**：兩台的小孩管理。
- **失敗時**：一邊 6、一邊不是 → 再【一輪來回】。穩定後仍不同 → 記錄兩邊數字，看 `unexplained`、`confirm`，截圖。數字比 6 多（7、8、9、11）→ 重複加星（F1）→ §9 R0。

#### 5-2 加星後立刻手動同步

- **裝置**：A。
- **操作**：A【切小孩 測試寶17】→ 送出任務17-6 → 回家長 →【通過 任務17-6】→ 馬上【A 同步】，再按一次。然後【B 同步】。
- **預期**：A 是 7，不是 8。基準一律取伺服器上的值，自己的事件只加一次（規格 §4.4 I2）。
- **星星**：測試寶17 A＝7／B＝7（累積 10）。
- **失敗時**：出現 8 → 重複加星（F1）→ §9 R0。


### 段 5：第 6 步，B 刪任務，A 橫幅與「最近刪除」復原

- **裝置**：B 做，A 處理。
- **操作**：
  1. B「任務」tab → 測試寶17 的區塊 →「任務17-2」左滑刪除 → 對話框「移除任務？」內文「將移除 測試寶17 的「任務17-2」任務。」→「移除任務」→【B 同步】。
  2. A【A 同步】→ 回「總覽」。
- **預期（A）**：
  - 總覽最上方橫幅「第二支手機 刪除了 1 項」、副標「可在「最近刪除」復原」。
  - 設定 → 家長帳號共享多一列「最近刪除（30 天）」，右邊數字 1。進去看到：類別標籤「指派」、標題「任務17-2｜測試寶17」、「第二支手機 · 月/日 時:分」、右邊「復原」。
  - 同步實驗室（可選）：`deletions=1`、`vaulted=1`。
- **操作**：A 按「復原」→ PIN（「復原刪除的項目需要家長同意，請輸入家長 PIN。」）→ 提示「已復原」→「好」→【A 同步】→【B 同步】。
- **預期**：A、B 的任務 tab 都有「任務17-2」（測試寶17）。最近刪除那一列變成「已復原 月日」（只顯示日期，`RecentDeletionsView.swift:406-414`）。再【A 同步】一次，總覽不再出現橫幅（規格：下一輪不再跳）。
- **星星**：不變，測試寶17 A＝7／B＝7；乙 3／3。
- **截圖**：A 的橫幅；最近刪除那一列（復原前、復原後）；B 的任務 tab。
- **失敗時**：
  - 復原後 B 仍沒有 →【一輪來回】；仍沒有 → 記錄。
  - 「復原」反灰並寫「完整資料存在…」→ 完整資料不在 A。A 就是偵測到刪除的那台，不應該發生 → 停。
  - 橫幅關掉後下一輪又跳出來 → 記錄（`RecentDeletionsModelTests.testBannerShowsOnceUntilDismissedAndNeverForDecidedEntries` 應該擋住）。

**段 5 結束（中途備份 1）**：【備份 A】【備份 B】＋摘要＋和段 2 後比對。A 的「刪除標記 bytes」變大、`SyncOutbox/DeletionVault/` 出現 1 個檔；Angela、Patty（含逐人明細）不變；重開後照 §3.4 第 4 點檢查。

### 段 6：第 7 步前半，B 刪小孩、A 延遲、撤銷

#### 6-0 把延遲改成 1 小時

- **裝置**：Mac、A、B。
- **操作**：Console 開發者模式（**不要按 Act as iCloud Account**）→ Production → Public → AppConfig →「appconfig-v1」→ heldChildDeletionHours 從 24 改成 1 → Save（第一次常只捲動，要再按一次）→ 用名字重新抓取，確認值是 1、**memberSyncEnabled 仍是 0**、Modified By 是 `_1095e3d7…`。A、B 都【重讀開關】，摘要出現 `heldHours=1`。
- **不想改 Production**：跳過這一小步。7a 用 24 小時照樣能測撤銷，7b、7c 記為跳過（見 §6）。

#### 6-1 第 7a 步：刪除、延遲、撤銷

- **裝置**：B 刪，A 撤銷。
- **操作**：
  1. B 設定 →「小孩管理」→「測試寶17乙」那一列的垃圾桶 → 確認框「確定要刪除嗎？」。**內文一定要是**「將會刪除「測試寶17乙」的所有任務和記錄；…」，下面還要多一段「家裡如果有還沒更新到 1.16 以上的裝置，那台裝置會立刻永久刪除這個小孩的紀錄，包括日記，無法復原。」（成員路線才有，規格 §5.5 緩解 2，`SettingsView.swift:1502-1506`）→「刪除」→【B 同步】。
  2. A【A 同步】→ 回「總覽」。
- **預期（A）**：
  - 總覽橫幅「「測試寶17乙」將在 60 分鐘後從全家刪除」（也可能是 59），副標「第二支手機 發起，可在「最近刪除」撤銷」。
  - 最近刪除有一列：「小孩」「測試寶17乙」，狀態「延遲發布中（剩 60 分鐘）」或「剩 59 分鐘」（不到一小時就用分鐘、無條件進位，`RecentDeletionsView.swift:395-404`），右邊「撤銷」。
  - A 上測試寶17乙照常顯示，仍是 3 顆。
  - 同步實驗室（可選）：`deletions=1`、`delayed=1`、`vaulted=1`。
- **預期（B）**：測試寶17乙已經不見。發起端是直接刪除，B 上沒有兩段式卡片（規格 §5.4）。
- **操作**：A 在那一列按「撤銷」→ PIN（「撤銷這次刪除需要家長同意，請輸入家長 PIN。」）→【A 同步】→【B 同步】。
- **預期**：B 的小孩管理重新出現測試寶17乙；A 的最近刪除那一列變成「已撤銷 月日」（只顯示日期）；橫幅消失。
- **星星**：測試寶17乙 A＝3／B＝3（累積 3），A 上從頭到尾都是 3；測試寶17 7／7。
- **截圖**：B 的確認框（含警語）；A 的橫幅；最近刪除那一列（撤銷前、撤銷後）；B 撤銷後的小孩管理。
- **失敗時**：
  - 確認框的名字不是「測試寶17乙」→ 立刻按「取消」。
  - A 沒有延遲、直接出現兩段式卡片 → 延遲時數是 0 或沒生效 → 在卡片上按「保留」、記錄、繼續，7b 改用 24 小時（段 9 記為跳過）。
  - 撤銷後 B 的乙回來了但是 0 顆 → 基準暫存沒用上（8810ce3 修的問題回歸）→ 記錄為失敗、截圖，不影響後續。

### 段 7：第 7 步中段，再刪一次、開始計時

- **裝置**：B 刪，A 確認。
- **操作**：B 照 6-1 第 1 點再刪一次「測試寶17乙」，**記下 B 按「刪除」的時間 T**（精確到分）→【B 同步】→ A【A 同步】→ 確認橫幅與「延遲發布中（剩 60 分鐘）」或「剩 59 分鐘」。開始計時。
- **預期**：同 6-1。到期時間＝T 加 60 分鐘。
- **這一小時內**：A 不按「撤銷」；誰都不動測試寶17乙。

### 段 8：等待中，第 8、13、15 步與中途備份 2、3

#### 8-1 第 8 步（變體：A 扮小孩送出、B 審核）

規格原本是 C（小孩 iPad）送出、B 審核。這裡由 A 上的小孩身分送出，驗的是「送出在建立者端、審核在成員端，而且跨 Apple ID」這條路；C 的部分見 §8。

- **裝置**：A 送出，B 審核。
- **操作**：
  1. A【切小孩 測試寶17】→ 送出任務17-7、17-8 → 回家長 →【A 同步】。
  2. B【B 同步】→【通過 任務17-7】→【退回 任務17-8】→【B 同步】。
  3. A【A 同步】，1 分鐘後再一次；B【B 同步】。
- **預期**：任務17-8 在 A、B 都是退回，A 同步兩次後「審核」tab 的「待審核」裡沒有它（沒有被蓋回送出狀態）。
- **星星**：測試寶17 A＝9／B＝9（累積 12）；乙：A＝3（延遲中），B 上沒有乙。
- **截圖**：A 的審核 tab；兩台的小孩管理。
- **失敗時**：A 上 17-8 變回待審核 → 記錄。星星是 7（17-7 沒套用）或 11（重複）→ 記錄，11 要走 §9 R0。

#### 8-2 前置：中途備份 2（第 13 步的前提）

- **操作**：【備份 A】【備份 B】＋摘要（照 §3.4，先滑掉 App）＋和中途備份 1 比。重開 App 後照 §3.4 第 4 點檢查。
- **看兩件事**，兩條都成立才做 8-2：
  1. B 摘要的「全勤」區：Angela、Patty 都是「今天沒領」。
  2. B 的總覽今日進度（手繪塗鴉與經典簡約是每個小孩一張列卡，糖果貼紙與清爽繪本是「今天的進度」區）：Angela、Patty 都還有沒完成的任務（摘要「今天的任務紀錄」可以參考，但以畫面為準）。
- 任何一條不成立 → **跳過第 13 步**（8-2 整段不做，附錄 A 照「跳過第 13 步」換算），直接到 8-3。
- **預期差異**（和中途備份 1 比）：乙在 A 上仍在、在 B 上沒有；測試寶17 是 9；Angela、Patty（含逐人明細、全勤）不變。

#### 8-2 第 13 步：全勤獎勵（每日完成獎勵）

**前提（兩條都要成立，上一步已確認）**：① Angela、Patty 現在都還有沒完成的任務；② 今天都還沒領過全勤。原因：B 的開關與顆數是對 B 上的每一位小孩動作（`SettingsView.swift:1561-1596`、`:1618-1641`）。打開時會替「今天全部完成、還沒領過」的小孩補發（`PointsService.swift:109-145`）；關閉與加減鈕只看「今天有沒有領過」，不管任務完成了沒（`PointsService.swift:155-201`）；而全勤日期會跨裝置同步（`SnapshotSchema.swift:195-196`），A 今天發給真實小孩的全勤，也會被 B 的操作改掉。

另外要知道：「每日完成獎勵」這個設定只存在各自的 Apple ID 裡，不在家庭快照（`SnapshotSchema.swift` 只帶扣星上限）。B 改設定，A 的設定不會跟著變，這是 1.16 就有的行為，不是失敗；變的只有星星事件。

- **裝置**：A 送出，B 審核與操作設定。
- **操作**：
  1. 記下 B 的「每日完成獎勵」開或關、「額外獎勵星數」幾顆（基準假設是關、1 顆）。
  2. A【切小孩 測試寶17】→ 重交任務17-2、任務17-8（有 17-0 的話一起送）→ 回家長 →【A 同步】。
  3. B【B 同步】→ 在「審核」全部「通過」。這時測試寶17 今天的任務全部完成；如果 B 的每日完成獎勵是開的，最後一個通過時會多加 N0 顆。
  4. B 設定 →「獎勵設定」：
     - 「每日完成獎勵」原本是關 → 打開（測試寶17 加 1）→ 關閉（減 1）→ 打開（加 1）。原本是開 → 關閉 → 打開。
     - 「額外獎勵星數」用加減鈕調成 3，再調成 4、3、4（每按一下都是一次操作）。
  5. 【一輪來回】兩次。
- **預期**：兩台一致，測試寶17 的全勤最後是 4 顆。Angela、Patty＝基準。A 的「每日完成獎勵」設定維持 A 原本的值。
- **星星**：測試寶17 A＝16／B＝16（＝12＋4），累積 19（＝15＋4）；乙：A＝3、B 沒有。
  - 有 17-0 的情況：通過三個任務後是 14／17（B 的每日完成獎勵是開的話，再加 B 的顆數），全勤最後 4 顆時一律是 18／21。
- **操作（改回設定）**：B 把「額外獎勵星數」調回原值、「每日完成獎勵」切回原狀 →【一輪來回】兩次。
- **預期（改回後）**：基準情況是測試寶17 A＝12／B＝12、累積 15。原本是開、N0 顆的話是 14＋N0、累積 17＋N0。
- **截圖**：B 的獎勵設定（4 顆時）；兩台的測試寶17（16 與改回後的 12）。
- **失敗時**：不是 16（例如 17、20、24）→ 全勤暫存器把某次操作算了兩次或沒有收斂（F1）→ 記錄兩台數字與診斷；比 16 多要走 §9 R0。真實小孩星星變了 → §9 R0。

#### 8-3 第 15 步（部分）：隱藏選單的執行期判斷

- 已經驗到的部分：A、B 都是 TestFlight（環境 sandbox）而且帳號在允許名單，連點版本 7 次會跳 PIN、進得了同步實驗室（段 0 到段 7 一直在用）。
- 選做（Mac 模擬器，證明力弱）：用沒有登入 Apple ID 的模擬器裝 Debug build，建一個本機家庭，到設定連點「版本」7 次，預期什麼都不出現。它只證明「拿不到身分或環境時選單不出現」。
- 做不到的部分：「非允許名單的帳號覆寫無效」（兩個帳號都在名單上）、「App Store 版看不到選單」（上架後才有 App Store 環境）。見 §8。

#### 8-4 中途備份 3

【備份 A】【備份 B】＋摘要＋和中途備份 2 比。這時乙在 A 上仍在、在 B 上沒有；測試寶17 是改回設定後的值（基準情況 12）；Angela、Patty（含逐人明細、全勤）不變。已經過了 T＋60 的話，A 重開後總覽可能已經出現兩段式卡片：先不要按，到段 9 處理。

### 段 9：第 7 步後半，到期、兩段式卡、保留

- **裝置**：A 處理，B 看。
- **操作**：過了 T 加 60 分鐘之後，A【A 同步】（或切到背景再回前景）。
- **預期（A）**：
  - 同步實驗室 `due=1`。
  - 總覽出現卡片「另一台裝置刪除了「測試寶17乙」」、「由 第二支手機 發起」、「這台先把「測試寶17乙」隱藏起來，等你決定。」、按鈕「先匯出日記備份」「保留」「刪除」。
  - 最近刪除那一列變成「這台正在等你決定：到總覽的卡片上選「保留」或「刪除」。」加上「等你決定」。
- **操作**：A 在卡片按「保留」→ 確認框「保留「測試寶17乙」？」→「保留」→【A 同步】→【B 同步】。**絕對不要按「刪除」。**
- **預期**：A、B 都有測試寶17乙，而且是 3 顆，不是 0。等家長決定的這段期間，家庭資料裡已經沒有他，他的星星暫存在 `extStarsWritten`，按保留那一輪拿回來當基準（規格 §4.7 最後一條，8810ce3）。B 上他的任務（任務17乙-1、B新任務17、B單向任務17）都回來。最近刪除那一列變成「已保留 月日」（只顯示日期）。
- **星星**：測試寶17乙 A＝3／B＝3（累積 3）；測試寶17 12／12。
- **接著**：Console 把 heldChildDeletionHours 改回 24（同 6-0 的做法，改完確認 memberSyncEnabled 仍是 0）→ 兩台【重讀開關】→ 摘要 `heldHours=24`。
- **截圖**：A 的兩段式卡；保留後 B 的小孩管理。
- **失敗時**：
  - 過了 T 加 60 分鐘，A 同步後仍是「延遲發布中」→ 等 5 分鐘再同步。T 加 90 分鐘還沒到期 → 記錄（B 的時鐘偏慢會讓到期變晚）。
  - 保留後乙變成 0 顆 → 基準暫存失效（F24 以外的情況都不應該發生）→ 記錄為失敗、截圖。

### 段 10：第 10 步，關閉、關閉期間的修改、換世代重開

（2026-09-24 對照最終程式重寫。步驟順序與星星數字和原本相同，改的是每一步看到的東西與出錯時的處理。）最終程式有三條規則決定這一段怎麼走：

- **覆寫與 AppConfig 決定建立者寫出的開關與 generation**（§0.1 第 1 項第 2 點，已接）：只有 A（釘住的建立者＝記錄的建立者）寫 `extSyncState`；generation 變大的那一次寫入同時換 epoch（`AppConfigSwitch.swift:230-270`；`CreatorPublishPlanner.swift:138-153`；`FamilyRecordExtras.swift:216-230`）。
- **重開防護只擋建立者**：由關轉開時，如果關閉之後 extEpoch 沒換過（記錄上的 `offEpoch`＝現在的 epoch）、這一次也沒把 generation 加大，A 不寫開、A 這一台也當成關閉，A 的同步實驗室出現紅字（`AppConfigSwitch.swift:263-266`、`:278-313`；`CloudKitSyncService.swift:808-828`、`:844-847`）。**成員不受影響**：B 選強制開啟時，不論家庭記錄是不是關、有沒有換世代，都照原本的成員路線走——記錄器開著、照常寫成員記錄，B 的同步實驗室也不會出現紅字（`AppConfigSwitch.swift:303-309`；`CloudKitSyncService.swift:864-875`；成員路線只要記錄上有 epoch 與名單，不看 on：`:1184-1190`；測試 `CreatorRouteTests.testMemberForcedOnStaysOnTheMemberRouteWhileTheRecordIsClosed`）。所以 B 在 10-1 到 10-3 之間仍是雙向，10-2 的兌換才會有 ep＝E1 的事件。
- **關閉那一輪的結算**：A 寫出「關」的那一次寫入，會把 A 的 outbox 裡還沒發布、效果已在這次上傳的星星變動記成已套用（`CloudKitSyncService.swift:695-701`、`:1782-1810`；`CreatorPublishPlanner.swift:816-987`），重開後不上舊世代卡、不再套一次（測試 `CreatorRouteTests.swift:1842`、`:1852`）。10-0 做完【一輪來回】時 A 的 outbox 通常是空的，這一條是保險。

每一小步都用 ext 那一行確認家庭記錄的實際狀態（§3.3）。**A 改開關的那一輪，A 自己的 ext 那一行還是改之前的值**，要再跑一輪才看得到：A 在 1.16 路線再按一次「立刻重讀開關」，在雙向路線按【A 同步】；B 要在 A 寫完之後跑一輪。下面的 `<E1>`、`<E2>` 是 ext 那一行裡的前 8 碼。**開關關閉期間（10-1 到 10-6 決定完舊世代卡之前）不要按任何兌換的「拒絕」**：舊世代卡被清掉之後「拒絕」不再反灰，按了之後重開照預設略過會多出 cost 顆（已知缺口，§9 R0 第 4 步）。

```
 10-0  兩台雙向，E1                                   ← 中途備份 4＋Console
 10-1  A 跟隨（AppConfig=0）→ A 寫 on=false gen=0 offEpoch=E1   B 仍強制開啟、仍是雙向
 10-2  B 兌換（事件 ep=E1；A 在 1.16 路線，不合併）
 10-3  B 跟隨 → B 還原成 12、「雙向同步暫停中，有 1 筆…」
 10-4  B 關閉期間再兌換（不記事件）
 10-5  Console generation 0→1；A 重讀 → A 寫 on=false gen=1 並換世代 E2（offEpoch 仍是 E1）
 10-6  A 強制開啟 → on=true gen=1（仍是 E2）；舊世代卡；全部套用
 10-7  B 強制開啟 → §6.5 簡短檢視 → 對齊
 10-8  A 同意 10-2 的兌換                              ← 中途備份 5
```

- **10-0 前提與中途備份 4**：【一輪來回】直到 A 的 `creatorRound` 是 `confirm=0`，B 的雲端共享卡是「這台的修改都已送出，和家庭資料一致」。測試寶17 兩台都是 12。接著【備份 A】【備份 B】＋摘要＋ Console 快照（家庭記錄的 extEpoch 應該仍是 E1；成員記錄的 state、epoch；appconfig-v1 是 memberSyncEnabled＝0、generation＝0、heldChildDeletionHours＝24）。重開 App 後照 §3.4 第 4 點檢查，兩台 ext 那一行都是 `ext on=true gen=0 epoch=<E1>`（沒有 `offEpoch=`）。
- **10-1 A 關**：A【同步實驗室】→ 覆寫選「跟隨遠端開關」→「立刻重讀開關」（這一輪 A 寫出「關」）→ **再按一次「立刻重讀開關」**（A 已在 1.16 路線，這就是【A 同步】；這一輪才讀得到自己寫的記錄）→「完成」。
  - 預期（A）：A 回到 1.16 路線。第一次按完就看得到：`override: none`；`state:` 變成 `role=creator activated=false gen=0`（`StarEventRecorder.swift:469-481`）；設定頁的「家庭成員」列消失（回到 1.16 路線那一輪就收掉雙向畫面狀態，`CloudKitSyncService.swift:915-951`；這一列只在 `creatorRoster` 有值時出現，`SettingsView.swift:1094-1098`）。第二次按完：ext 那一行 `ext on=false gen=0 epoch=<E1> offEpoch=<E1>`——A 用新鮮可信的 AppConfig＝0 寫出關閉（`AppConfigSwitch.swift:247-258`），offEpoch 記下關閉那一刻的 epoch（`:289-293`）。offEpoch 和 epoch 相同＝關閉之後還沒換過世代：這時 A 如果選「強制開啟」會被重開防護擋下（§9 R7），所以要先做 10-5 才能做 10-6。A 的星星不變，A 的同步實驗室沒有紅字。
  - B【B 同步】（B 仍是強制開啟、仍在雙向路線，按鈕會跑同步）→ 預期（B）：ext 那一行 `ext on=false gen=0 epoch=<E1> offEpoch=<E1>`；`override: on`；`state:` 仍是 `role=member activated=true gen=0`（仍在成員路線、記錄器開著）；同步實驗室**沒有**紅字；雲端共享卡仍是成員的狀態（「這台的修改都已送出，和家庭資料一致（時間）。」或「已送出，等建立家庭的手機合併（時間）…」），**不是**「雙向同步暫停中」。
  - 失敗時：
    - A 第二次重讀之後 ext 那一行仍是 `on=true` → 先看 A 的「遠端開關狀態」：不是「可信」、或讀取時間不是剛剛（kill switch 與建立者依 AppConfig 寫開關，都要快取新鮮而且驗證通過，`AppConfigSwitch.swift:143-148`、`:248`）→ A 改「強制關閉」→「立刻重讀開關」兩次再看（覆寫＝關不看新鮮度，`:241-246`）；還是 `on=true` → 照 §9 R0（先 A 後 B）。**不要讓 A 停在「跟隨遠端開關」而記錄仍是 on**：快取一過期，A 會照記錄上的 on 回到雙向。
    - B 變成「雙向同步暫停中」、`activated=false`，或 B 的同步實驗室出現「要先把 generation 加 1」的紅字 → B 被重開防護擋回 1.16 了。這是 c1b54cb 的行為，最終程式不應該發生 → 對照兩台「版本」的 build 號，確認裝的是 P1 用最終主線打包、開發線回報的那一個；記錄、截圖，照 §9 R3 停。
- **10-2 B（仍是強制開啟）做一筆會變成舊世代的星星變動**：B【切小孩 測試寶17】→「獎勵」→「測試獎勵17」→「兌換」（3 顆）→ 回家長 →【B 同步】。預期：B 的測試寶17＝9；B 的雲端共享卡「已送出，等建立家庭的手機合併（時間）。合併通常在幾分鐘到幾小時內完成。」（`SettingsView.swift:1414-1416`）；B 的記錄器開著，這筆兌換記成 ep＝E1 的扣星事件、寫進 B 的成員記錄（`CloudKitSyncService.swift:1279-1292`）；A 已經關了（1.16 路線不讀成員記錄），不會合併，A 仍是 12。
- **10-3 B 關**：B【同步實驗室】→「跟隨遠端開關」→「立刻重讀開關」→「完成」。家庭記錄在 10-1 已經是 off，所以 B 改回跟隨是安全的。
  - 預期（規格 §7.3「開啟變成關閉」）：B 的測試寶17 回到 12（含待套用事件的「虛的星星」還原成家庭資料，`CloudKitSyncService.swift:629-640`、`:2084-2119`）；雲端共享卡「雙向同步暫停中，有 1 筆星星變動暫停傳回。」（只算還沒有結局的事件，`:645-650`）；`override: none`；`state:` 變成 `role=member activated=false gen=0`；ext 那一行 `ext on=false gen=0 epoch=<E1> offEpoch=<E1>`。
  - **卡片不會回到中性說明**「你是用家庭代碼加入的家長…」：啟用過的成員走 1.16 路線時，每一輪都重新算出暫停提示，而且它排在成員狀態卡的第一順位，冷啟動後也一樣（`CloudKitSyncService.swift:645-650`、`SettingsView.swift:1393-1401`）。判斷 B 已回到 1.16 行為，看 `activated=false`。
- **10-4 關閉期間的修改**：B【切小孩 測試寶17】→ 再兌換一次「測試獎勵17」（3 顆；10-2 那筆還在等確認，卡上是「等爸媽確認」，照樣點整張卡 →「確定要兌換嗎？」→「兌換」；只有 (2) 會受理，(3) 起點了沒反應）。預期：B＝9；A 仍是 12，1.16 行為下傳不過去。B 的卡片仍是「雙向同步暫停中，有 1 筆星星變動暫停傳回。」（B 的記錄器在 10-3 已停，`CloudKitSyncService.swift:641`；關閉期間的兌換不記事件，筆數不變）。
- **10-5 換世代（E2 在這一步出現）**：Console 開發者模式 → appconfig-v1 的 generation 從 0 改成 1（memberSyncEnabled 維持 0）→ Save → 用名字重新抓取，確認 generation＝1、**memberSyncEnabled 仍是 0**。**先 A 後 B**：A【重讀開關】**兩次**（第一次寫出新 generation 並換世代，第二次才讀得到）；A 做完之後 B【重讀開關】一次。兩台的遠端開關摘要都是 `on=false gen=1 minBuild=0 heldHours=24`。
  - 預期（這個順序已由 `CreatorRouteTests.testScriptOrderBumpWhileOffThenReopenKeepsTheSecondEpoch` 驗過，`CreatorRouteTests.swift:1637-1672`）：**A 在第一次重讀就換世代。** A 手上是新鮮、可信的 AppConfig，generation 1 大於記錄上的 0，這一輪 1.16 路線上的開關寫入把 `{on: false, generation: 1}` 和新的 epoch 一起寫出去（`AppConfigSwitch.swift:247-258`；`CreatorPublishPlanner.swift:138-153`、`:754-780`；`FamilyRecordExtras.swift:216-230`）。A 的覆寫是「跟隨」或「強制關閉」都一樣（覆寫＝關也帶 generation，`AppConfigSwitch.swift:241-246`）。A 第二次重讀之後、B 重讀之後，兩台 ext 那一行都是 `ext on=false gen=1 epoch=<E2> offEpoch=<E1>`：epoch 換成新值，offEpoch 仍是 E1（關閉那一刻的世代沒變，`AppConfigSwitch.swift:289-293`）。兩者不同＝關閉之後換過世代，10-6 才開得起來。Console 的 `extEpoch` 變成新值，**抄下來，記為 E2**（和 E1 不同；前 8 碼等於 ext 那一行的 epoch）。星星都不變（A 12，B 9）；B 的卡片仍是「雙向同步暫停中，有 1 筆星星變動暫停傳回。」。
  - 失敗時：A 第二次重讀之後 ext 那一行仍是 `gen=0`、Console 的 extEpoch 仍是 E1 → 先看 A 的遠端開關狀態：不是「可信」、或摘要不是 `gen=1` → Console 重新抓取確認 generation 真的是 1，A 再按「立刻重讀開關」兩次；摘要已是 `gen=1`、ext 仍是 `gen=0` → A 沒寫出去（看雲端共享卡有沒有紅字）→ 截圖回報，先不要做 10-6。
- **10-6 A 重開**：A【同步實驗室】→「強制開啟」→「立刻重讀開關」（這一輪 A 寫出「開」、合併 B 的成員記錄）→「完成」→【A 同步】（A 已在雙向路線，按鈕會跑同步；這一輪才讀得到自己寫的「開」）。
  - 預期：Console 的 `extEpoch` **維持 E2**（世代在 10-5 已經換過；這一次 generation 1 不大於記錄上的 1，不再換，`FamilyRecordExtras.swift:226-229`）。【A 同步】之後 A 的 ext 那一行 `ext on=true gen=1 epoch=<E2>`（沒有 `offEpoch=`），`state:` 是 `role=creator activated=true gen=1`，同步實驗室**沒有**紅字（offEpoch E1 不等於 epoch E2，重開防護放行，`AppConfigSwitch.swift:278-286`）。「家庭成員」列回來，B 仍是已允許（換世代不重設名單，`CreatorPublishPlanner.swift:147-153`）。
  - A 的總覽出現卡片「有 1 筆星星變動來自重新開啟同步之前的世代。這些變動可能已經套用過，再套用可能會重複。」（B 的事件 ep＝E1 不等於 E2，進等確認，`StarEventLedger.swift:651-656`；卡片 `SyncConfirmationCardsView.swift:255-298`）。按「展開明細」看到「「測試寶17」・1 筆」與「-3 顆」（畫面用一般減號），每組有「略過」「套用」，下方有「全部略過」「全部套用」。A 的 `creatorRound` 是 `confirm=1`。
  - A 的「待處理兌換請求」多一筆「測試寶17 · 3 星」：10-2 那筆兌換的內容照常合併（舊世代成員的內容照合併、只有事件等確認，`MemberMergeGate.swift:402-406`；規格 §3.2 (c)），只有星星要等確認。這一筆的「拒絕」**反灰**，下面寫「這筆兌換的扣星還在總覽的卡片上等你決定，決定之後才能拒絕。」（`RewardManagementView.swift:155-168`、`:296-320`）。A 的星星仍是 12。
  - **不應該再出現舊版裝置警示**：設定頁 iCloud 同步區的「家裡有裝置還在使用舊版的點點任務」，以及「最近刪除」、延遲橫幅的「有舊版裝置，發布後會立刻永久刪除。」都不應該出現。關閉期間 A 每次照 1.16 上傳都會維護 extDataHash 與 extStarsWritten（`CloudKitSyncService.swift:1782-1810`；`CreatorPublishPlanner.swift:798-813`、`:1010-1018`），重開那一輪雜湊對得上（`FamilyRecordExtras.swift:185-189`）。出現了 → 截圖，照 §9 R2 判斷。
  - 操作：按「全部套用」→ PIN（「決定這些星星變動需要家長同意，請輸入家長 PIN。」）→【A 同步】。預期 A＝9，`creatorRound` 是 `applied=1 confirm=0`，待處理兌換的「拒絕」恢復可按（本腳本仍不按）。
  - 為什麼選套用：這筆是 A 關閉之後才產生的，我們確定 A 從來沒套用過。真實情況下無法確定，所以預設是略過。如果選了略過：A 維持 12，那筆兌換變成「沒扣星的兌換」；最終程式在這時按「拒絕」，退回會跟著被略過的扣星一起略過、淨額 0（`StarEventLedger.swift:737-741`、`:854-866`），不會多送，但本腳本仍然只按「同意」（§2.2）。B 之後會看到一次性提示「家長略過了 1 筆星星變動，這些星星不會加進家庭資料。」（`TwoWaySyncSettingsViews.swift:251`），按「知道了」。
- **10-7 B 重開**：B【同步實驗室】→「強制開啟」→「立刻重讀開關」→「完成」。
  - 進入檢視：最終程式會自動跳出全螢幕的 §6 檢視（中途備份 4 重開過 App，這次開 App 還沒關過檢視畫面）。同步實驗室還開著的時候可能跳不出來；關掉同步實驗室之後還是沒有，就按雲端共享卡的「開始檢視」或「開始雙向同步（有修改要先檢視）」列（旗標已經是 true 卻沒有畫面時，設定頁的入口會先收再開，`SettingsView.swift:1508`、`:1547-1556`）→ PIN。
  - 預期畫面：標題「重新開始雙向同步之前」（記錄上的 activation 是 generation 0、現在是 1，`MemberActivationFlow.swift:146-152`；`MemberActivationView.swift:176-181`）；開頭「雙向同步重新打開了。停用期間這台有 1 項修改沒有傳給建立家庭的那支手機。1.17 不會補送這些修改：…」（`MemberActivationView.swift:247-248`）；「只有這台有」裡是 10-4 那筆兌換。照本腳本的順序**沒有「星星」區**：B 的 9（10-4 的兌換）和家庭資料的 9（10-6 套用了 10-2 的扣星）剛好相同，星星區只列目前或累積不同的小孩（`LegacyChangeScanner.swift:226-233`）；10-6 選了略過的話會有「測試寶17：這台 9 顆，家庭資料 12 顆」。
  - 「這台有 N 筆星星變動還沒傳回去，這些也不會補送。」這一行**不會出現**（N＝0）：N 只算 outbox 裡真的會被捨棄的事件（`MemberActivationFlow.swift:227-258`、`:400-412`；N 大於 0 才顯示，`MemberActivationView.swift:193-208`）。10-2 那一筆在 10-6 已經有了結局（套用或略過），B 這一輪一開頭就把它從 outbox 移除（`CloudKitSyncService.swift:1174-1178`、`:1853-1863`）。A 在 10-6 還沒決定的話 N＝1。看到別的數字就照實記錄，把 B 的備份交給 Claude 對照（摘要的「outbox 事件筆數」）。
  - 操作：「我知道了，開始雙向同步」→「好」。
  - 預期：B 的測試寶17 和家庭資料一致（9）；10-4 的兌換消失；10-2 的兌換還在（它已經在家庭資料裡）；`state:` 是 `role=member activated=true gen=1`（`MemberActivationFlow.swift:503-517`）；ext 那一行 `ext on=true gen=1 epoch=<E2>`。名單不會因為換世代重置（`CreatorPublishPlanner.swift:147-153`），B 仍是已允許；如果 A 的家庭成員頁又出現核准卡，就按允許並記錄（不應該發生）。
- **10-8 收尾**：A「待處理兌換請求」裡 10-2 那一筆按「同意」（**不要按「拒絕」**）→【一輪來回】。
- **10-8 之後：中途備份 5**：【備份 A】【備份 B】＋摘要＋和中途備份 4 比。預期差異：測試寶17 兩台 9、累積 15；B 的 `PreActivationBackup/` 多 1 個檔（10-7）；兩台偏好設定的 `MemberSyncState.FSXLS3UC5F` epoch 變成 E2、generation 1；B 的 outbox 事件筆數 committed 0（10-7 啟用時清空，`MemberActivationFlow.swift:510`）；A **不應該**多出 `LegacyOverwrite.FSXLS3UC5F`（有的話回報，見 10-6）；Angela、Patty（含逐人明細、全勤）不變。重開後照 §3.4 第 4 點檢查，兩台 ext 那一行是 `ext on=true gen=1 epoch=<E2>`。
- **星星**：測試寶17 A＝9／B＝9（累積 15）；乙 3／3；Angela、Patty＝基準。
- **截圖**：兩台在 10-1、10-3、10-5、10-6 的 ext 那一行（連同下一行的讀取時間）與 `state:`；B 在 10-3 的雲端共享卡與星星；Console 的 extEpoch（10-0 的 E1、10-5 的 E2）；A 的舊世代卡（展開明細）與反灰的「拒絕」；B 的簡短檢視畫面；有出現的話，A 的舊版裝置警示（不應該出現）或同步實驗室的紅字。
- **失敗時**：
  - 10-5 之後 extEpoch 沒換：見 10-5 的失敗時。
  - **10-6 A 的同步實驗室出現紅字**「家庭記錄在開關關閉之後還沒換過世代，開關不會重新打開。要重新打開，先在 CloudKit Console 把 appconfig-v1 的 generation 加 1，再按「立刻重讀開關」。」，ext 那一行仍是 `on=false`、`state:` 仍是 `activated=false`、沒有舊世代卡 → 重開防護擋下了：記錄上的 offEpoch 等於 epoch（10-5 沒換成世代），A 手上的 generation 也沒比記錄上大（`AppConfigSwitch.swift:278-286`、`:303-313`）。A 留在 1.16 路線，家庭記錄仍是關，資料沒事。處理：Console 用名字重新抓取 appconfig-v1，確認 generation 是 1（不是就改成 1，memberSyncEnabled 維持 0）→ A「立刻重讀開關」→ 遠端開關摘要是 `gen=1` → 紅字消失，這一次寫入**同時換世代並重開**（generation 變大就放行，`AppConfigSwitch.swift:282`；換世代與新 generation 同一次寫出，`CreatorPublishPlanner.swift:138-153`）→【A 同步】→ ext 那一行 `ext on=true gen=1 epoch=<新值>`。Console 的 extEpoch 這時才變，這個值就是 E2（§11 的 10-5 那一格註明「E2 在 10-6 出現」）。其餘照 10-6 的預期。
  - 10-1 到 10-5 之間 A 誤選了「強制開啟」：同一段紅字、A 維持關閉，這是預期中的保護，不用停。改回「跟隨遠端開關」，照順序做 10-5；10-5 之後再強制開啟就不會被擋。
  - 10-6 沒有舊世代卡，而是直接扣了 3 顆 → 最終程式不應該發生：沒換世代的重開會被擋（上一條），換過世代時 ep＝E1 的事件一定進卡（`StarEventLedger.swift:651-656`）→ 截圖 ext 那一行、`creatorRound`、Console 的 extEpoch，停下來回報（§9 R2）。
  - 卡片出現，但 10-4 那筆也被算進去 → 關閉期間不應該產生事件 → 記錄。
  - B 的簡短檢視一直不出現 → 先看 B 的 ext 那一行與讀取時間：是 `on=true gen=1 epoch=<E2>` → 按【B 同步】（B 已強制開啟，按鈕會跑同步），還是沒有就從設定頁「開始雙向同步（有修改要先檢視）」列進去；還是 `on=false` 或 `gen=0`、讀取時間是舊的 → B 還沒讀到 A 重開之後的記錄 → 再「立刻重讀開關」一次；A 的 ext 那一行也不是 `on=true gen=1` → 回到 10-6 的失敗時。
  - 任何真實小孩有變動 → §9 R0。

### 段 11（選做）：第 9 步變體，移除 B、保留離線副本、重新允許

規格是移除 C。沒有 C，所以移除 B。放在最後，B 萬一卡住也只剩復原清單要做。

- **裝置**：A 移除與重新允許，B 看。
- **操作與預期**：
  1. A 設定 →「家庭成員」→「已允許的成員」那一列右邊的移除圖示 → 提示「移除成員」，內文「移除後，這支手機不再採納「第二支手機」的修改，對方的裝置會顯示已被移出。移除並不會收回讀取權：知道家庭代碼的人仍然讀得到家庭資料。…」→「移除成員」→ PIN（「移除「第二支手機」需要家長同意，請輸入家長 PIN。」）→【A 同步】。預期：這台移到「已移除」區。
  2. B【B 同步】（或切回前景）。預期：整頁「你已被移出這個家庭」、「建立家庭的家長不再接收這台的修改。這台上的資料還在，你可以保留離線副本，或清除這台裝置上的資料。」兩個按鈕。Console：B 的 FamilyMember 記錄被刪掉（查詢 0 筆）。
  3. B 按「保留離線副本，繼續使用」→ PIN。**絕對不要按「清除這台裝置的資料」。** 預期：回到 App，資料都在；家長帳號共享區有「已被移出（保留離線副本）」。
  4. A「已移除」區 →「重新允許」→ PIN →【A 同步】。預期：這台回到等待允許（「重新允許後，「第二支手機」會回到等待允許的狀態，重新走一次核准。」）。
  5. B【B 同步】（可能要兩次）。預期（推論，未實測，已對照 ee5f005）：B 不再是被移出狀態。B 的成員記錄（連同啟用紀錄）在被移出時已經刪掉，所以要重跑一次 §6。ee5f005 會自動跳出全螢幕的檢視畫面；這次開 App 如果已經關過一次檢視畫面就不會自動跳（10-8 之後的中途備份 5 重開過 App，通常會跳），改按設定頁「開始雙向同步（有修改要先檢視）」。被移出期間 B 仍在合併家庭資料，比對結果是空的，所以**不要 PIN、不列清單**：畫面從「正在比對這台和家庭的資料…」直接變成「這台已經開始雙向同步了。」，加上「備份檔：…」與暱稱欄（仍是「第二支手機」）→ 按「好」（`MemberActivationFlow.swift:316-318`：報告是空的就直接啟用；這一步只在檢視畫面打開時才會執行，所以畫面一定會出現、一定要按「好」）。之後 B 寫出新記錄、等核准：「已把這台的修改送到雲端，等建立家庭的手機上的家長允許後才會開始合併。」
  6. A「家庭成員」→ 核准卡「「第二支手機」想同步修改」再出現 →「允許」→ PIN →【一輪來回】→ B「這台的修改都已送出，和家庭資料一致」。Console：B 的記錄重新出現。
- **星星**：不變，9／9；乙 3／3。
- **截圖**：B 的被移出頁；A 的「已移除」區；B 重新啟用的完成畫面；重新允許後的核准卡。
- **失敗時**：重新允許後 B 一直停在被移出頁 → 冷啟動 B。仍然一樣 → 不要按清除；照 §9 R3（B「強制關閉」、A 也「強制關閉」，兩台 ext 那一行都是 `on=false` 之後才改回跟隨），直接做復原清單，回報。

---

## 8. 做不到的步驟與替代

| 步驟 | 為什麼做不到 | 替代：程式碼證據與單元測試 | 之後怎麼補 |
|---|---|---|---|
| 4 的「C 也拿到」 | 沒有第三個 Apple ID | C 讀家庭記錄和 B 讀 A 發布的內容是同一段程式，B 端每一段都驗到了。`CreatorRouteTests.testActiveMemberEventsAreAppliedContentMergedAndRosterAdvanced`、`MemberRouteTests.testMemberRouteWritesOnlyItsOwnRecordAndAlwaysReturnsFalse`（成員之間不互讀） | 借得到第三個 Apple ID 的裝置時補 |
| 5 的 C | 同上 | `StarSimulatorTests.testStarProperty_twoThousandSequences`（2 到 3 個成員 Apple ID、2,000 個隨機序列）、`StarSimulatorTests.testStarProperty_cleanSequencesAreExact`、`StarEventLedgerTests.testResultIsIndependentOfCandidateOrder`、`CreatorPublishTests.testMemberStarsReachTheCreatorsStoreWhenTheParentAlsoAwardedThisRound` | 同上 |
| 8 的 C（小孩 iPad） | 同上；改由 A 扮小孩 | `StarEventRecorderTests.testTwoDevicesApprovingTheSameAssignmentProduceTheSameId`、`StarEventLedgerTests.testSameAssignmentApprovedOnTwoDevicesAppliesOnce` | 同上 |
| 9 的 C | 同上；改成移除 B（段 11） | `FamilyMembersFlowTests.testRemoveDecisionRemovesTheMemberOnTheServer`、`FamilyMembersFlowTests.testRemovedNoticeAcknowledgementLifecycle`、`MemberRouteTests.testRemovedMemberStopsWritingAndDeletesItsRecord`、`MemberRecordStoreTests.testRemovedDeletesWithoutWritingAnything`、`MemberActivationTests.testRemovedMemberCannotActivate` | 同上 |
| 11 A 刪除整個家庭 | 會刪掉真實的 FSXLS3UC5F，連同 mchiao 的私有鏡射與旅行共享 zone；另建測試家庭又需要第三個 Apple ID 當成員 | `CreatorRouteTests.testCreatorSkipsMemberRecordCleanupAfterFamilyDeletion`、`MemberRecordStoreTests.testLeavingClearsTheContentBeforeDeleting`、`MemberRecordStoreTests.testFailedDeleteGoesIntoTheRetryQueue`、`MemberRecordStoreTests.testCleanupQueueDrainsAndTreatsMissingAsDone`、1.16 的 `FamilyLifecycleTests.testDeletedNoticeSourceFollowsTheVerification`、`FamilyLifecycleTests.testANotPerformedCheckNeitherShowsNorRetiresTheDeletedPage`、`FamilyLifecycleTests.testRemoteDeletionNeverWipesAutomatically`。**缺口**：沒有一支端對端測試驗「成員路線讀到家庭被刪時會呼叫 retireMine」（`CloudKitSyncService.swift:1853-1862` 的 `cleanUpMemberRecordAfterFamilyDeletion`）。ee5f005 已讓清理佇列在冷啟動與回前景都重試（PR7 必修 2），但本機實測資料夾 `~/DianDianTest117/PRETEST_FIX_LIST.md` 的 F 項推論冷啟動先顯示「已被刪除」頁時根本走不到這段清理，建議補一支端對端測試一起驗 | 只能靠測試；畫面用模擬器 `-screenshotFamilyDeleted` 看 |
| 12 D：建立者 Apple ID 上的 1.16 | 沒有 D。模擬器不能登入 mchiao | 規格 §10.1 第 4 件的三道防線。`FamilyCloudGatewayTests.testSaveOnlyOverwritesTheKeysItWasGiven`、`CloudKitSyncServiceBehaviourTests.testSyncKeepsServerFieldsThisVersionDoesNotKnow`、`CreatorPublishTests.testLegacyWriteBackKeepsExtAndIsDetectedAsAStarOverwrite`、`CreatorPublishTests.testNoLegacyDetectionWhenTheHashMatches`、`CreatorPublishTests.testLegacyWriteBackDoesNotReportAParkedStashAsAnOverwrite`、`CreatorPublishTests.testExtrasLostToLegacyRebuildRestoresFromTheMirrorAndResetsTheRoster`、`ConfirmationCardsTests.testResolveLegacyOverwriteFlow`、`ConfirmationCardsTests.testLegacyOverwriteChoiceAdjustments`、`ConfirmationCardsTests.testMirroredSiblingValueStillRaisesTheCardF18`、`StarEventLedgerTests.testConfirmationNeedsBothTheGracePeriodAndTwoReads` | 上架前如果湊得到一台登入 mchiao、仍是 1.16、關閉自動更新的裝置（不能是 1.13）再補；卡片外觀用模擬器 `-screenshotSyncCards` 看 |
| 14 E：成員 Apple ID 上的第二台 | 沒有 E。模擬器不能登入 sunfly | `MemberActivationTests.testSecondDeviceSkipsWhatTheFirstOneAlreadyDiscarded`、`MemberRouteTests.testSecondDeviceOfTheSameAppleIDStillNeedsItsOwnReview`、`MemberRouteTests.testUnexplainedDiffKeepsCountingAcrossRounds`、`ConfirmationCardsTests.testMirroredSiblingValueStillRaisesTheCardF18` | 有登入 sunfly 的第二台裝置時補 |
| 15 的「非允許名單無效」與「App Store 看不到」 | 兩個帳號都在允許名單；上架前沒有 App Store 環境 | `AppConfigSwitchTests.testProductionNeverAllowsTheOverrideEvenForAustin`、`AppConfigSwitchTests.testDebugOverrideGateTruthTable`、`AppConfigSwitchTests.testStoredOverrideIsGatedByTheAllowList`、`AppConfigSwitchTests.testStoredOverrideIsAlsoGatedByTheEnvironment`、`AppConfigSwitchTests.testSyncLabOverrideChoiceRoundTripsAndProductionStaysHidden`。這些只驗閘門本身；同步流程有沒有用它，最終程式另有測試：`AppConfigSwitchTests.testOverrideReadingIsNotReadyUntilEnvironmentAndIdentityAreKnown`、`CreatorRouteTests.testUnreadyOverrideShowsAStallReasonAndClearingItResumesSync`、`CreatorRouteTests.testMemberForcedOnStaysOnTheMemberRouteWhileTheRecordIsClosed`、`CreatorRouteTests.testCreatorForcedOnWithoutAGenerationBumpIsStillBlocked`（2026-09-24 更新） | 上架後 A 從 App Store 更新成 1.17，連點版本 7 次，預期不跳 PIN |
| 16 寫入成功、改本機前被殺 | TestFlight 版掛不了除錯器；手動強制關閉對不準那個時間點 | `StarEventLedgerTests.testKilledAfterWriteBeforeLocalRecomputesTheSameValue`、`CreatorPublishTests.testCommitWritesStarsThenClearsOutboxThenSavesMirror`、`CreatorPublishTests.testFailedSaveLeavesTheLocalStoreUntouched`、`CreatorRouteTests.testWriteFailureLeavesLocalStarsOutboxAndMirrorUntouched` | 只能靠測試 |
| 17 A 的第二台離線 24 小時 | 沒有第二台 mchiao 的 1.17 裝置 | `FamilyRecordExtrasTests.testDecideEpoch`、`CreatorPublishTests.testRotationAlwaysLandsTheNewGenerationInTheSameWrite`、`AppConfigSwitchTests.testStaleKillSwitchDoesNotTurnItOff`、`AppConfigSwitchTests.testOfflineKeepsTheOldCacheUntouched`、`CreatorRouteTests.testStateOnlyPublishTurnsTheSwitchOnThenTheNextRoundTakesTheCreatorRoute` | 有第二台 mchiao 裝置時補 |
| 18 家庭記錄寫入衝突 | 衝突要兩台同時寫 family-FSXLS3UC5F。只有建立者 Apple ID 的裝置寫得動，B 只寫自己的成員記錄；A 自己又是一次只跑一輪 | `CreatorDeletionRouteTests.testConflictRetryRecordsEachDeletionExactlyOnce`、`CreatorDeletionRouteTests.testTheSameDeletionJournaledOnTwoCreatorDevicesEndsUpAsOneLogEntry`、`CreatorDeletionRouteTests.testSaveFailureAfterTheMergeKeepsTheJournalUntilTheNextSuccessfulRound`、`CreatorPublishTests.testJournalSurvivesTheConflictAndIsClearedOnceAfterSuccess`、`CreatorPublishTests.testConflictRetryRebuildsTheBaselineFromTheFresherRecord` | 有第二台 mchiao 裝置時補 |

**在 Mac 上一次跑完這些替代測試**（用含 §0.1 接線的主線 HEAD，至少是 ee5f005 之後；模擬器不要登入 Apple ID，也不要用 UI 線專用的 3B700E09 那台；只跑這些類別不會碰到會跳權限框的錄音測試）：

```zsh
cd <主線工作樹>
xcodebuild test -project KidHabitTracker.xcodeproj -scheme KidHabitTracker \
  -destination "platform=iOS Simulator,id=<模擬器 UDID>" \
  -only-testing:KidHabitTrackerTests/AppConfigSwitchTests \
  -only-testing:KidHabitTrackerTests/CloudKitSyncServiceBehaviourTests \
  -only-testing:KidHabitTrackerTests/ConfirmationCardsTests \
  -only-testing:KidHabitTrackerTests/CreatorDeletionRouteTests \
  -only-testing:KidHabitTrackerTests/CreatorPublishTests \
  -only-testing:KidHabitTrackerTests/CreatorRouteTests \
  -only-testing:KidHabitTrackerTests/FamilyCloudGatewayTests \
  -only-testing:KidHabitTrackerTests/FamilyMembersFlowTests \
  -only-testing:KidHabitTrackerTests/FamilyRecordExtrasTests \
  -only-testing:KidHabitTrackerTests/HeldChildDeletionTests \
  -only-testing:KidHabitTrackerTests/MemberActivationTests \
  -only-testing:KidHabitTrackerTests/MemberRecordStoreTests \
  -only-testing:KidHabitTrackerTests/MemberRouteTests \
  -only-testing:KidHabitTrackerTests/RecentDeletionsModelTests \
  -only-testing:KidHabitTrackerTests/StarEventLedgerTests \
  -only-testing:KidHabitTrackerTests/StarEventRecorderTests \
  -only-testing:KidHabitTrackerTests/StarSimulatorTests \
  -only-testing:KidHabitTrackerTests/FamilyLifecycleTests \
  2>&1 | tee ~/DianDianTest117/substitute-tests.log | grep -E "Executed|failed|TEST (SUCCEEDED|FAILED)"
```

**畫面層次的替代**（只證明畫面長得對，不證明行為）：Debug build 的啟動參數 `-screenshotFamilyDeleted`（第 11 步的「這個家庭已被刪除」頁）、`-screenshotSyncCards`（第 12、14 步的確認卡）、`-screenshotRemovedFromFamily`、`-screenshotMemberActivation`、`-screenshotMemberWaiting`、`-screenshotPendingChildDeletion`、`-screenshotDeletionBanner`；PR7 修正輪（ee5f005）另外加了 `-screenshotMemberActivationCover`（§6 自動跳出）、`-screenshotMemberPaused=N`（「雙向同步暫停中，有 N 筆…」）、`-screenshotMemberNotices`、`-screenshotCreatorNotices`（含舊版裝置清單）、`-screenshotPreActivationBackups`。PR7 與修正輪的驗收已經用這些參數拍過，可以直接引用，不必重拍。

---

## 9. 出事時的退回步驟（依規格 §7.4 改寫；2026-09-24 對照最終程式）

共通原則：
- 要停雙向時一律先用「強制關閉」（不依賴 AppConfig），**兩台 ext 那一行都是 `on=false`（後面帶 `offEpoch=…`）之後，最後才改回「跟隨遠端開關」**。「跟隨」只在 AppConfig 快取新鮮（1 小時內）時靠 kill switch 關；快取一過期就改看家庭記錄上的 on（`AppConfigSwitch.swift:143-148`），記錄若還是 on，兩台會自己回到雙向。
- **A 改開關的那一輪，A 自己的 ext 那一行還是改之前的值**：A 每次改完覆寫，都要按兩次「立刻重讀開關」，第二次才看得到 A 自己寫的記錄（`CloudKitSyncService.swift:800-803`，§3.3）。B 要在 A 寫完之後重讀一次。
- **A 一旦寫出「關」，要再打開就一定要先換世代**：寫出「關」之後記錄上的 offEpoch 等於 epoch，A 再選「強制開啟」會被重開防護擋下（同步實驗室紅字，開關維持關閉），必須先在 Console 把 appconfig-v1 的 generation 加 1（`AppConfigSwitch.swift:263-266`、`:278-313`；處理見 R7）。只停 B、A 沒寫出「關」的時候不受影響：B 之後隨時可以再選「強制開啟」（成員不受重開防護影響，`AppConfigSwitch.swift:303-309`）。

**R0 緊急停止（先 A 後 B）**（§2.3 的任何一種情況）
1. **先停 A**：A【同步實驗室】→ 覆寫選「強制關閉」→「立刻重讀開關」→ **再按一次**「立刻重讀開關」→「完成」。「強制關閉」不依賴 AppConfig（`AppConfigSwitch.swift:241-246`），A 第一次重讀就回到 1.16 路線，並把家庭記錄寫成關閉（`CloudKitSyncService.swift:606-616`）；同一次寫入會把 A 的 outbox 裡還沒發布、效果已在上傳裡的星星變動記成已套用（`CreatorPublishPlanner.swift:816-987`），之後重開不會再套一次。先停 A，是因為只有 A 會寫家庭記錄：真實家庭的資料從這一刻起不再被合併、發布改動。
2. **再停 B**：B【同步實驗室】→「強制關閉」→「立刻重讀開關」→「完成」。
3. 兩台的 ext 那一行都要是 `ext on=false gen=… epoch=<X> offEpoch=<X>`（X＝關閉那一刻的 epoch；A 看第二次重讀之後的，B 要在 A 寫完之後重讀一次才看得到）。A 寫不出去（紅字、離線）時，兩台就一直停在「強制關閉」。同步實驗室打不開、雲端共享卡出現覆寫未就緒的紅字時，照 R6。
4. 不要在任何卡片上按「刪除」「加進家庭」，不要按任何清除（包括［清除開關覆寫］，R6 另有說明）。**開關關閉期間，不要按「拒絕」任何兌換**（直到照 R7 重開、舊世代卡決定完為止）。原因：A 回到 1.16 路線那一輪會把舊世代卡清掉（`CloudKitSyncService.swift:950`），「拒絕」也就不再反灰（反灰只看卡片，`RewardManagementView.swift:157-160`）；關閉期間記錄器停著，按「拒絕」退回的星星不會變成事件，照 1.16 直接上傳。之後換世代重開，同一張卡又出現，照預設「全部略過」就多出 cost 顆（驗收探針：扣星 −3 還在卡上時關閉，12 → 關閉期間拒絕變 15 → 重開後略過仍是 15，正確是 12）。這是已知缺口，會在下一版修（本機實測資料夾 `~/DianDianTest117/REOPEN_VERDICT.md` 建議 1）。萬一已經按了：先不要重開，截圖、把備份交給 Claude 對照。
5. 【備份 A】【備份 B】＋摘要＋截圖，保留現場。
6. 對照 §2.1 的「出事時」欄處理。拿不準就停在這裡，把備份交給 Claude 分析。
7. 事情處理完、要恢復日常使用時：先確認兩台 ext 那一行都是 `on=false`，最後才把兩台改回「跟隨遠端開關」（AppConfig＝0，兩台都會是關閉；AppConfig 快取過期之後也會照記錄上的 off 維持關閉）。
8. 事情處理完、要**繼續實測**（重新打開雙向）時：照 R7 換世代（Console 把 generation 加 1 → A「強制開啟」→ 舊世代卡 → B「強制開啟」、§6.5），和 10-5 到 10-7 同一套。之後的 generation 比原計畫多 1：§10 第 4 項核對的值與正式開啟時要設的值都跟著加 1，附錄 A 的帳本也要照實際的卡片決定重算。

**R1 刪錯東西（能救的只有三種）**
- 成員（B）發起的刪除：A →「最近刪除（30 天）」→「復原」（完整資料存在 A）。
- 延遲中的小孩 →「撤銷」。
- 等決定的小孩 → 總覽的兩段式卡片按「保留」。
- A 自己刪錯的，不會進「最近刪除」，**沒有退路**（R5 的匯入也救不回）。所以 A 端每一次刪除前都要先截圖、核對名字（§10 第 3 項）。

**R2 星星不對，或跳出星星確認卡**
- 測試小孩：記錄數字與診斷就好，不用修。
- 「建立家庭的 Apple ID 上有舊版裝置（裝置名稱：X）改了「…」的星星…」（舊版覆寫的**星星卡**）：代表有一次 dataJSON 寫入沒有更新雜湊，而且那個小孩的星星被改過 → 停，先找出是誰寫的（多半是家裡真的有一台登入 mchiao 的舊版裝置）。
- 只有「家裡有裝置還在使用舊版的點點任務」這張提示卡，或「最近刪除」、延遲橫幅多一句「有舊版裝置，發布後會立刻永久刪除。」，但沒有上面那種星星卡：最終程式在本腳本的順序裡**沒有已知的假警示**——10-6 不會（關閉期間 A 照 1.16 上傳也維護 extDataHash，`CloudKitSyncService.swift:1782-1810`、`CreatorPublishPlanner.swift:798-813`），冷啟動也不會（讀不到環境或身分就整輪不做、不上傳，`CloudKitSyncService.swift:600-605`）。唯一的良性來源是雙向期間 A 某一輪問不到自己的 Apple ID（`.waitingForIdentity`）而照 1.16 上傳。這一輪 A 如果有待結算的事件、而且上傳的星星每個小孩都交代得出來，雜湊會連同結算一起更新（`.integrityWithSettlement`），不會出警示；只有 A 這一輪沒有待結算的事件，或有小孩交代不出來時，才照 1.16 上傳而不更新雜湊（`CreatorPublishPlanner.swift:1010-1018` 的 `.legacyOnly`），下一輪就被標成舊版寫入者，裝置名稱顯示「舊版裝置」。處理：截圖、先停，確認家裡沒有登入 mchiao 的舊版裝置（§5 第 3 項）而且真實小孩的星星正常 → 記錄、繼續；有疑慮 → R0。
- 「這台「X」的星星和家庭資料差 ±N 顆…」：**不按［加進家庭］**。X 是測試小孩：A 上的數字等於帳本、只有 B 的卡片說差 N 顆 → 在 B 按［以家庭資料為準］；A 上的數字就不等於帳本 → 什麼都不按，停下來。X 是真實小孩 → R0。
- 舊世代卡在 10-6 以外出現：先截圖，按「全部略過」（預設的安全選擇），記錄。之後那幾筆如果是兌換，只按「同意」（卡片決定之前「拒絕」本來就反灰，`RewardManagementView.swift:155-168`）。
- 真實小孩：不要自己用審核、兌換、約定去「湊數字」。有確認卡就照卡片（［改成 N］、［以家庭資料為準］都會變成一筆調整傳給全家）；沒有卡片，就把備份交給 Claude 對照後再決定。

**R3 B 卡住**（被移出頁、檢視畫面失敗、狀態奇怪）：B 不按任何清除。B【同步實驗室】→「強制關閉」→「立刻重讀開關」，B 回到 1.16 行為（星星還原成家庭資料、「雙向同步暫停中…」）；B 的資料有 `PreActivationBackup/` 與容器備份兩份。問題排除後要讓 B 回到雙向：B 選「強制開啟」即可（成員不受重開防護影響；A 沒關、世代沒換時 B 不必重做 §6，`MemberActivationFlow.swift:146-152`）。實測要停在這裡時，A 也改「強制關閉」並【重讀開關】兩次，兩台 ext 那一行都是 `on=false` 之後，最後才把兩台改回「跟隨遠端開關」；之後要再開就走 R7。

**R4 A 出現紅字**：A 覆寫「強制關閉」→「立刻重讀開關」兩次。紅字若是「雲端服務設定中…」→ schema 問題，A 回到 1.16 路線後應該恢復；紅字若是「這台設定了同步實驗室的開關覆寫，但讀不到…」→ 不是這一條，照 R6；其他紅字 → 截圖、停。A 寫不出 off 的時候，兩台都停在「強制關閉」，不要改回跟隨。

**R5 匯入家庭資料救不回刪錯的東西**
- 設定 → 資料管理 →「匯入家庭資料」走的是和同步一樣的合併：刪除標記取聯集，標記比資料新就刪（`SnapshotMergeService.swift:63-79`）。測試前的匯出檔一定比測試中的刪除舊，匯入之後被刪的照樣是刪的。「雙向同步前的備份」那一頁寫的「用匯入家庭資料拿回來」，也只適用於沒有被刪除標記蓋掉的修改。
- 能救刪錯東西的只有 R1 的三種。
- 開始前的匯出檔與容器備份**只做分析用**：交給 Claude 對照、找出差在哪裡。容器備份也不直接灌回手機（會和 iCloud 鏡射互相覆蓋）。

**R6 雲端共享卡出現覆寫未就緒的紅字**（A 或 B；多半在備份後重開 App 時；最終程式新增）
- 字樣（`SettingsView.swift:1429-1436`；原文 `Localizable.xcstrings:33118`、`:33142`）：
  - 「這台設定了同步實驗室的開關覆寫，但讀不到 App 的安裝資訊（TestFlight 或 Xcode），無法判斷開關，這台的家庭同步已暫停。請確認網路正常後重新開啟 App；一直這樣的話，按「清除開關覆寫」恢復一般同步。」
  - 「這台設定了同步實驗室的開關覆寫，但讀不到這台的 Apple ID，無法判斷開關，這台的家庭同步已暫停。請確認已登入 iCloud、網路正常後重新開啟 App；一直這樣的話，按「清除開關覆寫」恢復一般同步。」
  - 下面一行灰字「清除之後，如果這台是建立家庭的裝置、而遠端開關是關，家庭記錄會被寫成關；之後要再「強制開啟」，必須先在 CloudKit Console 把 appconfig-v1 的 generation 加 1。」（`SettingsView.swift:1332-1337`、`:1438-1443`；`Localizable.xcstrings:33166`），再下面是［清除開關覆寫］鈕（`SettingsView.swift:1338-1343`；`Localizable.xcstrings:33070`）。
- 意思：這一台存了覆寫，但覆寫要過的兩道閘（安裝環境、這台的 Apple ID）有一樣讀不到，這一輪**整輪沒同步**：不寫開關、不停記錄器、不合併、不上傳（`CloudKitSyncService.swift:556-564`、`:600-605`；原因由 `AppConfigSwitch.swift:596-612` 分成兩種）。資料不會因此出錯，只是這一台停住；ext 那一行照樣更新（`CloudKitSyncService.swift:803`），`override:` 是 `not-ready`。讀到了下一輪自己收掉（`:605`）。這時同步實驗室多半也打不開（入口要同一組環境與身分，`CloudKitSyncService.swift:2633-2645`），所以同步卡的［清除開關覆寫］是唯一的出口。
- 處理：
  1. **先不要按［清除開關覆寫］。** 確認 Wi-Fi 正常、系統設定裡 iCloud 已登入，從多工畫面滑掉 App 再打開，等第一輪同步。
  2. 紅字消失 → 照 §3.4 第 4 點再檢查一次，繼續。
  3. 5 到 10 分鐘內試了兩三次還是一樣 → 看是哪一台：
     - **B**：可以按［清除開關覆寫］→ PIN（「清除開關覆寫需要家長同意，請輸入家長 PIN。」，`SettingsView.swift:868-879`；`Localizable.xcstrings:33094`）。清除＝同步實驗室選回「跟隨遠端開關」（`CloudKitSyncService.swift:2652-2661`）：B 讀到新鮮可信的 AppConfig＝0 就回到 1.16 路線（星星還原成家庭資料、「雙向同步暫停中，有 N 筆…」），家庭記錄不受影響（成員不寫家庭記錄）。之後同步實驗室打得開時，B 選「強制開啟」就回到雙向（同 R3）。
     - **A**：清除等於把全家關掉——A 讀到新鮮可信的 AppConfig＝0 就把家庭記錄寫成關（`AppConfigSwitch.swift:247-258`），之後要再強制開啟就得先換世代（R7），B 也要重做 §6.5。所以**只在決定結束實測或走 R0 時**才在 A 上按。按完之後確認家庭記錄真的變成關：A 的同步實驗室這時多半還打不開，改看 B 的 ext 那一行（B 重讀一次，要是 `on=false … offEpoch=…`）或 Console 的家庭記錄，接著 B「強制關閉」，照 §10 第 2 項收尾。A 的 AppConfig 快取如果已過期，A 要等重新讀到新鮮可信的 0 才會寫出「關」（`AppConfigSwitch.swift:144`、`:248`），在那之前 A 會照記錄上的 on 繼續雙向：確認記錄真的是關之前，不要把 B 改回跟隨。

**R7 A 的同步實驗室出現「要先把 generation 加 1」的紅字**（只會出現在 A；最終程式新增）
- 字樣（`SyncLabView.swift:146-152`；原文 `Localizable.xcstrings:33190`）：「家庭記錄在開關關閉之後還沒換過世代，開關不會重新打開。要重新打開，先在 CloudKit Console 把 appconfig-v1 的 generation 加 1，再按「立刻重讀開關」。」
- 意思：A 想由關轉開（覆寫＝強制開啟，或新鮮可信的 AppConfig＝1），但家庭記錄在關閉之後還沒換過世代（ext 那一行的 offEpoch 等於 epoch），A 手上的 generation 也沒比記錄上大。A 不寫開、A 這一台也當成關閉，留在 1.16 路線（`AppConfigSwitch.swift:263-266`、`:278-313`；`CloudKitSyncService.swift:808-828`、`:844-847`）。資料沒事，家庭記錄維持關閉。原因：關閉那一輪 A 照 1.16 上傳的星星可能含還沒發布的事件，同一個世代重開會再套一次。B 不會出現這段紅字，B 的強制開啟也不會被擋（`CloudKitSyncService.swift:844-847`、`AppConfigSwitch.swift:303-309`）。
- 什麼時候會遇到：10-5 沒換成世代就做 10-6；10-1 到 10-5 之間 A 誤選「強制開啟」；R0、R3 停下來之後、或在 A 上按過［清除開關覆寫］（R6）之後想繼續實測。
- 處理：
  - 不打算重開 → A 改回「強制關閉」（ext 那一行確定是 `on=false` 時，也可以改「跟隨遠端開關」），紅字下一輪消失。
  - 要重開 → Console 開發者模式把 appconfig-v1 的 generation 加 1（memberSyncEnabled 維持 0；10-6 的情況多半是 10-5 的修改其實沒存成 1，或 A 那一次沒讀到 AppConfig，先確認 Console 上的值與 A 遠端開關狀態的讀取時間）→ 用名字重新抓取核對 → A「立刻重讀開關」：遠端開關摘要出現新的 gen，這一次寫入同時換世代並重開（generation 變大就放行，`AppConfigSwitch.swift:282`；換世代與新 generation 同一次寫出，`CreatorPublishPlanner.swift:138-153`）→【A 同步】→ ext 那一行 `on=true gen=<新值> epoch=<新值>`，記下新的 extEpoch。接著照 10-6（B 還沒結局的事件會上舊世代卡）與 10-7（B「強制開啟」、§6.5）。每多換一次世代，§10 第 4 項核對的 generation 與正式開啟時要設的值都加 1。

**退回不了的部分**（都無害）：
- family-FSXLS3UC5F 上的擴充欄位（收尾後是 extSyncState＝{on: false, generation: 1, offEpoch: E2}、extEpoch＝E2）。1.13、1.16 只寫四個欄位，會原樣保留它們。
- 公開庫上 B 的成員記錄。只有 B 刪得掉；Production 的 Console 開發者模式能不能刪別人的記錄沒驗過，不建議試。
- Production schema 新增的型別與欄位（只能加不能刪）。
- appconfig-v1 的 generation＝1。不要改回 0。**正式開啟時一定要設成 2**（比記錄上的 1 大）：收尾後記錄上的 offEpoch 等於 extEpoch（E2），generation 不變大，這個家庭的開關就開不起來（`AppConfigSwitch.swift:278-286`）；設 2 的那一次寫入同時換世代。R0、R7 多換過世代的話，這兩個數字都跟著加。

---

## 10. 結束後復原清單

- [ ] 1. **最後對齊**：【一輪來回】直到 B 的雲端共享卡是「這台的修改都已送出，和家庭資料一致」，A 的 `creatorRound` 是 `confirm=0 unexplained=0`。還有沒套用的事件就關，會變成「暫停傳回」一直留著。
- [ ] 2. **關覆寫（B 先、A 後；兩台都看到 `ext on=false gen=1 … offEpoch=<E2>` 才算完成，最後才改回「跟隨遠端開關」）**（2026-09-24 對照最終程式：A 要重讀兩次、ext 那一行多 offEpoch）：
  1. B【同步實驗室】→「強制關閉」→「立刻重讀開關」→「完成」。B 走 1.16 路線：`override: off`；`state:` 是 `role=member activated=false gen=1`；雲端共享卡「雙向同步暫停中。」（第 1 項做完應該是 0 筆，不會帶「有 N 筆」，`SettingsView.swift:1397-1401`）。
  2. A【同步實驗室】→「強制關閉」→「立刻重讀開關」→ **再按一次「立刻重讀開關」** →「完成」。第一次重讀那一輪 A 把家庭記錄寫成關閉（`AppConfigSwitch.swift:241-246`），第二次才讀得到自己寫的記錄（§3.3）：ext 那一行 `ext on=false gen=1 epoch=<E2> offEpoch=<E2>`；`state:` 是 `role=creator activated=false gen=1`；「家庭成員」列消失。
  3. B【重讀開關】（B 已在 1.16 路線，要用重讀才會同步）→ B 的 ext 那一行也是 `ext on=false gen=1 epoch=<E2> offEpoch=<E2>`。
  4. **兩台都看到 `ext on=false gen=1`、offEpoch 與 epoch 都是 E2 的前 8 碼才算完成。** 任何一台不是 → 那一台再【重讀開關】一次（看讀取時間是不是剛剛）；A 還是寫不出 off → 兩台都停在「強制關閉」，不要改回跟隨，回報。
  5. 最後兩台都改回「跟隨遠端開關」→「立刻重讀開關」：遠端開關狀態「可信」、摘要 `on=false gen=1 minBuild=… heldHours=24`，`override: none`，ext 那一行仍是 `on=false gen=1 … offEpoch=<E2>`（新鮮可信的 AppConfig＝0、記錄上已經是關，A 不會再寫，`AppConfigSwitch.swift:255-262`）。B 的雲端共享卡之後一直是「雙向同步暫停中。」，最終程式也是這樣（`SettingsView.swift:1393-1401`），不是失敗。「最近刪除（30 天）」可能還看得到，那是測試留下的紀錄，30 天後自動清掉。offEpoch＝E2 代表這個家庭之後要重開一定得換世代，所以第 4 項的「正式開啟時 generation 設 2」是必要的。
- [ ] 3. **清測試資料**（開關已關，走 1.16 路線；A 做、B 看）。**這是全程唯一沒有退路的一步**：A 自己刪的不會進「最近刪除」，匯入家庭資料也救不回（§9 R5）。
  - A 設定 →「小孩管理」→「測試寶17」那一列的垃圾桶 → 確認框出來後**先截圖**（`10-3-A-confirm-測試寶17.png`），核對內文是「將會刪除「測試寶17」的所有任務和記錄；…」，名字一字不差才按「刪除」；名字不對就按「取消」。「測試寶17乙」同樣先截圖（`10-3-A-confirm-測試寶17乙.png`）再按。
  - B【B 同步】（1.16 路線，用【重讀開關】）→ 總覽出現「另一台裝置刪除了「測試寶17」」等卡片 → 每張先核對名字，再按「刪除」→ 確認框核對名字 →「刪除」。
  - A「獎勵」→「測試獎勵17」「測試獎勵17b」左滑刪除（會進「已封存的任務與獎勵」）。
  - 選做：A「任務」→「＋」→「選用範本」→ 範本清單左滑刪除任務17-1 到 17-8、任務17乙-1、B新任務17、B單向任務17（以及 17-0、17乙-0）。不刪只會留在範本清單。
  - 確認 B 的「每日完成獎勵」是原本的設定。
- [ ] 4. **Console（開發者模式）**：appconfig-v1 是 memberSyncEnabled＝0、generation＝1、heldChildDeletionHours＝24、minBuild 不變，Modified By 是 `_1095e3d7…`。在發布計畫記下「正式開啟時 generation 設 2」。**這不是建議而是必要**：收尾後記錄上 offEpoch＝extEpoch＝E2、generation 1，AppConfig 設成 memberSyncEnabled＝1 時 generation 不大於 1，A 會被重開防護擋下、這個家庭開不起來（`AppConfigSwitch.swift:278-286`）；設 2 的那一次寫入同時換世代並打開。實測中照 §9 R0／R7 多換過世代的話，這裡核對的值與正式開啟要設的值都跟著加 1。
- [ ] 5. **最終備份與比對**：【備份 A】【備份 B】（照 §3.4）→ 摘要 → 和開始前的基準 diff。
  - 必須相同：Angela、Patty 的目前與累積星星；「全勤」區這兩位的兩列；「真實小孩逐人明細」的每一行（任務紀錄各狀態筆數與 pointsAwarded 合計、今天的任務紀錄、兌換、成長紀錄／日記／約定）；成長紀錄、日記、約定、等級筆數；旅行三個筆數與家庭的旅行三欄；A 的每日完成獎勵設定。
  - 預期不同：
    - 刪除標記 bytes 變大；範本與獎勵多出已封存的測試項目（沒做選做清理時）。
    - A 多了 `SyncOutbox/FSXLS3UC5F.json`（A 自己的 outbox）、`.creator.json`、`.deletions.json` 與 `DeletionVault/`。
    - **B 多了 `SyncOutbox/FSXLS3UC5F.json`**（B 的 outbox；摘要的事件筆數應該是 committed 0，不是 0 時交給 Claude 對照）與 `PreActivationBackup/` 的檔（2-3、10-7 各一份，做了段 11 再多一份）。
    - 偏好設定多了 `AppConfigCache`、`MemberSyncState.FSXLS3UC5F`（`activated` 是 false）等 key；B 多了 `memberRecordLabel.FSXLS3UC5F`（「第二支手機」），做了段 11 還有 `RemovedNoticeAcknowledged.FSXLS3UC5F`，10-6 選了略過還有 `SkippedStarEventsNotice.FSXLS3UC5F`；A 可能多了 `MemberDiscovery.FSXLS3UC5F`；`MemberSyncDebugOverride` 應該已經不在。A **不應該**有 `LegacyOverwrite.FSXLS3UC5F`：最終程式在 10-6 沒有舊版裝置假警示（10-6），有的話回報。
  - 上面兩張清單以外的任何差異都算失敗，回報。
- [ ] 6. **Console 最終快照**：family-FSXLS3UC5F 的 Modified By 是 mchiao、extEpoch 是 E2；沒有 family-FSXLS3UC5F-tombstone；FamilyMember 查詢 1 筆（B 的，留著）。
- [ ] 7. **裝置**：A、B 留在 TestFlight 1.17，**不要刪 App**，也不要自己改裝回 App Store 1.16。1.17 上架後從 App Store 更新（App Store 版會取代 TestFlight 版），更新後在 A 連點版本 7 次，確認不跳 PIN（第 15 步補測）。
- [ ] 8. 填 §11 的實測紀錄，截圖整理到 `~/DianDianTest117/shots/`，備份資料夾留著直到 1.17 上架後兩週。

---

## 11. 實測紀錄（實測時填）

| 段／步 | 結果（通過／失敗／跳過） | 測試寶17 A／B | 測試寶17乙 A／B | Angela、Patty 和基準相同？ | ext 那一行（A／B） | 截圖 | 備註 |
|---|---|---|---|---|---|---|---|
| 段 0（基準備份） |  |  |  |  |  |  |  |
| 1-1 |  |  |  |  |  |  |  |
| 1-2 |  |  |  |  |  |  |  |
| 1-3 |  |  |  |  |  |  |  |
| 段 1 結束備份 |  |  |  |  |  |  |  |
| 2-1 |  |  |  |  |  |  |  |
| 2-2（E1＝　） |  |  |  |  |  |  |  |
| 2-3 |  |  |  |  |  |  |  |
| 2-4 |  |  |  |  |  |  |  |
| 段 2 結束備份 |  |  |  |  |  |  |  |
| 段 3 |  |  |  |  |  |  |  |
| 5-1 |  |  |  |  |  |  |  |
| 5-2 |  |  |  |  |  |  |  |
| 段 5 與中途備份 1 |  |  |  |  |  |  |  |
| 6-0、6-1 |  |  |  |  |  |  |  |
| 段 7（T＝　） |  |  |  |  |  |  |  |
| 8-1 |  |  |  |  |  |  |  |
| 中途備份 2（第 13 步前提） |  |  |  |  |  |  |  |
| 8-2 |  |  |  |  |  |  |  |
| 8-3 |  |  |  |  |  |  |  |
| 中途備份 3 |  |  |  |  |  |  |  |
| 段 9 |  |  |  |  |  |  |  |
| 中途備份 4（10-0） |  |  |  |  |  |  |  |
| 10-1 |  |  |  |  |  |  |  |
| 10-2 到 10-4 |  |  |  |  |  |  |  |
| 10-5（E2＝　） |  |  |  |  |  |  |  |
| 10-6 |  |  |  |  |  |  |  |
| 10-7（N＝　） |  |  |  |  |  |  |  |
| 10-8 與中途備份 5 |  |  |  |  |  |  |  |
| 段 11 |  |  |  |  |  |  |  |
| 復原：關覆寫 |  |  |  |  |  |  |  |
| 復原：清測試資料 |  |  |  |  |  |  |  |
| 復原：最終比對 |  |  |  |  |  |  |  |

---

## 附錄 A：星星帳本

基準假設：開始時 A、B 的「每日完成獎勵」都是關、1 顆（1.16 實測的基準就是這樣）。「目前／累積」；Angela、Patty 全程等於基準。

| 時點 | 動作（裝置） | 測試寶17 A | 測試寶17 B | 測試寶17乙 A／B |
|---|---|---|---|---|
| 1-1 | 建立 | 0／0 | 0／0 | 0／0 |
| 1-2 | 通過 17乙-1（A）＋3；通過 17-1（A）＋1、17-3（A）＋3；退回 17-2 | 4／4 | 4／4 | 3／3 |
| 1-3 | B 單向兌換 4 顆（不會到 A） | 4／4 | 0／4 | 3／3 |
| 2-3 | B 對齊家庭資料 | 4／4 | 4／4 | 3／3 |
| 段 3 | B 兌換 3 顆 | 1／4 | 1／4 | 3／3 |
| 5-1 | 通過 17-4（A）＋3、17-5（B）＋2 | 6／9 | 6／9 | 3／3 |
| 5-2 | 通過 17-6（A）＋1 | 7／10 | 7／10 | 3／3 |
| 段 5 | 刪除與復原，不動星星 | 7／10 | 7／10 | 3／3 |
| 6-1 | 刪乙、撤銷 | 7／10 | 7／10 | 3／3 |
| 段 7 | 再刪乙（延遲中） | 7／10 | 7／10 | A 3、B 沒有 |
| 8-1 | 通過 17-7（B）＋2；退回 17-8 | 9／12 | 9／12 | A 3、B 沒有 |
| 8-2 | 通過 17-2（B）＋2、17-8（B）＋1 | 12／15 | 12／15 | A 3、B 沒有 |
| 8-2 | 全勤：開、關、開，3、4、3、4，最後 4 | 16／19 | 16／19 | A 3、B 沒有 |
| 8-2 | 改回關、1 顆 | 12／15 | 12／15 | A 3、B 沒有 |
| 段 9 | 到期、保留 | 12／15 | 12／15 | 3／3 |
| 10-2 | B 兌換 3 顆（會變舊世代） | 12／15 | 9／15 | 3／3 |
| 10-3 | B 關閉，含待套用事件的星星還原成家庭資料 | 12／15 | 12／15 | 3／3 |
| 10-4 | B 關閉期間兌換 3 顆（會被捨棄） | 12／15 | 9／15 | 3／3 |
| 10-5 | 換世代（不動星星） | 12／15 | 9／15 | 3／3 |
| 10-6 | A 全部套用舊世代的 −3 | 9／15 | 9／15 | 3／3 |
| 10-7 | B 簡短檢視、對齊（10-4 的兌換被移除） | 9／15 | 9／15 | 3／3 |
| 段 11、復原 | 不動星星 | 9／15 | 9／15 | 3／3 |

**其他起始情況的換算：**
- A 或 B 的「每日完成獎勵」原本是開：多建 17-0 與 17乙-0。8-2 通過三個任務後是 14／17，B 原本是開（N_B 顆）的話再加 N_B；全勤最後 4 顆時一律是 18／21；改回 B 的原設定後是 14／17 加 N_B（B 原本是關就是 14／17）；最終再減 3。A 的設定不影響這張帳本，因為第 13 步的通過與開關都在 B。
- 10-6 選「全部略過」：A 維持 12，最終 12／15；那筆兌換要按「同意」，不要按「拒絕」。
- 跳過第 13 步（中途備份 2 判定前提不成立）：8-2 那三列不做，之後每列的目前與累積各少 3（重交的 17-2、17-8 沒做），最終 6／12。
- 7b、7c 記為跳過（沒改 Production 的延遲時數）：段 7 與段 9 不做，乙一直是 3／3，其他列不變。

---

## 附錄 B：摘要腳本 ddsummary.sh

另存為 repo 根目錄的 `TWO_PHONE_TEST_1.17_ddsummary.sh`，實測前複製成 Mac 的 `~/DianDianTest117/ddsummary.sh`，用 `zsh ~/DianDianTest117/ddsummary.sh <容器資料夾>` 執行。只讀：先把資料庫複製到暫存資料夾再查，不碰備份本身；暫存資料夾在結束時（含中途失敗）自動刪掉。找不到 store 回傳 2，查詢失敗回傳 1（成功判定見 §3.4 第 3 點）。試跑紀錄見 §3.4。

```zsh
#!/bin/zsh
# 用法：ddsummary.sh <devicectl 拉下來的容器資料夾>
#
# 只讀：先把資料庫複製到暫存資料夾再查，不碰備份本身；暫存資料夾在結束時（含中途失敗）自動刪掉。
# 輸出可以直接 diff。欄位名稱依 ee5f005 的 SwiftData store（和 1.16 相同，1.17 沒改主 store 的 schema）。
#
# 容器版面自動判斷（devicectl 的 --destination 會不會多套一層，兩種都接受）：
#   <資料夾>/Library/Application Support/           ← --source "Library" --destination "<資料夾>/Library" 沒多套
#   <資料夾>/Library/Library/Application Support/   ← 多套了一層
#   <資料夾>/Application Support/、<資料夾>/AS/       ← 舊救援備份只拉 Application Support 的版面
# 找不到 KidHabitTracker.store 就印錯誤、回傳 2：代表這次備份沒有拉成功（實測腳本 §3.4 的成功判定）。
# 查詢失敗（例如 store 壞掉、少了資料表）印錯誤、回傳 1。
#
# 刻意不用 set -e：zsh 在函式裡因 errexit 退出時不會跑 EXIT trap（2026-09-23 實測），暫存資料夾會留下來。
# 所以改成每個關鍵步驟自己檢查、用 fail 明確 exit——這樣 trap 一定會跑。
set -u

SRC="${1:?用法：ddsummary.sh <容器資料夾>}"
SRC="${SRC%/}"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/ddsummary.XXXXXX") || { print -u2 "ddsummary：建不了暫存資料夾"; exit 1; }
trap 'rm -rf "$TMP"' EXIT
fail() { print -u2 -r -- "ddsummary：$*"; exit 1; }

AS=""
for cand in "$SRC/Library/Application Support" "$SRC/Library/Library/Application Support" \
            "$SRC/Application Support" "$SRC/AS"; do
  if [[ -f "$cand/KidHabitTracker.store" ]]; then AS="$cand"; break; fi
done
if [[ -z "$AS" ]]; then
  print -u2 "找不到 KidHabitTracker.store（看過 Library/Application Support、Library/Library/Application Support、Application Support、AS）：這次備份沒有拉成功"
  exit 2
fi
LIB="${AS:h}"                       # Preferences 和 Application Support 在同一層
PL="$LIB/Preferences/com.austinweng.KidHabitTracker.plist"
REL="${AS#$SRC/}"

cp -p "$AS/KidHabitTracker.store" "$TMP/" || fail "複製 KidHabitTracker.store 失敗"
for suffix in -wal -shm; do
  if [[ -f "$AS/KidHabitTracker.store$suffix" ]]; then cp -p "$AS/KidHabitTracker.store$suffix" "$TMP/" || fail "複製 KidHabitTracker.store$suffix 失敗"; fi
done
HAS_TRAVEL=0
if [[ -f "$AS/Travel.store" ]]; then
  HAS_TRAVEL=1
  cp -p "$AS/Travel.store" "$TMP/" || fail "複製 Travel.store 失敗"
  for suffix in -wal -shm; do
    if [[ -f "$AS/Travel.store$suffix" ]]; then cp -p "$AS/Travel.store$suffix" "$TMP/" || fail "複製 Travel.store$suffix 失敗"; fi
  done
fi

Q() { sqlite3 -separator ' | ' "$TMP/KidHabitTracker.store" "$1" || fail "KidHabitTracker.store 查詢失敗（原因見上一行 sqlite3 的訊息）"; }
# Core Data 的日期欄位是「2001-01-01 起算的秒數」；轉成本機時區的日期。
D() { print -r -- "date($1 + 978307200, 'unixepoch', 'localtime')"; }
TODAY=$(date +%F)   # Mac 的本機日期（和手機同一個時區）
# 「小孩」＝這個 store 裡 role 是 child 的人；「真實小孩」＝名字不是「測試寶」開頭的小孩。
CHILD_OF_INSTANCE="coalesce(a.ZASSIGNEDTO, i.ZMAKEUPCHILD)"
REAL="p.ZROLE = 'child' and p.ZNAME not like '測試寶%'"

echo "== 容器版面：$REL"
echo "== 家庭（名稱｜每日完成獎勵開/顆｜扣星上限開/顆｜刪除標記 bytes｜旅行 owner／url 長度／世代）"
Q "select ZNAME, ZDAILYCOMPLETIONBONUSENABLED, ZDAILYCOMPLETIONBONUSSTARS, ZDAILYPENALTYCAPENABLED, ZDAILYPENALTYCAP,
          ifnull(length(ZTOMBSTONESDATA),0), ifnull(ZTRAVELOWNERRECORDNAME,'-'), ifnull(length(ZTRAVELSHAREURL),0),
          ifnull(ZTRAVELSHAREGENERATION,'-')
   from ZFAMILY order by ZNAME;"

echo "== 成員（名字｜角色｜目前星星｜累積）"
Q "select ZNAME, ZROLE, ZCURRENTSTARS, ZTOTALSTARSEARNED from ZUSERPROFILE order by ZROLE, ZNAME;"

echo "== 全勤（小孩｜上次領全勤的日期｜當時顆數｜跑摘要當天 $TODAY 領過沒）"
Q "select p.ZNAME,
          ifnull($(D s.ZLASTDAILYBONUSDATE), '-'),
          ifnull(s.ZLASTDAILYBONUSAMOUNT, 0),
          case when s.ZLASTDAILYBONUSDATE is not null and $(D s.ZLASTDAILYBONUSDATE) = '$TODAY'
               then '今天領過' else '今天沒領' end
   from ZUSERPROFILE p left join ZSTREAKRECORD s on s.Z_PK = p.ZSTREAKRECORD
   where p.ZROLE = 'child' order by p.ZNAME;"

echo "== 真實小孩逐人明細（名字不是「測試寶」開頭的小孩）"
echo "-- 任務紀錄（小孩｜狀態｜筆數｜pointsAwarded 合計）"
Q "select p.ZNAME, i.ZSTATUS, count(*), ifnull(sum(i.ZPOINTSAWARDED),0)
   from ZTASKINSTANCE i left join ZTASKASSIGNMENT a on a.Z_PK = i.ZASSIGNMENT
   join ZUSERPROFILE p on p.Z_PK = $CHILD_OF_INSTANCE
   where $REAL group by p.ZNAME, i.ZSTATUS order by p.ZNAME, i.ZSTATUS;"
echo "-- 任務紀錄合計（小孩｜筆數｜pointsAwarded 合計）"
Q "select p.ZNAME, count(i.Z_PK), ifnull(sum(i.ZPOINTSAWARDED),0)
   from ZUSERPROFILE p
   left join (select i.Z_PK, i.ZPOINTSAWARDED, $CHILD_OF_INSTANCE as kid
              from ZTASKINSTANCE i left join ZTASKASSIGNMENT a on a.Z_PK = i.ZASSIGNMENT) i on i.kid = p.Z_PK
   where $REAL group by p.ZNAME order by p.ZNAME;"
echo "-- 今天 $TODAY 的任務紀錄（小孩｜狀態｜筆數；第 13 步前提參考，以畫面「今天的進度」為準）"
Q "select p.ZNAME, i.ZSTATUS, count(*)
   from ZTASKINSTANCE i left join ZTASKASSIGNMENT a on a.Z_PK = i.ZASSIGNMENT
   join ZUSERPROFILE p on p.Z_PK = $CHILD_OF_INSTANCE
   where $REAL and $(D i.ZDATE) = '$TODAY'
   group by p.ZNAME, i.ZSTATUS order by p.ZNAME, i.ZSTATUS;"
echo "-- 兌換（小孩｜狀態｜筆數｜花費合計）"
Q "select p.ZNAME, r.ZSTATUS, count(*), ifnull(sum(r.ZPOINTSSPENT),0)
   from ZREWARDREDEMPTION r join ZUSERPROFILE p on p.Z_PK = r.ZREDEEMEDBY
   where $REAL group by p.ZNAME, r.ZSTATUS order by p.ZNAME, r.ZSTATUS;"
echo "-- 其他紀錄（小孩｜成長紀錄｜日記｜約定）"
Q "select p.ZNAME,
          (select count(*) from ZGROWTHRECORD g where g.ZCHILD = p.Z_PK),
          (select count(*) from ZDIARYENTRY d where d.ZCHILD = p.Z_PK),
          (select count(*) from ZPENALTYRECORD k where k.ZCHILD = p.Z_PK)
   from ZUSERPROFILE p where $REAL order by p.ZNAME;"

echo "== 筆數"
Q "select '任務範本 全部/啟用', count(*), ifnull(sum(ZISACTIVE),0) from ZTASKTEMPLATE;"
Q "select '獎勵 全部/啟用', count(*), ifnull(sum(ZISACTIVE),0) from ZREWARD;"
Q "select '指派', count(*) from ZTASKASSIGNMENT;"
Q "select '任務紀錄', count(*) from ZTASKINSTANCE;"
Q "select '任務紀錄（對不到小孩）', count(*) from ZTASKINSTANCE i left join ZTASKASSIGNMENT a on a.Z_PK = i.ZASSIGNMENT
   where $CHILD_OF_INSTANCE is null;"
Q "select '兌換', count(*) from ZREWARDREDEMPTION;"
Q "select '成長紀錄', count(*) from ZGROWTHRECORD;"
Q "select '日記', count(*) from ZDIARYENTRY;"
Q "select '約定', count(*) from ZPENALTYRECORD;"
Q "select '等級', count(*) from ZLEVELDEFINITION;"

if (( HAS_TRAVEL )); then
  echo "== 旅行（Travel.store）"
  sqlite3 -separator ' | ' "$TMP/Travel.store" \
    "select '旅行', count(*) from ZTRAVELTRIP; select '地點', count(*) from ZTRAVELPLACE; select '照片', count(*) from ZTRAVELPHOTO;" \
    || fail "Travel.store 查詢失敗"
else
  echo "== 旅行（沒有 Travel.store）"
fi

echo "== 1.17 本機檔案（名稱｜大小 bytes）"
# DeletionVault 的檔案在 <代碼>/ 子資料夾裡（DeletionVault.swift:7），所以那一層要往下找。
show_files() {
  local rel="$1"; shift
  if [[ ! -d "$AS/$rel" ]]; then echo "（沒有 $rel）"; return; fi
  if (( $# == 0 )); then echo "（$rel 底下沒有檔案）"; return; fi
  local f
  for f in "$@"; do print -r -- "${f#$AS/} | $(stat -f '%z' "$f")"; done
}
show_files SyncOutbox "$AS"/SyncOutbox/*(N.on)
show_files SyncOutbox/DeletionVault "$AS"/SyncOutbox/DeletionVault/**/*(N.on)
show_files PreActivationBackup "$AS"/PreActivationBackup/*(N.on)

# outbox（SyncOutbox/<代碼>.json）的事件筆數：「N 筆星星變動暫停傳回／還沒傳回」對照用。
# 同一個資料夾的 <代碼>.creator.json（建立者鏡像）與 <代碼>.deletions.json 不在這裡解，由 Claude 事後解碼。
if command -v python3 >/dev/null 2>&1; then
  outboxes=("$AS"/SyncOutbox/*.json(N.on))
  if (( ${#outboxes} > 0 )); then
    echo "== outbox 事件筆數（檔名｜committed｜pending｜expired｜epoch 前 8 碼）"
    python3 - "$outboxes[@]" <<'PY'
import json, os, re, sys
for path in sys.argv[1:]:
    name = os.path.basename(path)
    if not re.fullmatch(r"[A-Za-z0-9]+\.json", name):
        continue          # <代碼>.creator.json、<代碼>.deletions.json 不是 outbox
    try:
        with open(path, "rb") as fh:
            doc = json.load(fh)
    except Exception as exc:
        print(f"{name} | 解不開：{type(exc).__name__}")
        continue
    events = doc.get("events") or []
    committed = sum(1 for e in events if e.get("st", "c") == "c")
    pending = sum(1 for e in events if e.get("st") == "p")
    expired = len(doc.get("expired") or [])
    print(f"{name} | committed {committed} | pending {pending} | expired {expired} | epoch {(doc.get('epoch') or '-')[:8]}")
PY
  fi
fi

echo "== 偏好設定（只列同步相關的 key）"
if [[ ! -f "$PL" ]]; then
  echo "（沒有偏好設定檔）"
elif command -v python3 >/dev/null 2>&1; then
  python3 - "$PL" <<'PY'
import json, plistlib, re, sys
KEEP = re.compile(r"^(familyCode|familyRole|familyCreator\..+|iCloudSyncEnabled|travelShareEnabled"
                  r"|MemberSyncDebugOverride|AppConfigCache|MemberSyncState\..+|UnexplainedStars\..+"
                  r"|StarSiblingWriters\..+|SkippedStarEventsNotice\..+|SelfWrittenStars\..+"
                  r"|SeenExtrasRebuilt\..+|SeenExpiredStarEvents\..+|RemovedNoticeAcknowledged\..+"
                  r"|MemberDiscovery\..+|LegacyOverwrite\..+|memberRecordLabel\..+"
                  r"|pendingRemoteChildDeletions|pendingMemberRecordCleanup|pendingWholeFamilyDeletion"
                  r"|familyDeletedNotice)$")
with open(sys.argv[1], "rb") as fh:
    prefs = plistlib.load(fh)
def show(value):
    if isinstance(value, (bytes, bytearray)):
        try:
            value = json.loads(value.decode("utf-8"))
        except Exception:
            return f"<{len(value)} bytes>"
    text = json.dumps(value, ensure_ascii=False, sort_keys=True, default=str)
    return text if len(text) <= 240 else text[:240] + "…"
if "iCloudSyncEnabled" not in prefs:
    print("iCloudSyncEnabled = （沒有這個 key＝預設開）")
for key in sorted(k for k in prefs if KEEP.match(k)):
    print(f"{key} = {show(prefs[key])}")
PY
else
  plutil -p "$PL" | grep -E '"(familyCode|familyRole|familyCreator\.[^"]*|iCloudSyncEnabled|travelShareEnabled|MemberSyncDebugOverride|AppConfigCache|MemberSyncState\.[^"]*|UnexplainedStars\.[^"]*|StarSiblingWriters\.[^"]*|SkippedStarEventsNotice\.[^"]*|SelfWrittenStars\.[^"]*|SeenExtrasRebuilt\.[^"]*|SeenExpiredStarEvents\.[^"]*|RemovedNoticeAcknowledged\.[^"]*|MemberDiscovery\.[^"]*|LegacyOverwrite\.[^"]*|memberRecordLabel\.[^"]*|pendingRemoteChildDeletions|pendingMemberRecordCleanup|pendingWholeFamilyDeletion|familyDeletedNotice)"' | cut -c1-200 || true
fi
```

---

## 附錄 C：程式碼依據（ee5f005）

| 主題 | 位置 |
|---|---|
| 覆寫沒接進同步流程（ee5f005 當時；最終程式已接，見下方補充） | `Services/CloudKitSyncService.swift:656-690`（`noteFamilySyncGate`；`debugOverride: nil` 在 :666）、`:671-676`（`creatorStateWrite` 沒有覆寫參數）；`Services/FamilyCloud/AppConfigSwitch.swift:392-406`（`stored` 只有 `AppConfigSwitchTests.swift:200-231` 呼叫） |
| effectiveOn 的判斷順序；kill switch 只在快取新鮮時有效 | `AppConfigSwitch.swift:135-149`（覆寫 → 驗證過而且新鮮的 0 → extSyncState → minBuild；kill switch 在 :144） |
| 建立者什麼時候寫 extSyncState（含關閉方向、記錄上沒有就不寫、只要不同就寫） | `AppConfigSwitch.swift:184-199` |
| 換世代：generation 變大就換 epoch，和開關寫入同一次寫出 | `Services/FamilyCloud/FamilyRecordExtras.swift:216-230`（`decideEpoch`）、`Services/FamilyCloud/CreatorPublishPlanner.swift:751-781`（state-only 發布帶 epoch）、`CloudKitSyncService.swift:595-601` |
| 覆寫的兩道閘門與允許名單 | `AppConfigSwitch.swift:356-375` |
| 同步實驗室入口與內容 | `Views/Parent/SettingsView.swift:2391-2404`（版本連點 7 次）、`Views/Parent/SyncLabView.swift`（「立刻重讀開關」一定跑一輪同步 :123-133；`state:` :179-183） |
| 「立即同步並檢查狀態」只在雙向路線上順帶跑家庭同步 | `SettingsView.swift:2180-2208`（判斷在 :2196）；「啟用 iCloud 同步」關著時按鈕停用 :1899、同步整個停 `CloudKitSyncService.swift:336-339` |
| 回到 1.16 路線：收掉雙向畫面狀態、成員還原星星、停用記錄器、暫停筆數 | `CloudKitSyncService.swift:495-525`（還原 :503-513、暫停筆數 :519-524）、`:730-766`（`noteTwoWaySyncRoute`、`clearTwoWayRouteStatus`） |
| 成員狀態卡的文字與優先序（暫停提示排第一） | `SettingsView.swift:1287-1345`（狀態卡；中性說明 :1327）、`:1352-1380`（`memberSyncStateText`） |
| 成員路線在建立者不是 1.17 雙向時先返回（不合併） | `CloudKitSyncService.swift:997-1002` |
| 成員路線每輪開頭移除已套用、已決定的事件 | `CloudKitSyncService.swift:991`、`:1570-1584`；`Services/FamilyCloud/MemberOutboxNotices.swift` |
| §6 自動跳出、關過一次這次開 App 不再跳 | `Views/Parent/ParentTabView.swift:117-160`；設定頁入口 `SettingsView.swift:1442-1457`、`:1488-1497` |
| §6 報告是空的就直接啟用（只在檢視畫面打開時執行） | `Services/FamilyCloud/MemberActivationFlow.swift:316-318` |
| §6 備份沒寫成功就整個中止 | `MemberActivationFlow.swift:355-356` |
| 「N 筆星星變動還沒傳回」＝outbox 原始筆數，N 大於 0 才顯示（ee5f005 當時；最終程式只算會被捨棄的，見下方補充） | `MemberActivationFlow.swift:316`、`Views/Parent/MemberActivationView.swift:193-207` |
| 成員暱稱 | `SettingsView.swift:1085-1090`、`Views/Parent/TwoWaySyncSettingsViews.swift:18-81`、`MemberActivationView.swift:349`（暱稱欄） |
| 雙向同步前的備份（設定頁與分享） | `TwoWaySyncSettingsViews.swift:283-360`、`SettingsView.swift:2253-2257` |
| 家庭成員頁（核准、移除、重新允許） | `Views/Parent/FamilyMembersView.swift` |
| 最近刪除頁（剩餘分鐘、已復原／已撤銷／已保留只顯示日期） | `Views/Parent/RecentDeletionsView.swift:395-414` |
| 總覽的刪除橫幅、延遲橫幅、確認卡、兩段式卡 | `Views/Parent/DashboardView.swift:98-117`、`:380-443`；`Views/Parent/PendingChildDeletionCard.swift` |
| 舊版裝置警示與舊版覆寫卡 | `Services/FamilyCloud/LegacyOverwriteStore.swift`、`TwoWaySyncSettingsViews.swift:206-256`、`Views/Parent/SyncConfirmationCardsView.swift`；extDataHash 是整份 dataJSON 的雜湊 `FamilyRecordExtras.swift:176-189`，dataJSON 每次匯出的 exportedAt 都不同 `Services/SnapshotSchema.swift:407-409` |
| 延遲時數預設 24、到期從標記時間起算 | `Services/FamilyCloud/CreatorDeletionDetector.swift:220`、`:240-241` |
| §4.8 寬限期 30 分鐘、至少兩輪 | `Services/FamilyCloud/StarEventLedger.swift:720-723` |
| 刪指派只刪今天還沒開始的紀錄 | `Views/Parent/TaskManagementView.swift:129-148` |
| 全勤開關與顆數對每一位小孩動作 | `SettingsView.swift:1561-1596`（開關）、`:1618-1641`（加減鈕）；`Services/PointsService.swift:109-145`（補發：要全部完成、今天沒發過）、`:155-201`（關閉與調整：只看今天發過沒） |
| 全勤日期跨裝置同步；每日完成獎勵設定不在家庭快照 | `SnapshotSchema.swift:195-196`、`:475-476`；`:65-66`、`:600-603`（只帶扣星上限） |
| 兌換的「同意」「拒絕」 | `Views/Parent/RewardManagementView.swift:287-294` |
| 匯入家庭資料的合併規則（刪除標記） | `Services/SnapshotMergeService.swift:63-79`、`:135-170` |
| 家庭被刪時成員清自己的記錄 | `CloudKitSyncService.swift:1853-1862` |
| 被移出頁 | `Views/Launch/RemovedFromFamilyView.swift`；顯示條件 `App/KidHabitTrackerApp.swift:355-363` |
| Debug build 連 Development | `KidHabitTracker/KidHabitTracker.entitlements`（沒有指定 iCloud 容器環境） |

### 附錄 C 補充：最終程式依據（2026-09-24；提交 0f09c2f 的行號）

上表是 ee5f005 的行號。下面是 2026-09-24 修訂時引用的最終程式位置（App 程式碼的路徑省略開頭的 `KidHabitTracker/`；測試與 `project.yml` 寫完整路徑）。

| 主題 | 位置 |
|---|---|
| 同步閘門讀覆寫；覆寫決定 effectiveOn | `Services/CloudKitSyncService.swift:797-828`；`Services/FamilyCloud/AppConfigSwitch.swift:135-149` |
| 覆寫要的環境與身分事先讀好（只在存過覆寫值的裝置） | `CloudKitSyncService.swift:299-352`；`AppConfigSwitch.swift:491-506`、`:532-537`、`:575-601` |
| 讀不到就整輪不做；同步卡的原因與［清除開關覆寫］ | `CloudKitSyncService.swift:556-564`、`:600-605`、`:2652-2661`；`Views/Parent/SettingsView.swift:868-879`、`:1325-1344`、`:1429-1443`；`AppConfigSwitch.swift:596-612` |
| 建立者寫出的開關與 generation（有覆寫、沒覆寫；generation 只往上走） | `AppConfigSwitch.swift:230-270`；state-only 寫入 `CloudKitSyncService.swift:606-616`、`:663`、`:1782-1810`；`Services/FamilyCloud/CreatorPublishPlanner.swift:754-780` |
| 由關轉開一定要換過世代（offEpoch）；重開防護只擋建立者；紅字只在建立者裝置 | `AppConfigSwitch.swift:263-266`、`:278-313`；`CloudKitSyncService.swift:808-828`、`:844-847`、`:864-875`；`Services/FamilyCloud/FamilyRecordExtras.swift:255-279` |
| 換世代：generation 變大就換 epoch，和新 generation 同一次寫出 | `FamilyRecordExtras.swift:216-230`；`CreatorPublishPlanner.swift:138-153` |
| 成員路線只看記錄上的 epoch 與名單（不看 on）；成員記錄器 | `CloudKitSyncService.swift:1184-1190`、`:1279-1292` |
| 回到 1.16 路線：收掉雙向畫面狀態、成員還原星星、停記錄器、暫停筆數 | `CloudKitSyncService.swift:615-651`、`:915-951`、`:2084-2119`；`Services/FamilyCloud/StarEventRecorder.swift:469-481`；`SettingsView.swift:1393-1401` |
| 同步實驗室的「診斷」與 ext 那一行（格式、讀的時點、停在上一次讀數） | `Views/Parent/SyncLabView.swift:137-162`、`:197-214`；`FamilyRecordExtras.swift:284-339`；`CloudKitSyncService.swift:534-537`、`:570-577`、`:778-780`、`:800-803` |
| 關閉期間 1.16 上傳也維護 extDataHash 與 extStarsWritten | `CloudKitSyncService.swift:1782-1810`；`CreatorPublishPlanner.swift:798-813`、`:1010-1018`；偵測 `FamilyRecordExtras.swift:185-189` |
| 建立者照 1.16 上傳時的結算（關閉那一輪） | `CreatorPublishPlanner.swift:816-987`；`CloudKitSyncService.swift:695-701`、`:742-744`、`:1812-1840` |
| 舊世代事件進等確認；卡片 | `Services/FamilyCloud/StarEventLedger.swift:651-656`；`Views/Parent/SyncConfirmationCardsView.swift:255-333` |
| 扣星與退回配對（退回跟著扣星的結局） | `StarEventLedger.swift:678-756`、`:828-873` |
| 扣星還在卡上時「拒絕」反灰 | `Views/Parent/RewardManagementView.swift:155-168`、`:296-320` |
| 舊世代成員的內容照合併、事件等確認 | `Services/FamilyCloud/MemberMergeGate.swift:402-406` |
| §6.5：換世代要重做、N 的算法、outbox 移除 | `Services/FamilyCloud/MemberActivationFlow.swift:146-152`、`:227-258`、`:400-412`、`:503-517`；`Views/Parent/MemberActivationView.swift:176-208`、`:240-250`；`CloudKitSyncService.swift:1174-1178`、`:1853-1863` |
| 星星區只列數字不同的小孩 | `Services/FamilyCloud/LegacyChangeScanner.swift:226-233` |
| 建立者的「這台裝置的名稱」（不再寫真實裝置名） | `Services/FamilyCloud/DeletionVault.swift:73-106`；`CloudKitSyncService.swift:1524-1532`；`SettingsView.swift:1099-1104` |
| 版號 | `project.yml:33-34` |
| 相關測試 | `KidHabitTrackerTests/FamilyCloud/CreatorRouteTests.swift:1637`（段 10 的順序）、`:1678`（未就緒原因與清除）、`:1720`（ext 那一行）、`:1766`（成員不被擋）、`:1809`（建立者被擋）、`:1842`、`:1852`（關閉那一輪的結算）；`KidHabitTrackerTests/FamilyCloud/AppConfigSwitchTests.swift:661`、`:764` |
