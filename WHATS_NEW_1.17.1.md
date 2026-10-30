# What's New — 1.17.1 (12)（熱修草稿，2026-10-30）

> 貼到 App Store Connect → 1.17.1 →「此版本的新功能」欄位。語氣比照 `APPSTORE_COPY_1.17.md` 第一節。
> 背景：1.17.0 用家庭代碼加入的裝置（成員裝置）第一次開始雙向同步時，這台在單向期間多加的星星會被改回建立家庭那支手機的舊數字，畫面上沒有保留的選項；App 也沒有讓家長直接調整星星的地方。
> 按鈕與路徑名稱照 App 內字串（Localizable.xcstrings）：「保留這台多出的星星（建議）」「設定 → 資料管理 → 雙向同步前的備份」「還原這份備份的星星」「設定 → 小孩管理」「校正星星」。
> 尚未定稿：送審前請 Austin 確認文字，並以 python `len()` 重算字元數。
> **出版本注意：build 號（CURRENT_PROJECT_VERSION）不可小於 Production appconfig-v1 的 minBuild（目前 4）**，也不要從 1 重新起算：`AppConfigSwitch` 拿 CFBundleVersion 的整數和 minBuild 比（`AppConfigSwitch.swift:146-147`、`:249`），低於 minBuild 的 build 一律走 1.16 單向路線，雙向同步整個關掉。所以這一版是 1.17.1 (12)，比已送審的 1.17.0 (11) 大。

---

## zh-Hant（繁體中文，主要語言）

```
修正雙向同步後星星變少的問題，並新增家長直接校正星星

- 修正：用家庭代碼加入的裝置第一次開始雙向同步時，這台在單向期間多加的星星會被改回建立家庭那支手機的舊數字。現在畫面上多了「保留這台多出的星星（建議）」，預設打開：開始之後這台維持原本的星星，多出的星星會傳回建立家庭的那支手機
- 已經更新過、星星變少了：到「設定 → 資料管理 → 雙向同步前的備份」，在當時自動存下的備份按「還原這份備份的星星」，輸入家長 PIN 後就能一鍵補回備份裡比現在多的星星；只動星星，不會減少任何星星，也不會改到其他資料
- 家長可以直接校正星星：到「設定 → 小孩管理」點小孩，按「校正星星」，輸入家長 PIN 後填入正確的星星數。差額會記成一筆調整、同步給全家；往下校正時累積星星不會減少，等級不會倒退
```

---

## en-US（English）

```
Fixes stars going down after two-way sync, and lets parents correct stars directly.

- Fixed: the first time a device that joined with the family code started two-way sync, the extra stars it had collected while sync was one-way were set back to the older count from the phone that created the family. The screen now has "Keep the extra stars on this device (recommended)", on by default: the device keeps its stars after starting, and the extra stars are sent to the phone that created the family
- Already updated and lost stars? Go to Settings > Data > Backups Before Two-Way Sync, choose the backup saved at that time and tap "Restore Stars from This Backup". After the parent PIN, any stars the backup has more of come back in one tap. Only stars change, and no stars are ever taken away
- Parents can now correct stars directly: in Settings > Children, tap a child, then "Correct Stars", enter the parent PIN and type the right number. The difference is saved as one adjustment and synced to the whole family. Lowering the count never reduces total stars earned, so levels never go down
```

---

## ja（日本語）

```
双方向同期のあとでほしが減ってしまう問題を修正し、保護者がほしを直接調整できるようになりました

- 修正：家族コードで参加した端末で初めて双方向同期を始めると、片方向の同期中にその端末で増やしたほしが、ファミリーを作成した端末の古い数に戻ってしまうことがありました。画面に「この端末で多いほしを残す（おすすめ）」を追加し、はじめからオンにしています。開始後もその端末のほしはそのまま残り、多いぶんはファミリーを作成した端末に送られます
- すでにアップデートしてほしが減ってしまった場合は、「設定 > データ管理 > 双方向同期前のバックアップ」で、そのとき自動で保存されたバックアップの「このバックアップのほしを復元」をタップしてください。保護者PINを入力すると、バックアップのほうが多いほしをワンタップで戻せます。変わるのはほしだけで、ほしが減ることはありません
- 保護者がほしを直接調整できるようになりました：「設定 > お子さまの管理」でお子さまを選び、「ほしを調整」から保護者PINを入力して正しい数を入れてください。差分は1件の調整として家族全員に同期されます。減らす方向に調整しても累計のほしは減らず、レベルが下がることはありません
```
