# 1.17.4 低風險組實作報告（L1 診斷列＋L2 文案與規格）

Worktree：`/private/tmp/claude-501/-Users-austinweng-Git-Claude--claude-worktrees-tokyo-disney-vlog-edit-af16da/e776134e-1da6-48fe-bf1d-ebeba70a1509/scratchpad/kht-dup-low`，分支 `fix/1.17.4-low-risk`（基準 43ca818）。沒有 push、沒有開 PR、沒有動 main。

## 做了什麼（commit 清單）

| commit | 內容 |
|---|---|
| `8d57b2f` | 測試先行（現況紅）：`KidHabitTrackerTests/DuplicateDiagnosticsTests.swift`（14 支）＋ xcodegen 重產的 pbxproj。紅＝`DuplicateDiagnostics` 還不存在，測試目標編不過（`git grep 'enum DuplicateDiagnostics' 8d57b2f -- KidHabitTracker` 無結果）。 |
| `e69e943` | L1 實作：新檔 `KidHabitTracker/Services/DuplicateDiagnostics.swift`（純函式＋文案＋同步實驗室 token）；`SettingsView.swift` 只動 `SettingsSyncTechnicalDetails`（加 `@Query families`，在「本機儲存：…」下面加一行）；`SyncLabView.swift` 診斷區尾端加同一行＋token；`Localizable.xcstrings` 檔尾附加 2 個 key（三語）；xcodegen 重產 pbxproj。 |
| `ac78dd7` | L2：`WHATS_NEW_1.17.1.md` 三語「第四輪草稿（1.17.4）」＋頂部說明；`SUBMISSION.md` 頂部加「1.17.4（進行中）」。 |

### L1 診斷列的定義
- `DuplicateDiagnostics.summary(families:)` → `Summary { familyCount, childrenWithSameId: [IdCount(id,count)], childrenWithSameName: [NameCount(name,count)] }`，另有 `summary(familyCount:rows:)`（值型別輸入，給純函式測試）。
- 只數 `role == .child`、經 `Family.profiles` 掛在某個 Family 底下的列；家長不列入。
- 同 id：同一個 `UserProfile.id` 兩列以上（可跨 Family），count＝列數。
- 同名：名字去頭尾空白、不分大小寫與全半形後相同，**不同 id** 兩個以上，count＝不同 id 數。同 id 多列只算一個 id，所以純粹的同 id 重複不會再算進同名。空名字不算。
- 顯示：`這台有 N 份家庭資料；M 位小孩有重複（id 相同 K 份、名字相同 J 位）`，N＝Family 列數、M＝牽涉任何重複的不同 id 數、K＝同 id 群組列數加總、J＝同名群組不同 id 數加總。沒有任何小孩重複**且** Family ≤ 1 時顯示「沒有重複的家庭資料」。
- 同步實驗室另加 token（不翻譯、不含名字／家庭代碼／Apple ID）：`families=N childRows=R`、每個同 id 群組 `dupId=<id 前 8 碼> rows=<列數> families=<分屬幾個 Family> photos=<有照片的列數>`、每個同名群組 `dupName ids=<n>`——用來直接確認設計假設 1（三份是同一個 id、只有原列有照片）。
- 位置：設定 → iCloud 同步 → 同步診斷卡展開「同步診斷」後，「本機儲存：…」下一行（accessibilityIdentifier `settingsDuplicateDiagnostics`）；同步實驗室「診斷」區最後。

## 與設計／派工不同的決定
1. **回傳型別用 struct 而非 tuple**：派工寫 `-> (familyCount, childrenWithSameId: [(id, count)], childrenWithSameName: [(name, count)])`；Swift tuple 不能 Equatable，改成 `Summary`／`IdCount`／`NameCount` 三個 Equatable struct，欄位名照派工。
2. **「沒有重複」的條件**：派工說沒有重複時顯示「沒有重複的家庭資料」。我加了一條：Family 超過一份時即使小孩沒重複也照實寫份數（M、K、J 為 0），因為「多一個空殼 Family」本身就是要觀察的訊號（M3 的前置狀態）。
3. **同步實驗室多了 token 行**（派工只說加一行）：設計假設 1 的驗證方法要「每個小孩 id 的列數與所屬 Family、照片有無」，只有一行數字證明不了「只有原列有照片」，所以在實驗室（非產品畫面）加不含名字的 token。設定頁只有那一行。
4. **動了 `SyncLabView.swift`**：派工的「只動」清單沒列它，但第 1 項明寫「同步實驗室（若有）各加一行」，實驗室在這個檔，所以動了診斷區尾端（第 159 行起 9 行新增）。A 的 D1 若改 `SyncLabView` 的 `families.first`（:134）不會和我重疊。
5. **同名比對加全半形不分**（`.widthInsensitive`）：設計沒提，iPad／手機輸入法可能一全形一半形。
6. **測試紅轉綠沒有實跑**：依派工不開模擬器；紅的證據是符號不存在（測試目標編不過），綠的證據只有 `build-for-testing` 編過，**14 支測試都還沒執行**，留給合併後的全量。

## 測試／編譯結果
- `xcodebuild build-for-testing -destination 'generic/platform=iOS Simulator'`（含測試目標）：**TEST BUILD SUCCEEDED**。
- `xcodebuild build -destination 'generic/platform=iOS Simulator'`（派工指令）：**BUILD SUCCEEDED**；build 沒有改寫 `Localizable.xcstrings`。
- 沒有跑任何測試、沒有開模擬器。新類別 `DuplicateDiagnosticsTests`（14 支）合併後請跑；另外 `FamilyLifecycleTests` 的三語檢查不受影響（我的新 key 由自己的 `testCopyExistsInThreeLanguages` 檢查三語與 `%lld` 個數）。
- 注意：`testDisplayLineCarriesAllFourNumbers` 的逐字比對只在模擬器語系是中文時做；英文語系只驗三個計數。

## 沒做或做不到的
- 測試沒執行（見上）。
- What's New 的按鈕名稱「檢視並合併／Review and Merge／確認して統合」是占位，A 的合併卡定案後要照 xcstrings 改。
- What's New 最後一條（1.7 不再跳「收到同步資料」）依賴 Austin 對「開關關閉時也沿用舊版 deviceName」的決定；草稿頂部已註明。
- en-US What's New 四輪合計 5,053 字元（CRLF 5,077）超過 4,000；附精簡版 450 字元，用了仍約 4,378，定稿必須再刪第二輪。zh-Hant 1,814（CRLF 1,839）、ja 2,529（CRLF 2,554）在上限內。
- `SYNC_1.17_SPEC.md` 依派工不改。

## L2：共通三語文案清單（給 A、B 參考，沒有寫進 xcstrings）

用語對照（取自現有 xcstrings）：總覽＝Overview／ホーム；小孩管理＝Children／お子さまの管理；略過＝Skip／スキップ；匯出日記＝Export Diary／日記を書き出す；輸入家長 PIN＝Enter Parent PIN／保護者PINを入力；啟用 iCloud 同步＝Enable iCloud Sync／iCloud同期を有効にする；重新連結原本的家庭＝Reconnect to Your Original Family／もとのファミリーに再接続；家庭代碼＝Family Code／家族コード。xcstrings 目前**沒有**「合併」「再等等」「備份」單獨 key。

| # | 用途（誰用） | zh-Hant | en | ja |
|---|---|---|---|---|
| C1 | 合併按鈕（A） | 合併 | Merge | 統合 |
| C2 | 橫幅按鈕（A） | 檢視並合併 | Review and Merge | 確認して統合 |
| C3 | 合併卡按鈕（A） | 先匯出日記 | Export Diary First | 先に日記を書き出す |
| C4 | 總覽橫幅（A；%@＝名字清單、%lld＝份數） | 這台裝置上 %@ 各有 %lld 份資料（可能是 iCloud 從同一個 Apple ID 的另一台帶來的） | On this device, %@ each have %lld copies (iCloud may have brought them from another device on the same Apple ID) | この端末には %@ のデータがそれぞれ %lld 件あります（同じApple IDの別の端末からiCloudが運んできた可能性があります） |
| C5 | 合併卡說明（A） | 合併後保留最早建立的那一份，其他份的任務、兌換、成長、約定、日記都搬過去；星星預設採最近更新的那一份，可以改。 | After merging, the earliest copy is kept and the tasks, redemptions, growth records, agreements and diary entries from the other copies move into it. Stars default to the most recently updated copy, and you can change that. | 統合後は最初に作成されたデータを残し、ほかのデータのタスク、ごほうびの交換、成長の記録、約束、日記をすべて移します。ほしは最後に更新されたデータの数を使いますが、変更できます。 |
| C6 | 合併卡 PIN 說明（A） | 任何一份家庭資料的家長 PIN 都可以；合併後以保留那一份的 PIN 為準。 | The parent PIN of any copy works. After merging, the kept copy's PIN is used. | どのデータの保護者PINでも使えます。統合後は残したデータのPINになります。 |
| C7 | 合併前自動備份（A） | 合併前已自動備份這台的資料。 | This device's data was backed up automatically before merging. | 統合の前に、この端末のデータを自動でバックアップしました。 |
| C8 | 合併完成（A；%@＝名字） | 已合併「%@」的資料。 | “%@” has been merged into one. | 「%@」のデータを1つに統合しました。 |
| C9 | 同名不同 id 資訊卡（A；%@＝名字） | %@ 有兩位，資料各自獨立。如果是同一個孩子，請保留紀錄較多的一位，另一位在確認他的日記已匯出後再刪除。 | There are two children named %@, each with separate data. If they're the same child, keep the one with more history and delete the other only after exporting their diary. | %@ が2人いて、データはそれぞれ別です。同じお子さまの場合は記録の多いほうを残し、もう一方は日記を書き出してから削除してください。 |
| C10 | 等待頁標題（B） | 等 iCloud 帶來原本的家庭 | Waiting for iCloud to bring your family | iCloudがファミリーを運んでくるのを待っています |
| C11 | 等待頁說明（B） | 這個家庭是用這個 Apple ID 建立的，資料會由 iCloud 帶過來，不需要加入。到了之後會自動接上家庭代碼。 | This family was created with this Apple ID, so iCloud will bring its data here — there's no need to join. The family code connects automatically once it arrives. | このファミリーはこのApple IDで作成されたため、データはiCloudが運んできます。参加する必要はありません。届いたら家族コードに自動でつながります。 |
| C12 | 等待頁按鈕（B） | 再等等 | Keep Waiting | もう少し待つ |
| C13 | 等待頁出口（B） | 不等了，在這台建立一份 | Stop Waiting and Create One Here | 待たずにこの端末に作成 |
| C14 | 出口確認框（B） | 之後 iCloud 帶來原本的資料時會出現兩份，需要到「設定 → 小孩管理」合併。 | When iCloud later brings the original data, there will be two copies, and you'll need to merge them in Settings > Children. | あとでiCloudが元のデータを運んでくると2つになるため、「設定 > お子さまの管理」で統合する必要があります。 |
| C15 | iCloud 同步關著仍加入（B） | 加入後請不要在這台打開「啟用 iCloud 同步」，否則會出現兩份家庭資料。 | After joining, don't turn on "Enable iCloud Sync" on this device, or there will be two copies of the family data. | 参加後はこの端末で「iCloud同期を有効にする」をオンにしないでください。家族のデータが2つになってしまいます。 |
| C16 | 舊版提示（B，`LegacyWritersCard` 與 §4.7 卡） | 這台舊版裝置若跳出「收到同步資料」，請按［略過］，並盡快更新到最新版。 | If this older device shows “收到同步資料” (sync data received), tap “略過” (Skip) and update to the latest version soon. | この古い端末に「收到同步資料」（同期データを受信）が表示されたら「略過」（スキップ）をタップし、早めに最新版にアップデートしてください。 |
| C17 | 診斷列（低風險組，已入 xcstrings） | 這台有 %lld 份家庭資料；%lld 位小孩有重複（id 相同 %lld 份、名字相同 %lld 位） | Family data on this device: %lld. Children with duplicates: %lld (same ID: %lld copies; same name: %lld) | この端末の家族データ：%lld件。重複している子ども：%lld人（同じID：%lld件、同じ名前：%lld人） |
| C18 | 診斷列（低風險組，已入 xcstrings） | 沒有重複的家庭資料 | No duplicate family data | 重複した家族データはありません |

注意：1.7 只有中文介面，C16 en／ja 引用它的對話框時保留中文原文並附譯名；C4 的 en 複數（each have %lld copies）在 %lld＝1 不會出現（有重複才顯示），不必做 plural variation。

## 建議寫進規格 §9 的殘留文字（不要自己改 §9）
- **F32 補充（診斷列）**：1.17.4 起，設定 → iCloud 同步 → 同步診斷與同步實驗室顯示「這台有 N 份家庭資料；M 位小孩有重複（id 相同 K 份、名字相同 J 位）」，只讀不寫。只數掛在某個 Family 底下的小孩列（沒有 Family 的孤兒列不算）、不數家長；同名以去頭尾空白、不分大小寫與全半形比對，改了名字的同 id 副本照 id 算、不算同名。它只用來確認假設 1，不參與合併工具的判斷（合併以 A 的 `DuplicateFamilyDetector` 為準，兩者規則可能不同）。
