# 點點任務 1.17 實測速查表（雙機實測當天用：A＋家裡的 iPad、正式遠端開關、build 4）
> **來源**：同資料夾 `TWO_PHONE_TEST_1.17.md`（2026-09-25 改寫版，1181 行，SHA-1 `b3474d610782718261d04cdbf73eee31cc12a830`，下稱「腳本」）。本表把腳本濃縮成當天照著做的版本，步驟、預期與停止條件都沿用腳本；要查理由、程式依據時，照每段標的「腳本 §x」去查。
> **舊速查表**（B＝太太的手機、同步實驗室強制開啟、09:30–18:15）在 `git show 5bff3e2:RUNSHEET_1.17.md`，已作廢。
> **怎麼用**：每一段照「做 → 看到 → 通過 → 停」走。「R0–R7」是腳本 §9 的退回步驟，精簡版在本表第七節。**Console 寫入 C1–C8 每一次都要 Austin 當場授權**（第八節）。
> **記號**：A＝主手機（mchiao，建立者）；B＝家裡的 iPad（sunfly＝太太的 Apple ID，成員；2-3 起暱稱「家裡的 iPad」）；W＝太太的手機（也是 sunfly，**全程不開點點任務**）；Mac。17＝測試寶17，乙＝測試寶17乙。星星寫「目前／累積」，「17 A 4／B 4」指兩台的目前星星。

---

## 一、結論與當天記錄欄

- **前一天準備約 60–90 分**（第四節 P0–P6，含唯一一次實測前的 Console 寫入 C1）。
- **當天從 0:00 算，必做約 4 小時**（不做 m1、9B-4、10-6b），全部做約 4 小時 30 分。唯一的長等待是段 7 到段 9 的 60 分延遲刪除，已用 5-1、5-2 與段 9B（朋友情境＋錄影）填滿。
- **收尾不關開關**：做完就是送審狀態 Console {memberSyncEnabled 1, generation 1（做了 10-6b 是 2）, minBuild 4, heldChildDeletionHours 24}。
- **開工前一定要成立**（腳本 §0.1，任何一條不成立就不開始）：
  1. A、iPad 都是 1.17.0 (4)（設定 → 關於與隱私 →「版本」）。
  2. 兩台 TestFlight「自動更新」關掉。
  3. 兩台同步實驗室「本機開關覆寫」＝「跟隨遠端開關」、`override: none`。
  4. W 已照腳本 §1.5 處理完、從多工畫面滑掉、沒在跑。
  5. Console appconfig-v1＝{0, 0, 4, 24}（C1 已做）；family-FSXLS3UC5F 沒有 ext 欄位。
  6. TestFlight 拿得到 build 4 的只有 mchiao、sunfly。
  7. 沒有其他登入 mchiao 或 sunfly、裝著點點任務的裝置（W 是已知例外）。
  8. iPad 和 Mac 已配對，`bk2 pre` 兩台結束碼 0。
  9. **iPad 從前一晚 P2 起沒有人用過點點任務**（iPad 還是 1.16 的單向成員，在上面做的修改段 2 會被列出、移除）；W 也沒開過。
- **今晚先做（5 分）**：把**這一版**的 `TWO_PHONE_TEST_1.17_ddsummary.sh`（合併後的 repo 根目錄，或分支 claude/1.17-twoway）複製成 `~/DianDianTest117/ddsummary.sh`，`shasum` 要是 `aece371675816b004201593310771748976d4f03`（Mac 上原本那份是舊版 `b703dbd…`）；Mac 終端機貼好三.4 的小工具（DA＝A、DB＝iPad 的 Identifier）。

**當天記錄欄**

| 項目 | 值 |
|---|---|
| W 的版本（P1）／太太有沒有在 W 上做過沒傳到 A 的修改 | |
| iPad 的 App Store 帳號／起始狀態（原本裝 1.16，或新裝走「家庭代碼遺失」） | |
| 兩台的 devicectl Identifier | A： iPad： |
| Angela 目前／累積（段 0） | |
| Patty 目前／累積（段 0） | |
| A「審核」有沒有 Angela、Patty 的待審核項目（錄影要避開） | |
| E1（2-2，Console 的 extEpoch） | |
| 2-3 的備份檔名 | FSXLS3UC5F-…json |
| T（段 7，iPad 按「刪除」的時間） | T＋60＝ |
| 9B-4（選做）：提示／觀察一／觀察二 | |
| E2（10-5）／E3（10-6b） | |
| 送審狀態 Console | {1, , 4, 24} |

---

## 二、時間表

### 二.1 一條線看完

```
 前一天 ┬ P0 ASC 看測試員（只看）→ P1 W 處理、滑掉 → P2 iPad 裝 build 4、進家庭、冒煙、配對
        ├ P3 A 裝 build 4 → P4 bk2 pre、兩台匯出 → P5 C1 minBuild 0→4（授權）→ P6 看兩台
 當天   │
 0:00 ─ ┬ 段 0  §5 檢查、bk2 base、Console 快照
 0:20 ─ ├ 段 1  開關關閉＝1.16：建測試資料、審核、iPad 單向修改；bk2 s1
 0:55 ─ ├ 段 2  C2 開（授權）→ iPad 等待字樣 G6 → A 寫開 → iPad §6 → A 總覽橫幅 G1 → 允許；bk2 s2＋Console   ← 風險最高
 1:30 ─ ├ 段 3  iPad 的修改傳回 A
 1:42 ─ ├ 段 5  iPad 刪任務、A 復原
 1:54 ─ ├（選做）m1
 2:01 ─ ├ 6-0  C3 延遲 1 小時（授權）；6-1 iPad 刪乙、A 撤銷
 2:13 ─ ├ 段 7  iPad 再刪乙 → 記 T ─────────────────────────┐
 2:16 ─ ├ 5-1、5-2                                        │ 60 分等待
 2:26 ─ ├ 段 9B 朋友情境＋錄審核影片（9B-1、9B-2 錄；9B-3）      │
 2:56 ─ ├（緩衝）影片、截圖傳 Mac                              │
 3:15 ─ ├ 段 9  到期 → A 兩段式卡按保留 → C4 延遲改回 24（授權）◄┘
 3:25 ─ ├（選做）9B-4 iPad 時鐘快 10 分：提示＋彈回觀察
 3:37 ─ ├ 段 10 m4＋Console；C5 關 → iPad 還原 → 關閉期間兌換 17c → C6 換世代 → C7 開 → 舊世代卡
        │       →（選做 10-6b、C8）→ 全部套用 → iPad §6.5 → 同意；m5            ← C5–C8 都要授權
 4:14 ─ ├ 收尾  確認送審狀態、清測試資料、bk2 final
 4:30 ─ ┴ 結束（必做約 4:00）
```

### 二.2 逐段時刻

| 時刻 | 段 | 分鐘 | 內容 | 同時可做 | 腳本 |
|---|---|---|---|---|---|
| 0:00–0:20 | 段 0 | 20 | §5 檢查、bk2 base、Console 快照 | 拉容器時做 Console | §5、§7 段 0 |
| 0:20–0:55 | 段 1 | 35 | 1-1～1-3、bk2 s1 | — | §7 段 1 |
| 0:55–1:30 | 段 2 | 35 | C2、2-1～2-4、bk2 s2＋Console＋重開檢查 | 拉容器時做 Console | §7 段 2 |
| 1:30–1:42 | 段 3 | 12 | iPad 修改傳回 A | — | §7 段 3 |
| 1:42–1:54 | 段 5 | 12 | 刪任務、復原 | — | §7 段 5 |
| 1:54–2:01 | m1（選做） | 7 | bk2 m1 s2 | — | §7 段 5 後 |
| 2:01–2:13 | 6-0、6-1 | 12 | C3、刪乙、撤銷 | — | §7 6-0、6-1 |
| 2:13–2:16 | 段 7 | 3 | 再刪乙、記 T | — | §7 段 7 |
| 2:16–2:26 | 5-1、5-2 | 10 | 兩邊加星 | 等待期 | §7 5-1、5-2 |
| 2:26–2:56 | 段 9B | 30 | 9B-1～9B-3、錄影 | 等待期 | §7 段 9B |
| 2:56–3:15 | 緩衝 | 19 | 影片後製、截圖改名 | 等待期 | §7 段 9B |
| 3:15–3:25 | 段 9 | 10 | 必須已過 T＋60；C4 | — | §7 段 9 |
| 3:25–3:37 | 9B-4（選做） | 12 | 時鐘快 10 分 | — | §7 9B-4 |
| 3:37–4:14 | 段 10 | 37 | m4、C5–C7（C8 選做）、m5 | 拉容器時做 Console | §7 段 10 |
| 4:14–4:30 | 收尾 | 16 | 送審狀態確認、清測試資料、bk2 final | 拉容器時做最終 Console | §10 |

### 二.3 等待時間拿來做什麼

| 等待 | 多久 | 同時做 |
|---|---|---|
| 每次拉容器（bk2） | 2–5 分 | Console 快照（段 0、段 2 末、10-0、收尾）；截圖 AirDrop 到 Mac |
| 延遲刪除 T → T＋60 | 60 分 | 5-1、5-2、段 9B、影片後製 |
| 2-2、10-6 按「立刻重讀開關」之後 | 10 秒 | 數到 10 再看診斷（寫開會補跑一輪） |
| 1-2、9B-2 的「1 分鐘後再同步一次」 | 1 分 | 拍截圖 |

### 二.4 落後時怎麼辦

- 先劃掉 9B-4、10-6b、m1（約省 27 分）。
- 段 2 做不完 → 照腳本 §9「中途停下來」把開關關好（C2 改回 0，要授權；A 寫過開就重讀兩次），改天從段 0 重來（generation 要加 1，腳本 §9 R0 第 5 步）。
- **段 6 到段 9 一定同一天做完**（C3 的 1 小時延遲）。
- 不管多晚，收尾一定做完：收尾不關開關，但 W 的處理（腳本 §1.5）要跟著做。

---

## 三、全程規則卡

### 三.1 禁止（腳本 §2.2）

- A、iPad 都不按「刪除整個家庭」「只清除這台裝置」「離開家庭並清除這台裝置」「清除這台裝置的資料」。**W 不開點點任務。**
- 任何卡片都不按紅色「刪除」。唯一例外：收尾時 A 刪「測試寶17」「測試寶17乙」，以及 iPad 上名字是這兩位的兩段式卡片。
- **兌換請求只按「同意」，不按「拒絕」**。
- 不對 Angela、Patty 做任何會動星星的操作。錄影時 A「審核」頁有他們的項目 → 只錄、不按、事後打馬賽克。
- 不按［加進家庭］；出現任何星星確認卡先截圖，照 R2。
- 不動旅行回憶；不切換「啟用 iCloud 同步」與旅行共享開關。
- 不刪 App；A 不裝 Debug build；模擬器不登入 mchiao 或 sunfly。
- **同步實驗室的「本機開關覆寫」全程是「跟隨遠端開關」**（只有 R0／R3 的煞車才改「強制關閉」）。
- Console 只做 C1–C8（第八節），一律開發者模式，不按「Act as iCloud Account」、不按 Reset Development Environment，**每一次都要 Austin 當場授權**。

### 三.2 看到這些就 R0（腳本 §2.3）

- Angela、Patty 的星星、任務、成長紀錄、日記，任何一項和 base 不同。
- A 出現紅字、「這個家庭已被刪除」頁或「你已被移出這個家庭」頁。
- A 出現任何真實小孩的刪除卡片、延遲橫幅或星星確認卡。
- 任何一步的星星比帳本多（重複加星）。
- 雙向期間（2-2 之後到 10-1 之前、10-6 之後），ext 那一行不是因為 Console 的修改而變成 `on=false`，或 iPad 的雲端共享卡突然變成「雙向同步暫停中」。

**不是 R0**：A 同步實驗室「家庭記錄在開關關閉之後還沒換過世代，開關不會重新打開。…」→ R7（段 10 順序錯時的預期保護）。

### 三.3 固定操作（腳本 §3.3）

- **【進家長】**：「誰在使用？」→「家長管理」→ 家長 PIN（A 用 A 的；**iPad 用 W 的家長 PIN，兩台共用**）。
- **【切小孩 X】**：家長管理台的離開箭頭（手繪塗鴉與經典簡約在左上角，糖果貼紙與清爽繪本在右上角）→「誰在使用？」→ X。回家長：小孩畫面左上角小房子 →「誰在使用？」→【進家長】。
- **【小孩送出 T】**：小孩「今天」→「今天的任務」→ T 卡片右側圓形勾勾（變沙漏；送出後自己會同步一次）。
- **【通過 T】**：家長「審核」→「待審核」→ T「通過」。**【退回 T】**：T「退回」→「退回原因」填「測試退回」→ 右上「確定退回」。
- **【同步實驗室】**：設定 → 最下面「關於與隱私」→ 連點「版本」7 次 → 家長 PIN →「同步實驗室」；看完按右上「完成」。
  - 「遠端開關狀態」：可信／不可信／無法驗證／從未成功讀取，下面「讀取時間」與摘要，例如 `on=false gen=0 minBuild=4 heldHours=24`（AppConfig 快取，不是家庭記錄）。
  - 「診斷」由上到下：**ext 那一行**、它的「讀取時間：時:分:秒」、（只在 A、重開被擋時）紅字（R7）、`override:`（全程 `none`）、`state:`（例如 `role=member activated=true gen=0`；從沒走過雙向是 `-`）、`upload:`、`creatorRound:`（例如 `members=1/1 … applied=1 confirm=0 … deletions=0 delayed=0 due=0 vaulted=0 attempts=1`）、`memberRecord:`。
  - **ext 那一行**＝這次開 App 最後一輪**開始時**讀到的 family-FSXLS3UC5F：開啟時 `ext on=true gen=0 epoch=1A2B3C4D`；關閉中多 `offEpoch=`（**和 epoch 相同＝關閉之後還沒換過世代**，A 重開會被擋）；「ext：記錄上沒有擴充欄位（開關從沒開過）」＝2-2 之前；「ext：這次開 App 還沒讀到家庭記錄」＝等一下或重讀；「ext：雲端沒有這個家庭的記錄」＝A 出現就 R0。**每次都看讀取時間是不是剛剛。**
- **【重讀開關】**：【同步實驗室】→「立刻重讀開關」→ 讀取時間更新、摘要是預期值 → **數到 10**（同步還在跑）→ 看診斷 →「完成」。一定會跑一輪家庭同步。
  - **A 寫「開」：按一次**就看得到 `on=true`（寫開之後同一次同步補跑一輪）。
  - **A 寫「關」、或關閉中換世代：一律按兩次**，以第二次之後的結果為準（開關的值一變，重讀有時會另外排一輪，第一次就可能已是新值；兩次都一樣也無害）。
- **【A 同步】／【B 同步】**：雙向路線＝設定 →「iCloud 同步」→「立即同步並檢查狀態」（A 另外會強制查新成員）；1.16 路線＝用【重讀開關】（那顆按鈕在 1.16 路線不跑家庭同步），或按 Home、等 60 秒以上再點回。
- **【一輪來回】**（兩台都雙向時）：【B 同步】→ 等 10 秒 →【A 同步】→ 等 10 秒 →【B 同步】。
- **【看星星】**：設定 →「小孩管理」每一列「等級名 · N 星」；累積在小孩「我的」tab 的「累積已獲得」。
- 截圖 AirDrop 到 `~/DianDianTest117/shots/`，檔名「段-步-裝置-內容」；來不及就整批傳，事後由 Claude 改名。

**路線表**（決定【A 同步】【B 同步】怎麼按）

| 時段 | A | iPad |
|---|---|---|
| 準備、段 0、段 1、2-2 之前 | 1.16 | 1.16 |
| 2-2 之後、2-3 之前 | 雙向 | 1.16（下一輪起要檢視） |
| 2-3 之後到 10-1 之前 | 雙向 | 雙向 |
| 10-1 之後到 10-3 之前 | 1.16 | 雙向 |
| 10-3 之後到 10-6 之前 | 1.16 | 1.16 |
| 10-6 之後到 10-7 之前 | 雙向 | 1.16 |
| 10-7 之後（含收尾、送審） | 雙向 | 雙向 |

### 三.4 備份（腳本 §3.5，並行小工具 bk2；**只拉 Library**）

**裝置上**（每次都做）：雲端共享卡不是「同步中…」；沒有開著 PIN 畫面、§6 檢視或任何確認框 → 從多工畫面把點點任務往上滑掉（兩台都要備份就兩台都滑掉）。兩台都接線、解鎖。

**Mac 上，開工時貼一次這段**（新開終端機視窗要重貼；和 `~/DianDianTest117/bk.zsh` 相同，只是 DB 換成 iPad。**App 沒有 Documents 資料夾，舊版拉 Documents 會回傳 8**，9/25 真機實測）：

```zsh
# ── 備份小工具：貼進 Mac 終端機一次（新開視窗要重貼）──
DDT=~/DianDianTest117
DA="<A 的 Identifier>"          # xcrun devicectl list devices 看
DB="<iPad 的 Identifier>"

ddready() {
  [[ -f $DDT/ddsummary.sh ]] || { print -r -- "找不到 $DDT/ddsummary.sh，先放好再跑"; return 1; }
  [[ $DA != *'<'* && $DB != *'<'* ]] || { print -r -- "先把 DA、DB 換成 A 與 iPad 的 Identifier"; return 1; }
}
ddpull() {   # ddpull A|B 標籤：拉一台容器、跑摘要；成功才另存 <標籤>-<A|B>.summary.txt
  setopt localoptions clobber
  local X=$1 L=$2 D OUT part rc
  if [[ $X == A ]]; then D=$DA; else D=$DB; fi
  if [[ -e $DDT/$L-$X.summary.txt ]]; then
    print -r -- "標籤 $L 在 $X 已經有成功的備份，換一個標籤" >"$DDT/.last-$L-$X"; return 7
  fi
  OUT=$DDT/$(date +%Y%m%d-%H%M%S)-$L-$X
  print -r -- "$OUT" >"$DDT/.last-$L-$X"
  mkdir -p "$OUT" || return 9
  for part in Library; do   # App 沒有 Documents 資料夾（2026-09-25 真機實測）
    xcrun devicectl device copy from --device "$D" --domain-type appDataContainer \
      --domain-identifier com.austinweng.KidHabitTracker --source "$part" \
      --destination "$OUT/$part" >>"$OUT.pull.log" 2>&1 || return 8
  done
  zsh "$DDT/ddsummary.sh" "$OUT" >"$OUT.summary.txt" 2>>"$OUT.pull.log"; rc=$?
  (( rc == 0 )) && command cp "$OUT.summary.txt" "$DDT/$L-$X.summary.txt"
  return $rc
}
ddshow() {   # ddshow A|B 標籤 上一次標籤 結束碼
  local X=$1 L=$2 P=$3 rc=$4 OUT
  OUT=$(<"$DDT/.last-$L-$X")
  print -r -- "===== $X｜$L｜結束碼 $rc｜$OUT"
  case $rc in
    0) sed -n '1,/^== 全勤/p' "$DDT/$L-$X.summary.txt"
       if [[ -n $P ]]; then
         print -r -- "----- diff $P-$X → $L-$X（沒有輸出＝完全相同）"
         diff "$DDT/$P-$X.summary.txt" "$DDT/$L-$X.summary.txt"
       fi ;;
    7) ;;
    8) print -r -- "拉容器失敗（devicectl 訊息）："; tail -5 "$OUT.pull.log" ;;
    *) print -r -- "摘要失敗（2＝找不到 store，1＝查詢失敗）："; [[ -f $OUT.pull.log ]] && tail -5 "$OUT.pull.log" ;;
  esac
}
bk2() {      # bk2 這次標籤 [上一次標籤]：兩台同時拉
  setopt localoptions nomonitor
  ddready || return 1
  local L=$1 P=${2:-} pa pb ra rb
  ddpull A "$L" & pa=$!
  ddpull B "$L" & pb=$!
  wait $pa; ra=$?
  wait $pb; rb=$?
  ddshow A "$L" "$P" $ra
  ddshow B "$L" "$P" $rb
  print -r -- "== 結束碼 A=$ra B=$rb（兩個都要是 0；只有一台不是 0 就用 bk1 重拉那一台）"
}
bk1() {      # bk1 A|B 這次標籤 [上一次標籤]：只拉一台（重拉用）
  ddready || return 1
  ddpull "$1" "$2"; local rc=$?
  ddshow "$1" "$2" "${3:-}" $rc
  print -r -- "== 結束碼 $1=$rc（要是 0）"
}
```

**標籤表**（B＝iPad）

| 標籤 | 什麼時候 | 指令 |
|---|---|---|
| pre | 前一天 P4（兩台都裝好 build 4 之後） | `bk2 pre` |
| base | 段 0 | `bk2 base pre` |
| s1 | 段 1 末 | `bk2 s1 base` |
| s2 | 段 2 末 | `bk2 s2 s1` |
| m1（選做） | 段 5 之後 | `bk2 m1 s2` |
| m4 | 10-0 | `bk2 m4 m1`（沒做 m1 就 `bk2 m4 s2`） |
| m5 | 10-8 之後 | `bk2 m5 m4` |
| final | 收尾第 4 項 | `bk2 final base` |
| r0 | 緊急停止時 | `bk2 r0 <上一個標籤>` |

**成功判定（每次都看）**：結束碼兩個都是 0；第一行版面和 pre 相同；「家庭」下面剛好一列；「成員」有 Angela、Patty 各一列。不成立 → 那一台 `bk1` 重拉；還是不行，準備階段就不開測，實測中就停下來回報。

**重開檢查（雙向期間的 s2、m1、m4、m5、final 一定做）**：重開兩台，等第一輪同步完（ext 那一行還是「還沒讀到家庭記錄」就再等或重讀）：A 設定頁仍有「家庭成員」、iPad 雲端共享卡不是「雙向同步暫停中」、兩台 ext 那一行 `on=true`、沒有 `offEpoch=`（s2、m1、m4 是 `gen=0 epoch=<E1>`；m5、final 是 `gen=1 epoch=<E2>`，做了 10-6b 是 `gen=2 epoch=<E3>`）。任何一項不對 → R0。

---

## 四、前一天準備（腳本 §4）

| 步 | 做 | 看到／通過 | 停 |
|---|---|---|---|
| **P0** ASC（只看） | App Store Connect → 點點任務 → TestFlight：1.17.0 (4) 只在內部群組「測試」；「測試」的測試人員只有 mchiao、sunfly，看 sunfly 的狀態；外部群組「Family」沒有 build 4、公開連結關閉 → 截圖 | sunfly 是「已接受／已安裝」；只到「已邀請」就重寄邀請、在 iPad 上接受 | 名單上有別人、或 build 4 在 Family → 先處理，不開測 |
| **P1** W | 問太太最近有沒有在 W 上做過沒傳到 A 的修改；看 W 的「版本」（TestFlight 版就關自動更新、同步實驗室選「跟隨遠端開關」）；「啟用 iCloud 同步」要開；W 在前景連 Wi-Fi 開 1–2 分鐘 → **從多工畫面滑掉** | 記下 W 版本與太太的回答 | 太太不能接受她的單向修改被移除 → 先處理或改天 |
| **P2** iPad | 日期與時間「自動設定」、Wi-Fi、iCloud＝sunfly 而且「iCloud 雲碟」開著、低耗電關、自動鎖定「永不」→ 看 App Store 帳號（sunfly 最好；mchiao 也可；別的帳號就暫時改登 sunfly）→ TestFlight 裝 1.17.0 (4)、關自動更新 → 進家庭：**原本裝 1.16** 直接打開；**原本沒裝**：等「正在從 iCloud 載入你的資料…」自己結束（**不按「先不等了，直接開始」**）→「誰在使用？」有 Angela、Patty →【進家長】（W 的 PIN）→ 設定 →「家庭代碼遺失」→「輸入原本的家庭代碼」→ `FSXLS3UC5F` →「重新連結」→「重新連結原本的家庭」→「重新連結」（萬一跳出「設定家長 PIN」：設成和 W 相同、太太知道的 PIN，兩台共用）→ 當機冒煙（家長五分頁、設定捲到底、旅行回憶、約定；小孩四分頁）→ 同步實驗室看一次 → 接 Mac、信任、`xcrun devicectl list devices`（要開發者模式就開：設定 → 隱私權與安全性 → 開發者模式，重開機後確認；Austin 9/26 已同意）| 家庭代碼 FSXLS3UC5F；雲端共享卡中性說明「你是用家庭代碼加入的家長。…」；版本 1.17.0 (4)；`override: none`、`state: -`、ext「記錄上沒有擴充欄位」；冒煙不閃退 | **出現「建立新家庭／加入現有家庭」→ 停，一個都不要按**（W 的資料還沒鏡射到，或 iPad 的「iCloud 雲碟」沒開；檢查 W 的「啟用 iCloud 同步」、等幾分鐘重開）；**不要按「建立新的家庭代碼」**；閃退 → 停、接 Mac 拉紀錄；原本是別的家庭 → 停、回報；開了開發者模式還是拉不下容器 → 不開測 |
| **P3** A | TestFlight 裝 1.17.0 (4)（A 現在是 (3)）、關自動更新；**不要刪 App** → 版本、家庭代碼、小孩、雲端共享卡沒紅字 → 同步實驗室 → 自動鎖定「永不」 | `override: none`、`state: -`、ext「記錄上沒有擴充欄位」 | 看到 4EE7QP 或舊小孩 → 連到 Development，立刻停 |
| **P4** 備份 | 兩台滑掉 → `bk2 pre` → 重開 → 兩台「匯出家庭資料」、A「日記備份」AirDrop 到 Mac | 兩台結束碼 0；`pre-A`／`pre-B` 的「真實小孩逐人明細」不同的地方＝W／iPad 的單向修改，交給 Claude 看、Austin 決定能不能接受 | iPad 拉不下來 → 不開測 |
| **P5 C1** | 【Console 寫入 C1｜要授權】minBuild 0→4（第八節） | appconfig {0, 0, 4, 24}、Modified By `_1095e3d7…` | 值不對 → 改回、回報 |
| **P6** | 兩台【重讀開關】 | 摘要 `on=false gen=0 minBuild=4 heldHours=24`、可信、`override: none`、`state: -`、ext「記錄上沒有擴充欄位」、讀取時間剛剛 | A「無法驗證」→ 冷啟動再看；還是一樣 → 停 |

這一晚 A 照常用；**iPad 從 P2 起到實測結束都不要用點點任務**（iPad 還是 1.16 的單向成員：在上面交任務、審核、加扣星都只留在 iPad，段 2 的 §6 會列出、移除，超出段 0 同意的範圍就得停在段 2）；**W 仍然不開點點任務**。

---

## 五、主線

### 段 0｜0:00–0:20｜腳本 §5、§7 段 0

- **做**：腳本 §5 清單（W 沒被打開、兩台設定、`override: none`、記 Angela／Patty 基準、A「審核」有沒有真實小孩的項目、Mac、專注模式）→ 兩台滑掉 → `bk2 base pre` → 拉容器時做 Console 快照 → 重開 → **比對 base-A 與 base-B 的「真實小孩逐人明細」**，差異交給 Claude 整理、Austin 同意（段 2 的 §6 會列出、移除它們）。
- **看到**：Console：family-FSXLS3UC5F 沒有 ext 欄位、沒有 tombstone、FamilyMember 0 筆、appconfig {0, 0, 4, 24}。
- **通過**：兩台結束碼 0、家庭一列、Angela 與 Patty；Console 四項都對。**從這一刻起 base 就是真實小孩的基準**（`pre → base` 的差異只當參考，前一晚 A 照常使用）；base-A／base-B 的差異 Austin 已同意。
- **停**：Console 已經有 ext 欄位或 FamilyMember → 有東西先開過開關，回報。

### 段 1｜0:20–0:55｜規格第 1 步｜腳本 §7 段 1

路線：兩台都是 1.16（同步都用【重讀開關】）。

| 步 | 做 | 看到／星星 | 通過 | 停 |
|---|---|---|---|---|
| 1-1 | A 建：測試寶17、測試寶17乙；獎勵 17（2）、17b（1）、17c（3）；任務 17-1 簡單、17-2 普通、17-3 困難、17-4 困難、17-5 普通、17-6 簡單、17-7 普通、17-8 簡單、17-9 簡單、17-10 簡單（都給測試寶17）、17乙-1 困難、17乙-0 普通（給乙，**一直不送**）；排程都「每天」→ A 重讀 → iPad 重讀 | iPad 看得到兩位測試寶、他們的任務、三個獎勵；A 有時間沒紅字；iPad 中性說明。17 0／0、乙 0／0 | iPad 全部看得到 | A 紅字「雲端服務設定中…」→ 停 |
| 1-2 | A 以乙送出 17乙-1 → 通過；A 以 17 送出 17-1、17-2、17-3 → 通過 17-1、17-3，退回 17-2 → A 重讀，1 分鐘後再一次 → iPad 重讀 | 17-2 兩台都是退回（「再試試」）。17 A 4／B 4（累積 4）；乙 3／3 | 數字如上、17-2 沒變回待審核 | A 上 17-2 變回待審核 → 停 |
| 1-3 | iPad：17 花費改 4；17b 左滑刪除；建「B單向任務17」（簡單、乙、每天）；以 17 兌換「測試獎勵17」→ iPad 重讀；A 重讀 | A 一件都看不到；iPad 沒提示、中性說明。17 A 4／B 0；乙 3／3 | A 看不到任何一件 | A 看到 → 兩台 `override:` 不是 none 或開關意外開著 → 停 |

**段 1 結束**：`bk2 s1 base`。**通過**：多兩位測試寶、3 個獎勵、約 13 筆範本與指派、今天的任務紀錄；iPad 另外多 1 筆兌換、少 1 個啟用中獎勵、多 1 個範本與指派；**Angela、Patty（含逐人明細）與其他筆數不變**。

### 段 2｜0:55–1:30｜規格第 2、3 步｜腳本 §7 段 2

前提：A 在 1-3 剛重讀過、之後沒動任何星星。

| 步 | 做 | 看到 | 通過 | 停 |
|---|---|---|---|---|
| 2-0 | **【Console 寫入 C2｜要授權】memberSyncEnabled 0→1**（第八節） | appconfig {1, 0, 4, 24} | 重新抓取值對、Modified By `_1095e3d7…` | 值不對 → 改回 0 |
| 2-1 | **iPad 先**重讀 | 摘要 `on=true gen=0 minBuild=4 heldHours=24`、可信；ext「記錄上沒有擴充欄位」；`state: -`；雲端共享卡「**建立家庭的那支手機更新到最新版後，才能開始雙向同步；開始前會先請你檢視這段期間的修改。**」（G6）；FamilyMember 0 | 看到 G6 那一句 | 還是中性說明 → 再重讀；還是一樣 → 截圖回報，**繼續 2-2**（iPad 在等待期間不合併，要馬上做 2-2） |
| 2-2 | A 重讀**一次**，數到 10 | ext `on=true gen=0 epoch=<E1>`（沒有 offEpoch）；`state: role=creator activated=true gen=0`；家長帳號共享多「家庭成員」（成員 0 位）與「這台裝置的名稱」；Console extEpoch＝E1（**抄下**，前 8 碼同 ext）、extWriter `1.17.0(4)\|…`、Modified By mchiao。星星都不變 | A 的 ext 是 `on=true … <E1>` | ext 還是「沒有擴充欄位」→ 再按一次；紅字「雲端服務設定中…」→ 腳本 §9 中途停下來；「建立者和這台記得的不同」→ 停；真實小孩星星變了 → R0 |
| 2-3 | iPad 重讀 →「完成」→ 自動跳出「開始雙向同步之前」→ PIN（W 的）→ **逐項看清單、截圖當場給 Claude** → 「給這台取個暱稱」填「家裡的 iPad」→「我知道了，開始雙向同步」→ 抄備份檔名 →「好」 | 清單至少：只有這台有＝B單向任務17、兌換「測試獎勵17」；這台改過＝測試獎勵17；這台刪掉的＝17b；星星（1）＝「測試寶17：這台 0 顆，家庭資料 4 顆」；加上段 0 比對、Austin 已同意的 W／iPad 單向修改。完成後：17 花費 2、17b 回來、兌換消失、B單向任務17 進「已封存」；卡片「已把這台的修改送到雲端，等建立家庭的手機上的家長允許後才會開始合併。」；`state: role=member activated=true gen=0`；Console FamilyMember 1 筆（sunfly、label「家裡的 iPad」）。17 A 4／B 4 | 完成畫面、17 B 4、那一句、Console 一筆 | 沒自動跳 → 雲端共享卡「開始檢視」或「開始雙向同步（有修改要先檢視）」；清單有段 0 沒同意的真實項目 →「先匯出備份」→ 不能接受就「暫時不要，維持單向」→ 腳本 §9 中途停下來；卡在「再試一次／稍後再說」→「稍後再說」→ R3 |
| 2-4 | A【A 同步】→ 總覽 → 橫幅「**「家裡的 iPad」想同步修改**」（副標「在「家庭成員」允許之後，才會合併那邊的修改」；糖果貼紙／清爽繪本有「去查看」，手繪塗鴉／經典簡約只有「›」）→ 點 → 家庭成員 →「允許」→ PIN → iPad【B 同步】。（選做：A 錄這一段當影片第一段） | 已允許的成員有家裡的 iPad；設定列「成員 1 位」；橫幅消失；`creatorRound` `members=1/1`；iPad 卡片「這台的修改都已送出，和家庭資料一致（時間）。」或「已送出，等建立家庭的手機合併（時間）。…」。17 4／4、乙 3／3 | 橫幅出現過、允許成功、iPad 卡片是那兩句之一 | 沒有橫幅 → 直接開「家庭成員」頁；頁尾「找不到新成員：雲端查詢暫時失敗。」→ 停；「這個決定還沒送出…」三次 → 停 |

**段 2 結束**：`bk2 s2 s1`＋Console 快照（extEpoch E1；成員記錄 state、epoch、label、updatedAt；appconfig {1, 0, 4, 24}）→ 重開檢查。**通過**：A 的真實小孩和 s1 相同；iPad `PreActivationBackup/` 1 個檔、`SyncOutbox/FSXLS3UC5F.json`（committed 0）、1-3 的單向修改消失；重開檢查三項都對。

### 段 3｜1:30–1:42｜規格第 4 步｜腳本 §7 段 3

- **做**：iPad 建「B新任務17」（普通、乙、每天）；17 花費 2→3；「已封存的任務與獎勵」→「B單向任務17」重新上架 →「選用範本」指派給乙；以 17 兌換「測試獎勵17」（3）→【B 同步】→ A【A 同步】→ A「同意」那筆兌換（**不按拒絕**）→【一輪來回】。
- **看到**：A 乙的區塊有 B新任務17、B單向任務17；17 花費 3；總覽「1 個獎勵兌換待處理」、「測試寶17 · 3 星」；`creatorRound` `applied=1`。
- **通過**：四件事都到 A；17 A 1／B 1（累積 4）。
- **停**：A 看不到 →【一輪來回】兩次 → 看 `creatorRound`（`members=0/1`、`skipped=1`）與 iPad `memberRecord:` → 截圖停；只有 B單向任務17 沒到 → 記失敗（F20）、繼續。

### 段 5｜1:42–1:54｜規格第 6 步｜腳本 §7 段 5

- **做**：iPad「任務」→ 17 的「任務17-2」左滑 →「移除任務」→【B 同步】→ A【A 同步】→ 總覽 → 設定「最近刪除（30 天）」→「復原」→ PIN →「已復原」→「好」→【A 同步】→【B 同步】→ 再【A 同步】一次。
- **看到**：A 總覽「家裡的 iPad 刪除了 1 項」、副標「可在「最近刪除」復原」；那一列「指派」「任務17-2｜測試寶17」「家裡的 iPad · 月/日 時:分」；`deletions=1 vaulted=1`；復原後兩台都有 17-2、那一列「已復原 月日」、橫幅不再出現。星星不變 1／1。
- **通過**：兩台都有任務17-2、橫幅不再出現。
- **停**：「復原」反灰寫「完整資料存在…」→ 停。

**（選做）m1**：`bk2 m1 s2` → 重開檢查。A 刪除標記 bytes 變大、`DeletionVault/` 1 個檔；Angela、Patty 不變。

### 6-0、6-1｜2:01–2:13｜規格第 7 步前半｜腳本 §7 6-0、6-1

- **做**：**【Console 寫入 C3｜要授權】heldChildDeletionHours 24→1** → 兩台重讀（摘要 `heldHours=1`）→ iPad 設定 → 小孩管理 → 乙的垃圾桶 → 確認框**名字是「測試寶17乙」**、內文有「家裡如果有還沒更新到 1.16 以上的裝置，那台裝置會立刻永久刪除這個小孩的紀錄…」→「刪除」→【B 同步】→ A【A 同步】→ 看總覽 → 最近刪除「撤銷」→ PIN →【A 同步】→【B 同步】。
- **看到**：A 橫幅「「測試寶17乙」將在 60 分鐘後從全家刪除」（或 59）、副標「家裡的 iPad 發起，可在「最近刪除」撤銷」；那一列「延遲發布中（剩 60 分鐘）」；A 上乙仍是 3；`deletions=1 delayed=1 vaulted=1`；iPad 上乙不見、沒有兩段式卡片。撤銷後 iPad 乙回來、那一列「已撤銷 月日」、橫幅消失。
- **通過**：乙回到 iPad 而且是 3 顆。
- **停**：確認框名字不對 →「取消」；A 直接出兩段式卡 → 按「保留」、記錄，段 7／段 9 跳過；乙回來但 0 顆 → 記失敗、繼續。

### 段 7｜2:13–2:16｜腳本 §7 段 7

- **做**：iPad 再刪一次乙，**記 T**（精確到分）→【B 同步】→ A【A 同步】。
- **通過**：A「延遲發布中（剩 60 分鐘）」。到期＝T＋60。這一小時 A 不按「撤銷」、誰都不動乙；過了 T＋60 出現兩段式卡片先不要按。

### 5-1、5-2｜2:16–2:26｜腳本 §7 5-1、5-2

- **做**：A 以 17 送出 17-4、17-5 →【A 同步】→ iPad【B 同步】→ A 通過 17-4、iPad 通過 17-5 →【一輪來回】兩次 → A 以 17 送出 17-6 → 通過 → 馬上【A 同步】兩次 →【B 同步】。
- **通過**：5-1 後兩台 6（累積 9）；5-2 後兩台 **7，不是 8**（累積 10）。
- **停**：比帳本多 → 重複加星 → R0。

### 段 9B｜2:26–2:56｜朋友情境＋錄影｜腳本 §7 段 9B

- **準備**：兩台專注模式；兩台控制中心「螢幕錄製」開始錄；iPad 回「誰在使用？」（真實小孩的名字事後裁掉）。

| 步 | 做 | 看到／星星 | 通過 |
|---|---|---|---|
| 9B-1（錄） | iPad 選「測試寶17」→「今天」→ 17-7 勾勾（變沙漏）→ 數到 10 → A【A 同步】→「審核」→ 17-7「通過」→ 數到 10 → iPad 按 Home、等 60 秒以上再點回 | A 待審核出現 17-7；iPad 回來之後 17-7 已通過、星星 +2。17 A 9／B 9（累積 12） | **A 收得到 iPad 交的任務、核准後兩台都是 9**（朋友的問題修好了） |
| 9B-2（錄） | iPad 送出 17-8 → A【A 同步】→ 17-8「退回」（測試退回）→ A【A 同步】，1 分鐘後再一次 → iPad 回前景 → **兩台停止錄影** | iPad 17-8「再試試」；A 待審核沒有 17-8。星星不變 | 退回兩台都站得住 |
| 9B-3 | iPad 送出 17-9 → iPad【進家長】→ 通過 17-9 →【一輪來回】 | A `creatorRound` `applied=1`（iPad 記的事件）；17 A 10／B 10（累積 13） | 兩台 10 |

- **停**：9B-1 A 等 1 分鐘仍沒有 17-7 → 看 iPad `memberRecord:`、A `creatorRound` → 截圖回報。
- **緩衝時間**：兩支錄影 AirDrop 到 Mac → 剪成一支（左 iPad、右 iPhone；裁掉／模糊 Angela、Patty 的名字與頭像）→ 1–2 分鐘 → `~/DianDianTest117/shots/review_video_1.17.mp4`。

### 段 9｜3:15–3:25（一定要過了 T＋60）｜腳本 §7 段 9

- **做**：A【A 同步】→ 總覽卡片「另一台裝置刪除了「測試寶17乙」」「由 家裡的 iPad 發起」→「保留」→ 確認框「保留「測試寶17乙」？」→「保留」→【A 同步】→【B 同步】→ **【Console 寫入 C4｜要授權】heldChildDeletionHours 1→24** → 兩台重讀。**絕對不要按「刪除」。**
- **看到**：`creatorRound` `due=1`；保留後兩台乙都是 3（不是 0）、iPad 上乙的任務都回來、那一列「已保留 月日」；摘要 `heldHours=24`。
- **通過**：乙兩台 3／3；C4 完成。
- **停**：T＋60 後仍「延遲發布中」→ 等 5 分鐘；T＋90 還沒到期 → 記錄。保留後乙 0 顆 → 記失敗。

### 9B-4（選做）｜3:25–3:37｜腳本 §7 9B-4

- **做**：兩台狀態列並排截圖 → iPad 系統設定關「自動設定」、時間**調快 10 分鐘** → iPad 以 17 送出 17-10 → iPad【進家長】→ 設定 → 家長帳號共享 → 雲端共享卡最下面 →（觀察，可不做）A 退回 17-10 →【A 同步】→ iPad【B 同步】看**觀察一** → iPad 把 17b 花費 1 改 2 →【B 同步】→ A 隔 1 分鐘同步兩次看**觀察二** → **iPad 改回「自動設定」→ 滑掉點點任務重開** → 再看雲端共享卡。
- **看到**：「**這台的時間比實際快約 10 分鐘，家長退回的任務可能會跑回待審核。請到「設定 → 一般 → 日期與時間」打開「自動設定」。**」（9 或 10）；觀察一沙漏、觀察二 17-10 回到 A 待審核（已知限制 F31）；重開後提示消失。星星不變 10／10。
- **通過**：提示出現、改回並重開後消失（觀察一、二只記錄）。
- **停**：不論結果，**iPad 時間一定要改回自動**；17-10 回到待審核就放著不按；之後 15 分鐘不碰 17-10、17b。

### 段 10｜3:37–4:14｜規格第 10 步｜腳本 §7 段 10

規則：kill switch 要那一台自己讀到新鮮的 0；A 寫「關」、關閉中換世代都要**重讀兩次**；寫「開」重讀一次就好；**10-1 到 C5 之後的重讀為止，A 停在同步實驗室、不跑同步**。

| 步 | 做 | 看到（A／iPad） | 通過 |
|---|---|---|---|
| 10-0 | 【一輪來回】到 `confirm=0`、iPad「和家庭資料一致」→ `bk2 m4 m1`（或 `m4 s2`）＋Console →重開檢查 | 17 10／10；乙 3／3；兩台 `ext on=true gen=0 epoch=<E1>`；appconfig {1, 0, 4, 24} | 重開檢查三項對 |
| 10-1 | A 開同步實驗室**停著** → iPad 以 17 兌換「測試獎勵17」（3）→【B 同步】→ **【Console 寫入 C5｜要授權】memberSyncEnabled 1→0** → A 重讀 → **再重讀一次**（以第二次為準） | iPad：17＝7、「已送出，等建立家庭的手機合併…」。A：摘要 `on=false gen=0`；ext `on=false gen=0 epoch=<E1> offEpoch=<E1>`；`state: role=creator activated=false gen=0`；「家庭成員」列消失；A 仍 10；沒紅字 | A off、offEpoch＝E1、A 10 |
| 10-3 | iPad 重讀 | iPad 17 回到 10；「雙向同步暫停中，有 1 筆星星變動暫停傳回。」；`state: role=member activated=false gen=0`；ext `on=false gen=0 epoch=<E1> offEpoch=<E1>` | iPad 10、暫停 1 筆 |
| 10-4 | iPad 以 17 點「測試獎勵17」（不受理）→ 改兌換「測試獎勵17c」（3） | iPad 7；A 10；暫停筆數仍 1 | iPad 7 |
| 10-5 | **【Console 寫入 C6｜要授權】generation 0→1** → A 重讀**兩次** → iPad 重讀一次 | 兩台摘要 `on=false gen=1`；兩台 ext `on=false gen=1 epoch=<E2> offEpoch=<E1>`；Console extEpoch＝E2（**抄下**）；A 10、iPad 7 | E2≠E1、offEpoch 仍 E1 |
| 10-6 | **【Console 寫入 C7｜要授權】memberSyncEnabled 0→1** → A 重讀**一次**、數到 10 | A ext `on=true gen=1 epoch=<E2>`、`state: role=creator activated=true gen=1`、沒紅字；Console extEpoch 仍 E2；總覽「有 1 筆星星變動來自重新開啟同步之前的世代。…」→「展開明細」＝「測試寶17」・1 筆、−3；`confirm=1`；「待處理兌換請求」多「測試寶17 · 3 星」，「拒絕」**反灰**＋「這筆兌換的扣星還在總覽的卡片上等你決定，決定之後才能拒絕。」；沒有舊版裝置警示 | 卡片與反灰都對 |
| 10-6b（選做） | 卡片不決定 → **【C8 第一步｜要授權】memberSyncEnabled 1→0** → A 重讀兩次 → 看「拒絕」→ **【C8 第二步｜要授權】同一次存檔 generation 1→2、memberSyncEnabled 0→1** → A 重讀（一次，不是 on 再一次） | 第一步：A ext `on=false gen=1 epoch=<E2> offEpoch=<E2>`、卡片不見、「拒絕」**仍反灰**＋「雙向同步暫停中：這筆兌換的星星還沒從孩子的星星扣掉，現在拒絕會多還給孩子。等雙向同步恢復之後再拒絕。」。第二步：ext `on=true gen=2 epoch=<E3>`（**抄 E3**）、卡片回來 | 兩步都對 |
| 10-6（續） | 「全部套用」→ PIN →【A 同步】 | A 17＝7；`applied=1 confirm=0`；「拒絕」恢復可按（不按） | A 7 |
| 10-7 | iPad 重讀 →「完成」→ 自動跳「**重新開始雙向同步之前**」→ PIN（W 的）→「我知道了，開始雙向同步」→「好」 | 清單只有 10-4 的 17c 兌換；**沒有星星區**、沒有「N 筆星星變動還沒傳回去」；完成後 iPad 7、17c 兌換消失、10-1 兌換還在；`state: role=member activated=true gen=1`（10-6b 是 gen=2）；A 家庭成員頁不應出現核准卡 | iPad 7、重新啟用 |
| 10-8 | A 同意 10-1 那筆兌換 →【一輪來回】→ `bk2 m5 m4` → 重開檢查 | 17 7／7（累積 13）；iPad 多 1 個 `PreActivationBackup/`；`MemberSyncState` epoch＝E2（E3）；iPad outbox committed 0；A 沒有 `LegacyOverwrite.FSXLS3UC5F` | 重開檢查 `ext on=true gen=1 epoch=<E2>`（10-6b：gen=2 E3） |

- **停**：10-1 A 第二次重讀仍 `on=true` → 看遠端開關是不是可信、剛剛；還是 on → R0。A 在 10-1 就變 7 → 記「舊世代卡那條路沒走到」、照做（10-6 沒卡片、10-6b 做不了、最終一樣 7）。10-5 A 仍 `gen=0` → 先不要做 10-6、回報。10-6 A 出現「要先把 generation 加 1」紅字 → R7。10-6 直接扣 3、沒有卡片 → 截圖停。10-7 沒跳 → 雲端共享卡「開始檢視」。

---

## 六、收尾｜4:14–4:30｜腳本 §10（**開關維持開啟**）

1. **最後對齊**：【一輪來回】到 iPad「這台的修改都已送出，和家庭資料一致」、A `confirm=0 unexplained=0`。
2. **確認送審狀態（不改任何東西）**：兩台 `override: none`、摘要 `on=true gen=1 minBuild=4 heldHours=24`（10-6b：gen=2）、ext `on=true gen=1 epoch=<E2>`（10-6b：gen=2 E3）、沒有 offEpoch、`state:` creator／member 都 `activated=true`；A 有「家庭成員」、iPad 已允許；Console appconfig **{1, 1, 4, 24}**（10-6b：{1, 2, 4, 24}）、Modified By `_1095e3d7…`、家庭記錄 Modified By mchiao、沒有 tombstone、FamilyMember 1 筆。**這就是送審狀態，之後不動。**
3. **清測試資料**（兩台雙向；**全程唯一沒有退路的一步**；做過 9B-4 要在改回時間 15 分鐘後）：A 小孩管理 →「測試寶17」垃圾桶 → 確認框**先截圖、當場給 Claude 核對**、名字一字不差才「刪除」；乙同樣 → iPad【B 同步】→ 兩段式卡片核對名字 →「刪除」→ 確認框再核對 →「刪除」→ A 刪獎勵 17、17b、17c →（選做）範本 →【一輪來回】。
4. **最終備份**：`bk2 final base` → 重開檢查。**必須相同**：Angela、Patty 的目前與累積、「全勤」兩列、「真實小孩逐人明細」每一行、成長紀錄／日記／約定／等級筆數、旅行三筆數與三欄。**預期不同**：刪除標記變大；已封存的測試項目；A 的 `SyncOutbox/` 各檔與 `DeletionVault/`；iPad 的 `SyncOutbox/FSXLS3UC5F.json`（committed 0）與兩個 `PreActivationBackup/`；偏好多 `AppConfigCache`、`MemberSyncState.FSXLS3UC5F`（activated true）、iPad 的 `memberRecordLabel.FSXLS3UC5F`；兩台**沒有** `MemberSyncDebugOverride`；A **沒有** `LegacyOverwrite.FSXLS3UC5F`。iPad 的真實小孩在 base 時如果和 A 不同（段 0 比對、Austin 已同意的 W／iPad 單向修改），final 時等於 A 的值——不算失敗。
5. **Console 最終快照**（同第 2 項），截圖。
6. **裝置**：A、iPad 留在 build 4、自動更新維持關閉、不刪 App、自動鎖定改回原設定。iPad 之後照常給家裡用。
7. **W**：照腳本 §1.5「實測後」（Austin 已決定：同一天升 build 4、做第二台的簡短檢視）；在那之前 W 仍不開點點任務。
8. **影片**：`review_video_1.17.mp4` 沒有真實小孩名字（Claude 抽格檢查）。

---

## 七、出事時（腳本 §9 精簡）

**共通**：煞車兩層——A 同步實驗室「強制關閉」（本機、立刻）＋ Console memberSyncEnabled 改 0（要授權；緊急時 Austin 可以自己改）。A 寫出「關」之後要重開一定要先把 generation 加 1（可和開關同一次存檔）。覆寫只是煞車，恢復前一定改回「跟隨遠端開關」。寫關之後 A 一律重讀兩次、以第二次為準。

- **R0 緊急停止**：① A「強制關閉」→ 重讀兩次（ext `on=false … offEpoch=<X>`）② 【Console｜要授權】memberSyncEnabled→0 ③ iPad 重讀（1.16、星星還原、暫停）④ `bk2 r0 <上一個>`＋截圖，交給 Claude ⑤ 要繼續：A 改回「跟隨」→【Console｜要授權】同一次存檔 generation＋1、memberSyncEnabled 1 → A 重讀 → 舊世代卡照 10-6 → iPad 重讀、§6.5 照 10-7；之後 generation 預期都＋1 ⑥ 不繼續：兩台改回「跟隨」，停在關閉；送審前要再開照 ⑤ 的 Console 那一次。
- **中途停下來**（不是緊急）：2-2 之前 → Console C2 改回 0（要授權）、兩台重讀；2-2 之後 →【Console｜要授權】memberSyncEnabled 0 → A 重讀兩次 → iPad 重讀；之後要再開照 R0 ⑤。
- **R1 刪錯**：iPad 發起的刪除 → A「最近刪除」復原；延遲中 →「撤銷」；等決定 →「保留」。A 自己刪錯的沒有退路。
- **R2 星星卡**：iPad 出「這台「X」的星星和家庭資料差 ±N 顆…」→ 多半是 W 被打開 → 先滑掉 W；X 是測試小孩、A 數字等於帳本 → iPad 按［以家庭資料為準］；X 是真實小孩 → R0。A 出「舊版覆寫」星星卡 → 停、找是哪一台舊版。只有「家裡有裝置還在使用舊版的點點任務」→ 截圖、先停、確認沒有 mchiao 的舊版裝置。舊世代卡在 10-6 以外出現 → 截圖、「全部略過」。
- **R3 iPad 卡住**：iPad「強制關閉」→ 重讀；排除後改回「跟隨」→ 重讀。
- **R4 A 紅字**：A「強制關閉」→ 重讀兩次；「雲端服務設定中…」→ 停。
- **R5**：匯入家庭資料救不回刪除；匯出檔與容器備份只做分析用。
- **R6 覆寫未就緒紅字**（只在存了覆寫的裝置）：先不按清除；滑掉重開；5–10 分鐘還是一樣，iPad 可按［清除開關覆寫］。
- **R7 A「要先把 generation 加 1」紅字**：【Console｜要授權】generation＋1（memberSyncEnabled 維持 1）→ A 重讀 → 照 10-6、10-7。

---

## 八、Console 寫入一覽（每一次都要 Austin 當場授權；腳本 §3.4）

**流程**：到了這一步先停 → Claude 唸出「改哪一欄、從什麼改成什麼」→ **Austin 回覆「授權 Cn」**（或自己動手）→ 由 Claude（Austin 已登入的 Chrome）或 Austin 執行：CloudKit Console → iCloud.com.austinweng.KidHabitTracker → **Production** → Public Database →（開發者模式，**不按 Act as iCloud Account**）→ Records → AppConfig → `appconfig-v1` → 只改那一欄 → Save（常要按兩次）→ 用名字重新抓取：那一欄是新值、**其他三欄沒變**、Modified By `_1095e3d78c9d7b880c11aa725ed5f173` → 截圖 → 兩台照該步重讀。

| Cn | 什麼時候 | 改什麼 | 改完 {開關, generation, minBuild, heldHours} |
|---|---|---|---|
| C1 | 前一天 P5 | minBuild 0→4 | {0, 0, 4, 24} |
| C2 | 2-0 | memberSyncEnabled 0→1 | {1, 0, 4, 24} |
| C3 | 6-0 | heldChildDeletionHours 24→1 | {1, 0, 4, 1} |
| C4 | 段 9 | heldChildDeletionHours 1→24 | {1, 0, 4, 24} |
| C5 | 10-1 | memberSyncEnabled 1→0 | {0, 0, 4, 24} |
| C6 | 10-5 | generation 0→1 | {0, 1, 4, 24} |
| C7 | 10-6 | memberSyncEnabled 0→1 | {1, 1, 4, 24} |
| C8（選做） | 10-6b | 先 memberSyncEnabled 1→0；再同一次存檔 generation 1→2、memberSyncEnabled 0→1 | {0, 1, 4, 24} → {1, 2, 4, 24} |
| — | 收尾、送審 | **不改** | **{1, 1, 4, 24}**（做了 C8：{1, 2, 4, 24}） |

---

## 九、Claude 陪跑核對表

### 九.1 開工前 Claude 先做

1. `shasum` 腳本，要等於本表第 2 行記的 SHA-1；不同就先對照差異、告訴 Austin 再開工。
2. `shasum ~/DianDianTest117/ddsummary.sh` 要是 `aece371675816b004201593310771748976d4f03`（＝這一版 repo 根目錄的 `TWO_PHONE_TEST_1.17_ddsummary.sh`；舊版是 `b703dbd…`）。
3. 看 `pre-A`、`pre-B`（前一天 P4）與 `base-A`、`base-B`（段 0）的「真實小孩逐人明細」差異，整理成一句話給 Austin（段 2 §6 會列出、移除的 W／iPad 單向修改）；base 比 pre 多出來的差異要特別指出（代表前一晚有人用了 iPad）。
4. 設時間提醒：T＋60（段 9 最早開始）、4:00（還沒到段 10 就劃掉選做）。

### 九.2 Austin 每段回報（貼這段就好）

```
【段 X 完成 hh:mm】
星星（A 的小孩管理）：17 A=__ B=__｜乙 A=__ B=__｜Angela=__ Patty=__
同步實驗室 A：ext ____（讀取時間 __:__:__）｜override: __｜state: ____｜creatorRound: ____（這段有要求才貼）
同步實驗室 iPad：ext ____（讀取時間 __:__:__）｜override: __｜state: ____
Console（這段有做才填）：Cn=__｜extEpoch=____｜FamilyMember __ 筆｜appconfig {__,__,__,__}
備份：bk2 <標籤> 結束碼 A=_ B=_
卡片／紅字／異常：____｜W 有沒有被打開：____
截圖：已 AirDrop __ 張（沒有就寫沒有）
```

### 九.3 Claude 自己去讀（同一台 Mac）

- 摘要：`~/DianDianTest117/<標籤>-A.summary.txt`、`<標籤>-B.summary.txt`（B＝iPad），和上一份、和 base 各 diff 一次。
- A 的建立者鏡像：A 資料夾底下 `…/Application Support/SyncOutbox/FSXLS3UC5F.creator.json`（s2 起每次都有）→ epoch 在 m4 以前是 E1、m5 起是 E2（E3）；已套用與已決定集合只增不減，對照帳本。
- 截圖、影片：`~/Downloads` 或 `~/DianDianTest117/shots/` 最新幾個檔。

### 九.4 每次 bk2 固定核對 8 項

1. 結束碼 A、iPad 都是 0；版面那一行和 pre 相同。
2. 家庭剛好一列；「刪除標記 bytes」只在有刪除的段落之後變大（1-3 iPad 刪 17b 只在 iPad 本機、段 5、6-1 與段 7、收尾）。
3. 成員：Angela、Patty 的目前／累積＝base；測試寶＝九.6。
4. 全勤：Angela、Patty 兩列＝base。
5. 真實小孩逐人明細：每一行＝base（iPad 在 s2 之後等於 A 的值，見九.5）。
6. 旅行三欄與三個筆數＝base。
7. 1.17 本機檔案與 outbox 事件筆數照九.5；iPad 的 outbox 在 s2、m5、final 應是 committed 0。
8. 偏好設定：`MemberSyncDebugOverride` **全程都不應該出現**（出現＝有人按了覆寫）；`AppConfigCache` 的開關、generation、minBuild、時數對得上 Console；`RedemptionDenyHold.FSXLS3UC5F` 只在 A、10-6 到 10-6（續）之間可能有值。

### 九.5 各備份點的預期差異

| 標籤 | 和誰比 | 預期差異 | 一定不能變 |
|---|---|---|---|
| pre | — | 第一份（build 4、開關 0），只看成功判定；記下 pre-A 與 pre-B 真實小孩的差異 | — |
| base | pre | 前一晚 A 照常用，真實小孩可能變了（只當參考；iPad 前一晚不用點點任務，base-B 比 pre-B 多出的真實修改要指出）；`AppConfigCache` 摘要 `minBuild 4` | —（從 base 起才是基準） |
| s1 | base | 多兩位測試寶、3 個獎勵、約 13 筆範本與指派、今天的任務紀錄；iPad 另外多 1 筆兌換、少 1 個啟用中獎勵、多 1 個範本與指派；17 A 4／4、iPad 0／4；乙 3／3 | Angela、Patty（逐人明細、全勤）；其他筆數 |
| s2 | s1 | A：今天的任務紀錄可能暫時多幾筆、`SyncOutbox/FSXLS3UC5F.creator.json` 出現、偏好 `MemberSyncState.FSXLS3UC5F`；iPad：`PreActivationBackup/` 1 個檔、`SyncOutbox/FSXLS3UC5F.json`（committed 0）、1-3 的單向修改消失、17 變 4／4、`memberRecordLabel.FSXLS3UC5F`；iPad 的真實小孩變成等於 A（如果 pre 時不同） | A 的真實小孩與其他筆數 |
| m1（選做） | s2 | A 刪除標記 bytes 變大、`DeletionVault/` 1 個檔；17 1／4；乙 3／3 | Angela、Patty |
| m4 | m1 或 s2 | 17 兩台 10／13；乙 3／3；A `DeletionVault/` 多幾個檔、刪除標記變大；`AppConfigCache` 時數 24 | Angela、Patty |
| m5 | m4 | 17 兩台 7／13；iPad `PreActivationBackup/` 多 1 個檔（10-7）；兩台 `MemberSyncState.FSXLS3UC5F` epoch＝E2（E3）、generation 1（2）；iPad outbox committed 0；`AppConfigCache` generation 1（2）；A **不應該**多 `LegacyOverwrite.FSXLS3UC5F` | Angela、Patty |
| final | base | 六、第 4 項「預期不同」 | 六、第 4 項「必須相同」 |

### 九.6 各檢查點預期值（帳本＋同步實驗室＋Console）

「state」寫 role／activated／gen；「ext」寫 on、gen、epoch，關閉中加 off（＝offEpoch）；「沒有」＝「記錄上沒有擴充欄位」。

| 檢查點 | 17 A | 17 iPad | 乙 A／iPad | A state | iPad state | ext A／iPad | Console |
|---|---|---|---|---|---|---|---|
| 段 0（base） | — | — | — | `-` | `-` | 沒有／沒有 | 沒有 ext、沒有 tombstone、FamilyMember 0、appconfig {0,0,4,24} |
| 1-2 | 4／4 | 4／4 | 3／3 | `-` | `-` | 沒有／沒有 | — |
| 1-3、s1 | 4／4 | 0／4 | 3／3 | `-` | `-` | 沒有／沒有 | — |
| 2-0 | 4／4 | 0／4 | 3／3 | `-` | `-` | 沒有／沒有 | appconfig {1,0,4,24} |
| 2-1 | 4／4 | 0／4 | 3／3 | `-` | `-` | —／沒有（G6 字樣） | FamilyMember 0 |
| 2-2 | 4／4 | 0／4 | 3／3 | creator／true／0 | `-` | on=true gen=0 E1／— | extEpoch E1、extWriter `1.17.0(4)\|…` |
| 2-3 | 4／4 | 4／4 | 3／3 | creator／true／0 | member／true／0 | —／on=true gen=0 E1 | FamilyMember 1（sunfly、「家裡的 iPad」） |
| 2-4、s2 | 4／4 | 4／4 | 3／3 | creator／true／0 | member／true／0 | on=true gen=0 E1／同 | extEpoch E1 |
| 段 3 | 1／4 | 1／4 | 3／3 | | | | |
| 段 5、m1 | 1／4 | 1／4 | 3／3 | | | on=true gen=0 E1／同 | |
| 6-0、6-1 | 1／4 | 1／4 | 3／3 | | | | appconfig {1,0,4,1} |
| 段 7 | 1／4 | 1／4 | A 3、iPad 沒有 | | | | |
| 5-1 | 6／9 | 6／9 | A 3、iPad 沒有 | | | | |
| 5-2 | 7／10 | 7／10 | A 3、iPad 沒有 | | | | |
| 9B-1 | 9／12 | 9／12 | A 3、iPad 沒有 | | | | |
| 9B-2 | 9／12 | 9／12 | A 3、iPad 沒有 | | | | |
| 9B-3 | 10／13 | 10／13 | A 3、iPad 沒有 | | | | |
| 段 9 | 10／13 | 10／13 | 3／3 | | | | appconfig {1,0,4,24} |
| 9B-4（選做） | 10／13 | 10／13 | 3／3 | | | | |
| 10-0、m4 | 10／13 | 10／13 | 3／3 | creator／true／0 | member／true／0 | on=true gen=0 E1／同 | extEpoch E1 |
| 10-1 | 10／13 | 7／13 | 3／3 | creator／false／0 | member／true／0 | on=false gen=0 E1 off E1／— | appconfig {0,0,4,24} |
| 10-3 | 10／13 | 10／13 | 3／3 | | member／false／0 | ／on=false gen=0 E1 off E1 | |
| 10-4 | 10／13 | 7／13 | 3／3 | | | | |
| 10-5 | 10／13 | 7／13 | 3／3 | | | on=false gen=1 E2 off E1／同 | appconfig {0,1,4,24}；extEpoch E2 |
| 10-6 | 7／13（全部套用後） | 7／13 | 3／3 | creator／true／1 | | on=true gen=1 E2／— | appconfig {1,1,4,24}；extEpoch 仍 E2；`confirm=1` → 套用後 `applied=1 confirm=0` |
| 10-6b（選做） | 同上 | | | creator／true／2 | | on=true gen=2 E3／— | appconfig {1,2,4,24}；extEpoch E3 |
| 10-7 | 7／13 | 7／13 | 3／3 | | member／true／1（2） | —／on=true gen=1 E2（gen=2 E3） | |
| m5、收尾第 2 項 | 7／13 | 7／13 | 3／3 | creator／true／1（2） | member／true／1（2） | on=true gen=1 E2／同（gen=2 E3） | appconfig {1,1,4,24}（{1,2,4,24}） |
| final | 測試寶已刪 | | | creator／true／1（2） | member／true／1（2） | 同上 | 沒有 tombstone、FamilyMember 1 |

換算：10-6 選略過 → A 維持 10，10-7 多星星區，對齊後兩台 10／13。10-1 之前 A 已合併 iPad 的兌換 → A 在 10-1 就是 7，之後一樣 7／13。

### 九.7 要當場看的截圖

- 2-3 檢視畫面整頁：清單只有測試資料＋段 0 比對、Austin 已同意的項目，才讓 Austin 按「我知道了，開始雙向同步」。
- 2-1 iPad 的 G6 字樣；2-4 A 的總覽橫幅。
- 同步實驗室診斷（ext 那一行連同讀取時間、`override:`、`state:`）：2-2、10-1、10-3、10-5、10-6、10-6b、10-7、收尾第 2 項。A 寫關的那幾步看的是**第二次重讀之後**那張。
- 每一次 Console 寫入之後的重新抓取畫面（值、Modified By）。
- 10-6 舊世代卡（展開明細）與反灰的「拒絕」；10-6b 暫停中的反灰說明；10-7 簡短檢視。
- 9B-4 的提示。
- 收尾第 3 項 A 的兩張刪除確認框：名字是「測試寶17」「測試寶17乙」才讓 Austin 按。
- 任何沒預期的卡片、紅字、提示。

---

## 十、改寫紀錄（2026-09-25）

- **為什麼整份改寫**：Austin 2026-09-25 決定 1.17.0 以雙向同步開啟的狀態送審、B 改成家裡的 iPad（太太的 Apple ID）、用正式遠端開關、收尾維持開啟。舊表的前提（B＝太太的手機、同步實驗室強制開啟、開關全程 0、在 build (2) 上跑、收尾關閉、正式開啟要 generation 2）全部不成立，逐條修改反而容易漏，所以照腳本改寫版重新濃縮。
- **和舊表的主要差別**：build 4；C1–C8 的 Console 寫入（每一次都要授權）；W 全程不開 App；iPad 的安裝與進家庭（腳本 §1.6）；只拉 Library 的 bk 工具（舊表拉 Documents 會回傳 8）；段 2 先驗 G6、從總覽橫幅 G1 核准；拿掉 8-1、8-2（全勤）、8-3、段 11 與同一分鐘加星；新增段 9B（朋友情境＋錄影）與 9B-4（時鐘偏快提示）；段 10 改成正式開關的 kill switch 預演；收尾不關開關。
- **對照依據**：腳本改寫版（本表第 2 行的 SHA-1）；程式依據＝build 4 的提交 5bff3e2；畫面字樣逐一對照 `Localizable.xcstrings`。
