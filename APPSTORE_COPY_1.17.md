# 1.17.0 App Store 文案（三語，雙向同步開啟送審版）

> **2026-09-28 最新 r4 狀態（優先於下方歷史紀錄）**：source 已 freeze `d196dbb`、docs 基準 `3f731d0`；**1.17.0 build 11 r4 IPA 已於 11:12 上傳成功並為 VALID**（IPA SHA-256 前綴 `9fd044…`、ASC build id 前綴 `45ced0e9…`）。兩台已經由 TestFlight 更新 build 11，main 已實際核對兩台 TestFlight 版號及 A 的 App About 11；**使用者表示自行按送審；主上輪 GUI 已見 Waiting for Review，Manually release checked，已送審但未正式發布**。compiled source `d196dbb`／r4 未變，不重包。
> **新版實機限定驗收**：B 直向 PIN 96pt 集中、橫向左右布局；家長分類 122pt、小孩分類 134pt，均 ≥68pt，逐一 tap 與 scroll 全部 PASS；Doodle 淺色 back 44pt。fresh Godel 直橫 5+3 張 screens PASS；**完整 VoiceOver／Split View 未做，不宣稱通過**。
> **政策與 ASC 已完成現況**：新政策 GitHub Pages PR #1 已 merge `4910ca8`，live HTTP 200、main browser 正式渲染證據已完成；https://austinweng.github.io/diandian/privacy/ 的三語 policy／supportURL GUI 已 Save，七類 Linked Yes／App Functionality／Not Tracking 已 Publish。本機 manifest 同樣七項；完整新版 description 已在 GUI 儲存。notes 為 3,951 字元（CRLF 3,986）。同步操作說明原已加入三語公開 What's New，使用者再次提醒保留；本輪不改公開正文。
> **素材與 build 最後唯讀驗收 PASS**：Kant final60 商店素材（六組各 10 張、01..10 順序／checksum／COMPLETE）、三語公開 copy（含原有同步操作說明）、3,951 notes exact／CRLF 3,986、video COMPLETE hash match、MANUAL 與 build 11 relation／VALID 均 PASS，32 checks／0 failed。證據：`/private/tmp/asc-117-final-readonly.aTNLUb/final_verification.json`。build 11 已 GUI 選定並 Save；使用者表示是自己按送審，主上輪 GUI 已見 1.17.0 build 11 Waiting for Review、Manually release checked。**已送審、未正式發布**；不歸功主 agent、不杜撰送審時間。Kant 本輪唯讀 API PASS：2026-09-28 16:51:38 台灣時間觀測 `WAITING_FOR_REVIEW`、selected build11 relation `45ced0e9-6fb3-41ce-b6d7-f1f54777f0b6`、releaseType `MANUAL`；1 GET／HTTP200。證據 `/private/tmp/asc-117-review-status.dS9nwP/review_status.json`；GUI `/Users/austinweng/DianDianTest117/shots/asc_117_b11_waiting_for_review.png`。此為核對時間，不是按鈕／送審時間。
> **精確清理完成與測控交還（main／Gibbs 最新證據）**：使用者當場已同意精確刪除／封存 scope，清理已完成，Gibbs final clean A／B PASS／exit 0：測試孩子0、原19指派／54任務／2兌換／1成就／2連續紀錄均移除；14本輪17範本、測試獎勵17／17b／17c共3獎勵 inactive、可復原。真實孩子、roster、共用範本與舊 scope 排除項不變；held／pending／outbox events0、primary／Travel quick_check ok、activated=true／gen1／同E2，cache trusted on1／gen1／min4／held24、noOverride／noLegacy，B preactivation backup2。初版『兩筆本機刪除決策』額外門檻 FAIL 已保留，不宣稱完整雙孩子 tombstone 歷史 PASS。final clean 證據與精確範圍見 SUBMISSION.md 最新 r4 段。A4573 已 stop／exit 0，四次 copy exit 0、無 A 程序，iPhone 已交還正常使用，禁止再操作。此輪 B stop 為 connection refused；main 的 pgrep 核對兩機均無 xcodebuild／devicectl copy／DDRemote 測控程序。Gibbs 核對測控程序已全部停止（pgrep exit1）；B83805 session 已消失，最後退出碼未取得，不作 exit0 宣稱。這不是測試失敗，無需再重啟。
> **Production 已執行項目與清理前 m5 證據**：C5／C6／C7 已各自當場明確授權並 Save 成功，最終 {memberSyncEnabled 1, generation 1, minBuild 4, heldChildDeletionHours 24}；A 舊世代卡／All Apply PIN／deny 恢復限定操作 PASS。B normal retry loadcontext 後經 PIN、3 項報告（測試17c 與兩個既有測試任務，無 star section）於 12:17 reactivation 成功，自動備份 `PreActivationBackupFSXLS3UC5F-20260928-121702.json`；main 先唯讀核對兩個 unexpected Task 為 preprod 既存、核准時間僅 0.43／0.75 秒差且 stars／delta 一致，才接受對齊。A 批准原17 redemption 後並行 restart A／B，**Gibbs m5 fresh A／B PASS**：17 stars／lifetime 7／13、乙 3／3、真實孩子 0／0，兩 approved redemptions；B17c 消失，preactivation 1→2。兩 MemberState activated=true／gen1／同 E2、trusted cache on／gen1／min4／held24，committed／pending／outbox events 均 0，受保護資料與 roster 不變。B10-5 當時 cache on=0、無 lab 快照的證據限制仍保留，不補稱該步 full PASS；C8 跳過、清理已完成（見上方 final clean）、完整 VO／Split View 未做。詳細 m5 證據與限制見 SUBMISSION.md 最新 r4 段；**目前 GUI 已見 Waiting for Review，Kant 本輪 GET 已確認 WAITING_FOR_REVIEW／build11／MANUAL，尚未正式發布**。 Production 清理後 readonly：on1／gen1／min4／held24，changeTag `mue6kqzv`；證據 `/Users/austinweng/DianDianTest117/shots/cloud_final_after_cleanup_b11.png`。1512 passed／0 failed／1 optional skip 是 r3 local tests，不是 CI；完整 VO／Split View 未做，C8 skip。
> **r2 候選失效／重驗歷史**：r2 封裝驗證通過且含新隱私 manifest，但 fresh 商店圖驗收發現 iPad 自訂 bar 遮住旅行固定摘要及總覽底部文字。主 agent 已改為獨立 `TabletBottomNavigation` VStack 實際預留高度，正在 build／待 render；DEBUG 慶祝 fixture 的 allcomplete／背景 2/6 一致性亦在修正。**r2 IPA 是舊候選，不能標最終 ready 或拿去 upload；新 UI 修正須 r3 重驗／重包。**

> **2026-09-25 改寫**（Austin 當天定案：1.17.0 以「跨 Apple ID 雙向同步已開啟」的狀態送審）。**本文件是定稿候選，沒有寫入 ASC**，也沒有動任何原始碼。
> 上一版（四種風格、What's New 不提雙向同步、審核備註走 B 路線、截圖兩案並列）在 `git show 5bff3e2:APPSTORE_COPY_1.17.md`，整份作廢；它的查證表與風格段落的依據仍然有效，本檔只保留要用到的。
> 按鈕與頁面名稱逐一對照 build 4（5bff3e2）的 `KidHabitTracker/Resources/Localizable.xcstrings`（第六節）。字數用 python `len()`；三語都沒有 BMP 以外的字元，UTF-16 數與 `len()` 相同；「換行以 CRLF 計」另外列（`asc_push_117.py` 取三者最大值比上限）。
> **`asc_push_117.py` 讀本檔的三處**（2026-09-25 已改腳本，預設就讀 repo 的本檔）：第一節「### 版本 A」底下三個粗體語言標籤的程式碼區塊（What's New）、第二節三個區塊（推廣文字，要帶 `--with-promo`）、第三節「### 完整新版」三個區塊（描述；腳本**不寫**描述，只在 verify 時逐字核對網頁手改的結果）。改格式前先看腳本的 `load_copy`。

## 零、Austin 已定案的事（2026-09-25）

1. **1.17.0 開著送審**：送審時 Production 的 appconfig-v1＝{memberSyncEnabled 1, generation 1（實測做了 10-6b 是 2）, minBuild 4, heldChildDeletionHours 24}。
2. **What's New 三語以雙向同步開頭**，第一條寫明朋友回報的問題已修好（不同 Apple ID 的裝置上交的任務，建立家庭的手機現在收得到、星星加得上去），用家長看得懂的話；加一條和 1.16 What's New 同一寫法的隱私句（計畫 D13）。原本的風格段變成第二段，一字不改。
3. **推廣文字三語改成以雙向同步開頭**（D13）。
4. **描述＝草稿加雙向同步一句**：三語都要換兩行（第 40 行介面風格、第 41 行跨裝置同步），**在 ASC 網頁手改**（D14；腳本一語只能換一行，這一版改成腳本不寫描述）。
5. **審核備註改寫成「送審時已開啟」版，中英兩份**：定稿在 `APPSTORE_REVIEW_NOTES.md`（「ASC 貼上版」與「審核備註中文對照」）；**附操作影片、不提供示範家庭**（D7）。B 版作廢。
6. **隱私**：政策補一段家庭同步說明（含 Austin 定案的成員名單那一句）；App 隱私標籤照實加 **Identifiers → User ID**（App 功能、不追蹤）（D12）。第五節。
7. **歷史決定（9/25）**：商店截圖原定沿用現有 60 張（小孩糖果貼紙、家長清爽繪本）、不重拍；9/28 因 iPad UI 更新，iPad 素材改為更新待驗，依第八節。
8. **一次全部發布，不分階段**（releaseType MANUAL，審核通過後由 Austin 手動發布）。

---

## 一、What's New（此版本的新功能，上限 4,000 字元）

依據：計畫 §5.3 的三語草稿，加上 (a) 第一條「修正」（朋友的問題）；(b) 第三條改成先講總覽的提示（G1 總覽橫幅已在 build 4 實作：建立家庭那支手機的「總覽」最上方出現「「…」想同步修改」，點了直接到「家庭成員」）；(c) 最後一條隱私句（寫法照 1.16 What's New 的隱私句，內容照 App 內「關於家庭同步資料」頁：還沒合併的修改存在公開資料庫、知道代碼又登入 iCloud 的人讀得到）。「延後一天」依據送審時 heldChildDeletionHours＝24，之後改時數要跟著改。原有風格段與選人畫面條目沿用上一版版本 A；2026-09-28 在「也包含」追加 iPad PIN 直橫布局、大分類按鈕及設定同步技術資訊收合。雙向同步文案不變；本輪僅更正隱私句，照實交代公有家庭代碼／分享連結的存取風險與無廣告、不追蹤。

### 版本 A：送審用（雙向同步開啟版）

**zh-Hant（繁體中文，主要語言）　1,153 字元**

```
家長之間的雙向同步來了：另一位家長不論用哪個 Apple ID 加入，在自己裝置上做的修改，現在也會同步給全家

家長雙向同步
- 修正：孩子在另一個 Apple ID 的裝置（例如用家庭代碼加入的 iPad）上交的任務，以前建立家庭的那支手機收不到，星星也加不上去；現在收得到，家長核准後，星星也會回到孩子那台
- 用家庭代碼加入的家長（或孩子用自己 Apple ID 的 iPad），在那台新增或修改的任務、獎勵，孩子在那台送出的任務，以及在那台加扣的星星，現在都會傳回建立家庭的那支手機，合併後再同步給全家
- 第一次要做兩件事：先在加入的那台進一次「家長管理」，照畫面開始雙向同步；再到建立家庭的那支手機，點「總覽」上方「想同步修改」的提示（或到「設定 > 家長帳號共享 > 家庭成員」），按「允許」並輸入家長 PIN
- 加入的那台第一次開始雙向同步時，會先列出之前只存在那台、一直沒有傳出去的修改。這些修改不會補送，會從那台移除（移除前會自動備份）；開始之後的新修改都會正常傳回
- 同步不是即時的：兩邊打開或回到 App 時才會同步，可能要幾分鐘到幾小時才看得到，取決於兩邊什麼時候打開 App
- 其他家長刪除的項目，可以在建立家庭那支手機的「最近刪除（30 天）」復原；其他家長刪除孩子時，會延後一天才發布給全家
- 兩邊都需要登入 iCloud。請把家裡所有裝置都更新到最新版：沒更新的裝置無法把修改傳回來；1.16 之前的版本在其他家長刪除孩子時，可能直接永久刪掉那台上的紀錄（包括日記）
- 隱私：家庭快照存在 App 的 iCloud 公開資料庫，知道家庭代碼的人可讀；加入裝置的待合併修改也在公有庫，知道代碼並登入 iCloud 者可讀。快照包含旅行分享連結，持連結並登入 iCloud 者可加入讀寫照片與位置。代碼與連結請只給信任的人；沒有廣告、不用於跨 App 追蹤

新增兩種畫面風格：「糖果貼紙」和「清爽繪本」，想換就換

介面風格
- 原本的「手繪塗鴉」照舊是預設畫面，更新後不用重新設定
- 孩子在「我的」頁可以改選「糖果貼紙」（繽紛貼紙風）或「清爽繪本」（柔和筆觸風），想換回「手繪塗鴉」也隨時可以
- 家長在設定的「外觀」一樣有這三種，另外還能選「經典簡約」，共四種
- 每個人各自選、只改變自己看到的畫面：你選的風格不會影響其他家人，任務、星星、獎勵等共用資料都不受影響，隨時可以換

也包含：
- 「誰在使用？」選人畫面：家裡有 3 個以上小孩時，卡片改成自動換行、置中排列，不會再被擠壓變形或看不到內容
- iPad 家長 PIN 採專用直向／橫向布局，孩子與家長都有更好點的大分類按鈕
- 設定頁的同步技術資訊預設收合，需要時再展開，重要問題提示仍會顯示
```

**en-US（English）　3,318 字元**

```
Two-way sync between parents: whichever Apple ID the other parent joins with, the changes they make on their own device now reach the whole family.

Two-way family sync
- Fixed: tasks a child submitted on a device with a different Apple ID (for example, an iPad that joined with the family code) never reached the phone that created the family, so no stars could be added. Now they arrive, and once a parent approves, the stars show up on the child's device too
- Parents who joined with your family code (or a child's iPad on its own Apple ID) now send their changes back: tasks and rewards added or edited there, tasks a child submits there, and stars given or taken there all go to the phone that created the family, which merges them and syncs them to everyone
- The first time, do two things: on the joined device, open the Parent Zone once and start two-way sync on the screen that appears; then on the phone that created the family, tap the "wants to sync changes" notice at the top of the Overview (or go to Settings > Family Sharing > Family Members), tap Allow and enter the parent PIN
- The first time a joined device starts two-way sync, it lists the changes that were only on that device and never sent. Those changes won't be sent later; they are removed from that device (a backup is saved automatically first). Everything changed after that syncs normally
- Sync isn't instant: it happens when each device opens the app or comes back to it, so changes can take from a few minutes to a few hours to show up
- Items another parent deletes can be restored from Recently Deleted (30 days) on the phone that created the family, and a child deleted by another parent reaches the rest of the family a day later
- Both devices need to be signed in to iCloud. Please update every device in your family to the latest version: devices that aren't updated can't send their changes back, and versions older than 1.16 may permanently delete a child's records, diary included, when another parent deletes that child
- Privacy: family snapshots are in the app's iCloud public database and readable with the family code; pending edits also require iCloud sign-in. The snapshot includes a travel share link: anyone signed in to iCloud with it can join and read/write photos and locations. Share codes and links only with people you trust. No ads or cross-app tracking

Two new looks: Candy Stickers and Storybook, and kids can pick their own

Look & Feel
- Doodle, the hand-drawn look you already know, stays the default, so there's nothing to set up after updating
- On the "Me" page, kids can switch to Candy Stickers (bright, sticker-covered) or Storybook (soft, clean linework), or go back to Doodle anytime
- Parents get the same three under Settings > Appearance, plus Classic: four in all
- Everyone chooses for themselves: your style only changes your own screen, shared tasks, stars and rewards are unaffected, and you can switch anytime

Also in this release:
- The "Who's playing?" picker: with 3 or more kids, cards now wrap onto centered rows instead of getting squeezed or cut off
- iPad gets a dedicated parent PIN layout for portrait and landscape, plus larger navigation buttons for kids and parents
- Technical sync details in Settings now stay collapsed until needed; important warnings remain visible
```

**ja（日本語）　1,620 字元**

```
保護者どうしの双方向同期に対応：もうひとりの保護者がどのApple IDで参加しても、その端末での変更が家族みんなに届くようになりました

保護者どうしの双方向同期
- 修正：別のApple IDの端末（家族コードで参加したiPadなど）でお子さんが完了したタスクが、ファミリーを作成した端末に届かず、ほしを増やせませんでした。いまは届くようになり、保護者が承認するとお子さんの端末にもほしが反映されます
- 家族コードで参加した保護者の端末（お子さんが自分のApple IDで使うiPadも）で追加・編集したタスクやごほうび、その端末でお子さんが完了したタスク、その端末で増やしたり減らしたりしたほしが、ファミリーを作成した端末に届き、まとめてから家族全員に同期されます
- はじめに2つの操作が必要です：参加した端末で「ほごしゃメニュー」を一度開き、表示される画面で双方向同期を始めます。次に、ファミリーを作成した端末の「ホーム」上部に出る「変更の同期を求めています」のお知らせ（または「設定 > 保護者アカウント共有 > 家族のメンバー」）から「許可する」を選び、保護者PINを入力します
- 参加した端末で初めて双方向同期を始めるときは、それまでその端末にだけあって送られていなかった変更を一覧で表示します。これらはあとから送られず、その端末から取り除かれます（取り除く前に自動でバックアップします）。始めたあとの変更はふつうに送られます
- 同期はリアルタイムではありません。それぞれの端末でアプリを開いたときや戻ったときに同期するため、反映まで数分から数時間かかることがあります
- ほかの保護者が削除した項目は、ファミリーを作成した端末の「最近削除した項目（30 日）」から復元できます。ほかの保護者によるお子さんの削除は、1日たってから家族に反映されます
- 両方の端末でiCloudへのサインインが必要です。ご家族のすべての端末を最新バージョンに更新してください。更新していない端末は変更を送れません。また1.16より前のバージョンでは、ほかの保護者がお子さんを削除したときに、その端末の記録（日記を含む）がすぐに完全に削除されることがあります
- プライバシー：家族スナップショットはアプリのiCloud公開データベースに保存され、家族コードを知っている人が読めます。未反映の変更の読み取りにはiCloudへのサインインも必要です。スナップショットには旅の共有リンクが含まれ、リンクを持ちiCloudにサインインした人は参加して写真や位置情報を読み書きできます。コードとリンクは信頼できる人だけに伝えてください。広告やアプリをまたぐ追跡はありません

新しいデザインが2つ登場：「キャンディシール」と「すっきり絵本」

見た目のスタイル
- おなじみの「らくがき風」はこれまでどおり標準のデザインです。アップデート後に設定し直す必要はありません
- お子さんは「わたし」ページで「キャンディシール」（にぎやかなシール風）か「すっきり絵本」（やさしい線画風）に切り替えられます。「らくがき風」にもいつでも戻せます
- 保護者は設定の「外観」で同じ3つに加えて「クラシック」も選べます（4つから選択）
- 選ぶのはひとりずつ。自分の画面だけが変わり、タスクやほし、ごほうびなど共有データには影響しません。いつでも変更できます

このバージョンには次も含まれます：
- 「だれがつかう？」画面：お子さんが3人以上いる家庭でも、カードが自動で折り返して中央にそろい、つぶれたり見えなくなったりしなくなりました
- iPadの保護者PIN画面が縦向き・横向き専用レイアウトに対応。子ども・保護者のタブも大きなボタンで選びやすくなりました
- 設定の同期に関する技術情報は必要なときだけ展開できます。重要な警告は引き続き表示されます
```

### 舊的版本 A（只講風格）與版本 B（「準備中」）

作廢，全文在 `git show 5bff3e2:APPSTORE_COPY_1.17.md` 第一節。

---

## 二、推廣文字（Promotional Text，上限 170 字元，可隨時改、不需審核）

以雙向同步開頭（計畫 §5.4、D13）。push 時要帶 `--with-promo`，不帶會留著 1.16 的推廣文字（verify 會報不一致）。

**zh-Hant（繁體中文，主要語言）　100 字元**

```
家長雙向同步上線：另一位家長或孩子的 iPad 不論用哪個 Apple ID 加入，經建立家庭的手機允許後，雙方的修改都會同步給全家。另有兩種新畫面風格「糖果貼紙」「清爽繪本」，預設仍是「手繪塗鴉」。
```

**en-US（English）　159 字元**

```
Two-way sync is here: parents and a child's iPad on any Apple ID can now edit family data once the phone that created the family allows it. Plus two new looks.
```

**ja（日本語）　117 字元**

```
保護者どうしの双方向同期に対応：どのApple IDで参加した保護者やお子さんのiPadも、ファミリーを作成した端末で許可すると変更が家族みんなに届きます。新デザイン「キャンディシール」「すっきり絵本」も追加（標準は「らくがき風」）。
```

---

## 三、描述（Description，上限 4,000 字元）——完整新版含隱私更正

**原改動為兩行**：三語全文的第 40、41 行（【家長這邊】清單的最後兩行）加入四種風格與雙向同步。本輪另外最小更正三語隱私句，移除「我們不會存取」等絕對承諾，交代公有家庭代碼／分享連結風險；其他行銷內容保留。主代理推送／核對時以「完整新版」全文為準，不能只更新第 40、41 行。

### 要在網頁手改的兩行

**zh-Hant**

```diff
- 兩種介面風格：手繪塗鴉或經典簡約
+ 四種介面風格：孩子選「手繪塗鴉」（預設）、「糖果貼紙」或「清爽繪本」，家長還可以選「經典簡約」，每人各自設定
- 跨裝置同步，家庭代碼可讓另一位家長一起管理
+ 跨裝置同步；另一位家長用家庭代碼加入、經建立家庭的那支手機允許後，雙方的修改都會同步給全家（不同 Apple ID 也可以）
```

**en-US**

```diff
- Two interface styles: playful hand-drawn doodle, or clean classic
+ Four interface styles: kids pick Doodle (the default), Candy Stickers or Storybook, and parents can also choose Classic. Everyone sets their own
- Sync across devices, and share the family with the other parent by code
+ Sync across devices. The other parent joins with your family code and, once the phone that created the family allows it, changes from both sides sync to the whole family, even with different Apple IDs
```

**ja**

```diff
- 手描き風／クラシックの2つのデザイン
+ 4つのデザイン：子どもは「らくがき風」（標準）・「キャンディシール」・「すっきり絵本」から選べ、保護者は「クラシック」も選べます（それぞれ個別に設定）
- 複数デバイスで同期、家族コードでもう一人の保護者とも共有
+ 複数デバイスで同期。もう一人の保護者が家族コードで参加し、ファミリーを作成した端末で許可すると、どちらの変更も家族全員に同期されます（Apple IDが異なっていても使えます）
```

（diff 的「-」「+」後面接的是那一行本身；那一行在描述裡本來就以「- 」開頭，手改時保留行首的「- 」。）

### 網頁手改步驟（Austin）

1. 待候選驗收、build 11 上傳及適用門檻完成後，依使用者既有 metadata 授權，照 SUBMISSION.md 用 `asc_push_117.py push --build 11 --with-promo …` dry-run，再加 `--apply` 建好 1.17.0 版本記錄（新建時 ASC 會把 1.16.0 的描述複製過來），不重問一般寫入授權。隱私標籤／政策的最新授權與七項結論見第五節；本輪只修改本機來源。
2. App Store Connect →「App」→ 點點任務 → 左側 iOS 的「1.17.0 準備提交」（Prepare for Submission）→ 右上的語言選單選「繁體中文」→「描述」（Description）欄：貼上下面「完整新版」的整段（含第 40、41 行與本輪隱私更正）→「儲存」（Save）。
3. 語言選單切「英文（美國）」與「日文」，照做。
4. Mac 上跑 `python3 asc_push_117.py verify --build 11`：三語「描述 … 與第三節完整新版一致」都要 PASS（逐字比對；只忽略換行格式 CRLF／LF 與整段頭尾的空白，**每一行行尾多出的空白仍會判成不一致**）。

### 完整新版

**zh-Hant（繁體中文，主要語言）　1,379 字元**

```
孩子做任務賺星星，換你們約定好的獎勵
還有旅行回憶、成長紀錄、語音日記
不用註冊、沒有廣告與跨 App 追蹤，資料用 iCloud 同步

每天催小孩刷牙、寫作業、收玩具，催到自己心累？點點任務把每天的例行事變成一場賺星星的冒險：孩子完成任務、家長按下通過，星星就入帳，換成你們一起約定好的獎勵。任務之外，也幫你把童年好好收著——去過的地方、長高的曲線、孩子說過的話。

【旅行回憶】全家去過的地方，和孩子那時候的年紀
- 新增一趟旅行、選幾張照片，App 會從照片的拍攝位置找出這趟去過的地方，自動整理成一個個地點
- 淡色世界地圖上，每個去過的地方都是一枚照片貼紙；也可以切到時間軸依序回顧
- 每個地點蓋一枚回憶章，記下地名、日期，以及孩子當時幾歲
- 寫一句話回憶，記下孩子的「第一次」——第一次看鯨鯊、第一次搭飛機
- 沒有位置資訊的照片（截圖、轉傳）可以手動選地點
- 全家共享：另一位家長用家庭代碼加入，旅行、地點與照片透過 iCloud 共享；照片預設只在 Wi-Fi 下傳輸
- 不需要相簿或定位權限；共享旅行資料存在建立共享那位家長的 iCloud，持分享連結並登入 iCloud 者可加入讀寫

【成長紀錄】看見孩子一點一點長大
- 記下身高、體重，自動換算 BMI
- 對照 WHO 生長曲線與百分位，了解孩子的成長趨勢
- 和上個月、近半年相比長了多少，清楚列出來
- 每個孩子各有一張自己的曲線

【語音日記】孩子的聲音，值得留下來
- 按一下就開始說，說出來的話即時變成文字，不會打字也能寫日記
- 加上照片、選一個今天的心情，就是完整的一篇日記
- 原聲完整保留，多年後還聽得到孩子當時的聲音
- 家長可一鍵匯出整本日記備份：錄音、照片，以及一頁可離線翻閱的相簿網頁
- 語音辨識在裝置上完成，日記只存在自己的裝置與 iCloud

【孩子這邊】
- 點一下完成今天的任務，賺星星
- 全部通過的那一刻放煙火慶祝
- 用星星到「獎勵商店」換你們約定好的獎勵
- 成長樹升級、連續達成紀錄、成就徽章

【家長這邊】
- 依星期、難度、星星數指派任務，就像一張會自己動的獎勵表
- 一鍵通過，或退回讓孩子再試一次
- 約定機制：孩子行為不當時扣星星，並指派補救任務把星星賺回來——說到做到，等級與成就永遠不會倒退。擔心集點讓孩子「有獎勵才動」？補救設計讓行為有後果、也永遠有回頭的路
- 每週、每月摘要，孩子的努力一目了然
- 四種介面風格：孩子選「手繪塗鴉」（預設）、「糖果貼紙」或「清爽繪本」，家長還可以選「經典簡約」，每人各自設定
- 跨裝置同步；另一位家長用家庭代碼加入、經建立家庭的那支手機允許後，雙方的修改都會同步給全家（不同 Apple ID 也可以）

【隱私優先】
- 不需註冊帳號、沒有廣告、沒有分析追蹤、沒有第三方 SDK
- 家庭快照（不含 PIN、照片、日記）存在 App 的 iCloud 公開資料庫，知道家庭代碼的人可讀。快照中的旅行分享連結可讓登入 iCloud 者加入讀寫照片與位置；代碼與連結請只給信任的人
- 家長 PIN 只以加密雜湊保存，不會傳給另一位家長
- 照片使用系統選擇器，App 不需要相簿存取權限

觸控目標夠大，4 歲的小小孩也能自己操作。支援 iPhone 與 iPad。
```

**en-US（English）　3,581 字元**

```
Tasks earn stars. Stars earn rewards you agreed on.
Plus: Travel Memories, Growth Tracking, Voice Diary.
No accounts. No ads or cross-app tracking. Syncs via iCloud.

DotDot Tasks turns your family's daily routine into a star-earning adventure. Parents assign the tasks, kids check them off, and every approved task earns stars to spend in the family reward shop. Beyond tasks, it keeps the little things of childhood: the places you've been, how they've grown, and what they had to say.

TRAVEL MEMORIES: THE PLACES YOU'VE BEEN, AND HOW OLD THEY WERE
- Start a trip and pick a few photos; the app finds where they were taken and sorts them into places
- Every place becomes a photo sticker on a soft world map, or browse your trips on a timeline
- Each place gets a memory stamp with the place name, the date, and how old each child was
- Add a one-line memory and note your child's firsts: first whale shark, first flight
- Photos without location data (screenshots, forwarded pictures) can be placed by hand
- Family sharing: the other parent joins with your family code, and trips, places and photos sync via iCloud. Photos move over Wi-Fi only by default
- No photo library or location permission needed. Shared travel data lives in the share owner's iCloud; anyone signed in to iCloud with the link can join and read/write it

GROWTH TRACKING: WATCH THEM GROW UP
- Log height and weight; BMI is worked out for you
- See your child on the WHO growth curves and percentiles for their age
- Changes since last month and over the past six months, laid out clearly
- Each child has a chart of their own

VOICE DIARY: YOUR KID'S OWN VOICE, KEPT
- Tap once and start talking; speech becomes text as they speak, no typing needed
- Add photos and pick today's mood to finish the entry
- The original recording is kept, so years from now you can still hear how they sounded
- Parents can export the whole diary as a backup: audio, photos, and an offline album web page
- Speech recognition runs on the device; diaries stay on your device and your own iCloud

THE KID SIDE
- Tap to finish daily tasks and earn stars
- Fireworks celebration when everything is approved
- Spend stars in the reward shop you set up together
- Level up the growth tree, keep streaks, and earn badges

THE PARENT SIDE
- Assign tasks by weekday, difficulty and star value
- Review and approve with one tap, or return it for another try
- Promises: when behavior slips, take a few stars, then let a make-up task earn them right back. Levels and badges never go backwards
- Weekly and monthly summaries at a glance
- Four interface styles: kids pick Doodle (the default), Candy Stickers or Storybook, and parents can also choose Classic. Everyone sets their own
- Sync across devices. The other parent joins with your family code and, once the phone that created the family allows it, changes from both sides sync to the whole family, even with different Apple IDs

PRIVACY FIRST
- No accounts, no ads, no analytics, no tracking, no third-party SDKs
- Family snapshots (no PIN, photos or diaries) are in the app's iCloud public database and readable with the family code. The snapshot's travel link lets signed-in iCloud users join and read/write photos and locations. Share codes and links only with people you trust
- The parent PIN is stored only as a salted hash and is never shared with the other parent
- Photos use the system picker only, so the app needs no photo library access

Big touch targets let kids as young as 4 check off tasks on their own. For iPhone and iPad. Built by a parent, for parents.
```

**ja（日本語）　1,733 字元**

```
タスクでほしをためて、約束のごほうびと交換
旅の思い出・成長記録・音声日記もひとつに
登録不要・広告やアプリをまたぐ追跡なし。iCloudで同期

ポチポチクエストは、毎日のおてつだいを「ほしをためるぼうけん」に変える親子アプリです。保護者がタスクを設定し、子どもがポチッと完了。承認されるとほしがもらえて、家族で決めたごほうびと交換できます。さらに、行った場所、背がのびていく曲線、その日に話したこと——子ども時代の「いま」もいっしょに残せます。

【旅の思い出】家族で行った場所と、そのときの年齢
- 旅を追加して写真を何枚か選ぶと、撮影した場所から訪れた地点を見つけて、場所ごとにまとめます
- やさしい色の世界地図の上で、訪れた場所がひとつずつ写真シールに。タイムラインで順にふり返ることもできます
- 場所ごとに「思い出スタンプ」を押して、地名・日付・そのときの子どもの年齢を記録
- ひとことの思い出や、「はじめて」の記録——はじめてのジンベエザメ、はじめての飛行機——も残せます
- 位置情報のない写真（スクリーンショットや転送された写真）は手動で場所を選べます
- 家族で共有：もうひとりの保護者が家族コードで参加すると、旅・場所・写真をiCloud経由で共有できます。写真は標準ではWi-Fiのときだけ転送します
- 写真へのアクセス権限も位置情報の権限も不要。共有する旅のデータは作成した保護者のiCloudに保存され、リンクを持ちiCloudにサインインした人は参加して読み書きできます

【成長記録】WHO成長曲線で子どもの成長を見守る
- 身長・体重を記録すると、BMIも自動で計算
- WHO成長曲線とパーセンタイルで、同じ年齢の目安と照らし合わせられます
- 先月からの変化、直近半年の成長がひと目でわかります
- 子どもごとに、その子だけの曲線

【音声日記】子どもの「いまの声」を残す
- ボタンをひとつ押して話すだけ。話した言葉がその場で文字になります
- 写真を貼って、きょうの気分をえらべば日記の完成
- 録音した声はそのまま保存。何年たっても当時の声が聴けます
- 保護者は日記まるごとをバックアップ書き出しできます（音声・写真・オフラインで見られるアルバムページ入り）
- 音声認識は端末内で処理。日記はご自身の端末とiCloudだけに保存されます

子どもの画面
- きょうのタスクをポチッと完了、ほしをゲット
- ぜんぶ承認されたら花火のお祝い！
- ためたほしで「ごほうびショップ」へ
- 成長ツリーのレベルアップ、れんぞく記録、バッジ

保護者の画面
- 曜日・むずかしさ・ほし数でタスクを設定
- ワンタップで承認（やり直しのお願いもできます）
- おやくそく機能：ほしが減っても、とりかえしタスクで取り戻せる。レベルとバッジは絶対に下がりません
- 週・月ごとのまとめで、がんばりをふり返り
- 4つのデザイン：子どもは「らくがき風」（標準）・「キャンディシール」・「すっきり絵本」から選べ、保護者は「クラシック」も選べます（それぞれ個別に設定）
- 複数デバイスで同期。もう一人の保護者が家族コードで参加し、ファミリーを作成した端末で許可すると、どちらの変更も家族全員に同期されます（Apple IDが異なっていても使えます）

プライバシー最優先
- アカウント不要・広告なし・解析なし・追跡なし・外部SDKなし
- 家族スナップショット（PIN・写真・日記は含みません）はアプリのiCloud公開データベースに保存され、家族コードを知っている人が読めます。含まれる旅の共有リンクを持ちiCloudにサインインした人は参加して写真や位置情報を読み書きできます。コードとリンクは信頼できる人だけに伝えてください
- 保護者PINはハッシュ化して保存し、もうひとりの保護者には共有されません
- 写真はシステムのピッカーのみ使用（写真ライブラリへのアクセス権限は不要）

タッチしやすい大きなボタンで、4歳ごろの小さな子もひとりで操作できます。iPhone・iPadに対応。親が作った、親子のためのアプリです。
```

---

## 四、審核備註（App Review Information → Notes）

**定稿在 `APPSTORE_REVIEW_NOTES.md`**：英文「ASC 貼上版」3,951 字元（換行以 CRLF 計 3,986，上限 4,000）、「審核備註中文對照」。重點：
- 開場保留無示範帳號、無廣告追蹤，隱私段已依實際公有庫／旅行分享存取範圍更正。
- **TWO-WAY FAMILY SYNC（1.17, new; ON for review）**：功能說明 → 遠端開關（kill switch：只有開發者帳號改得動、審核期間一直開著、緊急才關、關了回 1.16 單向、不刪東西）→ 一台裝置看得到什麼 → 兩個 Apple ID 的六步（B 加入並設定自己的 PIN、B 進家長管理自動跳出雙向同步畫面、A 在家庭成員允許〔總覽也有橫幅〕、B 上的小孩交任務、A 同步後審核通過、B 回到 App 看到通過與星星）→ 附第 4–6 步的錄影。
- ICLOUD 段照實寫：加入者還沒合併的修改也存在公開資料庫（知道代碼、登入 iCloud 的人讀得到），家庭記錄以 App 專屬的 CloudKit 使用者 ID 與家長取的暱稱列出加入的裝置。
- DATA DELETION 段補「離開家庭並清除這台裝置也會刪掉那台的同步記錄」。
- 不給示範帳號與家庭代碼；附操作影片（ASC 網頁上傳，腳本不處理附件）。
- `asc_push_117.py` 的防呆：備註沒有「ON for review」或含 B 版字樣（「OFF in this build」「backend only」）就算錯誤。

---

## 五、隱私

### 5.1 App 隱私標籤：七項 Linked Yes（本機已改，ASC 未由本輪推送）

**技術結論（2026-09-28）**：CloudKit userRecordName 是帳號層級識別碼；`FamilyMember` 的 recordName、memberId、familyCode 與 dataJSON，以及 `FamilySync.extRosterJSON`，可把帳號與家庭資料連結。收集前沒有移除識別碼或切斷這些關聯；canonicalize／hash 是同步比對，不是匿名化。旅行 CKShare 的家庭、旅程、地點與照片關聯也仍保留，公有 snapshot 的 share URL 與 readWrite 形成開發者可加入並讀取精確座標的路徑。因此 **Name、Other User Content、Photos or Videos、Device ID、Health、User ID、Precise Location 七項均應 Linked Yes／App Functionality／Not Tracking**。日記音訊僅本機與同 Apple ID 私有庫，Audio Data 不另列；限定資料流與 Apple 官方來源見 PRIVACY_POLICY_1.17_DRAFT.md。

依據：`KidHabitTracker/Services/FamilyCloud/FamilyCloudGateway.swift:135-140`（取原始 recordName）；`MemberRecordStore.swift:34`、`:761-780`（記錄名稱與身分、家庭、快照同存）、`:327-346`（排序及 hash 未移除識別碼）；`FamilyRecordExtras.swift:681-710`（名單）；`KidHabitTracker/Services/SnapshotSchema.swift:462-489`（孩子及成長資料）；`KidHabitTracker/Services/TravelShare/TravelShareCodec.swift:250-280`（照片關聯）。Apple 的 identity 包含帳號／裝置，並不要求知道真實姓名，見 [Data linked to the user](https://developer.apple.com/app-store/app-privacy-details/#data-linked-to-the-user)。

**什麼時候做**：使用者已批准原六項並接受定位結論；本機 manifest 已補第七項，主代理依既有授權完成送審前的公開標籤核對／更新。本輪只改本機來源，不操作 ASC。App 隱私標籤不跟版本走，不能把本機候選修正視為公開更新已完成。

**步驟**（ASC 中文介面的字樣以畫面為準，括號是英文介面）：
1. App Store Connect →「App」→ 點點任務 → 左側「一般」（General）底下的「App 隱私權」（App Privacy）。
2. 「資料類型」（Data Types）旁邊的「編輯」（Edit）。
3. 在「識別碼」（Identifiers）底下勾「使用者 ID」（User ID），在「位置」（Location）底下勾「精確位置」（Precise Location）。**原本勾的五種保持勾選**（Device ID、Photos or Videos、Health、Name、Other User Content）→「儲存」（Save）。
4. 回到頁面，逐項檢查／更新全部七项：
   - 用途（How is this data used?）：只勾「App 功能」（App Functionality）→「下一步」（Next）。
   - 「是否與使用者的身分連結？」（Is this data linked to the user's identity?）：上述七項均選「是」（Yes）。舊 No 的理由不符實際資料關聯。
   - 「是否用於追蹤？」（Do you or your third-party partners use user ID for tracking purposes?）：「否」（No）→「儲存」（Save）。
5. 主代理依既有公開發布授權，核對七項答案後按頁面右上「發佈」（Publish）；本輪未執行。
6. 截圖存證；核對產品頁七項均列為與使用者連結、用途 App 功能、不追蹤。

2026-09-28 本機 PrivacyInfo.xcprivacy 已補為七類，全部 Linked Yes／App Functionality／Not Tracking；舊 r2 封裝含六項的紀錄不代表新增定位已進入封裝，**需由主代理重建／驗證，不得以本機來源取代封裝驗證**。本輪未 build、未推送 ASC。

### 5.2 隱私權政策（已授權發布，本輪僅本機修改）

**2026-09-28 待處理門檻**：主 agent 最新唯讀 curl 仍見 Last updated April 14，沒有 Family Sync；原 Children's Privacy 的「不服務 16 歲以下」模板與家長管理兒童資料的實際用途矛盾，必須一併確認並修訂，不能只追加下方四段就結案。此為送審門檻，不阻止 UI 驗收或本機封存候選；政策尚未發布。

**本機替換草稿**：PRIVACY_POLICY_1.17_DRAFT.md（使用者 2026-09-28 已授權發布，英文日期 September 28, 2026；本輪未外部發布）。新政策網址已批准為 https://austinweng.github.io/diandian/privacy/。下方四段保留原擬稿上下文，正式替換以完整 draft 英文區為準；技術查核與發布授權不是法律合規認證。

**舊政策歷史網址**：https://www.privacypolicies.com/live/1362d73e-1319-4a7c-88e8-ca1e6eb9fdb0（privacypolicies.com 產生的英文頁面）；2026-09-25 唯讀記錄為標題 “Privacy Policy for KidHabitTracker”、最後更新 2026-04-14，**沒有提到 iCloud、家庭代碼或同步**。本輪 Settings 常數已改為新網址，ASC URL／網站實際發布由主代理處理，不能把本機修改記為已上線。

**建議放的位置**：“Collecting and Using Your Personal Data” 底下新增一個小標 **Family Sync (iCloud)**，下面四段**一起補**（現行政策連家庭快照都沒寫，只補成員名單那一句會沒有前提；2026-09-25 兩輪獨立驗收的必修）。第三段的第一句就是 Austin 定案要補的「成員名單」那一句。

```
Family sync (iCloud). DotDot Tasks has no server of its own: your family's data stays on your devices and syncs through Apple iCloud. If you are signed in to iCloud and iCloud sync is on (the default), a copy of your family's data is kept in the app's iCloud public database under your family code so that other parents can join. It includes the family's name, children's names, genders, birthdays and growth records (height and weight), tasks, stars and rewards, and a device identifier used for syncing, but not the parent PIN, photos or diaries. Anyone who knows your family code can read this copy, whether or not they are signed in to iCloud, so share the code only with family.

If a parent has started Travel Memories sharing, this copy also contains a link to the shared trips and the app-specific iCloud user ID of the parent who started sharing. The trips and their photos are stored in that parent's iCloud account, and anyone signed in to iCloud who knows your family code can view and edit them.

If other parents or devices join with the family code (two-way sync, version 1.17 and later), the family record also keeps a list of the joined devices, identified by an app-specific iCloud user ID assigned by Apple and the nickname a parent gives each device, together with a summary of items they deleted in the last 30 days (type, title, time and who deleted it). Anyone who knows your family code can read this list. Changes made on a joined device are kept in the same public database until the device that created the family merges them; anyone signed in to iCloud who knows the family code can read them.

Public records and sharing links allow access as described above. The app uses these flows for family synchronization and sharing, with no advertising or cross-app tracking.
```

中文（給 Austin 核對）：**家庭同步（iCloud）。** 點點任務沒有自己的伺服器：你們家的資料存在你們的裝置上，透過 Apple iCloud 同步。有登入 iCloud 而且「iCloud 同步」開著（預設是開的）時，家庭資料的一份副本會以家庭代碼存在 App 的 iCloud 公開資料庫，讓其他家長能加入；內容包括家庭名稱、孩子的名字、性別、生日與成長紀錄（身高體重）、任務、星星與獎勵，以及同步用的裝置識別碼，不含家長 PIN、照片與日記。知道家庭代碼的人，不論有沒有登入 iCloud，都讀得到這份副本，所以代碼請只給家人。
有家長開始共享「旅行回憶」時，這份副本也會帶著共享旅行的連結，以及開始共享那位家長的 iCloud 使用者 ID（只在這個 App 使用）。旅行與照片存在那位家長的 iCloud，登入 iCloud 又知道家庭代碼的人都能看、也能修改。
**其他家長或裝置用家庭代碼加入時（雙向同步，1.17 起），家庭記錄也會保存一份加入裝置的清單，以 Apple 指派、只在這個 App 使用的 iCloud 使用者 ID 與家長替每台裝置取的暱稱表示，**並附上它們最近 30 天刪除項目的摘要（種類、標題、時間與刪除者）；知道家庭代碼的人都讀得到這份清單。加入的裝置做的修改，在建立家庭的那台合併之前也存在同一個公開資料庫，登入 iCloud 又知道家庭代碼的人讀得到。
公有記錄與分享連結具有上述可存取路徑。App 用這些資料流提供家庭同步與共享，沒有廣告或跨 App 追蹤。

**依據**：家庭代碼在建立家庭時就產生（`ProfilePickerView.swift:813`）；「iCloud 同步」預設開（`FamilyMembership.swift:937-941`）；家庭記錄 `_world` Read、成員記錄 `_icloud` Read（規格 §2.4 第 272 行、附錄 B）；快照有家庭名稱與小孩（`SnapshotSchema.swift` 的 `familyName`、`ChildSnap`：名字、性別、生日、成長紀錄，沒有家長的名字），不含 PIN（同檔的 PRIVACY 註解）；同步用的裝置識別碼寫在家庭記錄的 `deviceName` 欄位（`CloudKitSyncService.swift:774`、`:2854`，App 隱私標籤的 Device ID）；旅行共享連結與開始共享那位家長的 iCloud 使用者 ID 在快照裡（`SnapshotSchema.swift:75`、`:78` 的 `travelOwnerRecordName`，1.16 起就有），共享區域拿到連結就能讀寫（`TravelShareGateway.swift:289`），1.16 規格明訂要照實寫（`TRAVEL_SHARE_1.16_SPEC.md:95`）；名單是 `extRosterJSON`（memberId＝userRecordName、暱稱、狀態），刪除摘要是 `extDeletionLogJSON`（最近 30 天由成員發起的刪除：種類、標題、時間、`byMemberId`、`byLabel`，規格 §2.3 第 237 行；`FamilyRecordExtras.swift:735-747`）。

**發布方式（使用者 2026-09-28 已授權）**：主代理以完整 draft 英文政策區發布至 https://austinweng.github.io/diandian/privacy/，確認家庭同步、兒童資料、更新日期與網址，再依流程更新 ASC。**本輪只改本機來源，未發布網站、未推送 ASC，也未執行 dry-run。**

### 5.3 1.17 新增的雲端資料盤點

| 在哪裡 | 內容 | 標籤類別 |
|---|---|---|
| `family-<代碼>`（FamilySync，`_world` Read）新增的 11 個 ext 欄位 | 開關狀態、世代、雜湊、寫入者版本、星星事件 id、全勤暫存、星星三個數字、延遲中的刪除、刪除摘要（含家長取的裝置名稱）、**成員名單（userRecordName、暱稱、狀態）** | 原有類別＋**User ID**（名單） |
| `FamilyMember`（`_world` 無、`_icloud` Read＋Create） | 成員還沒被合併的修改（v4 家庭快照，拿掉旅行四欄）、星星事件、捨棄清單、啟用紀錄、暱稱；合併後縮成極小的 idle 記錄 | 同一種家庭資料的第二份副本（原有類別）；recordName 含 userRecordName |
| `AppConfig`（`_world`／`_icloud` Read、`_creator` Write） | 開關、generation、minBuild、延遲時數 | 不含使用者資料 |

---

## 六、查證表（每一條宣稱都對得到程式碼、字串或測試；行號為 build 4＝5bff3e2）

| 宣稱 | 證據 |
|---|---|
| 不同 Apple ID 的裝置上交的任務，建立家庭的手機收得到、核准後星星回到孩子那台（朋友的問題修好了） | 成員匯出含任務實例與 submitted（`CloudKitSyncService.swift:1301-1303`、`:1404-1412`）；建立者合併成員記錄、套用星星事件後發布（計畫 §1.2 逐步追程式）；端到端測試 `TwoAppleIDFriendScenarioTests` 正向主線（iPad 提交 → 建立者待審核 → 核准 → canonical 與 iPad 星星一致）；實機：雙機實測段 9B |
| 第一次要在加入的那台進「家長管理」、在建立家庭的手機按「允許」＋PIN | `ParentTabView.swift:117-151`（家長區自動跳出 §6）；`FamilyMembersView.swift:178`、`:202`、`:416`（核准卡、「允許」、PIN 字樣） |
| 建立家庭那支手機的「總覽」上方有「想同步修改」的提示 | `DashboardView.swift:629-645`（「「%@」想同步修改」「有 %lld 台裝置想同步修改」，只在建立者路線）；xcstrings：“%@” wants to sync changes／「%@」が変更の同期を求めています |
| 加入的那台第一次開始時列出單向期間的修改、不補送、移除前自動備份 | `MemberActivationFlow.swift:446`（先備份，沒寫成功就中止）、`:452-458`（canonical 全勝）；畫面開頭字樣「…1.17 不會補送這些修改：開始雙向同步後，這台會改成和家庭的共同資料一致，下面這些修改會從這台移除。」 |
| 不是即時、打開或回到 App 才同步 | 規格 §1.4（1.17 不做推播訂閱）；`KidHabitTrackerApp.swift:432-473`（前景、回前景、畫面操作才同步） |
| 其他家長刪的東西在「最近刪除（30 天）」復原；刪小孩延後一天 | 規格 §5.3、§5.4；延遲時數＝appconfig-v1 的 heldChildDeletionHours（送審時 24） |
| 沒更新的裝置傳不回來；1.16 之前的版本可能硬刪 | 低於 minBuild 或 1.16 走單向（`AppConfigSwitch.swift:143-147`；規格 §8）；1.13 串聯硬刪見規格 §5.5 |
| 隱私句：還沒合併的修改存在公開資料庫，知道代碼又登入 iCloud 的人讀得到 | `FamilySyncPrivacyView.swift:20-24`（App 內同一句）；FamilyMember 權限 `_icloud` Read（規格 §2.4）；寫法照 1.16 What's New 的隱私句（`WHATS_NEW_1.16.md:29`、`:62`、`:95`） |
| 風格段（四種、預設手繪塗鴉、各自設定） | 上一版文件第六節的查證（`git show 5bff3e2:APPSTORE_COPY_1.17.md`），這一版逐字沿用 |
| 按鈕與頁面名稱 | xcstrings：家長管理＝Parent Zone／ほごしゃメニュー；總覽＝Overview／ホーム；設定＝Settings／設定；家長帳號共享＝Family Sharing／保護者アカウント共有；家庭成員＝Family Members／家族のメンバー；允許＝Allow／許可する；最近刪除（30 天）＝Recently Deleted (30 days)／最近削除した項目（30 日） |

---

## 七、字數統計（python `len()`；UTF-16 同數）

| 欄位 | zh-Hant | en-US | ja | 上限 |
|---|---|---|---|---|
| whatsNew（送審版） | 1,153（CRLF 1,176） | 3,318（CRLF 3,341） | 1,620（CRLF 1,643） | 4,000 |
| promotionalText | 100 | 159 | 117 | 170 |
| description（完整新版） | 1,379（CRLF 1,427） | 3,581（CRLF 3,629） | 1,733（CRLF 1,781） | 4,000 |
| reviewNotes（英文貼上版） | — | 3,951（CRLF 3,986） | — | 4,000 |

上一版的數字（作廢）：whatsNew 版本 A 275／725／374、推廣文字 102／168／112、描述 1,336／3,422／1,658、審核備註 B 版 3,955。

---

## 八、商店截圖

**2026-09-28：iPad 商店素材更新待驗，尚未上傳。** Fresh 素材驗收發現自訂 bar 遮住旅行固定摘要與總覽底部文字；主 agent 已改實際預留底欄高度，待新 build/render 與 r3 驗收。DEBUG 慶祝 fixture 的 allcomplete 與背景 2/6 亦待修正重截。送出前須核對三語、尺寸、內容與最終 iPad UI，再選定 `--shots-dir`，不得沿用有遮擋／fixture 不一致的圖或自動沿用舊目錄。

歷史：Austin 2026-09-25 原定沿用現有 60 張（三語 × iPhone 6.9 吋／iPad 13 吋 × 10 張，小孩畫面糖果貼紙、家長畫面清爽繪本，`~/DianDianTest117/shots117/final/`）。保留作素材基準，非最終 iPad 素材已通過的證據。

---

## 歷史決定（Austin 2026-09-26；Linked No 已被 9/28 技術查核否定）

- 9/26 曾決定 User ID 選「否」，理由是 CloudKit 代號無法對應真實姓名／Apple ID，並與原五項 No 保持一致。**僅保留歷史，不可作操作指示**：9/28 查核確認 account/device identity 及家庭資料關聯未在收集前去識別，原六項應 Linked Yes，另補 Precise Location 為七項（5.1）。使用者已批准原六項並接受定位結論；本輪沒有推送 ASC。
