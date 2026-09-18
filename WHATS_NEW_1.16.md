# What's New — 1.16.0（草稿，尚未貼入 ASC）

> 貼到 App Store Connect → 1.16.0（由既有的 1.14.0 版本記錄改名）→ 「此版本的新功能」欄位。
> 背景：1.13.0（品質版）已於 2026-09-03 上架；1.14 的 Xcode 27 遷移與錄音／通知修正、1.15 旅行回憶（只上 TestFlight，不單獨送審）與 1.16 旅行回憶全家共享，一起在 1.16.0 送審。

---

## zh-Hant（繁體中文，主要語言）

全新「旅行回憶」——把全家一起去過的地方，和孩子那時候的年紀，一起留下來；現在還能和另一位家長一起整理！

旅行回憶
- 從相簿選幾張旅行照片，點點任務會從照片的拍攝位置找出去過的地方，自動整理成一趟趟旅行
- 淡色世界地圖上，每個去過的地方都是一枚照片貼紙，縮小時自動合併
- 每個地點蓋一枚「回憶章」，記下地名、日期，以及「阿倢 7 歲 0 個月、沛沛 3 歲 4 個月」那時候幾歲
- 可以寫一句話回憶（「阿倢說鯨鯊像一台公車！」），也能記下孩子的「第一次」——第一次看鯨鯊、第一次搭飛機
- 沒有位置資訊的照片（截圖、轉傳）可以手動選地點
- 不需要相簿或定位權限：照片與地點只會存在你的裝置和你自己的 iCloud，不會上傳給我們

旅行回憶全家共享（新）
- 另一位家長用家庭代碼加入後，旅行、地點和照片會透過 iCloud 在兩支手機之間同步；任何一邊新增或修改，另一邊打開 App 就看得到
- 旅行資料存在「建立共享那位家長」的 iCloud，另一位家長不佔自己的空間；如果那位家長的 iCloud 空間不夠，App 會提醒你們清理後再繼續
- 照片預設只在 Wi-Fi 下傳輸，行動網路不會偷偷跑流量；想用行動網路也可以在設定裡打開
- 兩位家長同時修改同一個地點時，會保留較新的那一筆；任一位刪掉的內容，兩邊都會一起清掉，不會「刪了又跑回來」
- 設定頁新增「旅行回憶家庭共享」開關與「共享狀態」；旅行頁上方也看得到同步進度
- 隱私：和其他家庭資料一樣，只有拿到家庭代碼的家人看得到旅行回憶；資料只在你們的 iCloud 之間傳遞，我們不會存取

也包含：
- 錄音日記取消後正確恢復自動鎖屏；拔掉耳機或系統音訊重置時自動收尾保留已錄內容
- 播放日記後釋放音訊，不再壓住其他 App 的音樂
- App 在前景時，任務審核與獎勵結果的通知也會顯示
- 已針對 iOS 27 完整測試

---

## en（English）

Introducing Travel Memories — keep the places your family has been, along with how old your children were at the time. Now you can build them together with the other parent.

Travel Memories
- Pick a few holiday photos and DotDot Tasks finds where they were taken, then groups them into trips for you
- Every place becomes a photo sticker on a soft world map, merging into clusters as you zoom out
- Each place gets a memory stamp with the place name, the date, and how old each child was ("Chieh was 7 years 0 months, Pei was 3 years 4 months")
- Add a one-line memory ("Chieh said the whale shark was as big as a bus!") and mark a child's firsts — first whale shark, first flight
- Photos without location data, such as screenshots or forwarded pictures, can be placed by hand
- No photo library or location permission needed: your photos and places stay on your device and in your own iCloud, and never reach us

Family sharing for Travel Memories (new)
- Once the other parent joins with your family code, trips, places and photos sync between both phones over iCloud. Add or edit on either phone and the other sees it on next launch
- Travel data lives in the iCloud of the parent who started the share, so it does not take up the other parent's storage. If that iCloud runs low on space, the app tells you both before anything is lost
- Photos transfer over Wi-Fi only by default, so nothing eats your data plan. You can allow cellular in Settings
- If both parents edit the same place, the newer edit is kept. Anything either parent deletes is cleared on both phones and stays deleted
- Settings gains a Family Sharing switch and a Sharing Status row; the travel page shows sync progress at the top
- Privacy: like the rest of your family data, only family members with your family code can see Travel Memories. It travels between your own iCloud accounts and we never access it

Also in this release:
- Cancelling a voice diary now restores auto-lock correctly, and unplugging headphones or an audio reset finishes the recording instead of losing it
- Audio is released after diary playback, so it no longer keeps other apps' music quiet
- Task approvals and reward results now appear as notifications while the app is open
- Fully tested on iOS 27

---

## ja（日本語）

新しい「旅の思い出」——家族で行った場所と、そのときのお子さんの年齢をいっしょに残せます。もうひとりの保護者といっしょに整理できるようになりました。

旅の思い出
- 旅行の写真をいくつか選ぶと、撮影した場所から訪れた地点を見つけて、旅ごとにまとめます
- やさしい色の世界地図の上で、訪れた場所がひとつずつ写真シールになり、縮小すると自動でまとまります
- 場所ごとに「思い出スタンプ」を押して、地名と日付、そのときの年齢（「チエは7歳0か月、ペイは3歳4か月」）を残します
- ひとことの思い出（「チエがジンベエザメはバスみたいって！」）や、「はじめて」の記録——はじめてのジンベエザメ、はじめての飛行機——も残せます
- 位置情報のない写真（スクリーンショットや転送された写真）は、手動で場所を選べます
- 写真へのアクセス権限も位置情報の権限も不要です。写真と場所はあなたの端末とあなた自身のiCloudにだけ保存され、私たちには送られません

旅の思い出の家族共有（新機能）
- もうひとりの保護者がファミリーコードで参加すると、旅・場所・写真がiCloud経由で2台のあいだで同期します。どちらで追加・編集しても、もう一方はアプリを開いたときに見られます
- 旅のデータは共有を作成した保護者のiCloudに保存されるので、もうひとりの保護者の容量は使いません。その保護者のiCloudの空き容量が足りないときは、続ける前におしらせします
- 写真は標準ではWi-Fiのときだけ転送します。モバイル通信を使いたい場合は設定でオンにできます
- 同じ場所を二人が同時に編集したときは、新しいほうを残します。どちらかが削除したものは両方から消え、復活しません
- 設定に「旅の思い出の家族共有」スイッチと「共有の状態」が加わりました。旅のページの上部でも同期の進み具合が見られます
- プライバシー：ほかの家族データと同じく、ファミリーコードを知っているご家族だけが旅の思い出を見られます。データはご家族のiCloudのあいだだけを行き来し、私たちはアクセスしません

このバージョンには次も含まれます：
- 音声日記をキャンセルしたあと自動ロックが正しく戻るようになりました。イヤホンを抜いたときやオーディオがリセットされたときも、録音を残して終了します
- 日記の再生後にオーディオを解放するようになり、ほかのアプリの音楽を小さくしたままにしません
- アプリを開いているあいだも、タスクの承認結果やごほうびの通知が表示されます
- iOS 27 で全面的にテスト済みです
