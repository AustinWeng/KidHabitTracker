# What's New — 1.16.0（定稿，2026-09-19；已推上 ASC，隨 1.16.0 (2) 送審）

> 貼到 App Store Connect → 1.16.0（由既有的 1.14.0 版本記錄改名）→ 「此版本的新功能」欄位。
> 背景：1.13.0（品質版）已於 2026-09-03 上架；1.14 的 Xcode 27 遷移與錄音／通知修正、1.15 旅行回憶（只上 TestFlight，不單獨送審）與 1.16 旅行回憶全家共享，一起在 1.16.0 送審。
> 定稿說明與其他商店文案（描述、推廣文字、關鍵字、截圖標題）見 APPSTORE_COPY_1.16.md。本檔三語與 APPSTORE_COPY_1.16.md 第四節一字不差。
> 示範人名與截圖一致：en Alex／Penny、ja あおい／ひなた（App 內 demo 資料的在地化名字）；zh 版不放示範人名與精確年齡。
> 2026-09-19 家庭刪除與同步安全修正後，「也包含」多一條（中性描述、不提事故；按鈕名稱照 App 內字串）；字元數已重算（python len()，與 UTF-16 長度相同）。

---

## zh-Hant（繁體中文，主要語言）　971 字元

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

---

## en-US（English）　2874 字元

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

---

## ja（日本語）　1351 字元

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
