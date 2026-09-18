# 1.16.0 App Store 文案（三語，送審時直接貼）

> 建立於 2026-09-19。對應 ASC 版本記錄 id `7d4c8458-3127-4f0a-8449-baa89de79dcc`（目前名為 1.14.0，送審前改名 1.16.0）。
> 這份是人讀版；機讀版（合成截圖與寫 ASC 用）在 session scratchpad `mkt/copy_1.16.json`，兩者由同一份原稿產生，文字一字不差。
> **本文件只是提案，沒有寫入 ASC**。name 與 subtitle 不改（排名依賴），關鍵字依第五節替換。
>
> 主軸：Austin 要求「更新及行銷要強調旅行札記、成長記錄、語音日記等附加功能」。行銷文字一律用 App 內的功能名稱，才會和截圖畫面一致：
> 旅行回憶（en Travel Memories／ja 旅の思い出）、成長紀錄（en **Growth Tracking**／ja 成長記録）、語音日記（en Voice Diary／ja 音声日記）。
> 註：App 內 en 的「成長紀錄」字串是 `Growth Tracking`（Localizable.xcstrings），不是 `Growth`，文案照 App 內字串寫。

## 零、這一版文案改了什麼（摘要）

- 2026-09-19 驗證後修正（視覺 QA＋文案 QA）：旅行回憶第一條改成「新增一趟旅行、選照片，App 整理出這趟去過的地點」（App 不會自動分出多趟旅行）；拿掉 en／ja 的 Made for kids／〜歳のお子さま向け 與 FOR KIDS／こども向け 小標（Guideline 2.3.8，App 不在 Kids 類別）；隱私段改成如實說明家庭快照存在 App 的 iCloud 公開資料庫、PIN 以雜湊保存；What's New 的共享隱私句改回 SPEC §七 的限制寫法（拿到代碼的人就看得到）、iOS 27 改「支援」；截圖 04／05／10 標題調整（見第一節差異清單）。
- 截圖從 7 張擴成 10 張：新增旅行回憶三張（02 世界地圖、03 地點卡、06 全家共享說明卡，都加「新功能」標籤）；06 用 intro、09 用煙火（理由見第一節）。
- 描述前三行改成三行短句，折疊前就看得到「任務→星星→獎勵」與旅行回憶／成長紀錄／語音日記；新增旅行回憶（含全家共享）與成長紀錄兩個獨立段落，接回原本的孩子／家長／隱私段落。
- 推廣文字（線上目前是空的）三語新寫，主打旅行回憶全家共享＋成長紀錄＋語音日記。
- What's New 以 WHATS_NEW_1.16.md 為底，修正英日文示範人名、ja 家族コード、隱私措辭，結尾加一段既有亮點提醒（第四節列出每一處改動）。
- 關鍵字：zh-Hant 實測後發現現有 20 個字幾乎全部撐著前 10 名（含原本以為可刪的零用錢、積分、打卡、體重），所以一個都不刪、只加旅行／成長字（76 → 99 字元）；ja 刪掉和 subtitle 重複的ごほうび、補滿旅行與成長字（48 → 97）；en-US 刪掉 4 個和 name／subtitle 重複的字（chores、stars、tasks、diary）與泛用的 parenting，換成 travel／map／growth／height／chart／tracker（92 → 96）。
- 措辭：隱私承諾一律「我們不會存取」；「收集星星的冒險」改「賺星星的冒險」、en「collect badges」改「earn badges」、ja「バッジあつめ」改「バッジ」，避開收集機制的聯想；沒有任何排行榜或比較語句。

## 一、截圖標題（10 張，順序即 App Store 顯示順序）

上限：zh-Hant 與 ja 每行 ≤ 11 個字（半形英數也以 1 字計，較保守）；en-US 每行 ≤ 22 個字元。badge＝合成時加「新功能／NEW／新機能」小標籤。

| # | slug | variant | badge | zh-Hant | en-US | ja |
|---|---|---|---|---|---|---|
| 01 | `01_today` | — |  | 做完任務賺星星<br>換你們約定的獎勵（7／8） | Do tasks, earn stars<br>Rewards you agreed on（20／21） | おてつだいでほしゲット<br>約束のごほうびと交換（11／10） |
| 02 | `02_travel_map` | — | 是 | 全家的旅行回憶<br>照片自動貼上地圖（7／8） | Family Travel Memories<br>Photos map themselves（22／21） | 家族の旅の思い出<br>写真が地図のシールに（8／10） |
| 03 | `03_travel_place` | — | 是 | 每個地方蓋回憶章<br>記下孩子那時幾歲（8／8） | A stamp for each place<br>And how old they were（22／21） | 思い出スタンプを押して<br>そのときの年齢も残す（11／10） |
| 04 | `04_growth` | — |  | WHO 生長曲線<br>看見孩子一點一點長大（8／10） | WHO growth curves<br>Watch them grow up（17／18） | WHO成長曲線で<br>子どもの成長を見守る（8／10） |
| 05 | `05_voice_diary` | — |  | 不會打字<br>用說的也能寫日記（4／8） | Can't type yet?<br>Keep a diary by voice（15／21） | まだ字が書けなくても<br>声でにっきが書ける（10／9） |
| 06 | `06_travel_share` | intro | 是 | 旅行回憶全家共享<br>兩位家長一起整理（8／8） | Share Travel Memories<br>Both parents, one map（21／21） | 旅の思い出を家族で共有<br>ふたりの端末で同期（11／9） |
| 07 | `07_rewards` | — |  | 星星換獎勵<br>孩子自己更有動力（5／8） | Stars become rewards<br>Kids stay motivated（20／19） | ほしをごほうびに<br>子どものやる気がつづく（8／11） |
| 08 | `08_parent` | — |  | 指派與審核<br>爸媽這邊一手掌握（5／8） | Assign and approve<br>All in one dashboard（18／20） | タスクの指定と承認<br>保護者がまとめて管理（9／10） |
| 09 | `09_extra` | celebration |  | 全部完成<br>放煙火慶祝！（4／6） | All tasks done<br>Time for fireworks!（14／19） | ぜんぶできたら<br>花火でお祝い！（7／7） |
| 10 | `10_picker` | — |  | 不用註冊・沒有廣告<br>我們不會存取資料（9／8） | No sign-up. No ads.<br>We never access data（19／20） | 登録不要・広告なし<br>データへのアクセスなし（9／11） |

括號內是每行字數。01／04／05／07／08／09／10 沿用 1.12 的標題（相同，或只為符合新的字數上限而縮短，見下方差異清單）；旅行三張（02／03／06）是新寫的。

**variant 選擇**

- `06_travel_share` 用 **intro**：說明卡的大標就是「旅行回憶全家共享」，卡片內文直接寫出「存在建立共享那位家長的 iCloud、只與相同家庭代碼的家長共享、我們不會存取」——一張圖同時講清楚功能與隱私承諾。syncing 只是在 02 同一張地圖上方多一顆「第 k／n 張」小膠囊，縮圖下看不出差別，會變成 02 的重複畫面。
- `09_extra` 用 **celebration**：10 張裡旅行已佔 02／03／06 三張；trip（旅程詳情）再加一張就是 4／10 都在講同一個家長端附加功能，而且畫面內容（地點卡、年齡膠囊、照片）與 03 高度重疊，底部還有紅色「刪除這趟旅行」按鈕。煙火是孩子端的情緒高點、也是「任務→星星→獎勵」核心循環的收尾，放在 07 獎勵商店、08 家長管理台之後剛好把核心循環講完整。

**與 1.12 標題的差異**（只列有改的）

- 01 en 第二行「Trade for rewards you agreed on」（31 字元）→「Rewards you agreed on」（21），符合新的 22 字元上限。
- 01 ja「タスクでほしを集めて／やくそくのごほうびと交換」（第二行 12 字超限）→「おてつだいでほしゲット／約束のごほうびと交換」；順便避開「集め」，並和 subtitle 的「おてつだい」同字。
- 04 zh 第二行「看著孩子照曲線長大」→「看見孩子一點一點長大」、en「See them grow on track」→「Watch them grow up」：「照曲線／on track」暗示偏離曲線就是落後，改成不帶評比的說法（ja 原本就是「子どもの成長を見守る」）。
- 05 ja 第一行「字がうてなくても」→「まだ字が書けなくても」（和 What's New 的「字が書けなくても」一致）。
- 10 第二行「資料只留在你家／Your data stays home／データは家の中だけ」→「我們不會存取資料／We never access data／データへのアクセスなし」：家庭代碼的家庭快照存在 App 的 iCloud 公開資料庫，「只留在你家」不精確；改用隱私鐵則的「我們不會存取」。
- 08 en 第二行「Parents stay on top of it all」（29）→「All in one dashboard」（20，對應 App 內「Parent Dashboard」）。
- 09 en 第二行「Fireworks to celebrate!」（23）→「Time for fireworks!」（19）。
- 10 zh 第一行間隔號改全形「・」（第二行見上）。

## 二、描述（Description，上限 4000 字元）

前三行（商店頁折疊前可見）刻意寫成三行短句：第一行講「任務→星星→獎勵」核心，第二行點名旅行回憶／成長紀錄／語音日記，第三行講無帳號無廣告。之後依序是旅行回憶（含全家共享）、成長紀錄、語音日記各一段，再接原本的孩子／家長／隱私段落。

以 1.13 線上描述為底改寫，保留仍正確的內容；新增或改寫的功能描述都對過程式碼（見第六節查證表）。

### zh-Hant（繁體中文，主要語言）　1298 字元

```
孩子做任務賺星星，換你們約定好的獎勵
還有旅行回憶、成長紀錄、語音日記
不用註冊、沒有廣告，資料用 iCloud 同步、我們不會存取

每天催小孩刷牙、寫作業、收玩具，催到自己心累？點點任務把每天的例行事變成一場賺星星的冒險：孩子完成任務、家長按下通過，星星就入帳，換成你們一起約定好的獎勵。任務之外，也幫你把童年好好收著——去過的地方、長高的曲線、孩子說過的話。

【旅行回憶】全家去過的地方，和孩子那時候的年紀
- 新增一趟旅行、選幾張照片，App 會從照片的拍攝位置找出這趟去過的地方，自動整理成一個個地點
- 淡色世界地圖上，每個去過的地方都是一枚照片貼紙；也可以切到時間軸依序回顧
- 每個地點蓋一枚回憶章，記下地名、日期，以及孩子當時幾歲
- 寫一句話回憶，記下孩子的「第一次」——第一次看鯨鯊、第一次搭飛機
- 沒有位置資訊的照片（截圖、轉傳）可以手動選地點
- 全家共享：另一位家長用家庭代碼加入，旅行、地點與照片透過 iCloud 在兩支手機間同步；照片預設只在 Wi-Fi 下傳輸
- 不需要相簿或定位權限；旅行資料存在這台裝置，開啟共享後存在建立共享那位家長的 iCloud，我們不會存取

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
- 兩種介面風格：手繪塗鴉或經典簡約
- 跨裝置同步，家庭代碼可讓另一位家長一起管理

【隱私優先】
- 不需註冊帳號、沒有廣告、沒有分析追蹤、沒有第三方 SDK
- 沒有我們自己的伺服器：資料存在你家的裝置，透過 Apple iCloud 同步；家庭代碼用的家庭快照（不含 PIN、照片、日記）存在 App 的 iCloud 公開資料庫。我們不會存取這些資料
- 家長 PIN 只以加密雜湊保存，不會傳給另一位家長
- 照片使用系統選擇器，App 不需要相簿存取權限

觸控目標夠大，4 歲的小小孩也能自己操作。支援 iPhone 與 iPad。
```

### en-US（English）　3343 字元

```
Tasks earn stars. Stars earn rewards you agreed on.
Plus: Travel Memories, Growth Tracking, Voice Diary.
No accounts. No ads. Syncs via iCloud, and we never access your data.

DotDot Tasks turns your family's daily routine into a star-earning adventure. Parents assign the tasks, kids check them off, and every approved task earns stars to spend in the family reward shop. Beyond tasks, it keeps the little things of childhood: the places you've been, how they've grown, and what they had to say.

TRAVEL MEMORIES: THE PLACES YOU'VE BEEN, AND HOW OLD THEY WERE
- Start a trip and pick a few photos; the app finds where they were taken and sorts them into places
- Every place becomes a photo sticker on a soft world map, or browse your trips on a timeline
- Each place gets a memory stamp with the place name, the date, and how old each child was
- Add a one-line memory and note your child's firsts: first whale shark, first flight
- Photos without location data (screenshots, forwarded pictures) can be placed by hand
- Family sharing: the other parent joins with your family code, and trips, places and photos sync between both phones over iCloud. Photos move over Wi-Fi only by default
- No photo library or location permission needed. Travel data stays on the device, and once shared it lives in the iCloud of the parent who started sharing. We never access it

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
- Two interface styles: playful hand-drawn doodle, or clean classic
- Sync across devices, and share the family with the other parent by code

PRIVACY FIRST
- No accounts, no ads, no analytics, no third-party SDKs
- No servers of our own: data stays on your family's devices and syncs through Apple iCloud. The family-code snapshot (no PIN, photos or diaries) is kept in the app's iCloud public database. We never access any of it
- The parent PIN is stored only as a salted hash and is never shared with the other parent
- Photos use the system picker only, so the app needs no photo library access

Big touch targets let kids as young as 4 check off tasks on their own. For iPhone and iPad. Built by a parent, for parents.
```

### ja（日本語）　1601 字元

```
タスクでほしをためて、約束のごほうびと交換
旅の思い出・成長記録・音声日記もひとつに
登録不要・広告なし。iCloudで同期、私たちはアクセスしません

ポチポチクエストは、毎日のおてつだいを「ほしをためるぼうけん」に変える親子アプリです。保護者がタスクを設定し、子どもがポチッと完了。承認されるとほしがもらえて、家族で決めたごほうびと交換できます。さらに、行った場所、背がのびていく曲線、その日に話したこと——子ども時代の「いま」もいっしょに残せます。

【旅の思い出】家族で行った場所と、そのときの年齢
- 旅を追加して写真を何枚か選ぶと、撮影した場所から訪れた地点を見つけて、場所ごとにまとめます
- やさしい色の世界地図の上で、訪れた場所がひとつずつ写真シールに。タイムラインで順にふり返ることもできます
- 場所ごとに「思い出スタンプ」を押して、地名・日付・そのときの子どもの年齢を記録
- ひとことの思い出や、「はじめて」の記録——はじめてのジンベエザメ、はじめての飛行機——も残せます
- 位置情報のない写真（スクリーンショットや転送された写真）は手動で場所を選べます
- 家族で共有：もうひとりの保護者が家族コードで参加すると、旅・場所・写真がiCloud経由で2台のあいだで同期。写真は標準ではWi-Fiのときだけ転送します
- 写真へのアクセス権限も位置情報の権限も不要。旅のデータは端末に保存され、共有を始めると共有を作成した保護者のiCloudに保存されます。私たちがアクセスすることはありません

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
- 手描き風／クラシックの2つのデザイン
- 複数デバイスで同期、家族コードでもう一人の保護者とも共有

プライバシー最優先
- アカウント不要・広告なし・解析なし・外部SDKなし
- 私たちのサーバーはありません。データはご家族の端末に保存され、Apple iCloudで同期します。家族コード用の家族スナップショット（PIN・写真・日記は含みません）はアプリのiCloud公開データベースに保存されます。私たちがアクセスすることはありません
- 保護者PINはハッシュ化して保存し、もうひとりの保護者には共有されません
- 写真はシステムのピッカーのみ使用（写真ライブラリへのアクセス権限は不要）

タッチしやすい大きなボタンで、4歳ごろの小さな子もひとりで操作できます。iPhone・iPadに対応。親が作った、親子のためのアプリです。
```

## 三、推廣文字（Promotional Text，上限 170 字元，可隨時改、不需審核）

### zh-Hant（繁體中文，主要語言）　101 字元

```
全新「旅行回憶」：照片自動貼上世界地圖，另一位家長用家庭代碼加入就能全家共享，透過 iCloud 同步、我們不會存取。再加上對照 WHO 曲線的成長紀錄、用說的就能寫的語音日記，把孩子的童年好好留下來。
```

### en-US（English）　160 字元

```
New: Travel Memories, shared with the other parent via iCloud. We never access them. Plus Growth Tracking on WHO curves and a Voice Diary kids write by talking.
```

### ja（日本語）　101 字元

```
新機能「旅の思い出」：写真が世界地図のシールに。もうひとりの保護者と家族で共有でき、iCloudで同期します（私たちはアクセスしません）。WHO成長曲線の成長記録、話すだけで書ける音声日記もいっしょに。
```

## 四、What's New（此版本的新功能，上限 4000 字元）

以 WHATS_NEW_1.16.md 草稿為底（該檔已同步更新為本節最終版）。改動：

- en 示範人名 Chieh／Pei → Alex／Penny，ja チエ／ペイ → あおい／ひなた：和 App 內 demo 資料的在地化名字一致（英日文截圖上就是這兩個名字），也不在英日文商店頁放孩子本名的拼音。zh 維持阿倢／沛沛（zh 截圖上的名字）。
- ja「ファミリーコード」→「家族コード」（App 內 12 處都用家族コード）；設定開關名改成 App 內字串「旅の思い出を家族と共有」，小標改「旅の思い出を家族で共有」（App 內共享說明卡的大標）。
- 拿掉小標「旅行回憶全家共享（新）」的「（新）」與開頭的「現在還能」：App Store 使用者從 1.13 直接升到 1.16，旅行回憶整個都是新的，不該暗示先前已有。
- 第一段隱私句「你自己的 iCloud，不會上傳給我們」→「你們家自己的 iCloud，我們不會存取」：開啟共享後照片存在建立共享那位家長的 iCloud，對另一位家長來說「你自己的 iCloud」不精確；措辭統一為「我們不會存取」（en／ja 同步）。
- en 空間不足一句「the app tells you both before anything is lost」→「the app lets you know so you can free some up」：App 的實際行為是提醒清理並停止重試（quotaExceeded 專用文案），不宣稱保證不遺失；ja 同步改成「整理してから続けられるようおしらせします」。
- 地圖那一條補上「也可以切到時間軸依序回顧」（旅行頁的另一個分頁）。
- 結尾新增一段既有亮點提醒（成長紀錄 WHO 曲線、語音日記），標題明講「一直都在」，不把舊功能寫成新功能。
- （QA 修正）旅行回憶第一條：「自動整理成一趟趟旅行／groups them into trips／旅ごとにまとめます」→「新增一趟旅行、選照片…整理成一個個地點／Start a trip… sorts them into places／旅を追加して…場所ごとにまとめます」。旅行是家長自己建立的，App 只把同一趟的照片聚成地點。
- （QA 修正）共享隱私條：「只有拿到家庭代碼的家人看得到」→「拿到家庭代碼的人就看得到旅行回憶，請只把代碼給家人」：照 TRAVEL_SHARE_1.16_SPEC §七把限制講清楚，不寫成保證（en／ja 同步）。
- （QA 修正）「已針對 iOS 27 完整測試」→「支援 iOS 27」（en Ready for iOS 27、ja iOS 27 に対応しました）：只有模擬器實測，沒有實機與 iPad 多尺寸目視，不宣稱完整測試。
- （QA 修正）zh 拿掉示範人名與精確年齡（「阿倢 7 歲 0 個月、沛沛 3 歲 4 個月」→「例如 7 歲 0 個月」、一句話回憶範例拿掉「阿倢說」）；en「holiday photos」隨第一條改寫一併拿掉、「Cancelling」→ 美式「Canceling」；ja 一句話回憶範例改成和 App 示範資料一致的「あおい『ジンベエザメはバスみたい！』」。
- 2026-09-19 家庭刪除與同步安全修正後，「也包含」多一條「家庭資料的刪除與同步更安全」：按鈕名稱照 App 內字串（刪除整個家庭／Delete Entire Family／ファミリー全体を削除；離開家庭並清除這台裝置／Leave Family and Clear This Device／ファミリーから退出してこの端末を消去），中性描述、不提事故。

### zh-Hant（繁體中文，主要語言）　971 字元

```
全新「旅行回憶」——把全家一起去過的地方，和孩子那時候的年紀，一起留下來；還能和另一位家長一起整理！

旅行回憶
- 新增一趟旅行、從相簿選幾張照片，點點任務會從照片的拍攝位置找出這趟去過的地方，自動整理成一個個地點
- 淡色世界地圖上，每個去過的地方都是一枚照片貼紙，縮小時自動合併；也可以切到時間軸依序回顧
- 每個地點蓋一枚「回憶章」，記下地名、日期，以及每個孩子那時候幾歲（例如「7 歲 0 個月」）
- 可以寫一句話回憶（「鯨鯊像一台公車！」），也能記下孩子的「第一次」——第一次看鯨鯊、第一次搭飛機
- 沒有位置資訊的照片（截圖、轉傳）可以手動選地點
- 不需要相簿或定位權限：照片與地點只存在你的裝置和你們家自己的 iCloud，我們不會存取

旅行回憶全家共享
- 另一位家長用家庭代碼加入後，旅行、地點和照片會透過 iCloud 在兩支手機之間同步；任何一邊新增或修改，另一邊打開 App 就看得到
- 旅行資料存在「建立共享那位家長」的 iCloud，另一位家長不佔自己的空間；如果那位家長的 iCloud 空間不夠，App 會提醒你們清理後再繼續
- 照片預設只在 Wi-Fi 下傳輸，行動網路不會偷偷跑流量；想用行動網路也可以在設定裡打開
- 兩位家長同時修改同一個地點時，會保留較新的那一筆；任一位刪掉的內容，兩邊都會一起清掉，不會「刪了又跑回來」
- 設定頁新增「旅行回憶家庭共享」開關與「共享狀態」；旅行頁上方也看得到同步進度
- 隱私：和其他家庭資料一樣，拿到家庭代碼的人就看得到旅行回憶，請只把代碼給家人；資料只在你們的 iCloud 之間傳遞，我們不會存取

也包含：
- 錄音日記取消後正確恢復自動鎖屏；拔掉耳機或系統音訊重置時自動收尾保留已錄內容
- 播放日記後釋放音訊，不再壓住其他 App 的音樂
- App 在前景時，任務審核與獎勵結果的通知也會顯示
- 支援 iOS 27
- 家庭資料的刪除與同步更安全：「刪除整個家庭」與「離開家庭並清除這台裝置」分成兩個清楚的選項；清除任何資料前都會先請家長確認，並提醒先備份日記

一直都在的好幫手，還沒用過的話也試試看：
- 成長紀錄：記下身高體重，對照 WHO 生長曲線看孩子的百分位
- 語音日記：不會打字的孩子按一下就能用說的寫日記，原聲完整保留
```

### en-US（English）　2874 字元

```
Introducing Travel Memories: keep the places your family has been, along with how old your children were at the time, and build them together with the other parent.

Travel Memories
- Start a trip, pick a few photos, and DotDot Tasks finds where they were taken and sorts them into places for you
- Every place becomes a photo sticker on a soft world map, merging into clusters as you zoom out; you can also browse trips on a timeline
- Each place gets a memory stamp with the place name, the date, and how old each child was ("Alex was 7 years 0 months, Penny was 3 years 4 months")
- Add a one-line memory ("Alex said the whale shark looked like a bus!") and note your child's firsts, like a first whale shark or a first flight
- Photos without location data, such as screenshots or forwarded pictures, can be placed by hand
- No photo library or location permission needed: your photos and places stay on your devices and in your family's own iCloud, and we never access them

Share Travel Memories with family
- Once the other parent joins with your family code, trips, places and photos sync between both phones over iCloud. Add or edit on either phone and the other sees it the next time they open the app
- Travel data lives in the iCloud of the parent who started sharing, so it doesn't use the other parent's storage. If that iCloud runs low on space, the app lets you know so you can free some up
- Photos transfer over Wi-Fi only by default, so nothing eats your data plan. You can allow cellular in Settings
- If both parents edit the same place, the newer edit is kept. Anything either parent deletes is cleared on both phones and stays deleted
- Settings gains a "Share Travel Memories with Family" switch and a Sharing Status row; the travel page shows sync progress at the top
- Privacy: like the rest of your family data, anyone with your family code can see Travel Memories, so share the code only with family. It moves only between your family's iCloud accounts, and we never access it

Also in this release:
- Canceling a voice diary now restores auto-lock correctly, and unplugging headphones or an audio reset finishes the recording instead of losing it
- Audio is released after diary playback, so it no longer keeps other apps' music quiet
- Task approvals and reward results now appear as notifications while the app is open
- Ready for iOS 27
- Safer family data deletion and syncing: "Delete Entire Family" and "Leave Family and Clear This Device" are now two clearly separate options, and nothing is cleared without a parent's confirmation and a reminder to back up diaries first

Already in DotDot Tasks, if you haven't tried them yet:
- Growth Tracking: log height and weight and see where your child sits on the WHO growth curves
- Voice Diary: kids who can't type yet tap once and talk to write their diary, and the original recording is kept
```

### ja（日本語）　1351 字元

```
新しい「旅の思い出」——家族で行った場所と、そのときのお子さんの年齢をいっしょに残せます。もうひとりの保護者といっしょに整理することもできます。

旅の思い出
- 旅を追加して写真をいくつか選ぶと、撮影した場所から訪れた地点を見つけて、場所ごとにまとめます
- やさしい色の世界地図の上で、訪れた場所がひとつずつ写真シールになり、縮小すると自動でまとまります。タイムラインで順にふり返ることもできます
- 場所ごとに「思い出スタンプ」を押して、地名と日付、そのときの年齢（「あおいは7歳0か月、ひなたは3歳4か月」）を残します
- ひとことの思い出（「あおい『ジンベエザメはバスみたい！』」）や、「はじめて」の記録——はじめてのジンベエザメ、はじめての飛行機——も残せます
- 位置情報のない写真（スクリーンショットや転送された写真）は、手動で場所を選べます
- 写真へのアクセス権限も位置情報の権限も不要です。写真と場所はあなたの端末とご家族のiCloudにだけ保存され、私たちがアクセスすることはありません

旅の思い出を家族で共有
- もうひとりの保護者が家族コードで参加すると、旅・場所・写真がiCloud経由で2台のあいだで同期します。どちらで追加・編集しても、もう一方はアプリを開いたときに見られます
- 旅のデータは共有を作成した保護者のiCloudに保存されるので、もうひとりの保護者の容量は使いません。その保護者のiCloudの空き容量が足りないときは、整理してから続けられるようおしらせします
- 写真は標準ではWi-Fiのときだけ転送します。モバイル通信を使いたい場合は設定でオンにできます
- 同じ場所を二人が同時に編集したときは、新しいほうを残します。どちらかが削除したものは両方から消え、復活しません
- 設定に「旅の思い出を家族と共有」スイッチと「共有の状態」が加わりました。旅のページの上部でも同期の進み具合が見られます
- プライバシー：ほかの家族データと同じく、家族コードを知っている人は旅の思い出を見られるので、コードはご家族だけに伝えてください。データはご家族のiCloudのあいだだけを行き来し、私たちがアクセスすることはありません

このバージョンには次も含まれます：
- 音声日記をキャンセルしたあと自動ロックが正しく戻るようになりました。イヤホンを抜いたときやオーディオがリセットされたときも、録音を残して終了します
- 日記の再生後にオーディオを解放するようになり、ほかのアプリの音楽を小さくしたままにしません
- アプリを開いているあいだも、タスクの承認結果やごほうびの通知が表示されます
- iOS 27 に対応しました
- 家族データの削除と同期がより安全になりました。「ファミリー全体を削除」と「ファミリーから退出してこの端末を消去」をはっきり分け、データを消去する前には必ず保護者に確認し、日記のバックアップもおすすめします

すでにあるこんな機能も、まだの方はぜひ：
- 成長記録：身長・体重を記録して、WHO成長曲線でお子さんの成長を見守れます
- 音声日記：字が書けなくても、ボタンを押して話すだけで日記に。録音した声もそのまま残ります
```

## 五、關鍵字（Keywords，上限 100 字元，逗號分隔不加空白）

原則：GROWTH_PLAN.md §六 的前 10 名詞與它們依賴的字不動；name 與 subtitle 已有的字不重複放（Apple 會把 name、subtitle、keywords 合併索引）。
排名證據：2026-09-19 用 iTunes Search API（country=tw／jp／us、entity=software、limit=200）實測點點任務（id 6762136582）的名次。它和 App Store 內建搜尋的排序相近但不完全相同，只拿來判斷「哪個字有撐起哪個排名」；原始結果在 session scratchpad `mkt/kw/{tw,tw2,jp,us}.json`。

### zh-Hant（繁體中文，主要語言）

- name：`點點任務 - 兒童集點獎勵與習慣養成`　subtitle：`小孩家事任務表，換點數養自律`（都不改）
- 之前（76 字元）：`零用錢,打卡,貼紙,星星,積分,親子,存摺,改善,育兒,成長,身高,體重,行為,日記,語音,正向教養,獎勵表,chores,kids,allowance`
- **之後（99 字元）**：`零用錢,打卡,貼紙,星星,積分,親子,存摺,改善,育兒,成長,身高,體重,行為,日記,語音,正向教養,獎勵表,chores,kids,allowance,旅行,旅遊,回憶,足跡,地圖,紀錄,生長曲線`

| 動作 | 字 | 為什麼 |
|---|---|---|
| 保留 | 親子、獎勵表、星星、正向教養、行為、改善、存摺、零用錢、積分、日記、體重、貼紙、打卡 | 都撐著前 10 名的詞（星星獎勵今天 #13，但 GROWTH_PLAN 列為要守的詞；見下表）。其中四個是這次實測才發現的依賴：零用錢（小孩零用錢 #1、零用錢存摺 #1、兒童零用錢 #7）、積分（兒童積分 #3）、打卡（集點卡 #4，關鍵字裡唯一的「卡」字）、體重（兒童體重 #4）——原本看起來「單字沒排名」可以刪，其實不能刪。 |
| 保留 | 成長、身高、語音 | 撐著兒童成長 #19、兒童身高 #17、語音日記 #104；這次要主打成長紀錄與語音日記，不能拿掉。 |
| 保留 | 育兒 | 單字不在前 200、育兒日記 #60；沒有前 10 依賴，但也沒有更好的替換字需要它的空間，先不動（下一輪覆盤若旅行字表現好再評估）。 |
| 保留 | chores、kids、allowance | 台灣商店實測 kids chores #26、chores #44、allowance #106；對照組 journal／memories 等只在 en-US 關鍵字欄位的字，在台灣不在前 200；但 voice diary（voice、diary 只在 en-US 欄位）在台灣排 #53，表示 en-US 欄位在台灣可能也有被索引。結論不變：zh 欄位裡的英文字在台灣確實有作用，留著最保險。 |
| 加入 | 旅行、旅遊、回憶、足跡、地圖 | 旅行回憶（App 內名稱）＝旅行＋回憶；旅遊回憶、親子旅遊（＋親子）、旅遊日記／旅行日記（＋日記）、旅行地圖／旅遊地圖、旅行足跡。台灣家長搜尋多用「旅遊」，所以兩個都放。目前全部不在前 200。 |
| 加入 | 紀錄 | 成長紀錄（App 內名稱）＝成長＋紀錄；順帶組出身高紀錄、旅行紀錄、旅遊紀錄。 |
| 加入 | 生長曲線 | 截圖 04 的標題就是「WHO 生長曲線」；生長曲線目前 122 個結果、點點任務不在其中。 |
| 移除 | （無） | 現有 20 個字全部有排名依賴或是這次主打功能的字，所以只用剩下的 24 字元空間加字，從 76 → 99 字元。 |

實測排名（2026-09-19，iTunes Search API，前 200 名內的名次；—＝不在前 200）：

| 搜尋詞 | 名次 | 依賴的關鍵字欄位字 |
|---|---|---|
| 兒童任務 | #1 | （name） |
| 小孩任務 | #1 | （subtitle＋name） |
| 親子任務 | #2 | 親子 |
| 兒童集點 | #3 | （name） |
| 兒童獎勵 | #5 | （name） |
| 親子集點 | #5 | 親子 |
| 獎勵表 | #8 | 獎勵表 |
| 星星獎勵 | #13 | 星星（1.12 上線時 #10，今天 #13） |
| 正向教養 | #1 | 正向教養 |
| 行為改善 | #1 | 行為、改善 |
| 點數存摺 | #4 | 存摺（＋subtitle 點數） |
| 零用錢存摺 | #1 | 零用錢、存摺 |
| 小孩零用錢 | #1 | 零用錢（＋subtitle 小孩） |
| 兒童零用錢 | #7 | 零用錢 |
| 兒童積分 | #3 | 積分 |
| 兒童日記 | #4 | 日記 |
| 兒童體重 | #4 | 體重 |
| 集點卡 | #4 | 打卡（唯一帶「卡」字的索引字） |
| 貼紙獎勵 | #7 | 貼紙 |
| 小孩家事 | #3 | （subtitle） |
| 兒童身高 | #17 | 身高 |
| 兒童成長 | #19 | 成長 |
| 行為 | #22 | 行為 |
| kids chores | #26 | chores、kids |
| chores | #44 | chores |
| 育兒日記 | #60 | 育兒、日記 |
| 語音日記 | #104 | 語音、日記 |
| allowance | #106 | allowance |
| 旅行回憶／旅遊回憶／親子旅遊／旅行地圖／旅遊地圖／旅行足跡／旅行日記／旅遊日記 | 全部 — | 目前 metadata 沒有旅行字（本次新增） |
| 生長曲線／成長紀錄／身高紀錄 | 全部 — | 目前沒有「生長曲線」「紀錄」（本次新增） |
| journal／memories／routine／parenting／habits／reward chart（只在 en-US 關鍵字欄位） | 全部 — | 對照組：這幾個只放在 en-US 關鍵字欄位的字在台灣沒有名次，放在 zh 欄位的 chores／allowance 有 |
| voice diary | #53 | 反例：voice（en-US 關鍵字）＋diary（en-US subtitle），zh 欄位沒有這兩個英文字，台灣仍排得到——en-US 欄位在台灣可能也有被索引 |

- 依賴關係是推定：搜尋詞的每個字若都能在 name／subtitle／keywords 找到，就把對應的關鍵字字視為依賴。例如「集點卡」#4，集點在 name，「卡」只出現在關鍵字「打卡」裡，所以推定拿掉打卡會讓集點卡掉榜。App Store 的斷詞規則不公開，寧可保守保留。
- 和 GROWTH_PLAN.md §六（1.12 上線當日）相比，今天的前 10 名有升有降：親子任務 #3→#2、兒童集點 #4→#3、親子集點 #6→#5、兒童獎勵 #4→#5、獎勵表 #3→#8、星星獎勵 #10→#13（掉出前 10）。獎勵表與星星獎勵在退，這次保留獎勵表、星星兩個字不動，建議覆盤時優先看這兩個詞。
- 1.16 上線兩週後，用同一支腳本（`mkt/kw/rank.py`）重測上表＋旅行／成長新詞，記進 GROWTH_PLAN.md 覆盤表。

### en-US（English）

- name：`DotDot Tasks`　subtitle：`Chores, stars & kids' diary`（都不改）
- 之前（92 字元）：`kids,chores,rewards,habits,stars,routine,family,tasks,parenting,diary,voice,journal,memories`
- **之後（96 字元）**：`kids,rewards,habits,routine,family,voice,journal,memories,travel,map,growth,height,chart,tracker`

| 動作 | 字 | 為什麼 |
|---|---|---|
| 移除 | chores、stars、tasks、diary | name「DotDot Tasks」與 subtitle「Chores, stars & kids' diary」已經有這 4 個字，Apple 合併索引，放在關鍵字欄位是浪費（共 24 字元）。 |
| 保留 | kids | subtitle 只有所有格「kids'」，Apple 會不會把它當成 kids 沒有官方說法；而「kids tasks」#38 是美國商店目前最好的名次（habit tracker kids #144 也靠它），寧可保留這 5 字元。 |
| 移除 | parenting | 泛用大詞（parenting 單字實測不在前 200）；美國商店實測 24 個詞只有 kids tasks #38、habit tracker kids #144 進前 200，這個字最不可能排上，空出 10 字元給旅行與成長字。 |
| 保留 | rewards、habits、routine、family、voice、journal、memories | 核心與語音日記詞；memories 與新加的 travel 組成 App 內名稱 Travel Memories，voice＋subtitle 的 diary 組成 voice diary。 |
| 加入 | travel、map | Travel Memories（App 內名稱）、travel map、family travel（＋family）、travel journal（＋journal）。 |
| 加入 | growth、height | Growth Tracking（App 內名稱）、growth chart（＋chart）、height tracker（＋tracker）。舊欄位完全沒有成長相關字。weight 因空間不足沒放（保留 kids 優先）。 |
| 加入 | chart、tracker | chart 一個字就能和既有字組出 chore chart、reward chart、star chart、growth chart 四個高搜尋量詞；tracker 組出 chore tracker、growth tracker、habit tracker。 |

實測排名（2026-09-19，iTunes Search API，前 200 名內的名次；—＝不在前 200）：

| 搜尋詞 | 名次 | 依賴的關鍵字欄位字 |
|---|---|---|
| chore chart | — |  |
| chores | — |  |
| kids chores | — |  |
| reward chart | — |  |
| chore tracker | — |  |
| kids rewards | — |  |
| habit tracker kids | #144 | kids、habits（tracker 本次新增） |
| kids diary | — |  |
| voice diary | — |  |
| voice journal | — |  |
| kids journal | — |  |
| growth chart | — |  |
| height tracker | — |  |
| travel map | — |  |
| travel memories | — |  |
| trip journal | — |  |
| family travel | — |  |
| sticker chart | — |  |
| allowance | — |  |
| routine | — |  |
| parenting | — |  |
| family chores | — |  |
| kids tasks | #38 | kids（＋name Tasks） |
| star chart | — |  |

- 美國商店每月約 1 次下載、實測只有 kids tasks #38、habit tracker kids #144 進前 200（都不是前 10），沒有前 10 要守；這次以「和 name／subtitle 不重複＋能組出最多高搜尋量詞」為準。

### ja（日本語）

- name：`ポチポチクエスト`　subtitle：`おてつだい・ごほうび・にっき`（都不改）
- 之前（48 字元）：`子供,お手伝い,ごほうび,習慣,ほし,タスク,家族,育児,しつけ,日記,音声,録音,記録,子育て`
- **之後（97 字元）**：`子供,子ども,お手伝い,ご褒美,シール,ポイント,習慣,ほし,タスク,家族,家事,育児,子育て,しつけ,日記,音声,録音,記録,アルバム,成長,身長,体重,成長曲線,旅行,旅,思い出,地図,写真`

| 動作 | 字 | 為什麼 |
|---|---|---|
| 移除 | ごほうび | subtitle「おてつだい・ごほうび・にっき」已有，Apple 合併索引，放在關鍵字欄位是浪費。 |
| 保留 | 子供、お手伝い、習慣、ほし、タスク、家族、育児、子育て、しつけ、日記、音声、録音、記録 | 日本商店沒有前 10 名要守（最好的是「子供 お手伝い」#105）；這些都是品類核心詞或語音日記相關詞，沒有理由拿掉。お手伝い（漢字）與 subtitle 的おてつだい（平假名）是不同寫法，兩個都要。 |
| 加入 | 旅行、旅、思い出、地図、写真、アルバム | 旅の思い出（App 內名稱）需要「旅」＋「思い出」；旅行記録（＋記録）、旅行 地図、写真 地図、思い出 アルバム。 |
| 加入 | 成長、身長、体重、成長曲線 | 成長記録（App 內名稱）＝成長＋記録；身長 体重、成長曲線是日本家長查生長曲線的常用詞。舊欄位完全沒有成長相關字。 |
| 加入 | 子ども、ご褒美、シール、ポイント、家事 | 子ども是日本官方與家長常用寫法（與子供並列）；ご褒美（漢字）與 subtitle 的ごほうび不同寫法；ご褒美シール 只有 56 個結果（低競爭）；ポイント可組出お手伝い ポイント、家事 ポイント（未實測）。 |

實測排名（2026-09-19，iTunes Search API，前 200 名內的名次；—＝不在前 200）：

| 搜尋詞 | 名次 | 依賴的關鍵字欄位字 |
|---|---|---|
| 子供 お手伝い | #105 | 子供、お手伝い |
| お手伝い／ごほうび／ご褒美／習慣／子育て／育児／しつけ／日記 | 全部 — | 日本商店目前沒有任何詞進前 100 |
| ご褒美シール | — | 只有 56 個結果的低競爭詞，本次加入ご褒美＋シール |
| 音声日記／成長記録／成長曲線／身長 体重 | 全部 — |  |
| 旅行／旅の思い出／思い出 | 全部 — | 本次新增旅行字 |

- 舊欄位只用了 48／100 字元，這次補到接近上限。

### subtitle 替代方案（僅供 Austin 參考，本次不改）

- zh-Hant 現行「小孩家事任務表，換點數養自律」（14 字）撐著：小孩任務 #1、小孩家事 #3、小孩零用錢 #1（小孩＋關鍵字零用錢）、點數存摺 #4（點數＋關鍵字存摺）。替代案「小孩家事任務表，點數換旅行成長」不好讀；較可行的是「小孩家事任務表・點數・旅行成長」（15 字）：保住小孩／家事／任務表／點數，拿掉「換」「養自律」，把旅行、成長提到權重較高的 subtitle。風險：「自律」相關詞會掉（未實測），而且旅行、成長已在新關鍵字裡，實際增益只有 subtitle 權重。建議 1.16 上線兩週、看過旅行詞的新排名後再決定。
- en-US 現行「Chores, stars & kids' diary」（27）。替代案「Chores, stars, diary & trips」（28）：保住 chores／stars／diary，拿掉 kids'、加入 trips；新關鍵字欄位仍保留 kids，所以 kids tasks 不受影響。美國商店每月約 1 次下載，優先度低。
- ja 現行「おてつだい・ごほうび・にっき」（14）。替代案「おてつだい・ごほうび・にっき・旅」（16）或「おてつだい・ごほうび・旅と日記」（15）：日本商店目前沒有任何前 10 名的詞可守，改 subtitle 的風險最低，可以和 1.16 一起改；但本次依指示不改。

## 六、功能描述查證（每一條宣稱都對得到程式碼）

| 宣稱 | 證據 |
|---|---|
| 新增一趟旅行、選照片，自動找出這趟去過的地方、整理成一個個地點（旅行由家長自己建立，App 不會把照片自動分成多趟旅行） | `Views/Parent/Travel/TravelTripFormSheet.swift`（「新增旅行」由家長建立並命名一趟）、`Services/TravelImportService.swift`、`TravelPhotoMetadata.swift`（讀 EXIF GPS）、`TravelPlaceClustering.swift`（同一當地日期且 2 km 內的照片聚成一個地點）；字串「選幾張旅行照片，我會幫你找出去過的地方。」 |
| 世界地圖照片貼紙、縮小時合併 | `Views/Parent/Travel/TravelMapView.swift`、`TravelPhotoPin.swift` |
| 時間軸回顧 | `Views/Parent/Travel/TravelTimelineView.swift`；字串「時間軸」en Timeline／ja タイムライン |
| 回憶章＋孩子當時幾歲 | `TravelStampView.swift`、`Utilities/TravelAgeLabel.swift`；字串「每個地方蓋一枚回憶章」「記下孩子那時候幾歲」 |
| 一句話回憶、孩子的第一次 | `Models/TravelPlace.swift`（quote、firstTags）；字串「一句話回憶」「加一個第一次」「第一次看鯨鯊」 |
| 沒有位置的照片可手動選地點 | `Views/Parent/Travel/TravelPickPlaceSheet.swift` |
| 不需要相簿或定位權限 | 系統 PhotosPicker（SUBMISSION.md 1.15 節隱私說明） |
| 全家共享：家庭代碼加入、iCloud 同步、存在建立共享者的 iCloud、我們不會存取 | `Services/TravelShare/*`、TRAVEL_SHARE_1.16_SPEC.md 決策 1／3；說明卡字串「旅行回憶會存在建立共享那位家長的 iCloud，只與輸入相同家庭代碼的家長共享；我們不會存取你的照片。」 |
| 照片預設只走 Wi-Fi、可在設定開行動網路 | `SettingsView.swift:106` `travelShareAllowsCellular = false`、`:1235`「使用行動網路下載照片」 |
| 身高、體重、BMI 對照 WHO 生長曲線與百分位 | `Services/GrowthStandardsService.swift`、`Resources/GrowthStandards/who_lms_{boys,girls}.json`（身高／體重／BMI LMS，0–19 歲）、`GrowthRecord.bmi`、`GrowthTrackingView.swift:699` |
| 上個月、近半年變化 | 字串「近半年成長」；1.13 What's New「上月／半年比較改用合理的基準日」 |
| 每個孩子一張自己的曲線 | 成長紀錄頁以孩子分段切換（demo 截圖：阿倢／沛沛各自一張），沒有手足並列比較 |
| 語音辨識在裝置上完成 | `DiaryRecorderService.swift:495` `requiresOnDeviceRecognition = true` |
| 日記加照片、選心情、原聲保留、一鍵匯出備份 | `DiaryComposeView.swift:201`（最多 3 張）、`DiaryEntry` 心情 5 種、`DiaryExportService.swift`（zip：m4a／jpg／index.html） |
| 每週、每月摘要 | `Views/Shared/WeeklySummaryView.swift`、`MonthlySummaryView.swift`（家長總覽使用） |
| 成長樹升級、連續紀錄、成就徽章 | `LevelDefinition.swift`、`StreakRecord.swift`、`AchievementService.swift`；字串「調整小孩成長樹等級的名稱…」 |
| 約定扣星＋補救任務、等級不倒退 | `PenaltyRecord.swift`、`AgreementSheetView.swift`；字串「補救任務」en Make-up task／ja とりかえしタスク |
| 兩種介面風格 | `Utilities/ParentUIStyle.swift`（doodle／classic） |
| 沒有第三方 SDK | `Package.swift` 無依賴、project.yml 無 packages |
| 沒有我們自己的伺服器；家庭快照（不含 PIN、照片、日記）在 App 的 iCloud 公開資料庫 | `Services/CloudKitSyncService.swift:277`（family record 的 `dataJSON` 寫進 publicCloudDatabase，內容見 SnapshotSchema：名字、生日、成長紀錄、任務／兌換／約定）；PIN、頭像、日記、旅行不在快照（APPSTORE_REVIEW_NOTES.md CloudKit 一節）。所以文案不能再寫「資料只存在你們自己的 iCloud」 |
| 家長 PIN 只以雜湊保存、不會傳給另一位家長 | `Models/Family.swift:14-20`（PBKDF2-SHA256＋salt）；primary store `cloudKitDatabase .automatic` 會鏡射到使用者自己的私有庫（`ModelStoreLayout.swift`），所以不能寫「PIN 不出裝置」；家庭快照不含 PIN，另一位家長加入時必須自設 PIN |
| 拿到家庭代碼的人就看得到旅行回憶（限制，照 SPEC §七明講） | `Services/TravelShare/TravelShareGateway.swift:260` `publicPermission = .readWrite`，分享連結放在持有家庭代碼就讀得到的公開快照 |

## 七、字數統計（python 驗證：len() 字元數，同時核對 UTF-16 長度與上限）

| 欄位 | zh-Hant | en-US | ja | 上限 |
|---|---|---|---|---|
| description | 1298 | 3343 | 1601 | 4000 |
| promotionalText | 101 | 160 | 101 | 170 |
| whatsNew | 971 | 2874 | 1351 | 4000 |
| keywords | 99 | 96 | 97 | 100 |

截圖標題每行字數見第一節表格；全部通過（驗證腳本 `mkt/build_copy.py`，含鐵則字詞掃描：排行榜／比誰／看不到／轉蛋／圖鑑／收集等）。

## 八、貼到 ASC 的對照（由協調者執行，本文件不寫入）

- App Information（不動）：name、subtitle。
- 版本記錄 `7d4c8458…`（改名 1.16.0）三語各自：Description＝第二節、Keywords＝第五節「之後」、Promotional Text＝第三節、What's New＝第四節。
- 截圖：10 張，順序與標題見第一節；06 用 `-screenshotTravelShare=intro`、09 用煙火（celebration）。
- 截圖拍攝參數（2026-09-19 QA 後重拍，全部 DEBUG 截圖鉤子）：示範旅行照片 `-screenshotDemoPhotoDir=`（`AppStoreScreenshots/tools/demo_photos.py` 程式生成的風景圖，無人物）；02／03／06 `-screenshotTravelFocus=3`（地圖對焦沖繩、照片貼紙分開顯示）；03 `-screenshotHideDestructive`（不拍紅色刪除鈕）；04 `-screenshotGrowth=chart`（捲到曲線卡，WHO 百分位下方那句同齡比較文字不入鏡）；status bar 9:41、滿格、不充電。
- **送審前 Austin 必須手動處理**：ASC 網頁 App Privacy 頁把 Photos or Videos 的用途從 Analytics 改成 App Functionality（並補 Identifiers → Device ID），否則描述裡的「沒有分析」和公開標籤互相矛盾（詳見 APPSTORE_REVIEW_NOTES.md 最後一節）。
- **下一個 build 要改的 App 字串**：成長紀錄頁「身高贏過約 N% 的同齡孩子」（`GrowthTrackingView.swift` percentileBlock，三語在 Localizable.xcstrings）是同齡比較的輸贏說法，違反不做比較的鐵則；建議改中性的百分位描述（例如「身高在 WHO 同齡第 N 百分位」）。1.16.0 (1) 仍含這句，所以 04 截圖改拍曲線卡、不讓它入鏡。

