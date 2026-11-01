# What's New — 1.17.1 (14) 定稿（2026-11-01）

> 送審 1.17.1 時貼進 App Store Connect →「此版本的新功能」。三語各 13 條、同一結構，把四輪草稿（build 12 熱修、第二輪、1.17.2／1.17.3、1.17.4）合併改寫；按鈕與路徑名稱對照 main 909d0a1 的 Localizable.xcstrings（「檢視並合併」「Review and merge」「確認して統合」、合併卡按鈕「合併」「Merge」「統合」、「校正星星」「Correct Stars」「ほしを調整」）。
> 字數用 python `len()` 算（三語都沒有 BMP 以外的字元，與 UTF-16 數相同），上限 4,000。
> 合併卡實際顯示每一份的家庭名稱、建立時間、有沒有照片、星星（目前／累積）、任務／兌換／日記筆數，並可在「合併後的星星」選要採用哪一份；文案只提「星星、任務與日記筆數」。
> 舊版裝置那一條依「1.16 路線也沿用舊版識別碼」的實作寫成；Austin 否決那個決定時，這條改成「開始雙向同步的家庭」限定。
> 下方四輪草稿留作來源，不再更新。

## zh-Hant（繁體中文，主要語言）　1,013 字元（換行以 CRLF 計 1,027）

```
雙向同步更穩：星星不再變少或消失、重複的小孩可以合併，家長也能直接校正星星

- 修正：用家庭代碼加入的裝置第一次開始雙向同步時，這台多出的星星會被改回建立家庭那支手機的舊數字。現在「保留這台多出的星星（建議）」預設打開，每一種「開始雙向同步之前」的畫面都能用
- 更新後星星變少了：到「設定 → 資料管理 → 雙向同步前的備份」按「還原這份備份的星星」，輸入家長 PIN 就能補回。只動星星、不會減少任何星星，同一份備份對同一位小孩只補回一次
- 家長可以直接校正星星：到「設定 → 小孩管理」點小孩，按「校正星星」。套用前會先顯示「累積星星會變成 N（等級 X）」，差額會記成一筆調整、同步給全家
- 同一個 Apple ID 的裝置上同一位小孩出現好幾份時（例如 iPad 用家庭代碼加入後，iCloud 又把原本的家庭帶過來），總覽與「設定 → 小孩管理」會提醒；按「檢視並合併」可以看到每一份的星星、任務與日記筆數，輸入家長 PIN 後合併成一份，任務、兌換、成長紀錄與日記都會搬過去，合併前會自動備份。名字相同但其實是不同資料的小孩只提醒、不合併
- 在登入建立家庭那個 Apple ID 的裝置上輸入家庭代碼時，不會再另外建立一份家庭，而是等 iCloud 把原本的家庭帶過來後自動接上
- 同一個 Apple ID 上還有舊版（1.7 以前）點點任務的裝置，不會再跳出「收到同步資料」；如果還是看到，請按「略過」，並盡快更新那台
- 建立家庭的裝置很久沒打開時，這台還沒傳過去的星星不會再從畫面上消失；「設定」會顯示它幾天沒同步、這台還有幾筆星星變動在排隊
- 每日完成獎勵的全勤星不再在 7 天後消失
- 很久沒打開、或累積很多筆星星變動的裝置回來同步時，不會再卡住，也不會把早就傳回家庭的星星重複加一次
- 別的裝置刪除小孩後，這台會把小孩的星星多保留 30 天，在這段期間復原小孩，星星會一起回來；另一台按了「保留」的小孩回來時也不會再變成 0
- 在其中一台選「離開家庭」或「只清除這台裝置」，不會動到其他裝置的星星和家庭資料；建立家庭的裝置會先送出還沒傳出去的星星，並告訴你還有幾筆
- 小孩自己用的裝置（例如 iPad）會出現「需要家長在這台完成一次設定」，點進去輸入家長 PIN 就能完成
- 「家庭成員」頁會標出超過 30 天或 60 天沒同步的裝置；在那台打開 App 同步一次，標示就會消失
```

## en-US（English）　2,759 字元（換行以 CRLF 計 2,773）

```
Steadier two-way sync: stars no longer drop or disappear, duplicate children can be merged, and parents can correct stars directly.

- Fixed: the first time a device that joined with the family code started two-way sync, its extra stars were set back to the older count from the phone that created the family. "Keep the extra stars on this device (recommended)" is now on by default, on every "Before Two-Way Sync" screen
- Lost stars after updating? Go to Settings > Data > Backups Before Two-Way Sync and tap "Restore Stars from This Backup". Only stars change, nothing is taken away, and each backup restores a child's stars only once
- Parents can correct stars directly: in Settings > Children, tap a child, then "Correct Stars". The screen shows "Total stars earned will become N (level X)" before you apply, and the adjustment syncs to the whole family
- If a child appears more than once on devices sharing an Apple ID (for example, an iPad joined with the family code and iCloud then brought over the original family), Overview and Settings > Children show a notice. "Review and merge" lists each copy's stars, tasks and diary entries; enter the parent PIN to merge them into one. Tasks, rewards, growth records and diary entries all move over, and a backup is saved first. Children who only share a name are never merged
- Entering the family code on a device signed in to the family creator's Apple ID no longer creates a second family; the app waits for iCloud to bring the original one and connects it
- Devices on the same Apple ID still running an old version (1.7 or earlier) no longer show the "sync data received" prompt. If it still appears, tap Skip and update that device
- Stars waiting to be sent no longer disappear while the device that created the family stays closed; Settings shows how many days it has been and how many changes are queued on this device
- Daily Completion Bonus stars no longer vanish after 7 days
- A device returning after a long idle period, or with a large backlog of changes, now finishes sync without stalling and without adding stars twice
- After another device deletes a child, this device keeps the child's stars for 30 more days, so restoring the child brings them back; a child kept with "Keep" no longer comes back with zero stars
- "Leave Family" or "Clear Only This Device" on one device never touches stars or family data on the others, and the device that created the family sends unsent stars first and tells you how many are waiting
- The device a child uses (an iPad, for example) shows "A parent needs to finish a one-time setup on this device"; tap it and enter the parent PIN
- Family Members marks devices that haven't synced for 30 or 60 days; syncing once on that device clears the label
```

## ja（日本語）　1,436 字元（換行以 CRLF 計 1,450）

```
双方向同期がより安定：ほしが減ったり消えたりしなくなり、重複したお子さまのデータを統合でき、保護者がほしを直接調整できるようになりました

- 修正：家族コードで参加した端末で初めて双方向同期を始めると、その端末で増やしたほしがファミリーを作成した端末の古い数に戻ってしまうことがありました。「この端末で多いほしを残す（おすすめ）」がはじめからオンになり、「双方向同期の前」のどの画面でも使えます
- アップデート後にほしが減ってしまった場合は、「設定 > データ管理 > 双方向同期前のバックアップ」で「このバックアップのほしを復元」をタップし、保護者PINを入力してください。変わるのはほしだけで減ることはなく、同じバックアップから復元できるのはお子さまごとに1回だけです
- 保護者がほしを直接調整できます：「設定 > お子さまの管理」でお子さまを選び、「ほしを調整」をタップします。適用する前に「累計のほしがN個になります（レベルX）」と表示し、差分は1件の調整として家族全員に同期されます
- 同じApple IDの端末で同じお子さまのデータが複数あるとき（たとえばiPadで家族コードから参加したあと、iCloudが元のファミリーも運んできた場合）、ホームと「設定 > お子さまの管理」にお知らせを表示します。「確認して統合」でそれぞれのほし、タスク、日記の件数を確認し、保護者PINを入力すると1つに統合します。タスク、ごほうびの交換、成長の記録、日記はすべて移され、統合の前に自動でバックアップします。名前が同じだけの別のお子さまは統合しません
- ファミリーを作成したApple IDでサインインしている端末で家族コードを入力しても、ファミリーをもう1つ作らず、iCloudが元のファミリーを運んでくるのを待って自動でつなぎます
- 同じApple IDで古いバージョン（1.7以前）を使っている端末に、「收到同步資料」（同期データを受信）が表示されなくなりました。表示された場合は「略過」（スキップ）をタップし、その端末をアップデートしてください
- ファミリーを作成した端末を長く開いていなくても、まだ送れていないほしが画面から消えなくなりました。「設定」に何日同期していないかと、この端末で送信待ちのほしの変更の件数を表示します
- 毎日達成ボーナスの全勤のほしが、7日たつと消えてしまう問題を修正しました
- 長く開いていなかった端末や、ほしの変更がたくさんたまった端末が同期に戻っても、途中で止まったり、すでに家族に届いているほしが二重に加わったりしません
- ほかの端末でお子さまを削除しても、この端末はお子さまのほしを30日間残し、その間に復元するとほしも戻ります。別の端末で「残す」をタップしたお子さまが、ほし0個で戻ることもなくなりました
- 1台で「ファミリーから退出」や「この端末だけを消去」を選んでも、ほかの端末のほしや家族のデータには影響しません。ファミリーを作成した端末では、まだ送れていないほしを先に送信し、未送信の件数をお知らせします
- お子さまが使う端末（iPadなど）には「保護者がこの端末で1回だけ設定を完了する必要があります」と表示します。タップして保護者PINを入力すれば完了です
- 「家族のメンバー」で、30日または60日以上同期していない端末に印を付けます。その端末でアプリを開いて一度同期すると消えます
```

---

# 四輪草稿（來源；定稿在上方）

# What's New — 1.17.1 (13)（熱修草稿，2026-10-30；第二輪草稿 2026-10-31；第三輪草稿 2026-10-31，build 13；第四輪草稿 2026-11-01，1.17.4）

> 貼到 App Store Connect → 1.17.1 →「此版本的新功能」欄位。語氣比照 `APPSTORE_COPY_1.17.md` 第一節。
> 背景：1.17.0 用家庭代碼加入的裝置（成員裝置）第一次開始雙向同步時，這台在單向期間多加的星星會被改回建立家庭那支手機的舊數字，畫面上沒有保留的選項；App 也沒有讓家長直接調整星星的地方。
> 按鈕與路徑名稱照 App 內字串（Localizable.xcstrings）：「保留這台多出的星星（建議）」「設定 → 資料管理 → 雙向同步前的備份」「還原這份備份的星星」「設定 → 小孩管理」「校正星星」。
> 尚未定稿：送審前請 Austin 確認文字。每段上方的字數是 2026-10-31 用 python `len()` 算的（三語都沒有 BMP 以外的字元，UTF-16 數與 `len()` 相同；「換行以 CRLF 計」另列），定稿改字後要重算。
> **第二輪草稿（2026-10-31）**：依 `IMPL_BRIEF_1.17.1_round2.md` 的修法 B、D、F、G、H、I、J、K 寫成使用者可見的八條（合併審查後再補 F9、M12 兩條，共十條），放在每個語言的「第二輪追加」區塊；**待實作合併後對照實際行為與 Localizable.xcstrings 的字串定稿**。文中的 N 是實際天數／顆數的占位。
> 第二輪合併後已處理（2026-10-31）：(1) 第一輪第三條末句改成「套用前會先顯示累積星星與等級，往下校正時兩者一起調整」，對應修法 F5 的實際行為；(2) 三語標題行改成涵蓋同步更穩的總括。送審前仍請 Austin 確認文字。
> 第二輪合併審查後補兩條（2026-10-31）：F9（建立家庭的裝置上，星星對不起來的確認卡只剩［以家庭資料為準］，要補星改用校正星星）與 M12（「家庭成員」頁的久未同步標示；成員記錄 30 天沒更新時，那台打開 App 就會重寫一次，標示會消失——審查 P2-4）。第二輪追加因此是十條。
> 第二輪仍沒寫進文案的使用者可見變更：修法 L 的 M3、M5、M13（被移除成員不再單向吸收、成員刪小孩的 24 小時延遲改從偵測時間起算、清除時一併刪備份）與第三波其他項，可見度低，待指揮官決定要不要寫。第二輪各項的原始問題編號見 `SYNC_REVIEW_2026-10-30.md`。
> **第三輪草稿（2026-10-31，build 13）**：1.17.2（PR #10）與 1.17.3（PR #12）兩個同步另案的使用者可見變更，各語言另列「第三輪追加」區塊；en-US 三輪合計已接近 4,000 上限，定稿時請優先精簡第二輪。沒寫進文案的：建立者修剪保留集合、永無結局事件結案、上傳視窗等內部機制（見 `docs/1.17.2/`、`docs/1.17.3/`）。
> **第四輪草稿（2026-11-01，1.17.4，下一個 build 14）**：依 1.17.4 設計（重複小孩、同 Apple ID 加入守門、殘留 1.7 裝置）第 0 節結論寫的使用者可見變更，各語言另列「第四輪草稿（1.17.4）」區塊；**待實作合併後對照實際行為定稿**。按鈕名稱「檢視並合併」「Review and merge」「確認して統合」是占位，實作者 A 的合併卡定案後照 Localizable.xcstrings 改。最後一條（舊版裝置不再跳「收到同步資料」）只有在 Austin 同意「雙向開關關閉時也沿用舊版的裝置識別碼」後才完全成立；不同意的話改成「開始雙向同步的家庭」限定，或整條拿掉。1.7 只有中文介面，所以 en、ja 引用它的對話框時保留中文原文並附譯名。沒寫進文案：設定 → iCloud 同步 → 同步診斷新增的「這台有 N 份家庭資料」診斷列（技術細節，可見度低）。**en-US 四輪合計 5,053 字元（CRLF 5,077），超過 4,000 上限**：區塊下附一版精簡寫法（450 字元），但就算用精簡版合計仍約 4,378，定稿時必須同時刪減第二輪；zh-Hant、ja 合計仍在上限內。
> **出版本注意：build 號（CURRENT_PROJECT_VERSION）不可小於 Production appconfig-v1 的 minBuild（目前 4）**，也不要從 1 重新起算：`AppConfigSwitch` 拿 CFBundleVersion 的整數和 minBuild 比（`AppConfigSwitch.swift:146-147`、`:249`），低於 minBuild 的 build 一律走 1.16 單向路線，雙向同步整個關掉。所以這一版是 1.17.1 (13)（build 12 已於 2026-10-31 上傳 TestFlight，13 含 1.17.2、1.17.3），比已送審的 1.17.0 (11) 大。

---

## zh-Hant（繁體中文，主要語言）

**第一輪定稿文字　371 字元**

```
雙向同步更穩：星星不再變少或消失，並新增家長直接校正星星

- 修正：用家庭代碼加入的裝置第一次開始雙向同步時，這台在單向期間多加的星星會被改回建立家庭那支手機的舊數字。現在畫面上多了「保留這台多出的星星（建議）」，預設打開：開始之後這台維持原本的星星，多出的星星會傳回建立家庭的那支手機
- 已經更新過、星星變少了：到「設定 → 資料管理 → 雙向同步前的備份」，在當時自動存下的備份按「還原這份備份的星星」，輸入家長 PIN 後就能一鍵補回備份裡比現在多的星星；只動星星，不會減少任何星星，也不會改到其他資料
- 家長可以直接校正星星：到「設定 → 小孩管理」點小孩，按「校正星星」，輸入家長 PIN 後填入正確的星星數。差額會記成一筆調整、同步給全家；套用前會先顯示「累積星星會變成 N（等級 X）」，往下校正時累積星星和等級會一起調整
```

### 第二輪追加（草稿，待實作合併後對照實際行為定稿）

**追加 702 字元；與第一輪合計 1,074 字元（換行以 CRLF 計 1,088，上限 4,000）**

貼上時接在第一輪最後一條之後：

```
- 「保留這台多出的星星（建議）」現在在每一種「開始雙向同步之前」的畫面都能用：除了第一次，家庭資料重新設定後再次開始同步時，這台多出的星星也能保留；同一個 Apple ID 的第二台裝置也不再誤報「開始後會變成 N 顆」
- 建立家庭的那台裝置很久沒打開時，這台還沒傳過去的星星不會再從畫面上消失：設定與總覽會改顯示「建立家庭的裝置已 N 天沒同步」，等它打開 App，這些星星就會進入家庭資料
- 每日完成獎勵的全勤星不再在 7 天後消失，建立家庭的裝置晚幾天才打開，全勤星一樣會補上
- 校正星星時會先顯示「累積星星會變成 N（等級 X）」；不小心多加再校正回來，累積星星和等級也會一起回到原本的數字
- 同一份備份對同一位小孩只會補回一次星星，按兩次也不會重複加；按「還原這份備份的星星」前，確認視窗會多顯示「家庭資料目前 N 顆」
- 小孩自己用的那台裝置（例如 iPad）會出現「需要家長在這台完成一次設定」，點進去輸入家長 PIN 就能完成，不必再自己找入口
- 建立家庭的裝置刪除小孩後，如果另一台裝置按了「保留」，小孩回來時星星不會再變成 0
- 在建立家庭的裝置選「只清除這台裝置」之前，會先把還沒傳出去的星星送出，並告訴你還有幾筆沒送出，確認後才會清除
- 建立家庭的裝置上，星星和家庭資料對不起來的確認卡改成只提供「以家庭資料為準」，不會再因為按了「加進家庭」而重複加星；要補星請到「設定 → 小孩管理」用「校正星星」
- 「家庭成員」頁會標出很久沒同步的裝置：超過 30 天顯示「久未同步」、超過 60 天顯示「超過 60 天沒同步」；在那台打開 App 同步一次，標示就會消失
```

### 第三輪追加（1.17.2／1.17.3 同步另案，隨 build 13 一起出；草稿，送審前請 Austin 確認）

**追加 338 字元；與前兩輪合計 1,412 字元（上限 4,000）**

貼上時接在第二輪最後一條之後：

```
- 同一個 Apple ID 有好幾台裝置在同步時，在其中一台選「離開家庭」或「只清除這台裝置」，只會移除這台自己的紀錄，其他裝置的星星和家庭資料都不受影響
- 累積很多筆星星變動的裝置也能順利完成「開始雙向同步」，不會再停在等待檢視；星星變動很多、或建立家庭的裝置很久沒打開時，同步資料也不會再卡住
- 很久沒打開的裝置回來同步時，早就傳回家庭的星星不會再被重複加一次
- 別的裝置刪除小孩後，這台會把小孩的星星資料多保留 30 天，在這段期間復原小孩，星星會一起回來
- 「設定」的同步狀態會顯示這台還有幾筆星星變動在排隊；雙向同步暫停期間要清除這台裝置時，會先告訴你還有幾筆星星變動或刪除紀錄沒傳出去
- 復原已封存任務的指派時，會提示先到「已封存的任務與獎勵」重新上架
```

### 第四輪草稿（1.17.4）（同 Apple ID 的重複資料與加入守門、舊版裝置；待實作合併後對照實際行為定稿）

**追加 400 字元；與前三輪合計 1,814 字元（換行以 CRLF 計 1,839，上限 4,000）**

貼上時接在第三輪最後一條之後：

```
- 同一個 Apple ID 的裝置上同一位小孩出現好幾份資料時（例如 iPad 用家庭代碼加入後，iCloud 又把原本的家庭帶過來），總覽與「設定 → 小孩管理」會顯示提醒；按「檢視並合併」可以看到每一份的星星、任務紀錄與日記筆數，輸入家長 PIN 後合併成一份，任務、兌換、成長紀錄與日記都會搬過去，合併前會自動備份
- 同一位小孩有好幾份資料時，同步一律採用同一份的星星，不會再被其中一份較舊的數字蓋掉
- 名字相同、但其實是兩筆不同資料的小孩，只會提醒，不會自動合併
- 在登入建立家庭那個 Apple ID 的裝置上輸入家庭代碼時，不會再另外建立一份家庭，而是等 iCloud 把原本的家庭帶過來後自動接上；等不到也可以選擇仍在這台建立一份
- 同一個 Apple ID 上還有舊版（1.7 以前）點點任務的裝置，不會再跳出「收到同步資料」；如果還是看到，請按「略過」，並盡快更新到最新版
```

---

## en-US（English）

**第一輪定稿文字　1,178 字元**

```
Steadier two-way sync: stars no longer drop or disappear, and parents can correct stars directly.

- Fixed: the first time a device that joined with the family code started two-way sync, the extra stars it had collected while sync was one-way were set back to the older count from the phone that created the family. The screen now has "Keep the extra stars on this device (recommended)", on by default: the device keeps its stars after starting, and the extra stars are sent to the phone that created the family
- Already updated and lost stars? Go to Settings > Data > Backups Before Two-Way Sync, choose the backup saved at that time and tap "Restore Stars from This Backup". After the parent PIN, any stars the backup has more of come back in one tap. Only stars change, and no stars are ever taken away
- Parents can now correct stars directly: in Settings > Children, tap a child, then "Correct Stars", enter the parent PIN and type the right number. The difference is saved as one adjustment and synced to the whole family. Before you apply, the screen shows "Total stars earned will become N (level X)"; lowering the count adjusts total stars earned and the level with it
```

### 第二輪追加（草稿，待實作合併後對照實際行為定稿）

**追加 2,052 字元；與第一輪合計 3,231 字元（換行以 CRLF 計 3,245，上限 4,000）**

貼上時接在第一輪最後一條之後：

```
- "Keep the extra stars on this device (recommended)" now works on every "Before Two-Way Sync" screen. Besides the first time, extra stars can also be kept when sync is started again after the family data is reset, and a second device on the same Apple ID no longer shows a wrong "will become N" warning
- If the device that created the family hasn't been opened for a long time, stars waiting to be sent no longer disappear from the screen. Settings and Overview now show "The device that created the family hasn't synced in N days", and the stars join the family data once it opens the app
- Daily Completion Bonus stars no longer vanish after 7 days; they are still added when the device that created the family is opened a few days later
- Correcting stars now shows "Total stars earned will become N (level X)" first. If you add too many by mistake and correct back down, total stars earned and the level return to where they were
- A backup restores stars only once per child, so tapping "Restore Stars from This Backup" twice never adds them twice. The confirmation now also shows "The family data has N stars right now"
- The device a child uses (an iPad, for example) now shows "A parent needs to finish a one-time setup on this device". Tap it, enter the parent PIN, and you're done
- If a child is deleted on the device that created the family and another device taps "Keep", the child now comes back with their stars instead of zero
- Before "Clear Only This Device" on the device that created the family, any stars not yet sent are sent first, and you're told how many are still waiting before you confirm
- On the device that created the family, the card for stars that don't match the family data now offers only "Use Family Data", so "Add to Family" can no longer add stars twice. To add stars, use "Correct Stars" in Settings > Children
- Family Members now marks devices that haven't synced in a while: "Inactive" after 30 days and "No sync for 60+ days" after 60 days. Open the app on that device to sync once and the label goes away
```

### 第三輪追加（1.17.2／1.17.3 同步另案，隨 build 13 一起出；草稿，送審前請 Austin 確認）

**追加 695 字元；與前兩輪合計 3,926 字元（換行以 CRLF 計 3,944，上限 4,000）**

貼上時接在第二輪最後一條之後：

```
- With several devices syncing on one Apple ID, "Leave Family" or "Clear Only This Device" removes only that device's record; stars and family data on the others are untouched
- A device with a large backlog of star changes can now finish "Start Two-Way Sync", and sync no longer stalls when changes pile up or the creating device stays closed for long
- A device returning after a long idle period no longer adds stars that already reached the family a second time
- After another device deletes a child, this device keeps the child's stars for 30 more days, so restoring the child in that time brings the stars back
- Sync status now shows how many star changes are still queued on this device
```

### 第四輪草稿（1.17.4）（同 Apple ID 的重複資料與加入守門、舊版裝置；待實作合併後對照實際行為定稿）

**追加 1,125 字元；與前三輪合計 5,053 字元（換行以 CRLF 計 5,077）——超過上限 4,000，定稿前必須精簡**

貼上時接在第三輪最後一條之後：

```
- When a child appears more than once on devices with the same Apple ID (for example, an iPad joined with the family code and iCloud then brought over the original family), Overview and Settings > Children show a notice. Tap "Review and merge" to see each copy's stars, task history and diary entries, then enter the parent PIN to merge them into one. Tasks, rewards, growth records and diary entries all move over, and a backup is saved first
- When a child has more than one copy, sync always uses the stars from the same copy, so an older copy can no longer overwrite them
- Two children who only share a name are pointed out but never merged automatically
- Entering the family code on a device signed in to the Apple ID that created the family no longer creates a second family. The app waits for iCloud to bring the original family and connects it automatically, or you can still choose to create one on this device
- Devices on the same Apple ID still running an old version (1.7 or earlier) no longer show the "收到同步資料" (sync data received) prompt. If it still appears, tap "略過" (Skip) and update to the latest version
```

精簡寫法（450 字元；換行以 CRLF 計 452）：用它取代上面整塊時，四輪合計約 4,378，仍需再從第二輪刪掉約 400 字元：

```text
- If a child appears more than once on devices sharing an Apple ID, Overview and Settings > Children offer "Review and merge" (parent PIN; a backup is saved first). Children who only share a name are never merged
- A device on the family creator's Apple ID that enters the family code now waits for iCloud instead of creating a second family
- Old versions (1.7 or earlier) on the same Apple ID no longer show the sync data prompt; please update them
```

---

## ja（日本語）

**第一輪定稿文字　554 字元**

```
双方向同期がより安定：ほしが減ったり消えたりしなくなり、保護者がほしを直接調整できるようになりました

- 修正：家族コードで参加した端末で初めて双方向同期を始めると、片方向の同期中にその端末で増やしたほしが、ファミリーを作成した端末の古い数に戻ってしまうことがありました。画面に「この端末で多いほしを残す（おすすめ）」を追加し、はじめからオンにしています。開始後もその端末のほしはそのまま残り、多いぶんはファミリーを作成した端末に送られます
- すでにアップデートしてほしが減ってしまった場合は、「設定 > データ管理 > 双方向同期前のバックアップ」で、そのとき自動で保存されたバックアップの「このバックアップのほしを復元」をタップしてください。保護者PINを入力すると、バックアップのほうが多いほしをワンタップで戻せます。変わるのはほしだけで、ほしが減ることはありません
- 保護者がほしを直接調整できるようになりました：「設定 > お子さまの管理」でお子さまを選び、「ほしを調整」から保護者PINを入力して正しい数を入れてください。差分は1件の調整として家族全員に同期されます。適用する前に「累計のほしがN個になります（レベルX）」と表示し、減らす方向に調整すると累計のほしとレベルも一緒に変わります
```

### 第二輪追加（草稿，待實作合併後對照實際行為定稿）

**追加 957 字元；與第一輪合計 1,512 字元（換行以 CRLF 計 1,526，上限 4,000）**

貼上時接在第一輪最後一條之後：

```
- 「この端末で多いほしを残す（おすすめ）」は、「双方向同期の前」のどの画面でも使えるようになりました。初回に加えて、家族データを設定し直したあとにもう一度同期を始めるときも多いほしを残せます。同じApple IDの2台目の端末で「開始後はN個になります」と誤って表示されることもなくなりました
- ファミリーを作成した端末を長いあいだ開いていなくても、まだ送れていないほしが画面から消えなくなりました。設定とホームに「ファミリーを作成した端末はN日間同期していません」と表示し、その端末でアプリを開くとほしが家族のデータに入ります
- 毎日達成ボーナスの全勤のほしが、7日たつと消えてしまう問題を修正しました。ファミリーを作成した端末を数日あとに開いても、そのぶんが加わります
- ほしの調整では、適用する前に「累計のほしがN個になります（レベルX）」と表示します。間違って増やしたあとに調整し直すと、累計のほしとレベルも元の数に戻ります
- 同じバックアップから復元できるのは、お子さまごとに1回だけです。「このバックアップのほしを復元」を2回タップしても二重には加わりません。確認画面には「ファミリーのデータは現在N個」も表示します
- お子さまが使う端末（iPadなど）にも「保護者がこの端末で1回だけ設定を完了する必要があります」と表示します。タップして保護者PINを入力すれば完了です
- ファミリーを作成した端末でお子さまを削除したあと、別の端末で「残す」をタップしても、お子さまのほしが0になりません
- ファミリーを作成した端末で「この端末だけを消去」を選ぶ前に、まだ送れていないほしを先に送信し、未送信の件数を表示してから確認します
- ファミリーを作成した端末では、ほしが家族のデータと合わないときの確認カードに「家族のデータに合わせる」だけを表示します。「家族のデータに加える」でほしが二重に加わることはなくなりました。ほしを足したいときは「設定 > お子さまの管理」の「ほしを調整」を使ってください
- 「家族のメンバー」で、しばらく同期していない端末に印を付けます。30日以上は「長期間未同期」、60日以上は「60日以上同期なし」と表示し、その端末でアプリを開いて一度同期すると消えます
```

### 第三輪追加（1.17.2／1.17.3 同步另案，隨 build 13 一起出；草稿，送審前請 Austin 確認）

**追加 472 字元；與前兩輪合計 1,984 字元（上限 4,000）**

貼上時接在第二輪最後一條之後：

```
- 同じApple IDの複数の端末で同期しているとき、そのうち1台で「ファミリーから退出」や「この端末だけを消去」を選んでも、その端末の記録だけを取り除き、ほかの端末のほしや家族のデータには影響しません
- ほしの変更がたくさんたまった端末でも「双方向同期を開始」を最後まで進められるようになりました。変更が多いときや、ファミリーを作成した端末を長く開いていないときも、同期が止まらなくなりました
- 長いあいだ開いていなかった端末が同期に戻っても、すでに家族に届いているほしが二重に加わることはありません
- ほかの端末でお子さまを削除したあとも、この端末はお子さまのほしのデータを30日間残します。その間にお子さまを復元すると、ほしも戻ります
- 同期の状態に、この端末で送信待ちのほしの変更の件数を表示します。双方向同期の停止中にこの端末を消去するときは、まだ送れていないほしの変更や削除の記録の件数を先にお知らせします
- アーカイブ済みのタスクの割り当てを復元するときは、「アーカイブしたタスクとごほうび」で先に戻すようご案内します
```

### 第四輪草稿（1.17.4）（同 Apple ID 的重複資料與加入守門、舊版裝置；待實作合併後對照實際行為定稿）

**追加 543 字元；與前三輪合計 2,529 字元（換行以 CRLF 計 2,554，上限 4,000）**

貼上時接在第三輪最後一條之後：

```
- 同じApple IDの端末で同じお子さまのデータが複数あるとき（たとえばiPadで家族コードから参加したあと、iCloudが元のファミリーも運んできた場合）、ホームと「設定 > お子さまの管理」にお知らせを表示します。「確認して統合」で、それぞれのほし、タスクの記録、日記の件数を確認でき、保護者PINを入力すると1つに統合します。タスク、ごほうびの交換、成長の記録、日記はすべて移され、統合の前に自動でバックアップします
- 同じお子さまのデータが複数あっても、同期では常に同じデータのほしを使い、古いデータの数で上書きされることはなくなりました
- 名前が同じでも別々のデータのお子さまは、お知らせだけで自動では統合しません
- ファミリーを作成したApple IDでサインインしている端末で家族コードを入力しても、ファミリーをもう1つ作らず、iCloudが元のファミリーを運んでくるのを待って自動でつなぎます。待てないときは、この端末に作成することもできます
- 同じApple IDで古いバージョン（1.7以前）を使っている端末に、「收到同步資料」（同期データを受信）が表示されなくなりました。表示された場合は「略過」（スキップ）をタップし、最新版にアップデートしてください
```
