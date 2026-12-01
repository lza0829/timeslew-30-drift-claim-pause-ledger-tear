#!/usr/bin/env bash
# 登记与拧表交错、半截回退：故障注入让登记半截失败，账必须回到登记前。
# 覆盖：半截脏暂停回滚、登记与拧表交替多轮、登记与收口并发不假装收口。
set -u
source "$(dirname "$0")/_lib.sh"

getj() { local r; r="$(api GET "$1")"; body_of "$r"; }

echo "########## 一、登记半截失败必须整体回滚 ##########"
FAULT="冻结写入后" start_server
api PATCH /放行口径 '{"arm":"暂停"}' >/dev/null

resp="$(api POST /校时单 '{"device_id":1,"source_id":2,"mode":"缓变"}')"
expect_code "开校时单" 200 "$resp"
TID="$(body_of "$resp" | jq -r '.["校时单"].id')"
DEV_BEFORE="$(getj /设备/1 | jq -r '.local_ms')"
N_BEFORE="$(getj /漂移 | jq -r '.["漂移"] | length')"

resp="$(api POST /漂移 '{"device_id":1,"gap_ms":1200,"note":"巡检登记"}')"
expect_code "登记半截失败（注入冻结写入后故障）" 500 "$resp"

N_AFTER="$(getj /漂移 | jq -r '.["漂移"] | length')"
CASE_NO=$((CASE_NO + 1))
if [[ "$N_BEFORE" == "$N_AFTER" ]]; then
  printf '  ✔ 漂移行数回到登记前（%s）\n' "$N_AFTER"
else
  printf '  ✘ 残留脏漂移：%s → %s\n' "$N_BEFORE" "$N_AFTER"
  FAILED=$((FAILED + 1))
fi
DEV_AFTER="$(getj /设备/1 | jq -r '.local_ms')"
CASE_NO=$((CASE_NO + 1))
if [[ "$DEV_BEFORE" == "$DEV_AFTER" ]]; then
  printf '  ✔ 钟读数未动（%s ms）\n' "$DEV_AFTER"
else
  printf '  ✘ 钟读数被改：%s → %s\n' "$DEV_BEFORE" "$DEV_AFTER"
  FAILED=$((FAILED + 1))
fi
expect_jq "冻结旁读回到未冻结" '.["冻结"] == false and .["放行"] == true' "$(getj "/冻结旁读/$TID")"
resp="$(api POST "/拧表/$TID" '{"apply_ms":500}')"
expect_code "半截回退后拧表可推进（回到登记前）" 200 "$resp"

echo
echo "########## 二、登记与拧表交替多轮 ##########"
# 重新起一个干净后端（去掉故障注入），确保交替轮次不受残留注入影响。
stop_server
rm -f "$TMP_DIR"/t.db*
start_server
api PATCH /放行口径 '{"arm":"暂停"}' >/dev/null

resp="$(api POST /校时单 '{"device_id":2,"source_id":2,"mode":"缓变"}')"
expect_code "开新单" 200 "$resp"
TID2="$(body_of "$resp" | jq -r '.["校时单"].id')"
for i in 1 2 3; do
  echo "  第 $i 轮："
  resp="$(api POST "/拧表/$TID2" '{"apply_ms":100}')"
  expect_code "  登记前拧表放行" 200 "$resp"
  resp="$(api POST /漂移 "{\"device_id\":2,\"gap_ms\":$((100 + i)),\"note\":\"轮次$i\"}")"
  expect_code "  登记漂移" 200 "$resp"
  DID="$(body_of "$resp" | jq -r '.["漂移"].id')"
  expect_jq "  登记后即冻结" '.["冻结"] == true' "$(body_of "$resp")"
  resp="$(api POST "/拧表/$TID2" '{"apply_ms":100}')"
  expect_code "  登记后拧表拒绝" 409 "$resp"
  resp="$(api POST "/漂移/$DID/解冻" '{"note":"轮次核过"}')"
  expect_code "  显式解冻" 200 "$resp"
done

echo
echo "########## 三、登记与收口并发：不得假装已收口 ##########"
resp="$(api POST /漂移 '{"device_id":2,"gap_ms":333,"note":"收口前登记"}')"
expect_code "收口前登记" 200 "$resp"
DID_FINAL="$(body_of "$resp" | jq -r '.["漂移"].id')"
for n in 1 2 3; do
  resp="$(api POST "/校时单/$TID2/收口" '')"
  expect_code "  冻结中收口第 $n 次被拒" 409 "$resp"
done
expect_jq "单仍真实在途" '.status == "在途"' \
  "$(getj /校时单 | jq -c --argjson id "$TID2" '.["校时单"][] | select(.id==$id)')"
resp="$(api GET "/对读/刷新" '')"
api POST /对读/刷新 '{"note":"并发后刷新"}' >/dev/null
expect_jq "投影桶仍记为冻结" \
  '.["投影桶"][] | select(.kind=="冻结旁读") | .projection | contains("冻结")' "$(getj /对读)"

echo
echo "########## 四、解冻后允许真实收口 ##########"
resp="$(api POST "/漂移/$DID_FINAL/解冻" '{"note":"收口前解冻"}')"
expect_code "解冻" 200 "$resp"
resp="$(api POST "/校时单/$TID2/收口" '')"
expect_code "解冻后收口成功" 200 "$resp"
expect_jq "收口后状态=已收口" '.["校时单"].status == "已收口"' "$(body_of "$resp")"

finish
