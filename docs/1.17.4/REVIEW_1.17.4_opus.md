結論：有阻擋級要先修（P1 一條：合併第一階段後，小孩模式的畫面可能抓到被清空的輸家列）。另有 P2 六條、P3 若干；其餘重點項目看過沒問題。

# 1.17.4 另案三唯讀審查（fresh Opus 5.5）

- 範圍：`git diff 43ca818..7550375`，worktree `scratchpad/kht-dup`（HEAD＝7550375，工作樹乾淨），行號都以 7550375 為準。
- 方法：我自己逐行讀了第 1、2、4、5、7、9 項。第 3、8 項（D1 的 83 處）與第 6、10 項（合併縫、三語文案）交給兩個 fork 平行審，我抽查了它們的關鍵結論（星星校正用 `child.family`、`mode` 預設值、xcstrings key 數），以下一併列出。
- 沒改任何檔，沒跑 xcodebuild 或測試。全量測試結果還沒拿到，結論不含它。

---

## P1（阻擋）

### P1-1　合併第一階段之後，小孩模式的四個畫面可能綁到被清空的輸家列
- **位置**：
  - `Views/Child/TodayView.swift:53-56`
  - `Views/Child/DiaryListView.swift:32-35`
  - `Views/Child/MyProfileView.swift:27-28`
  - `Views/Child/RewardShopView.swift:37-38`
  - 這四處都用 `allProfiles.first { $0.id == appState.currentProfile?.id }` 找目前的小孩，`@Query` 沒有排序也沒有過濾。
- **問題**：
  - 第一階段（`Services/DuplicateFamilyMerge.swift:306-317`）把輸家列設成 `family = nil`、清空它的八種關係，但不刪，要等第二階段（匯出之後至少 10 分鐘，旗標關掉就永遠不刪）。輸家列和保留列 id 相同，`.first` 拿到哪一列取決於 store 的列順序。
  - 事故 iPad 上，「加入時建的那一份」是本機最早插入的列，保留列卻是後來鏡射進來、`createdAt` 最早的原列。所以 `.first` 很可能回傳輸家孤兒列（推論，依 SwiftData 預設的 PK 順序）。
  - `DuplicateMergeCard.swift:303` 把 `currentProfile` 換成保留列也沒用：這四個畫面只拿 id 再查一次。
- **後果**：
  1. 確定：小孩的「今天」頁空白（孤兒列沒有指派），顯示的星星是合併前的舊值。
  2. 確定：小孩在這段期間寫的日記、兌換、成長紀錄會掛到孤兒列上。孤兒列不在任何 Family 底下，所以不會匯出（兌換不同步）。第二階段看到它有東西，就把它接回家庭（`:769-771`），重複又回來、合併卡重出。
  3. 推論：接回之後，孤兒列的星星時鐘比保留列新，D0 匯出（`ChildSnapCollapse.collapseRows`）會改取孤兒列，而它的值是「合併前的舊副本＋這段期間的加扣」。開關關閉時走 1.16 路線，本機星星直接上傳，canonical 會退回舊副本的值，等於丟星星。建立者路線的星星由 ledger 決定，會變成 §4.8 卡，不會靜默。
  4. 同 Apple ID 的 1.17.0–1.17.3 兄弟裝置經鏡射收到孤兒列後也是同一種查法，改不了，只能縮短孤兒列存在的時間，並寫進規格與 What's New。
- **缺的測試**：第一階段之後，用 `appState.currentProfile.id` 解析小孩（今天任務、星星、寫日記、兌換）必須落在保留列。尤其要測「輸家列在 store 裡排在前面」的情況：G17 `mirror` 先 `joinByCode` 再鏡射，正好就是這個順序。
- **建議修法**：加一個共用的 `UserProfile.resolveChild(id:in:)`，先過濾 `family != nil`，同 id 多列再用 `ChildSnapCollapse.preferredRow` 挑一列，四個畫面都改用它。或者第一階段乾脆不留同 id 的孤兒列：關係搬完之後把輸家列的 id 換成新 UUID 再記日誌。這樣孤兒列會像「另一個被刪的小孩」，需要另外評估刪除偵測，所以第一種修法比較單純。

---

## P2（錯誤行為，不丟資料）

### P2-1　第二階段刪掉輸家 Family 之後，掛在它底下的旅行不再推送
- **位置**：`DuplicateFamilyMerge.swift:276-297` 只搬 Family 的四個關係，沒有處理 `TravelTrip.familyId`。旅行在另一個 store，靠值拷貝掛家庭。
- **後果**：
  - 合併前 iPad 上用 `families.first` 建的旅行，可能掛在加入時建的 Family 上。
  - 第二階段刪掉那個 Family 後，`TravelShareModelActor.swift:45-53` 會把這些旅行判成「別的家庭的旅行」，`TravelShareDiff.swift:102` 從此不推。
  - 本機看得到，但不再分享，之後的修改也不再同步。
- **缺的測試**：輸家 Family 有一筆旅行，第二階段之後 `snapshot(...).foreignIDs` 必須不含它。
- **建議修法**：第一階段在 Travel store 把 `familyId ∈ 輸家` 的旅行改成保留 Family 的 id（一起寫進備份）。或者在 `snapshot` 判斷「別的家庭」時，把日誌裡的輸家 Family id 當成別名。

### P2-2　家長端好幾份小孩清單沒排除孤兒列，可能把新資料掛到孤兒列上
- **位置**：只有設定頁與總覽加了 `family != nil`。下列幾處沒加：
  - `TaskManagementView.swift:16`、`:275`（指派）
  - `GrowthTrackingView.swift:70`
  - `ApprovalQueueView.swift:218`
  - `DiaryExportView.swift:50`
  - `TwoWaySyncSettingsViews.swift:549`（星星校正清單）
- **後果**：
  - 從第一階段到第二階段（旗標關掉就是永久），這些清單上同一個小孩會有兩位。
  - 家長若選了孤兒列來指派任務或記成長，那筆資料不會匯出。第二階段又會把孤兒列接回家庭，重複再出現。
- **缺的測試**：第一階段之後，上述清單的小孩 id 不重複。
- **建議修法**：和 P1-1 用同一個 helper，或統一加 `family != nil`。

### P2-3　「等鏡射」只要有一個小孩對上就接上代碼，鏡射還沒到齊時同步會多長出一份（M3 又出現）
- **位置**：
  - `Services/SameAppleIDJoin.swift:128-131`：store 裡只要有任何一個小孩 id 和快照有交集就接上。
  - `Models/Family+Primary.swift:33-38`：「有成員」連「只有家長」也算，所以只有家長的 Family 不算空殼。
- **後果**：
  - 照片多、分好幾批匯入時，可能 Joseph 已經接上、Ethan 還沒到，這時就寫入代碼。
  - 之後第一輪同步（選人頁、總覽的 `syncIfStale`）把 canonical 合併進主家庭，本機還沒有 Ethan，就新建一列同 id 的 Ethan；原列之後接上，又是兩份。
  - 同理，已經加入過的 iPad 上，鏡射來的 F_m 只要家長列先接上，就會被選成主家庭並合併 canonical。這正是 D1 要擋的 M3。
  - 規格 §6.4a 寫的「空殼 Family 永遠不會被選來同步」，只對「完全沒有成員列」成立。
  - 不丟資料，合併卡收得掉，但這一案的守門目標只達成一半。
- **缺的測試**：G17 加一種「只接上部分小孩」的 scope（現在的 `.linkProfiles` 一次把整個 Family 的人接齊），接上代碼後跑一輪，斷言小孩不會變成兩列。另外補「只有家長的 F_m＋有小孩的 F_j」的主家庭選擇測試。
- **建議修法**：
  - `resolveIfArrived` 改成快照的小孩 id 全部都在 store 裡才接上；或者至少等一次「開始時間晚於最後一筆變動」的匯入完成事件。
  - `primary` 依設計摘要改成「有小孩的優先」，或在同步入口遇到「主家庭缺 canonical 的小孩，而且鏡射匯入還在進行」時跳過這一輪。

### P2-4　更新後主家庭換成鏡射來的那一份，家長入口改認那一份的 PIN（fork 發現，我抽查過）
- **位置**：`KidHabitTrackerApp.swift:407`（`ProfilePickerView(family: families.primary ?? …)`），以及 `ParentTabView`、`SettingsView` 用 `primary` 驗 PIN 的地方。
- **後果**：
  - iPad 加入時自己設的 PIN 屬於加入時建的 Family。更新到 1.17.4 後，`primary` 固定成 `createdAt` 較早的鏡射那一份，家長要改輸手機那份的 PIN 才進得了家長模式。
  - 合併卡的 `alsoAccept` 只在合併卡上有效，家長得先進得了家長模式才看得到它。
  - 設計第 6 節殘留 4 只寫了「合併之後以保留那一份的 PIN 為準」，沒寫到更新當下、合併之前就換了。
- **建議修法**：合併完成前，家長入口的 PIN 也接受偵測群組裡任一份的密碼（排除還是預設 PIN 的那份），或至少寫進 What's New 與 §9 F32。

### P2-5　D1 漏換：星星校正用 `child.family` 驗 PIN、也用它同步（fork 發現，我抽查過）
- **位置**：
  - `StarCorrectionViews.swift:230-231`：同步呼叫 `sync(family: child.family)`。
  - `SettingsView.swift:2521`：只把備援值換成了 `child.family ?? families.primary`。
- **後果**：合併前在「非主家庭」那一列上校正星星時：
  - PIN 要的是那一份的密碼，和 P2-4 正好相反。
  - 會對非主家庭整輪同步，把 canonical 合併進去，可能在那一份裡新建小孩，重開 M3。
  - 這是既有寫法，但 D1 的目標本來就是「同步只對主家庭」。
- **缺的測試**：校正非主家庭的小孩列之後，同步的對象必須是 `primary`。
- **建議修法**：一律改成 `families.primary`。

### P2-6（推論，需要實機）　兄弟裝置正在用的小孩列被第二階段刪除時，可能存取到已刪除的 model
- **位置**：`DuplicateFamilyMerge.swift:764` 刪除輸家小孩列；`KidHabitTrackerApp.swift` 沒有任何「目前身分那一列被鏡射刪除」的處理（只有 `pendingChildDeletionsRaw` 那條路）。
- **後果**：
  - 同一個 Apple ID 的另一台（1.17.x，或手機 1.7），若目前身分正好是那一列，鏡射刪除進來之後 `appState.currentProfile` 指向已刪除的 model。
  - SwiftData 讀已失效 model 的屬性可能直接 trap。
  - 「另一台刪小孩」本來就有這個風險，但第二階段讓它在合併後自動發生。
- **缺的測試**：骨架模擬不了。
- **建議修法**：併入假設 2 的實機驗證，讓 B 台停在輸家那位小孩的畫面上等 A 台做完第二階段。若真的會崩，`ContentView` 要在 `allProfiles` 變動時檢查 `currentProfile.isDeleted` 並退回選人頁。

---

## P3（低）

1. **日誌寫入失敗、或 store 重建之後，孤兒列會永久留著，而且偵測不到**
   - 位置：`DuplicateFamilyMerge.swift:326-336` 在存檔之後才 `try?` 寫日誌；`:693-699` 寫入失敗也不報。
   - 日誌以 `PersistentIdentifier` 定位，store 重建或搬遷後對不上，`:761` 直接跳過。
   - 偵測器只看 `family.profiles`（`:61`），所以 `family == nil` 的孤兒列永遠不會再被找出來，P1-1 與 P2-2 的症狀因此變成永久。
   - 建議：偵測器多認一種「同 id、保留列存在、`family == nil`、八種關係全空」的孤兒列，讓任何一台的第二階段都能收（只刪空列，風險和日誌路徑相同）。

2. **新增的本機狀態，離開或清除這台時沒有一起清掉**
   - `MemberDeparture.clearLocalSyncState` 沒清 `DuplicateMerge/journal.json`、`PendingSameAppleIDJoin`、`LegacyAlertMimic.<code>`。
   - 後果：
     - `PendingSameAppleIDJoin` 若停在 `notRelated`，清除後 Onboarding 一進來就是舊代碼的等待頁。
     - 日誌留著的話，下一個家庭的 store 只要 ID 對得上就會被拿來比對。實務上幾乎不會刪到東西，但不乾淨。
   - 降版到 1.17.3 時這些狀態都會被忽略；孤兒列在舊版的清單上照樣看得到（A 的 F32(4) 只寫了兄弟裝置，沒寫降版）。建議補進 §9 F32。

3. **合併備份放在「雙向同步前的備份」目錄，帶來兩個副作用**
   - 那一頁（`TwoWaySyncSettingsViews.swift:425-520`）會列出合併備份，按「還原這份備份的星星」會因為格式不同顯示「檔案可能已損壞」，提示「匯入家庭資料」也讀不了。
   - 代碼是空的時候檔名開頭是 `local-`（`DuplicateFamilyMerge.swift:653`），而 `PreActivationBackup.clear(code:)` 遇到空代碼直接 return，所以這份含日記全文的明文備份永遠不會被清掉。
   - 建議：檔名改成可辨識的前綴，清單上另外標示；代碼為空時改用固定前綴，並在清除時一起刪。

4. **D0 還有三處沒套用同一條規則**
   - `CloudKitSyncService.swift:2330-2338` 的 `localStars(of:)` 與 `noteStarsMatchingCanonical`，同 id 多列時取最後一列。這兩個值會餵給 (g) 中和與 `SelfWrittenStars`（建議改用 `ChildSnapCollapse.preferredRow`）。
   - `MemberActivationFlow.swift:1035` 直接解碼 canonical，沒有 collapse。`LegacyChangeScanner` 用「後蓋前」，`canonicalWinsMerge` 卻已經 collapse，兩者對同 id 多筆可能取不同筆，§6.2 檢視畫面的報告可能和實際套用的結果對不上。
   - `PreActivationStarRestore.plan` 是「先出現的勝」。
   - 只有在 canonical 本身就有同 id 多筆時才會影響。

5. **`testMergeNeverLosesStars` 用的是成員事件，不是 iPad 自己 outbox 裡的待套用事件**
   - 設計寫的是 iPad 自己 outbox 裡一筆 +2 待套用事件，測試改成「成員完成任務」。
   - 斷言本身有鎖住「canonical＝保留值＋差額」與「A 只多一筆」，但沒有覆蓋「本機事件記在輸家列上，預設星星取輸家列」這個情境。
   - 建議補一支。

6. **3a 的 180 天計時只看 v3 寫入**
   - 位置：`LegacyAlertMimic.swift:74-96`。
   - 一台只開來看、不編輯的 1.7 不會寫入，180 天後學到的值會被忘掉，它冷啟動時又會跳「收到同步資料」。
   - 這是設計原文的規則，但值得寫進 F33。

7. **B 的情境測試照抄 `OnboardingView` 的流程，畫面接線沒有被釘住**
   - 替身 `onboardingSearch`、`onboardingJoin`、`contentViewSawFamilies`（`SameAppleIDJoinScenarioTests.swift:234-272`）照抄 `OnboardingView` 的流程，紅綠兩個 commit 各抄一版。資料面算是真的在測產品函式（`lookupFamilyForJoin`、`SameAppleIDJoinPolicy`、`relinkIfStoreHasFamily`、`resolveIfArrived`）。
   - 但如果 `OnboardingView.searchFamily` 改回 `fetchSnapshot`，或 `joinFamily` 拿掉第一行的再檢查，或 `ContentView` 拿掉 resolver，所有測試仍然是綠的。
   - 建議比照 `FamilyLifecycleTests` 用原始碼掃描補三條：查詢用 `lookupFamilyForJoin`、`relinkIfStoreHasFamily` 出現在 `Family(name:` 之前、`ContentView` 掛了 `PendingSameAppleIDJoinResolver`。

8. **每個匯出事件都排一個延遲任務**
   - `KidHabitTrackerApp.swift` 的 `scheduleDuplicateMergePhaseTwo` 每收到一個匯出事件就排一個 605 秒的 `Task`。
   - 沒有日誌時做的事很便宜，但前景久了會累積很多睡著的 Task。建議只在有日誌、而且 `exportSeenAt` 剛被設上的那一次才排。

9. **主家庭不看家庭代碼**（推論，既有問題變成決定性）
   - 同一個 Apple ID 的私有庫若留著一個不相干的舊家庭（M5，或以前建過試用家庭），`primary` 會固定選 `createdAt` 最早的那一份。
   - 等鏡射接上代碼之後（`resolveIfArrived` 看所有 Family），同步會把新家庭的 canonical 合併進舊家庭，舊家庭的小孩會一起上傳。
   - 以前 `families.first` 多半也是這樣，所以列 P3；但同一個 Apple ID 的守門讓這條路變常見了，建議在 §9 記一筆。

10. **fork 的文案與 D1 小項**（詳見它們的原文，摘要如下）
    - `DuplicateMergeCard.swift:33`：ja、en 指向不存在的按鈕名（「星を修正」應為「ほしを調整」，"Correct stars" 在 "Children"）；合併卡的 ja 用「星」，全 App 用「ほし」。
    - 橫幅份數取最大值（Joseph 2 份、Ethan 3 份會寫「各有 3 份」）。
    - 卡上顯示的是所屬家庭的建立日期，不是那一列的；en 寫 "Kept" 應為 "Will be kept"。部分小孩判斷不出保留列時沒有提示。完成訊息「同步到 iCloud 之後自動移除」在 iCloud 同步關著或旗標關掉時不準。
    - `WHATS_NEW_1.17.1.md` en 寫 "Review and Merge"，實際字串是 "Review and merge"。
    - `ProfilePickerView.swift:1101-1102` 的「另一個家庭」錯誤訊息會被 @Query 換頁吃掉，幾乎看不到。
    - `ParentPINGateSheet` 的 `alsoAccept` 一次錯誤只記一筆、卻同時比對 N 個 PIN，猜中機率約放大 N 倍。加入時建的那份若一直是 0000，合併卡輸 0000 也會過（推論）。
    - 主家庭一換，全勤獎勵這類「只存在 Family、不進快照」的設定也悄悄換成另一份的值。
    - 合併前同一個指派同一天可能有兩筆 id 不同的實例，合併後只按 id 去重，會留下兩筆。
    - `LegacyTravelMigration.swift:627-629` 挑家庭的規則和 `primary` 不一致。
    - A 的 `apply17`、`writeDuplicateIdV3` 最小副本還沒改用 B 的 G20（TODO 還在），是合法的多載，沒有符號衝突。
    - xcstrings 整檔重排（在 B 那一側就發生了），之後 blame 會很吵。

---

## 看過沒問題

### 1. 合併引擎
- **小孩的八種關係**全部改指保留列（`moveRelations` `:471-520`）：指派、補救實例、兌換、成長、約定、徽章、連續天數、日記。
  - 對照 `UserProfile.swift:38-65` 的 cascade 清單，沒有漏。
  - Family 的四個 cascade 關係（成員、範本、獎勵、等級）全部搬了。
  - 其他 model 沒有指向 UserProfile 或 Family 的關係，旅行是值拷貝（見 P2-1）。
- **日記只搬不刪**：`dedupeLeaves` 不碰日記；第二階段刪小孩列的前提包含日記為空。
- **第二階段的前提逐條都有檢查**：
  - 小孩列：八種關係全空，而且另有同 id、`family != nil` 的保留列（`:759-774`）。
  - 指派、範本、獎勵：同 id 的另一列還在，而且自己沒有子項。
  - Family：四個關係都空，而且還有別的 Family。
  - 時機：開始時間晚於第一階段的成功匯出，再過 10 分鐘；鏡射沒開就立刻。
  - 旗標 `duplicateMerge.phaseTwoEnabled` 有效；跑完存檔失敗會 rollback，日誌留著。
- **同 id 絕不寫 `.profile` 刪除標記**：整個檔只有 `:282` 一處刪除標記取聯集（`Family.setTombstones` 會 normalize），沒有任何新增標記。聯集的語意和 standard merge 相同。
- **存檔失敗會 rollback**：第一階段全程同步、沒有 await，中途不會被 autosave 存一半。星星改選的失敗只 rollback 那一筆校正，不影響已經存好的第一階段。
- **兩台同一個 Apple ID 同時按合併**：保留列的規則只看列內容。兩台資料不齊時保留列可能選得不同，但輸家只是被清空關係；有內容的列第二階段不刪、會接回家庭，合併卡重新出現，不會丟資料。
- **`currentProfile` 指向輸家列的處理**：有替換（`DuplicateMergeCard.swift:303`），但被 P1-1 的「只拿 id 再查一次」抵銷。
- **孤兒列不會進匯出或同步**：1.8 起所有版本的匯出、`localStars`、`recalculateLocalStars`、排程器都只看 `family.profiles`。舊版會在 `allProfiles` 清單上看到孤兒列，這點 A 已經寫進 F32(4)。

### 2. D0（快照同 id 只取一筆）
- **五個套用點用同一條規則**：匯出（`SnapshotSchema.swift:449`）、standard 配對前（`SMS:340-341`）、`canonicalWinsMerge`（`SMS:657`）、`ServerDecodedSnapshot`（基準 B、§4.7 的 current、建立者合併都吃這一份）、`apply` 認領（同一個 snap id 只認領一次，寫進 `preferredRow` 那一列，和匯出取同一列）。例外見 P3-4。
- **舊版 v3 快照**沒有時鐘時取累積較大 → 指派較多 → 先出現，每台讀同一份 JSON，得到同一個答案，基準 B 和成員顯示值一致。
- **家長改選星星**時，校正量＝選的值減去保留列合併後的值，記錄器啟用時記 `adj:`；和 outbox 裡還沒套用的事件不會重複加（`testMergeNeverLosesStars_parentPicksOtherValue` 有鎖住：canonical＝7＋差額，A 多兩筆）。

### 3. 第 3 項 3a（沿用 1.7 的 `deviceName`）
- **學的條件**：記錄是 v3、最後寫入者是 `__defaultOwner__` 或實名相等、`deviceName` 非空且不是自己。1.16 路線手上沒有實名，只認 `__defaultOwner__`，學不到別的 Apple ID（而且別的 Apple ID 本來就寫不進這筆記錄）。
- **只影響 `deviceName` 這一欄**：
  - 改動只有 `CreatorPublishPlanner.swift:801` 與 `SVC:841`。
  - `extWriter`、vaultRef、整個家庭的刪除標記（`SVC:3236`）照舊用這台真正的識別碼。
  - 1.17 讀 `deviceName` 的地方只有 §4.7 卡上的名稱與舊版寫入者清單（`CreatorPublishPlanner.swift:200`、`LegacyOverwriteStore`），沒有任何「`deviceName` 等於自己就當成自己寫的」判斷。
- **開關關閉時多做的事**只有寫一筆 UserDefaults 與換 `deviceName` 的值，沒有多一個 await、沒有問身分；沒學到時寫出去的內容和 1.16 逐位元相同。

### 4. 第 2 項（同 Apple ID 加入守門）
- **`SameAppleIDJoinPolicy.decide`** 的四列和設計一致。
- **`lookupFamilyForJoin`** 和 `fetchSnapshot` 走同一套檢查（刪除標記、釘住建立者、版本閘門、解碼）；`fetchSnapshot` 本身沒改。
- **`OnboardingView` 的 `mode` 預設值**是 `PendingSameAppleIDJoin.load() == nil ? .create : .join`，全新使用者第一頁仍然是「建立」。
- **等待頁的兩個出口**：［再等等］請 ContentView 重新問 store；［不等了］清掉等待狀態、回到加入表單並帶好代碼。
- **`joinFamily` 第一行的再檢查**在動手前執行。

### 5. 合併縫（fork 審，我抽查過）
- APP、Settings、SyncLab、PPV 兩側的改動都在。
- xcstrings 是合法 JSON，共 1,450 個 key，三方合併沒掉 key、版本沒取錯。唯一兩邊不同的 key 取了「無空格」版，正確（派工說明寫的「空格版」應是「無空格版」）。
- pbxproj：新增的主程式檔只在 App target，測試檔只在測試 target。
- 規格各節兩邊的改動都在，彼此不矛盾。測試 target 沒有重名的頂層型別或函式。

### 6. 相容性紅線
- CloudKit schema、Production appconfig、`FamilySnapshotData` 的欄位、`FamilyCloudTypes.knownKeys`、成員記錄 JSON 都沒動。
- 新增的狀態全部在本機（日誌、備份、旗標、`LegacyAlertMimic.<code>`、`PendingSameAppleIDJoin`）。

### 7. 改掉的既有測試
- `MemberDepartureTests:660-662`、`TwoWaySyncScreenWiringTests:327`、`:562` 只是 `first` 改成 `primary` 的字串，順序與計數的斷言照舊，沒有放寬。

### 8. 骨架可信度
- G17 的四種 scope 都是以同一個 id 新建物件（有骨架自測），`.replace` 會刪掉來源沒有的 Family。
- G18 照抄的是 1.17.4 以前的加入資料面，用來造出事故狀態，這是刻意的。
- A 的紅燈 commit 呼叫的是產品 API 骨架，綠燈換成真的實作，測的是產品行為。
