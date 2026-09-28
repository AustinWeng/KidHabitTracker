#!/bin/zsh
# 用法：ddsummary.sh <devicectl 拉下來的容器資料夾>
#
# 只讀：先把資料庫複製到暫存資料夾再查，不碰備份本身；暫存資料夾在結束時（含中途失敗）自動刪掉。
# 輸出可以直接 diff。欄位名稱依 ee5f005 的 SwiftData store（和 1.16 相同，1.17 沒改主 store 的 schema）。
# 2026-09-25 對照 build 4（5bff3e2）：0f09c2f 之後 Models/ 只多了兩個排序用的 extension（沒有新欄位），查詢不用改；
# 偏好設定多列 F30 的 RedemptionDenyHold.<代碼>（開關關閉期間仍擋「拒絕」的扣星清單）。
#
# 容器版面自動判斷（devicectl 的 --destination 會不會多套一層，兩種都接受）：
#   <資料夾>/Library/Application Support/           ← --source "Library" --destination "<資料夾>/Library" 沒多套
#   <資料夾>/Library/Library/Application Support/   ← 多套了一層
#   <資料夾>/Application Support/、<資料夾>/AS/       ← 舊救援備份只拉 Application Support 的版面
# 找不到 KidHabitTracker.store 就印錯誤、回傳 2：代表這次備份沒有拉成功（實測腳本 §3.4 的成功判定）。
# 查詢失敗（例如 store 壞掉、少了資料表）印錯誤、回傳 1。
#
# 刻意不用 set -e：zsh 在函式裡因 errexit 退出時不會跑 EXIT trap（2026-09-23 實測），暫存資料夾會留下來。
# 所以改成每個關鍵步驟自己檢查、用 fail 明確 exit——這樣 trap 一定會跑。
set -u

SRC="${1:?用法：ddsummary.sh <容器資料夾>}"
SRC="${SRC%/}"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/ddsummary.XXXXXX") || { print -u2 "ddsummary：建不了暫存資料夾"; exit 1; }
trap 'rm -rf "$TMP"' EXIT
fail() { print -u2 -r -- "ddsummary：$*"; exit 1; }

AS=""
for cand in "$SRC/Library/Application Support" "$SRC/Library/Library/Application Support" \
            "$SRC/Application Support" "$SRC/AS"; do
  if [[ -f "$cand/KidHabitTracker.store" ]]; then AS="$cand"; break; fi
done
if [[ -z "$AS" ]]; then
  print -u2 "找不到 KidHabitTracker.store（看過 Library/Application Support、Library/Library/Application Support、Application Support、AS）：這次備份沒有拉成功"
  exit 2
fi
LIB="${AS:h}"                       # Preferences 和 Application Support 在同一層
PL="$LIB/Preferences/com.austinweng.KidHabitTracker.plist"
REL="${AS#$SRC/}"

cp -p "$AS/KidHabitTracker.store" "$TMP/" || fail "複製 KidHabitTracker.store 失敗"
for suffix in -wal -shm; do
  if [[ -f "$AS/KidHabitTracker.store$suffix" ]]; then cp -p "$AS/KidHabitTracker.store$suffix" "$TMP/" || fail "複製 KidHabitTracker.store$suffix 失敗"; fi
done
HAS_TRAVEL=0
if [[ -f "$AS/Travel.store" ]]; then
  HAS_TRAVEL=1
  cp -p "$AS/Travel.store" "$TMP/" || fail "複製 Travel.store 失敗"
  for suffix in -wal -shm; do
    if [[ -f "$AS/Travel.store$suffix" ]]; then cp -p "$AS/Travel.store$suffix" "$TMP/" || fail "複製 Travel.store$suffix 失敗"; fi
  done
fi

Q() { sqlite3 -separator ' | ' "$TMP/KidHabitTracker.store" "$1" || fail "KidHabitTracker.store 查詢失敗（原因見上一行 sqlite3 的訊息）"; }
# Core Data 的日期欄位是「2001-01-01 起算的秒數」；轉成本機時區的日期。
D() { print -r -- "date($1 + 978307200, 'unixepoch', 'localtime')"; }
TODAY=$(date +%F)   # Mac 的本機日期（和手機同一個時區）
# 「小孩」＝這個 store 裡 role 是 child 的人；「真實小孩」＝名字不是「測試寶」開頭的小孩。
CHILD_OF_INSTANCE="coalesce(a.ZASSIGNEDTO, i.ZMAKEUPCHILD)"
REAL="p.ZROLE = 'child' and p.ZNAME not like '測試寶%'"

echo "== 容器版面：$REL"
echo "== 家庭（名稱｜每日完成獎勵開/顆｜扣星上限開/顆｜刪除標記 bytes｜旅行 owner／url 長度／世代）"
Q "select ZNAME, ZDAILYCOMPLETIONBONUSENABLED, ZDAILYCOMPLETIONBONUSSTARS, ZDAILYPENALTYCAPENABLED, ZDAILYPENALTYCAP,
          ifnull(length(ZTOMBSTONESDATA),0), ifnull(ZTRAVELOWNERRECORDNAME,'-'), ifnull(length(ZTRAVELSHAREURL),0),
          ifnull(ZTRAVELSHAREGENERATION,'-')
   from ZFAMILY order by ZNAME;"

echo "== 成員（名字｜角色｜目前星星｜累積）"
Q "select ZNAME, ZROLE, ZCURRENTSTARS, ZTOTALSTARSEARNED from ZUSERPROFILE order by ZROLE, ZNAME;"

echo "== 全勤（小孩｜上次領全勤的日期｜當時顆數｜跑摘要當天 $TODAY 領過沒）"
Q "select p.ZNAME,
          ifnull($(D s.ZLASTDAILYBONUSDATE), '-'),
          ifnull(s.ZLASTDAILYBONUSAMOUNT, 0),
          case when s.ZLASTDAILYBONUSDATE is not null and $(D s.ZLASTDAILYBONUSDATE) = '$TODAY'
               then '今天領過' else '今天沒領' end
   from ZUSERPROFILE p left join ZSTREAKRECORD s on s.Z_PK = p.ZSTREAKRECORD
   where p.ZROLE = 'child' order by p.ZNAME;"

echo "== 真實小孩逐人明細（名字不是「測試寶」開頭的小孩）"
echo "-- 任務紀錄（小孩｜狀態｜筆數｜pointsAwarded 合計）"
Q "select p.ZNAME, i.ZSTATUS, count(*), ifnull(sum(i.ZPOINTSAWARDED),0)
   from ZTASKINSTANCE i left join ZTASKASSIGNMENT a on a.Z_PK = i.ZASSIGNMENT
   join ZUSERPROFILE p on p.Z_PK = $CHILD_OF_INSTANCE
   where $REAL group by p.ZNAME, i.ZSTATUS order by p.ZNAME, i.ZSTATUS;"
echo "-- 任務紀錄合計（小孩｜筆數｜pointsAwarded 合計）"
Q "select p.ZNAME, count(i.Z_PK), ifnull(sum(i.ZPOINTSAWARDED),0)
   from ZUSERPROFILE p
   left join (select i.Z_PK, i.ZPOINTSAWARDED, $CHILD_OF_INSTANCE as kid
              from ZTASKINSTANCE i left join ZTASKASSIGNMENT a on a.Z_PK = i.ZASSIGNMENT) i on i.kid = p.Z_PK
   where $REAL group by p.ZNAME order by p.ZNAME;"
echo "-- 今天 $TODAY 的任務紀錄（小孩｜狀態｜筆數；第 13 步前提參考，以畫面「今天的進度」為準）"
Q "select p.ZNAME, i.ZSTATUS, count(*)
   from ZTASKINSTANCE i left join ZTASKASSIGNMENT a on a.Z_PK = i.ZASSIGNMENT
   join ZUSERPROFILE p on p.Z_PK = $CHILD_OF_INSTANCE
   where $REAL and $(D i.ZDATE) = '$TODAY'
   group by p.ZNAME, i.ZSTATUS order by p.ZNAME, i.ZSTATUS;"
echo "-- 兌換（小孩｜狀態｜筆數｜花費合計）"
Q "select p.ZNAME, r.ZSTATUS, count(*), ifnull(sum(r.ZPOINTSSPENT),0)
   from ZREWARDREDEMPTION r join ZUSERPROFILE p on p.Z_PK = r.ZREDEEMEDBY
   where $REAL group by p.ZNAME, r.ZSTATUS order by p.ZNAME, r.ZSTATUS;"
echo "-- 其他紀錄（小孩｜成長紀錄｜日記｜約定）"
Q "select p.ZNAME,
          (select count(*) from ZGROWTHRECORD g where g.ZCHILD = p.Z_PK),
          (select count(*) from ZDIARYENTRY d where d.ZCHILD = p.Z_PK),
          (select count(*) from ZPENALTYRECORD k where k.ZCHILD = p.Z_PK)
   from ZUSERPROFILE p where $REAL order by p.ZNAME;"

echo "== 筆數"
Q "select '任務範本 全部/啟用', count(*), ifnull(sum(ZISACTIVE),0) from ZTASKTEMPLATE;"
Q "select '獎勵 全部/啟用', count(*), ifnull(sum(ZISACTIVE),0) from ZREWARD;"
Q "select '指派', count(*) from ZTASKASSIGNMENT;"
Q "select '任務紀錄', count(*) from ZTASKINSTANCE;"
Q "select '任務紀錄（對不到小孩）', count(*) from ZTASKINSTANCE i left join ZTASKASSIGNMENT a on a.Z_PK = i.ZASSIGNMENT
   where $CHILD_OF_INSTANCE is null;"
Q "select '兌換', count(*) from ZREWARDREDEMPTION;"
Q "select '成長紀錄', count(*) from ZGROWTHRECORD;"
Q "select '日記', count(*) from ZDIARYENTRY;"
Q "select '約定', count(*) from ZPENALTYRECORD;"
Q "select '等級', count(*) from ZLEVELDEFINITION;"

if (( HAS_TRAVEL )); then
  echo "== 旅行（Travel.store）"
  sqlite3 -separator ' | ' "$TMP/Travel.store" \
    "select '旅行', count(*) from ZTRAVELTRIP; select '地點', count(*) from ZTRAVELPLACE; select '照片', count(*) from ZTRAVELPHOTO;" \
    || fail "Travel.store 查詢失敗"
else
  echo "== 旅行（沒有 Travel.store）"
fi

echo "== 1.17 本機檔案（名稱｜大小 bytes）"
# DeletionVault 的檔案在 <代碼>/ 子資料夾裡（DeletionVault.swift:7），所以那一層要往下找。
show_files() {
  local rel="$1"; shift
  if [[ ! -d "$AS/$rel" ]]; then echo "（沒有 $rel）"; return; fi
  if (( $# == 0 )); then echo "（$rel 底下沒有檔案）"; return; fi
  local f
  for f in "$@"; do print -r -- "${f#$AS/} | $(stat -f '%z' "$f")"; done
}
show_files SyncOutbox "$AS"/SyncOutbox/*(N.on)
show_files SyncOutbox/DeletionVault "$AS"/SyncOutbox/DeletionVault/**/*(N.on)
show_files PreActivationBackup "$AS"/PreActivationBackup/*(N.on)

# outbox（SyncOutbox/<代碼>.json）的事件筆數：「N 筆星星變動暫停傳回／還沒傳回」對照用。
# 同一個資料夾的 <代碼>.creator.json（建立者鏡像）與 <代碼>.deletions.json 不在這裡解，由 Claude 事後解碼。
if command -v python3 >/dev/null 2>&1; then
  outboxes=("$AS"/SyncOutbox/*.json(N.on))
  if (( ${#outboxes} > 0 )); then
    echo "== outbox 事件筆數（檔名｜committed｜pending｜expired｜epoch 前 8 碼）"
    python3 - "$outboxes[@]" <<'PY'
import json, os, re, sys
for path in sys.argv[1:]:
    name = os.path.basename(path)
    if not re.fullmatch(r"[A-Za-z0-9]+\.json", name):
        continue          # <代碼>.creator.json、<代碼>.deletions.json 不是 outbox
    try:
        with open(path, "rb") as fh:
            doc = json.load(fh)
    except Exception as exc:
        print(f"{name} | 解不開：{type(exc).__name__}")
        continue
    events = doc.get("events") or []
    committed = sum(1 for e in events if e.get("st", "c") == "c")
    pending = sum(1 for e in events if e.get("st") == "p")
    expired = len(doc.get("expired") or [])
    print(f"{name} | committed {committed} | pending {pending} | expired {expired} | epoch {(doc.get('epoch') or '-')[:8]}")
PY
  fi
fi

echo "== 偏好設定（只列同步相關的 key）"
if [[ ! -f "$PL" ]]; then
  echo "（沒有偏好設定檔）"
elif command -v python3 >/dev/null 2>&1; then
  python3 - "$PL" <<'PY'
import json, plistlib, re, sys
KEEP = re.compile(r"^(familyCode|familyRole|familyCreator\..+|iCloudSyncEnabled|travelShareEnabled"
                  r"|MemberSyncDebugOverride|AppConfigCache|MemberSyncState\..+|UnexplainedStars\..+"
                  r"|StarSiblingWriters\..+|SkippedStarEventsNotice\..+|SelfWrittenStars\..+"
                  r"|SeenExtrasRebuilt\..+|SeenExpiredStarEvents\..+|RemovedNoticeAcknowledged\..+"
                  r"|MemberDiscovery\..+|LegacyOverwrite\..+|memberRecordLabel\..+|RedemptionDenyHold\..+"
                  r"|pendingRemoteChildDeletions|pendingMemberRecordCleanup|pendingWholeFamilyDeletion"
                  r"|familyDeletedNotice)$")
with open(sys.argv[1], "rb") as fh:
    prefs = plistlib.load(fh)
def show(value):
    if isinstance(value, (bytes, bytearray)):
        try:
            value = json.loads(value.decode("utf-8"))
        except Exception:
            return f"<{len(value)} bytes>"
    text = json.dumps(value, ensure_ascii=False, sort_keys=True, default=str)
    return text if len(text) <= 240 else text[:240] + "…"
if "iCloudSyncEnabled" not in prefs:
    print("iCloudSyncEnabled = （沒有這個 key＝預設開）")
for key in sorted(k for k in prefs if KEEP.match(k)):
    print(f"{key} = {show(prefs[key])}")
PY
else
  plutil -p "$PL" | grep -E '"(familyCode|familyRole|familyCreator\.[^"]*|iCloudSyncEnabled|travelShareEnabled|MemberSyncDebugOverride|AppConfigCache|MemberSyncState\.[^"]*|UnexplainedStars\.[^"]*|StarSiblingWriters\.[^"]*|SkippedStarEventsNotice\.[^"]*|SelfWrittenStars\.[^"]*|SeenExtrasRebuilt\.[^"]*|SeenExpiredStarEvents\.[^"]*|RemovedNoticeAcknowledged\.[^"]*|MemberDiscovery\.[^"]*|LegacyOverwrite\.[^"]*|memberRecordLabel\.[^"]*|RedemptionDenyHold\.[^"]*|pendingRemoteChildDeletions|pendingMemberRecordCleanup|pendingWholeFamilyDeletion|familyDeletedNotice)"' | cut -c1-200 || true
fi
