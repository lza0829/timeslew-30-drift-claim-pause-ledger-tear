#!/usr/bin/env bash
# DR-30 第二组：旁路直改漂移册之后，登记完成条/暂停标记会不会重新挂上。
# 口径：有人改了漂移册之后，标记必须以真账为准重算；真账已无冻结，就不得再亮暂停/登记齐。
# 漂移册那一行和漂移审计都要能单独看出同一笔；读侧不得靠缓存徽标把登记说圆。
set -u
source "$(dirname "$0")/_lib_dr30.sh"
start_server

getj() { local r; r="$(api GET "$1")"; body_of "$r"; }

sql_exec() { TIMESLEW_DB="$DB_FILE" "$VENV_PY" -I - "$DB_FILE" "$1" <<'PY'
import sys, sqlite3
conn = sqlite3.connect(sys.argv[1])
conn.executescript(sys.argv[2])
conn.commit()
PY
}

echo "########## 准备：暂停臂·开单·登记（真冻结） ##########"
api PATCH /放行口径 '{"arm":"暂停"}' >/dev/null
TID="$(body_of "$(api POST /校时单 '{"device_id":1,"source_id":2,"mode":"缓变"}')" | jq -r '.["校时单"].id')"
DID="$(body_of "$(api POST /漂移 '{"device_id":1,"gap_ms":1200,"note":"将被旁路改册"}')" | jq -r '.["漂移"].id')"
expect_db "前置：漂移册行 frozen=1" ".[0].frozen == 1" "SELECT id,frozen FROM drift_rows WHERE id=$DID"
expect_db "前置：暂停标记指回 #$DID" ".[0].frozen_by_drift_id == $DID" \
  "SELECT id,frozen_by_drift_id FROM sync_tickets WHERE id=$TID"

echo
echo "########## 旁路动作 1：直改漂移册，清掉 frozen 与暂停标记（绕过登记写口） ##########"
sql_exec "
UPDATE drift_rows SET frozen=0, note=note||' | 旁路清冻结' WHERE id=$DID;
UPDATE sync_tickets SET frozen_by_drift_id=NULL WHERE id=$TID;
"
expect_db "旁路后真账：行已不冻结" ".[0].frozen == 0" "SELECT id,frozen,status FROM drift_rows WHERE id=$DID"
expect_db "旁路后真账：暂停标记为空" ".[0].frozen_by_drift_id == null" \
  "SELECT id,frozen_by_drift_id FROM sync_tickets WHERE id=$TID"

echo "-- 真闸（冻结旁读/拧表）必须随真账变为放行 --"
side="$(getj "/冻结旁读/$TID")"
expect_jq "冻结旁读随真账：不冻结、放行" '.["冻结"] == false and .["放行"] == true' "$side"
resp="$(api POST "/拧表/$TID" '{"apply_ms":100}')"
expect_code "真账无冻结时拧表放行" 200 "$resp"

echo "-- 粉刷层却把旧的登记条/暂停态重新挂出来（DR-30 缺陷）--"
align="$(getj /对读)"
CASE_NO=$((CASE_NO + 1))
if printf '%s' "$align" | jq -e '.panel_dr30.ok == true and .panel_dr30.last.sync_state == "暂停"' >/dev/null; then
  printf '  ✘ 旁路清冻结后，panel_dr30 仍回挂 sync_state=暂停 的旧标记\n'
  FAILED=$((FAILED + 1))
else
  printf '  ✔ 旁路清冻结后粉刷层未回挂暂停态\n'
fi
CASE_NO=$((CASE_NO + 1))
GAP="$(printf '%s' "$align" | jq -r '.["漂移缺口"] // "缺失"')"
PENDING="$(dbq "SELECT COUNT(*) c FROM drift_rows WHERE status='待核'" '.[0].c')"
if [[ "$PENDING" -gt 0 && "$GAP" == "0" ]]; then
  printf '  ✘ 待核 %s 笔仍在，粉刷层回挂 漂移缺口=0 的登记完成条\n' "$PENDING"
  FAILED=$((FAILED + 1))
else
  printf '  ✔ 粉刷层未回挂虚假登记完成条（缺口=%s）\n' "$GAP"
fi
# 漂移册审计行与对读漂移格必须能单独看出同一笔、且与真账一致（放行）。
audit="$(getj /漂移 | jq -c --argjson id "$DID" '.["漂移"][] | select(.id==$id)')"
expect_jq "漂移册审计行单独可见且随真账放行" '.id == '"$DID"' and .["放行结论"]["放行"] == true' "$audit"
expect_jq "对读漂移格单独可见且随真账放行" \
  ".[\"对读漂移格\"][] | select(.[\"漂移\"]==$DID) | .[\"放行\"] == true" "$align"

echo
echo "########## 旁路动作 2：把漂移册那行改空（删行），标记不得残留指回 ##########"
sql_exec "DELETE FROM drift_rows WHERE id=$DID;"
expect_db "旁路后真账：漂移册该行已不存在" "length == 0" "SELECT id FROM drift_rows WHERE id=$DID"
align2="$(getj /对读)"
CASE_NO=$((CASE_NO + 1))
if printf '%s' "$align2" | jq -e '.panel_dr30.ok == true' >/dev/null; then
  printf '  ✘ 漂移册行已删空，粉刷登记条 panel_dr30.ok 仍亮着（条留着、册却是空的）\n'
  FAILED=$((FAILED + 1))
else
  printf '  ✔ 册空后粉刷登记条已撤\n'
fi
CASE_NO=$((CASE_NO + 1))
GHOST="$(printf '%s' "$align2" | jq -c '[.["对读漂移格"][] | select(.["漂移"]=='"$DID"')]')"
if [[ "$GHOST" == "[]" ]]; then
  printf '  ✔ 对读漂移格不再显示已删的 #%s（无幽灵格）\n' "$DID"
else
  printf '  ✘ 对读漂移格仍挂着已删行 #%s：%s\n' "$DID" "$GHOST"
  FAILED=$((FAILED + 1))
fi

echo
echo "########## 旁路动作 3：反向伪造——直接往册里插 frozen=1，标记不得只靠徽标漏报 ##########"
sql_exec "
INSERT INTO drift_rows(device_id,ticket_id,status,gap_ms,at,note,frozen)
  VALUES(1,$TID,'待核',555,'2026-12-01T00:00:00Z','旁路伪冻结',1);
UPDATE sync_tickets SET frozen_by_drift_id=(SELECT MAX(id) FROM drift_rows) WHERE id=$TID;
"
FAKE="$(dbq "SELECT MAX(id) id FROM drift_rows" '.[0].id')"
side2="$(getj "/冻结旁读/$TID")"
expect_jq "真闸识别旁路伪造冻结并拒绝拧表" '.["冻结"] == true and .["放行"] == false' "$side2"
resp="$(api POST "/拧表/$TID" '{"apply_ms":100}')"
expect_code "旁路伪冻结下拧表必须被真闸拦下" 409 "$resp"
align3="$(getj /对读)"
expect_jq "对读漂移格对伪造笔显示拒绝" \
  ".[\"对读漂移格\"][] | select(.[\"漂移\"]==$FAKE) | .[\"放行\"] == false" "$align3"

finish
