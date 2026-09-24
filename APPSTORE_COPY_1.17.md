# 1.17.0 App Store 文案（三語，提案）

> 建立於 2026-09-23。純文件工作，**本文件只是提案，沒有寫入 ASC**，也沒有動任何原始碼。
> 參考來源（唯讀）：分支 `claude/1.17-ui25` 當時的內容（等於主線 `9abeaf8`，含 PR3–PR7）的
> `APPSTORE_COPY_1.16.md`、`APPSTORE_REVIEW_NOTES.md`、`SUBMISSION.md`、`SYNC_1.17_SPEC.md`、
> `DESIGN_1.17_STYLES.md`、`KidHabitTracker/Resources/Localizable.xcstrings`。
> 格式、字數上限與過去用語沿用 1.16 版本（`APPSTORE_COPY_1.16.md`）。按鈕名稱已逐一對照
> `Localizable.xcstrings` 的實際字串（見第六節查證表），不是憑印象翻的。
> **2026-09-24 更新**：對照最終程式（c1b54cb 與第三輪修正 0f09c2f）只修
> 過時的敘述：下面的 PR7 警語、第五節「送審前請留意的兩點」（都已解決）、第六節查證表的行號、
> 第八節回報摘要。三語文案、審核備註英文本文與字數都沒有動。
> **2026-09-25 更新（Austin 2026-09-24 定案：1.16 的「手繪塗鴉」加回來當第四種風格）**：家長四選一（手繪塗鴉、
> 糖果貼紙、清爽繪本、經典簡約）、小孩三選一（前三種）；所有人預設手繪塗鴉（升級與全新安裝都是，不做升級偵測），
> 1.16 選過經典簡約的家長升級後維持經典簡約。這次改了：第零節第 3、4 點；第一節開頭加 B 路線的註、版本 A 三語（版本 B
> 只更新合計字數）；第二節推廣文字三語；第三節描述三語的新句（和本機實測資料夾 `~/DianDianTest117/asc117/DESCRIPTION_1.17_draft.md`
> 的定稿一致）；第四節加註、引言「雙風格」改「介面風格」，英文草稿只改 LOOK & FEEL 兩行（字數標題跟著改）；第六節查證表（風格三列、新增升級一列、雙向同步那一列加註）；第七節字數；
> 第八節；新增第九節商店截圖兩案。
> 風格名稱逐字取自 `Localizable.xcstrings`：手繪塗鴉 Doodle／らくがき風、糖果貼紙 Candy Stickers／キャンディシール、
> 清爽繪本 Storybook／すっきり絵本、經典簡約 Classic／クラシック。程式行號以分支 `claude/1.17-doodle` 的 30cb237 為準。

> **（2026-09-24 更新，原本的「PR7 FAIL」警語已過時）** 當時 `claude/1.17-ui25`（9abeaf8）的 PR7 驗收是 FAIL，
> 列了 6 條必修（成員暱稱沒有設定入口、§6 檢視畫面不會自動跳出來、提示字串沒接畫面、「關於家庭同步
> 資料」頁的「離線時會重試」與實作不符等）。這些已在 ee5f005「1.17 PR7 驗收必修修正輪：暱稱／備份入口／
> §6 自動跳出／提示接線…」修完，之後 adf211e、c1b54cb 與第三輪修正 0f09c2f 又補了實測前必修（覆寫接線、裝置
> 名稱、扣退配對、重開防護等）。這些都只在**遠端開關打開後**才會被使用者遇到，開關預設關閉時畫面完全
> 到不了，所以不影響這次送審；本文件對外的宣稱（審核備註）不受這些修正影響。

## 零、這次要 Austin 決定的事

1. **What's New 要不要提「雙向同步準備中」**——第一節給了 A（完全不提）與 B（準確的「準備中」措辭）
   兩個完整三語版本，取捨說明見該節結尾。**本文件預設收錄 A 案**（推廣文字與描述固定不提，理由見
   第一節）。
2. **隱私標籤結論：1.17 不需要新增資料類型／類別**，5 種既有類型（Device ID、Photos or Videos、
   Health、Name、Other User Content）都還蓋得住新增的雲端欄位，維持「不與你連結」「App 功能」
   「非追蹤」。第五節原本請上架前留意的兩點，已在後續提交解決（2026-09-24 更新，見第五節）。
3. **描述（Description）只有一段要改**：【家長這邊】的介面風格那一行，從「兩種」改「四種」（2026-09-25：原本提案
   是「三種」，手繪塗鴉加回來後改四種）。
4. **商店截圖要不要改回手繪塗鴉：Austin 還沒決定。** 現有 60 張是小孩糖果貼紙、家長清爽繪本；第九節把「沿用新風格
   截圖」和「改拍手繪塗鴉截圖」兩案的利弊並列，本文件不替 Austin 選。

---

## 一、What's New（此版本的新功能，上限 4,000 字元）

雙向同步的遠端開關（`memberSyncEnabled`）**預設關閉，要等 1.17 上架後才由 Austin 用 CloudKit
Console 開發者模式手動打開**（SYNC_1.17_SPEC.md §0 決策 5、§7.1）。也就是說，送審當下、以及一般
使用者剛更新到 1.17 的當下，這個功能在畫面上完全不存在（第六節查證表有程式碼證據）。這帶出一個文案問題：
What's New 要不要提它。以下給兩個版本。（2026-09-25 註：審核備註改走 B 路線之後，「上架後就打開」這個計畫已經改掉——
1.17 上架期間開關一律是關的，要等下一版以開啟狀態送審通過才對 App Store 使用者打開，見 SUBMISSION.md 1.17.0 節與
SYNC_1.17_SPEC.md §13。這段是當時的寫法，不影響下面兩個版本的比較。）

### 版本 A：完全不提（本文件預設採用）

**zh-Hant（繁體中文，主要語言）　275 字元**

```
新增兩種畫面風格：「糖果貼紙」和「清爽繪本」，想換就換

介面風格
- 原本的「手繪塗鴉」照舊是預設畫面，更新後不用重新設定
- 孩子在「我的」頁可以改選「糖果貼紙」（繽紛貼紙風）或「清爽繪本」（柔和筆觸風），想換回「手繪塗鴉」也隨時可以
- 家長在設定的「外觀」一樣有這三種，另外還能選「經典簡約」，共四種
- 每個人各自選、只改變自己看到的畫面：你選的風格不會影響其他家人，任務、星星、獎勵等共用資料都不受影響，隨時可以換

也包含：
- 「誰在使用？」選人畫面：家裡有 3 個以上小孩時，卡片改成自動換行、置中排列，不會再被擠壓變形或看不到內容
```

**en-US（English）　725 字元**

```
Two new looks: Candy Stickers and Storybook, and kids can pick their own

Look & Feel
- Doodle, the hand-drawn look you already know, stays the default, so there's nothing to set up after updating
- On the "Me" page, kids can switch to Candy Stickers (bright, sticker-covered) or Storybook (soft, clean linework), or go back to Doodle anytime
- Parents get the same three under Settings > Appearance, plus Classic: four in all
- Everyone chooses for themselves: your style only changes your own screen, shared tasks, stars and rewards are unaffected, and you can switch anytime

Also in this release:
- The "Who's playing?" picker: with 3 or more kids, cards now wrap onto centered rows instead of getting squeezed or cut off
```

**ja（日本語）　374 字元**

```
新しいデザインが2つ登場：「キャンディシール」と「すっきり絵本」

見た目のスタイル
- おなじみの「らくがき風」はこれまでどおり標準のデザインです。アップデート後に設定し直す必要はありません
- お子さんは「わたし」ページで「キャンディシール」（にぎやかなシール風）か「すっきり絵本」（やさしい線画風）に切り替えられます。「らくがき風」にもいつでも戻せます
- 保護者は設定の「外観」で同じ3つに加えて「クラシック」も選べます（4つから選択）
- 選ぶのはひとりずつ。自分の画面だけが変わり、タスクやほし、ごほうびなど共有データには影響しません。いつでも変更できます

このバージョンには次も含まれます：
- 「だれがつかう？」画面：お子さんが3人以上いる家庭でも、カードが自動で折り返して中央にそろい、つぶれたり見えなくなったりしなくなりました
```

### 版本 B：準確的「準備中」措辭（在版本 A 尾端加一段）

在版本 A 的「也包含」段落之後，各語言再加一段：

**zh-Hant　（下面 93 字元，接在版本 A 之後、中間空一行，合計 370 字元）**

```
雙向同步，準備中
- 我們正在為「家長之間的雙向同步」做準備：未來不論用哪個 Apple ID 加入家庭，家長都能一起新增與修改家庭資料。這項功能還在測試、尚未開放，準備好後會再另行通知
```

**en-US　（下面 238 字元，接在版本 A 之後、中間空一行，合計 965 字元）**

```
Getting ready: two-way sync between parents
- We're laying the groundwork so parents who join with any Apple ID can add and edit shared family data together. It's still in testing and not turned on yet - we'll let you know when it's ready
```

**ja　（下面 107 字元，接在版本 A 之後、中間空一行，合計 483 字元）**

```
準備中：保護者どうしの双方向同期
- どのApple IDで参加した保護者も、いっしょに家族のデータを追加・編集できる双方向同期の準備を進めています。まだテスト中でご利用いただけません。準備ができたらお知らせします
```

### 取捨說明

| | 版本 A（不提） | 版本 B（「準備中」） |
|---|---|---|
| 準確性 | 不會錯，因為完全沒講 | 用詞已經很保守（「準備」「測試中」「尚未開放」），沒有宣稱現在能用，也不算錯 |
| 對使用者的效果 | 使用者不會期待、也不會來問「兩個家長同步在哪」 | 有心理準備，之後真的打開時比較不會覺得「怎麼突然多一個大功能」；但也可能有人現在就想找、找不到而來問 |
| **對送審的影響（這是主要考量）** | 審核員不會被引導去找任何跟同步有關的東西 | 審核員讀 What's New 後，理論上可能會想在畫面上找「雙向同步」相關的入口；雖然照第六節查證表的證據，開關關閉時這些入口**一行程式碼都不會執行**（`SettingsView.swift:1094-1107` 的註解直接寫「這一列一行都不長」；行號為最終程式），真的去找也找不到東西，但這等於主動邀請審核員做這件事，而不是被動 |
| Guideline 2.3.1（禁止隱藏／休眠功能） | 沒有主動提到，降低被聯想的機率 | 文字本身沒有違規（沒有宣稱可用），但既然功能是靠**遠端開關**在上架後才開，越不強調它的存在，審核當下的風險越低；真正需要對審核員交代「這是什麼、為什麼現在看不到」的地方是第四節的審核備註，不是 What's New |
| 一致性 | 推廣文字、描述也都不提，三處口徑一致 | 只有 What's New 提，推廣文字與描述沒提，三處口徑不一致，可能顯得像是「偷偷加一句」 |

**建議：送審用版本 A。** 理由主要是最後兩列——遠端開關這件事本來就應該在審核備註裡對審核員交代清楚
（第四節已經寫了），沒有必要再讓 What's New 這種給一般使用者、審核員也會看到的文字去主動提示「這裡
有東西在準備」，徒增被多看一眼的機會，換不到什麼使用者利益（功能還沒開放，說了使用者也用不到）。
版本 B 留著是給 Austin 萬一想先幫「兩位家長」這個使用情境做心理建設時的備案，例如未來的推廣文字或
App 內公告可以再用。

---

## 二、推廣文字（Promotional Text，上限 170 字元，可隨時改、不需審核）

三語都不提雙向同步，理由同上（推廣文字比 What's New 更顯眼，更沒有必要主動提示還沒開放的功能）。

**zh-Hant　102 字元**

```
新增兩種畫面風格：孩子在「我的」頁可以把預設的「手繪塗鴉」換成「糖果貼紙」或「清爽繪本」，家長還能選「經典簡約」，每人各自設定、互不影響。家裡小孩多也不擠：「誰在使用？」選人畫面重新排版，卡片不再被擠壓。
```

**en-US　168 字元**

```
New: Candy Stickers and Storybook join Doodle; parents can add Classic too. Each choice only changes your own screen. Plus a tidier "Who's playing?" picker for 3+ kids.
```

**ja　112 字元**

```
新デザイン2種：お子さんは標準の「らくがき風」から「キャンディシール」「すっきり絵本」に切り替え可、保護者は「クラシック」も選べます。自分の画面だけ変わります。「だれがつかう？」画面もお子さんが3人以上で見やすくなりました。
```

---

## 三、描述（Description，上限 4,000 字元）要改的段落（只列 diff）

只有【家長這邊】清單裡「介面風格」那一行要改，其餘段落不動（2026-09-25 改成四種風格；新句和本機實測資料夾
`~/DianDianTest117/asc117/DESCRIPTION_1.17_draft.md` 的定稿逐字相同：en 用「. 」分句、ja 用「子ども」，都是照
現行描述的寫法，理由見該稿附註）。雙向同步不提（原因同第一節：功能還沒
開放，描述是常態性文字，不該描述使用者現在用不到的東西）；「誰在使用？」排版修正是 bug fix，也不
放進以功能為主的描述。

### zh-Hant

```diff
- 兩種介面風格：手繪塗鴉或經典簡約
+ 四種介面風格：孩子選「手繪塗鴉」（預設）、「糖果貼紙」或「清爽繪本」，家長還可以選「經典簡約」，每人各自設定
```

行變更 +38 字元；描述總字數 1,298 → **1,336 / 4,000**。

### en-US

```diff
- Two interface styles: playful hand-drawn doodle, or clean classic
+ Four interface styles: kids pick Doodle (the default), Candy Stickers or Storybook, and parents can also choose Classic. Everyone sets their own
```

行變更 +79 字元；描述總字數 3,343 → **3,422 / 4,000**。

### ja

```diff
- 手描き風／クラシックの2つのデザイン
+ 4つのデザイン：子どもは「らくがき風」（標準）・「キャンディシール」・「すっきり絵本」から選べ、保護者は「クラシック」も選べます（それぞれ個別に設定）
```

行變更 +57 字元；描述總字數 1,601 → **1,658 / 4,000**。

三語改完都還在 4000 字元上限之內，有充分餘裕，不需要砍別的段落。

---

## 四、審核備註（App Review Information → Notes，英文為主，上限 4,000 字元）

> **2026-09-25**：送審用的審核備註是 B 路線的定稿候選（本機實測資料夾 `~/DianDianTest117/asc117/REVIEW_NOTES_1.17_B.md`，
> 中文對照 `REVIEW_NOTES_1.17_B_zh.md`），本節是 2026-09-23 的草稿，保留作紀錄。手繪塗鴉加回來之後只把下面
> LOOK & FEEL 兩行改成四種風格（手繪塗鴉是預設），字數跟著更新；英文其他段落沒動（下面引言的「雙風格」順手改成「介面風格」）。

沿用 `APPSTORE_REVIEW_NOTES.md`「ASC 貼上版」的結構與語氣，把 1.17 的兩件事（介面風格、選人排版
修正）加進去、把「雙向同步」整段用一個獨立小節主動向審核員交代**為什麼看不到、看不到是不是正常**。
既有的旅行回憶／語音日記／其他流程段落做了精簡（這兩個功能已經審過兩次，不需要每次都給完整步驟），
空間讓給新內容。

**English（3,838 字元，UTF-16 同碼，上限 4,000；2026-09-25 前是 3,805）**

```
DotDot Tasks is a family chore and star-reward app with no account system and no server of ours: data stays on the device and in CloudKit (see ICLOUD). No demo account is needed. No ads, analytics, tracking or third-party SDKs.

Builds on 1.14-1.16 (prior review notes); this version's changes are below.

SETUP
1. First launch: "Create a Family" > enter a child's name > "Get Started". If signed in to iCloud, "Loading your data from iCloud…" may show first (tap "Don't Wait, Start Now" to skip).
2. Tap "Parent Zone" > PIN 0000 (default, shown on screen). 3 wrong PINs trigger a short cooldown, never a permanent lock.

LOOK & FEEL (1.17, new)
- Child "Me" tab > "Look & Feel": "Doodle" (default), "Candy Stickers" or "Storybook", effective immediately for that child only.
- Parent Settings > "Appearance": "Doodle" (default), "Candy Stickers", "Storybook", or "Classic". Each parent's device keeps its own choice.

WHO'S PLAYING PICKER (1.17)
Layout fix only: with 3+ children, profile cards wrap onto centered rows instead of being squeezed. No behavior change.

TWO-WAY FAMILY SYNC (1.17, backend only - OFF in this build, flagging proactively)
This build adds backend groundwork so two parents (any Apple ID) can both edit shared family data, gated by a server-side flag we alone control (a read-only CloudKit config record; only our developer account can write it). The flag ships OFF. Every screen or control it would add - a "Family Members" row, approval cards, a "Recently Deleted" row, a review screen - is rendered only when the flag reads on, so none of it exists in this build's UI; we verified this by pixel-diffing Overview and Settings against the prior release with the flag off. Today's one-way behavior (a joined parent's changes stay on their own device) is unchanged; only the Settings footer wording describing it was corrected. We plan to turn the flag on for our own family first, then more broadly in a later build that we will submit separately for review once satisfied. Turning it on needs no new binary, but nothing reviewable is enabled by it now - we're disclosing the mechanism so it isn't mistaken for an undisclosed feature.

TRAVEL MEMORIES (1.15) - one device, one Apple ID
Parent Zone > Overview > "Travel Memories" > "Add Trip" > "Add Photos" (system PhotosPicker; no photo library or location permission). Places come from photo GPS; photos without it (e.g. Simulator photos) prompt "Pick a Place Manually" > search or tap the map > "Use This Location". A trip needs one place before "Save".

SHARING TRAVEL MEMORIES (1.16) - optional, needs 2 Apple IDs
Settings > iCloud Sync > "Share Travel Memories with Family" (off until "Start sharing" is tapped; one device works fully without it). Data lives in the CKShare zone of the parent who started sharing; we never access it.

VOICE DIARY (1.11)
Child "Diary" tab > "Talk about my day" > speak > "Tap when you're done" > "Put it in my diary". Recognition is on-device only; mic/speech permissions are requested on first use only.

OTHER FLOWS
Child: "Today" submits tasks; "Rewards" requests a reward. Parent: "Review" approves; Overview has "Growth Tracking" and "Promises". Notifications are requested on first parent-area visit or when "Daily Task Reminder" is turned on, never at launch.

ICLOUD
Data syncs via the user's private CloudKit database. The Family Code keeps a snapshot (no PIN, no photos) in the app's public database so a second parent can join.

PERMISSIONS (none new)
Microphone and speech recognition (voice diary), notifications. No location, photo library or camera.

DATA DELETION (5.1.1(v))
Creator's device: Settings > About & Privacy > "Delete Entire Family" (PIN + family code). Joined parents: "Leave Family and Clear This Device". Other devices show "This Family Was Deleted" and clear nothing without the parent PIN.
```

**為什麼特別寫「TWO-WAY FAMILY SYNC」這一段（而不是乾脆也不提）：** 審核備註和 What's New 的判斷
不一樣。What's New 是給一般使用者看的行銷文字，沒有必要主動提示未開放的功能；但審核備註是給審核員
的技術說明，目的是讓對方在測試時不會對「這個 build 好像有 CloudKit 相關的新程式碼／字串，但畫面上
什麼都沒有」感到困惑或起疑。Guideline 2.3.1 明講不可以有「hidden, dormant, or undocumented
features」，而遠端開關本身正是那種「這次沒東西可審、但之後會靠伺服器端開關生效」的機制——**主動
講清楚它是什麼、目前是關的、為什麼審核員看不到、以及我們之後打算怎麼分階段打開**，是把它從「審核員
自己發現、可能誤判成刻意隱藏」變成「開發者已經主動揭露」，這正是這類機制最安全的處理方式。

---

## 五、隱私標籤檢查

### 1.16 現況（2026-09-19 12:3x 已發布，來源：`APPSTORE_REVIEW_NOTES.md`、記憶）

5 種資料，全部 **Not Linked to You**、**Used for App Functionality**、非追蹤：

| Apple 分類 | 資料類型 | 對應程式碼 |
|---|---|---|
| Identifiers | Device ID | `syncDeviceId`（`identifierForVendor` 衍生值），寫進 family record／tombstone 的 `deviceName` 欄位 |
| User Content | Photos or Videos | 旅行照片、頭像、任務佐證照片、日記照片等 |
| User Content | Other User Content | 任務、獎勵、約定等一般文字/結構化資料 |
| Health & Fitness | Health | 小孩生日、成長紀錄（身高體重），在公開庫的家庭快照裡 |
| Contact Info | Name | 家長名稱、小孩名字 |

### 1.17 新增的雲端欄位盤點

**`family-<code>`（FamilySync，`_world`＝Read，權限不變）新增的欄位**（SYNC_1.17_SPEC.md §2.3）：

| 欄位 | 內容 | 落在哪個既有類別 |
|---|---|---|
| `extSyncState`／`extEpoch`／`extDataHash`／`extWriter` | 同步狀態、世代 UUID、雜湊、`"<版本>(<build>)\|<裝置識別碼>"` | Identifiers → Device ID（`extWriter` 含裝置識別碼，其餘是不涉及個人的狀態值） |
| `extAppliedStarEvents`／`extDecidedStarEvents`／`extDailyBonus`／`extStarsWritten` | 星星事件 id、已決定集合、全勤暫存、每個小孩的星星三個數字 | User Content → Other User Content（星星/積分本來就算一般 App 內容，非新類別） |
| `extRosterJSON` | 成員名單：`memberId`（＝userRecordName）、成員自取的 `label` 暱稱、狀態 | Contact Info → Name（`label` 是文字暱稱）＋ Identifiers → Device ID（`memberId`），都已涵蓋 |
| `extDeletionLogJSON` | 刪除摘要：種類、標題、時間、發起成員暱稱（`byLabel`）、**`vaultDeviceName`**（2026-09-24 更新：現在是建立者自己替那台裝置取的名字，沒取就不寫，見下方） | User Content → Other User Content ＋ Name（家長自己填的文字，見下方） |
| `extHeldTombstonesJSON` | 延遲發布中的小孩刪除標記 | 不含新資料，屬既有「小孩」資料的狀態欄位 |

**新 record type `FamilyMember`**（`_world`＝無、`_icloud`＝Read＋Create，比 FamilySync 嚴格）：
`dataJSON` 是成員這台裝置的 v4 家庭快照（拿掉旅行四欄），內容種類與 `family-<code>.dataJSON` 相同
（任務、星星、獎勵、小孩生日與成長紀錄等）；`label` 是成員自己填的暱稱，規格明講「**不自動帶入裝置
名稱或 Apple ID 名稱**」（SYNC_1.17_SPEC.md §2.4）。因為是同一種資料的第二份副本（合併前的暫存），
不是新的資料**類型**。

**新 record type `AppConfig`**（遠端開關本身）：只有 `memberSyncEnabled`、`generation`、`minBuild`
等數字/設定值，不含任何使用者或家庭資料。

### 結論：**不需要新增資料類型／類別**

新增的欄位在「這是什麼種類的資料」這件事上，全部落在現有 5 個已宣告類別之內；用途都還是
App Functionality（同步家庭資料本身），不是分析、不是追蹤，也沒有連到使用者身分做廣告或畫像；
資料流向也維持「只在家庭自己的 iCloud 帳號之間，我們不存取」的既有定位。**現有的 App Privacy
標籤（Not Linked、App Functionality、非追蹤）不需要修改，這次送審不用動 ASC 網頁的隱私問卷。**

### 送審前請 Austin 留意的兩點（不是標籤要改，是程式碼／文案細節）——2026-09-24：兩點都已解決

1. **（已解決）`extDeletionLogJSON.vaultDeviceName` 原本用的是裝置的真實顯示名稱。** adf211e「1.17 實測前必修：A–G 全項修正＋版號 1.17.0 (1)」的 B 項已改。
   原本（`claude/1.17-ui25`，9abeaf8）是 `UIDevice.current.name`，會寫進 `_world`＝Read 的 `family-<code>` 記錄。最終程式
   改成寫**建立者自己在「設定 → 家長帳號共享 → 這台裝置的名稱」替那台裝置取的名字，沒取名就不寫**
   （讀的那一台顯示中性的「另一台家長裝置」）；比照成員暱稱，上限 40 字、不自動帶入裝置名稱或 Apple ID
   名稱，產品碼已不再呼叫 `UIDevice.current.name`（`KidHabitTracker/Services/FamilyCloud/DeletionVault.swift:73-106`、
   `KidHabitTracker/Services/CloudKitSyncService.swift:1524-1532`）。「關於家庭同步資料」頁也改成照實寫
   「刪除紀錄會包含你替存有完整資料的那台裝置取的名字（「這台裝置的名稱」，沒取就不寫）…不會寫入裝置本身的
   名稱或 Apple ID 名稱」（`KidHabitTracker/Views/Parent/FamilySyncPrivacyView.swift:27-29`）。性質上是家長
   自己填的文字，仍落在既有 Name／Other User Content 類別，**隱私標籤結論不變**。
2. **（已解決）App 內「離線時會在下次開啟 App 重試」原本與實作不符。** ee5f005「1.17 PR7 驗收必修修正輪」的必修 2 已修。
   成員記錄的清理佇列現在在 App 冷啟動與每次回前景都會重試，不需要還在家庭裡
   （`KidHabitTracker/App/KidHabitTrackerApp.swift:44-48`、`:459-461`；佇列保留 180 天，
   `KidHabitTracker/Services/FamilyCloud/MemberRecordStore.swift:1038`）；頁面文案也改成
   「離開家庭或清除這台裝置時，會刪除自己留在雲端的同步資料；當下離線刪不掉的，之後每次開啟或回到 App
   都會再試，最多 180 天（需要登入 iCloud）。」（`FamilySyncPrivacyView.swift:32-35`），文案與實作一致。

---

## 六、查證表（每一條宣稱都對得到程式碼或字串）

> 2026-09-25：寫「行號為塗鴉分支 30cb237」的列是新行號；其他列仍是 2026-09-24 最終程式的行號。69c7da0（真機當機修正）
> 把 `SettingsView` 等七個家長畫面拆成 struct 之後，那些列裡 `SettingsView.swift` 的行號已經位移，送審前要對送審的提交重新核對。

| 宣稱 | 證據 |
|---|---|
| 孩子在「我的」頁選「手繪塗鴉」（預設）／「糖果貼紙」／「清爽繪本」，即時生效、只影響自己（2026-09-25 更新） | `Views/Child/MyProfileView.swift:128`（糖果貼紙／清爽繪本的版面）與 `:599`（手繪塗鴉的 1.16 版面）都呼叫 `VisualStyleSwitcher()`，預設選項是 `childChoices`；`Utilities/VisualStyle.swift:24` `enum VisualStyle`、`:33` `childChoices = [.doodle, .candy, .storybook]`；DESIGN_1.17_STYLES.md §4.1 `visualStyle.<ownerID>` 各自存、不進 CloudKit（行號為塗鴉分支 30cb237） |
| 家長在設定「外觀」可選「手繪塗鴉」「糖果貼紙」「清爽繪本」「經典簡約」（2026-09-25 更新） | `Views/Parent/SettingsView.swift:2907-2931`（`SettingsAppearanceSection`，真機當機修正 69c7da0 把原本的 `appearanceSection` 拆成 struct）：`:2918` `VisualStyleSwitcher(choices: VisualStyle.parentChoices…)`、`:2920` 標題「家長畫面風格」、`:2928` section header 字串「外觀」；`Utilities/VisualStyle.swift:35` `parentChoices = [.doodle, .candy, .storybook, .classic]`（行號為塗鴉分支 30cb237） |
| 按鈕/選項名稱「手繪塗鴉」「糖果貼紙」「清爽繪本」「經典簡約」「主題顏色」「外觀」「誰在使用？」 | `Localizable.xcstrings`：`"手繪塗鴉"`→`Doodle`/`らくがき風`（`:12184`，和 1.16 的 `ParentUIStyle` 共用同一個 key）；`"主題顏色"`→`Theme Colors`/`テーマカラー`；`"糖果貼紙"`→`Candy Stickers`/`キャンディシール`；`"清爽繪本"`→`Storybook`/`すっきり絵本`；`"經典簡約"`→`Classic`/`クラシック`；`"外觀"`→`Appearance`/`外観`；`"誰在使用？"`→`Who's playing?`/`だれがつかう？` |
| 每人各自設定、不影響其他家人 | DESIGN_1.17_STYLES.md §4.1：`visualStyle.<ownerID>` 只存本機 UserDefaults，「和 `doodlePalette` 一樣只存本機、不進 CloudKit」 |
| 原本的手繪塗鴉照舊是預設、更新後不用重新設定；1.16 選過經典簡約的家長維持經典簡約（2026-09-25 新增） | `Utilities/VisualStyle.swift:45-47`（`defaultStyle` 每個角色都回 `.doodle`）、`:61-73`（`resolveStored`：家長舊 key `parentUIStyle`＝`classic` → 經典簡約，其餘 → 手繪塗鴉）；`Utilities/DoodleTheme.swift:404-416`（家長第一次讀到時寫回）；DESIGN_1.17_STYLES.md §4.5 升級規則；測試 `VisualStyleTests.testResolveStoredTable`、`testLegacyClassicParentMigratesToClassic`、`testLegacyDoodleParentStaysDoodle`（行號為塗鴉分支 30cb237）。TestFlight 裝過 1.17.0 (1)／(2) 的家長會維持清爽繪本（§4.5 註），不影響 App Store 使用者 |
| 「誰在使用？」3 個以上小孩改成自動換行、置中 | `Views/Launch/ProfilePickerView.swift:51-56` 註解與 `ChildCardGridLayout` struct（`:354` 起，行號為最終程式）；單元測試 `KidHabitTrackerTests/ChildCardGridLayoutTests.swift` |
| 雙向同步遠端開關預設關閉、要上架後才由開發者打開（2026-09-25：B 路線後改成 1.17 期間一律關閉，下一版以開啟狀態送審通過才打開） | SYNC_1.17_SPEC.md §0 決策 5、§7.1：「建立順序：在 1.17 送審之前，由 Austin 用 Console 開發者模式建好這筆記錄…並設 `memberSyncEnabled`＝0」 |
| 開關關閉時「家庭成員」「最近刪除」等入口完全不存在 | `Views/Parent/SettingsView.swift:1094-1098`：`if syncService.creatorRoster != nil { familyMembersRow }`（註解：「開關關閉時 creatorRoster 永遠 nil → 這一列一行都不長」）；「這台裝置的名稱」「這台的暱稱」兩列也只在雙向路線出現（`:1099-1110`）；`if syncService.memberNeedsActivationReview`（`:1113`）；`hasRecentDeletions` 才顯示「最近刪除」列（`:1121`）（行號為最終程式） |
| 開關關閉時的畫面與前一版逐像素相同 | 本機實測資料夾 `~/DianDianTest117/PR7_VERDICT.md`：「開關關閉時的畫面…總覽、設定頁（家庭區、同步區、底部）在 candy 和 classic 都相同；設定頁頂端只有示範小孩排序不同，這是資料雜訊」（驗收通過項） |
| 1.17 不需要新增隱私標籤類別 | SYNC_1.17_SPEC.md §2.3、§2.4 欄位清單；`FamilyMember.label` 規格「不自動帶入裝置名稱或 Apple ID 名稱」；AppConfig 欄位只有設定值 |
| `vaultDeviceName` 寫進 `_world`＝Read 記錄的是什麼（2026-09-24 更新：已不是裝置真實名稱） | 最終程式：建立者自取的「這台裝置的名稱」，沒取就不寫——`Services/FamilyCloud/DeletionVault.swift:73-106`、`Services/CloudKitSyncService.swift:1524-1532`；FamilySync 權限 `_world`＝Read（FAMILY_DELETE_1.16_SPEC.md:29，1.17 未變更）。原本 `claude/1.17-ui25`（9abeaf8）的 `CloudKitSyncService.swift:244` `UIDevice.current.name` 已移除 |
| 「關於家庭同步資料」頁的重試說明與實作一致（2026-09-24 更新：原本不符，ee5f005 已修） | 文案 `Views/Parent/FamilySyncPrivacyView.swift:32-35`；冷啟動與回前景重試 `App/KidHabitTrackerApp.swift:44-48`、`:459-461`；保留 180 天 `Services/FamilyCloud/MemberRecordStore.swift:1038` |

---

## 七、字數統計（python `len()`；本次文案無 emoji／無 astral 字元，UTF-16 code unit 數與 `len()` 相同）

| 欄位 | zh-Hant | en-US | ja | 上限 |
|---|---|---|---|---|
| whatsNew（版本 A） | 275 | 725 | 374 | 4,000 |
| whatsNew（版本 B） | 370 | 965 | 483 | 4,000 |
| promotionalText | 102 | 168 | 112 | 170 |
| description（改動後） | 1,336 | 3,422 | 1,658 | 4,000 |
| reviewNotes（英文，第四節草稿） | — | 3,838 | — | 4,000 |
| reviewNotes（英文，送審用 B 版定稿候選） | — | 3,955（換行以 CRLF 計 3,990） | — | 4,000 |

2026-09-25 以前（三種風格版）的數字：whatsNew 版本 A 243／585／298、版本 B 338／825／407，推廣文字 89／166／103，
描述約 1,325／3,398／1,643，第四節審核備註草稿 3,805。

---

## 八、回報摘要

- **各段字數**（2026-09-25 更新）：見第七節表格；全部在上限之內。餘裕最小的是 en-US 推廣文字（168／170，
  餘 2 字元）與送審用的 B 版審核備註（3,955／4,000，換行以 CRLF 計 3,990，餘 10）；en-US 描述改動後
  3,422／4,000，餘 578 字元。
- **手繪塗鴉加回（2026-09-25）**：What's New、推廣文字、描述都改成「新增兩種風格、原本的手繪塗鴉照舊是預設」的
  口徑：小孩三種、家長四種，風格名稱逐字對照 `Localizable.xcstrings`。商店截圖要不要改回手繪塗鴉還沒決定，
  第九節兩案並列。
- **What's New 兩個版本**：版本 A（完全不提雙向同步）與版本 B（「準備中」的準確措辭），三語都已
  寫在第一節；**本文件建議用版本 A**，主要理由是避免主動引導審核員去找一個當下確實找不到、但
  提了之後對方可能會特別去確認的東西——這件事該對審核員交代的地方是審核備註，不是給一般使用者看
  的 What's New。
- **隱私標籤結論**：**1.17 不需要新增資料類型／類別**，現有 5 種（Device ID、Photos or Videos、
  Health、Name、Other User Content）都涵蓋得住新增的雲端欄位，維持 Not Linked／App
  Functionality／非追蹤，這次送審不用改 ASC 的隱私問卷。原本建議 Austin 在正式打開遠端開關之前
  處理的兩點（`vaultDeviceName` 用裝置真實名稱、「關於家庭同步資料」頁的「會重試」與實作不符），
  **2026-09-24 對照最終程式都已解決**：前者在 adf211e 改成建立者自取的名字、沒取就不寫；後者在
  ee5f005 補上冷啟動與回前景的重試並改寫文案（第五節）。
- **額外發現（2026-09-24 更新）**：當時 `claude/1.17-ui25`（`9abeaf8`）的 PR7 驗收是 FAIL；成員暱稱設定入口、
  §6 檢視畫面自動跳出、提示接線等必修項已在 ee5f005 修完，之後的 adf211e、c1b54cb 與第三輪修正 0f09c2f 又補了
  實測前必修。這些都只在遠端開關打開後才會被使用者遇到，不影響送審本身。

---

## 九、商店截圖：兩案並列（2026-09-25 新增，待 Austin 決定，本文件不選）

**現況**：`asc_push_117.py` 預設上傳的 60 張（三語 × iPhone 6.9 吋／iPad 13 吋 × 10 張）是手繪塗鴉加回之前拍的：
小孩畫面（01 今天、05 語音日記、07 獎勵、09 煙火、10 選人）是糖果貼紙，家長畫面（02、03 旅行、04 成長、06 旅行
共享、08 總覽）是清爽繪本；2026-09-24 凌晨拍完，存在本機實測資料夾 `~/DianDianTest117/shots117/final/`。1.17 定案後
所有人預設手繪塗鴉，所以這批截圖和使用者打開 App 預設看到的畫面不一樣。10 張裡沒有一張畫到畫面風格切換卡。

### 案一：沿用現有的新風格截圖

- **好處**
  - 不用重拍：60 張已經拍好，送審時程不變。
  - 商店頁直接看得到這一版新增的兩種風格，和 What's New「新增兩種畫面風格」呼應。
  - 和上一版（1.16）商店頁的手繪塗鴉截圖看得出差別，老使用者一眼知道有新樣子。
- **壞處**
  - 新下載或從 1.16 更新的使用者，預設看到的是手繪塗鴉，要自己到「我的」頁或設定 → 外觀切換，才會看到截圖的
    樣子，可能覺得截圖和 App 對不上。
  - 截圖畫的是 App 裡選得到、但不是預設的畫面；審核員打開 App 看到的也是手繪塗鴉，要靠審核備註 LOOK & FEEL
    那段（已寫「Doodle (default)」與切換路徑）對上。
  - 商店頁看不到手繪塗鴉，偏好原本樣子的使用者從截圖看不出它還在、而且還是預設。

### 案二：改拍手繪塗鴉截圖

- **好處**
  - 截圖就是打開 App 預設看到的畫面，新使用者的期待和實際一致，不需要靠審核備註解釋。
  - 和上一版商店頁同一種風格，老使用者更新後看到的和商店頁一樣。
- **壞處**
  - 要重拍、重合成、重新驗收 60 張（同一套取景與示範資料，拍攝用 DEBUG 掛鉤 `-screenshotVisualStyle=doodle`），
    送審要往後排。
  - 商店頁看不到 1.17 新增的兩種風格：What's New 說「新增兩種畫面風格」，截圖卻和 1.16 幾乎一樣。
  - 如果想省下重拍、直接沿用 1.16 上架的截圖，要逐張核對和 1.17 的畫面是否一致；已知 iPad 07「遊樂園一日遊」
    的獎勵圖示在 1.16 截圖是空白圓（1.17 已改成備用圖示）。

不論選哪一案，推素材時用 `asc_push_117.py` 的 `--shots-dir` 指到那一組截圖；決定之前不要推截圖。
