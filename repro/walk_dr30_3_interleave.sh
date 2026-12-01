#!/usr/bin/env bash
# DR-30 第三组：登记写口和拧表撞在一起。
# 口径：拧表和登记交错失败，暂停水位回到登记前；未登记项未结，对读漂移格不能自称已登记齐。
# 覆盖：多轮交错次序、故障注入半截回滚、登记↔拧表真并发、收口并发不假装收口、空闲误登分开。
set -u
source "$(dirname "$0")/_lib_dr30.sh"

getj() { local r; r="$(api GET "$1")"; body_of "$r"; }

echo "########## 一、登记↔拧表多轮交错：每轮只许「冻结前放行、冻结后拒绝」 ##########"
start_server
api PATCH /放行口径 '{"arm":"暂停"}' >/dev/null
TID="$(body_of "$(api POST /校时单 '{"device_id":2,"source_id":2,"mode":"缓变"}')" | jq -r '.["校时单"].id')"
for i in 1 2 3; do
  echo "  -- 第 $i 轮 --"
  resp="$(api POST "/拧表/$TID" '{"apply_ms":100}')"
  expect_code "  登记前拧表放行" 200 "$resp"
  resp="$(api POST /漂移 "{\"device_id\":2,\"gap_ms\":$((100+i)),\"note\":\"轮次$i\"}")"
  expect_code "  登记漂移" 200 "$resp"
  DID="$(body_of "$resp" | jq -r '.["漂移"].id')"
  expect_jq "  登记后即冻结" '.["冻结"] == true' "$(body_of "$resp")"
  expect_db "  暂停水位立即抬到 #$DID" ".[0].frozen_by_drift_id == $DID" \
    "SELECT id,frozen_by_drift_id FROM sync_tickets WHERE id=$TID"
  resp="$(api POST "/拧表/$TID" '{"apply_ms":100}')"
  expect_code "  登记后拧表拒绝" 409 "$resp"
  # 漂移半截再看一次暂停水位：解冻前后标记与漂移册必须始终指同一笔。
  expect_db "  冻结中漂移册行与暂停标记同行" \
    ".[0].frozen == 1" "SELECT id,frozen FROM drift_rows WHERE id=$DID"
  api POST "/漂移/$DID/解冻" '{"note":"轮次核过"}' >/dev/null
  expect_db "  解冻后暂停水位回落" ".[0].frozen_by_drift_id == null" \
    "SELECT id,frozen_by_drift_id FROM sync_tickets WHERE id=$TID"
done

echo
echo "########## 二、故障注入：登记半截失败，暂停水位/钟/账全部回到登记前 ##########"
stop_server
rm -f "$DB_FILE"*
FAULT="冻结写入后" start_server
api PATCH /放行口径 '{"arm":"暂停"}' >/dev/null
TID2="$(body_of "$(api POST /校时单 '{"device_id":1,"source_id":2,"mode":"缓变"}')" | jq -r '.["校时单"].id')"
N_BEFORE="$(dbq "SELECT COUNT(*) c FROM drift_rows" '.[0].c')"
DEV_BEFORE="$(getj /设备/1 | jq -r '.local_ms')"
resp="$(api POST /漂移 '{"device_id":1,"gap_ms":4321,"note":"半截登记"}')"
expect_code "半截登记返回 500" 500 "$resp"
expect_db "漂移行数回到登记前（$N_BEFORE）" ".[0].c == $N_BEFORE" "SELECT COUNT(*) c FROM drift_rows"
expect_db "无残留冻结行" ".[0].c == 0" "SELECT COUNT(*) c FROM drift_rows WHERE frozen=1"
expect_db "暂停水位回到登记前（NULL）" ".[0].frozen_by_drift_id == null" \
  "SELECT id,frozen_by_drift_id FROM sync_tickets WHERE id=$TID2"
expect_db "无残留冻结旁读投影" "length == 0" \
  "SELECT id FROM align_bucket WHERE kind='冻结旁读'"
DEV_AFTER="$(getj /设备/1 | jq -r '.local_ms')"
CASE_NO=$((CASE_NO + 1))
if [[ "$DEV_BEFORE" == "$DEV_AFTER" ]]; then printf '  ✔ 钟未被半截登记改动（%s）\n' "$DEV_AFTER"; else
  printf '  ✘ 钟被半截登记改动：%s → %s\n' "$DEV_BEFORE" "$DEV_AFTER"; FAILED=$((FAILED + 1)); fi
resp="$(api POST "/拧表/$TID2" '{"apply_ms":100}')"
expect_code "回退后拧表可推进（水位确在登记前）" 200 "$resp"
# 注意：HTTP 500 不触发 facade，但此前任何成功动作都可能留下粉刷登记条；回退后它不得再自称登记齐。
align="$(getj /对读)"
CASE_NO=$((CASE_NO + 1))
if printf '%s' "$align" | jq -e '(.["漂移缺口"] // 1) == 0' >/dev/null && \
   [[ "$(dbq "SELECT COUNT(*) c FROM drift_rows WHERE status='待核'" '.[0].c')" -gt 0 ]]; then
  printf '  ✘ 半截回退后仍有未结项，粉刷层却自称缺口 0\n'; FAILED=$((FAILED + 1))
else
  printf '  ✔ 半截回退后粉刷层未谎称登记齐\n'
fi

echo
echo "########## 三、登记↔拧表真并发：写事务串行，不允许半截账 ##########"
stop_server
rm -f "$DB_FILE"*
start_server
api PATCH /放行口径 '{"arm":"暂停"}' >/dev/null
TID3="$(body_of "$(api POST /校时单 '{"device_id":1,"source_id":2,"mode":"缓变"}')" | jq -r '.["校时单"].id')"
START_LOCAL="$(getj /设备/1 | jq -r '.local_ms')"
# 裸 curl 起两个并发写；只 wait 这两个 PID——裸 wait 会把同 shell 后台的 uvicorn 一起等成死等。
curl -sS -m 30 -X POST -H 'Content-Type: application/json' \
  -d '{"device_id":1,"gap_ms":1500,"note":"并发登记"}' \
  -w '\n%{http_code}' "$BASE/api/漂移" >"$TMP_DIR/r_reg.txt" 2>&1 &
P1=$!
curl -sS -m 30 -X POST -H 'Content-Type: application/json' \
  -d '{"apply_ms":200}' \
  -w '\n%{http_code}' "$BASE/api/拧表/$TID3" >"$TMP_DIR/r_slew.txt" 2>&1 &
P2=$!
wait $P1 $P2
REG_CODE="$(tail -n1 "$TMP_DIR/r_reg.txt")"; SLEW_CODE="$(tail -n1 "$TMP_DIR/r_slew.txt")"
CASE_NO=$((CASE_NO + 1))
if [[ "$REG_CODE" == "200" && ( "$SLEW_CODE" == "200" || "$SLEW_CODE" == "409" ) ]]; then
  printf '  ✔ 并发收口确定：登记 200、拧表 %s（先到放行/后到拒绝都合法）\n' "$SLEW_CODE"
else
  printf '  ✘ 并发结果不确定：登记=%s 拧表=%s\n' "$REG_CODE" "$SLEW_CODE"; FAILED=$((FAILED + 1))
fi
RUNS="$(dbq "SELECT COUNT(*) c FROM slew_runs WHERE ticket_id=$TID3" '.[0].c')"
CASE_NO=$((CASE_NO + 1))
if [[ "$RUNS" -le 1 ]]; then printf '  ✔ 拧表账完整（%s 条，无半截）\n' "$RUNS"; else
  printf '  ✘ 拧表出现多条/半截账：%s\n' "$RUNS"; FAILED=$((FAILED + 1)); fi
# 并发落定后最终态：冻结成立，后续拧表必拒。
resp="$(api POST "/拧表/$TID3" '{"apply_ms":100}')"
expect_code "并发落定后再拧必拒" 409 "$resp"
expect_db "并发后暂停水位指向真实冻结行" ".[0].frozen_by_drift_id != null" \
  "SELECT id,frozen_by_drift_id FROM sync_tickets WHERE id=$TID3"

echo
echo "########## 四、未登记项未结时，对读漂移格不能自称登记齐 ##########"
align2="$(getj /对读)"
PENDING="$(dbq "SELECT COUNT(*) c FROM drift_rows WHERE status='待核'" '.[0].c')"
CASE_NO=$((CASE_NO + 1))
GAP="$(printf '%s' "$align2" | jq -r '.["漂移缺口"] // "缺失"')"
if [[ "$PENDING" -gt 0 && "$GAP" == "0" ]]; then
  printf '  ✘ 待核 %s 笔未结，对读粉刷层 漂移缺口=0 自称登记齐\n' "$PENDING"
  FAILED=$((FAILED + 1))
else
  printf '  ✔ 待核 %s 笔时未谎称登记齐（缺口=%s）\n' "$PENDING" "$GAP"
fi
# 真账的对读漂移格（gate 产出）对冻结笔必须仍是拒绝，不能被亮色粉刷圆。
FREEZE_N="$(dbq "SELECT COUNT(*) c FROM drift_rows WHERE frozen=1" '.[0].c')"
expect_jq "真·对读漂移格对冻结笔算拒绝账" \
  "[.[\"对读漂移格\"][] | select(.[\"放行\"]==false)] | length == $FREEZE_N" "$align2"

echo
echo "########## 五、登记↔收口并发不假装收口（独立于掉线/到站收口之外，仅验冻结拦截） ##########"
for n in 1 2 3; do
  resp="$(api POST "/校时单/$TID3/收口")"
  expect_code "  冻结中收口第 $n 次被拒" 409 "$resp"
done
expect_db "单仍真实在途" ".[0].status == \"在途\" and .[0].closed_at == null" \
  "SELECT id,status,closed_at FROM sync_tickets WHERE id=$TID3"

echo
echo "########## 六、无在途单误登记：分开准备，不得冒充暂停结论 ##########"
stop_server
rm -f "$DB_FILE"*
start_server
api PATCH /放行口径 '{"arm":"暂停"}' >/dev/null
resp="$(api POST /漂移 '{"device_id":2,"gap_ms":33,"note":"无单误登"}')"
expect_code "无单登记成功（仅记账）" 200 "$resp"
IDLE_ID="$(body_of "$resp" | jq -r '.["漂移"].id')"
expect_jq "无单登记不冻结" '.["冻结"] == false' "$(body_of "$resp")"
expect_db "无单登记无暂停标记、无绑定单（设备2该笔）" \
  ".[0].frozen == 0 and .[0].ticket_id == null" \
  "SELECT id,device_id,frozen,ticket_id FROM drift_rows WHERE id=$IDLE_ID AND device_id=2"
TID4="$(body_of "$(api POST /校时单 '{"device_id":2,"source_id":2,"mode":"缓变"}')" | jq -r '.["校时单"].id')"
resp="$(api POST "/拧表/$TID4" '{"apply_ms":100}')"
expect_code "无单误登不影响后续开单拧表" 200 "$resp"

finish
