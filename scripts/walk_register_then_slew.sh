#!/usr/bin/env bash
# 登记漂移后立刻点拧表：暂停臂拒绝、旁观臂放行；同一夹具两臂结论相反且分得清。
# 覆盖：漂移册放行结论、校时单冻结旁读、对读漂移格三处同屏对齐。
set -u
source "$(dirname "$0")/_lib.sh"
start_server

getj() { local r; r="$(api GET "$1")"; body_of "$r"; }

echo "== 切口径：暂停臂 =="
resp="$(api PATCH /放行口径 '{"arm":"暂停"}')"
expect_code "切口径为暂停" 200 "$resp"

echo "== 开单（缓变，目标与本地有差） =="
resp="$(api POST /校时单 '{"device_id":1,"source_id":2,"mode":"缓变"}')"
expect_code "开校时单" 200 "$resp"
TID="$(body_of "$resp" | jq -r '.["校时单"].id')"
BEFORE="$(getj /设备/1 | jq -r '.local_ms')"
echo "   单 #$TID，本地钟 $BEFORE ms"

echo "== 登记漂移 =="
resp="$(api POST /漂移 '{"device_id":1,"gap_ms":1200,"note":"巡检登记"}')"
expect_code "登记漂移" 200 "$resp"
DRIFT="$(body_of "$resp" | jq -r '.["漂移"].id')"
expect_jq "登记响应：已冻结" '.["冻结"] == true' "$(body_of "$resp")"
expect_jq "登记响应：放行=拒绝" '.["放行结论"]["放行"] == false and .["放行结论"]["放行结论"] == "拒绝"' "$(body_of "$resp")"

echo "== 登记后立刻点拧表 =="
resp="$(api POST "/拧表/$TID" '{"apply_ms":500}')"
expect_code "暂停臂：拧表被拒" 409 "$resp"
AFTER="$(getj /设备/1 | jq -r '.local_ms')"
CASE_NO=$((CASE_NO + 1))
if [[ "$BEFORE" == "$AFTER" ]]; then
  printf '  ✔ 钟未被推进（%s ms）\n' "$AFTER"
else
  printf '  ✘ 钟被推进了：%s → %s\n' "$BEFORE" "$AFTER"
  FAILED=$((FAILED + 1))
fi

echo "== 三处同屏对齐（漂移册 / 冻结旁读 / 对读漂移格） =="
audit="$(getj /漂移 | jq -c --argjson id "$DRIFT" '.["漂移"][] | select(.id==$id)')"
expect_jq "漂移册审计行带放行结论" '.["放行结论"]["放行"] == false' "$audit"
expect_jq "漂移册审计行：对读格=拒绝" '.["对读漂移格"]["格"] == "暂停冻结/拧拨拒绝" and .["对读漂移格"]["放行"] == false' "$audit"

side="$(getj "/冻结旁读/$TID")"
expect_jq "冻结旁读：冻结且拒绝" '.["冻结"] == true and .["放行"] == false' "$side"

align="$(getj /对读)"
expect_jq "对读漂移格与审计行同口径" '.["对读漂移格"][] | select(.["漂移"]=='"$DRIFT"') | .["放行"] == false' "$align"
expect_jq "对读冻结旁读与单旁读同口径" '.["冻结旁读"][] | select(.["校时单"]=='"$TID"') | .["放行"] == false' "$align"

echo "== 冻结中收口必须拒绝 =="
resp="$(api POST "/校时单/$TID/收口")"
expect_code "暂停臂冻结中收口被拒" 409 "$resp"
expect_jq "单仍在途（未假装收口）" '.status == "在途"' \
  "$(getj /校时单 | jq -c --argjson id "$TID" '.["校时单"][] | select(.id==$id)')"

echo "== 解冻后可推进 =="
resp="$(api POST "/漂移/$DRIFT/解冻" '{"note":"人工核过"}')"
expect_code "显式解冻" 200 "$resp"
resp="$(api POST "/拧表/$TID" '{"apply_ms":500}')"
expect_code "暂停臂解冻后拧表放行" 200 "$resp"

echo "== 收口，切旁观臂，重跑同一夹具 =="
api POST "/校时单/$TID/收口" >/dev/null
resp="$(api PATCH /放行口径 '{"arm":"旁观"}')"
expect_code "切口径为旁观" 200 "$resp"
resp="$(api POST /校时单 '{"device_id":2,"source_id":2,"mode":"缓变"}')"
expect_code "旁观臂开校时单" 200 "$resp"
TID2="$(body_of "$resp" | jq -r '.["校时单"].id')"
BEFORE2="$(getj /设备/2 | jq -r '.local_ms')"
resp="$(api POST /漂移 '{"device_id":2,"gap_ms":900,"note":"旁观巡检"}')"
expect_code "旁观臂登记漂移" 200 "$resp"
DRIFT2="$(body_of "$resp" | jq -r '.["漂移"].id')"
expect_jq "旁观臂：不冻结、放行" '.["冻结"] == false and .["放行结论"]["放行"] == true' "$(body_of "$resp")"
resp="$(api POST "/拧表/$TID2" '{"apply_ms":500}')"
expect_code "旁观臂：登记后拧表仍推进" 200 "$resp"
AFTER2="$(getj /设备/2 | jq -r '.local_ms')"
CASE_NO=$((CASE_NO + 1))
if [[ "$BEFORE2" != "$AFTER2" ]]; then
  printf '  ✔ 旁观臂钟已推进：%s → %s\n' "$BEFORE2" "$AFTER2"
else
  printf '  ✘ 旁观臂钟未推进\n'
  FAILED=$((FAILED + 1))
fi
expect_jq "旁观口径：冻结旁读仍放行" '.["放行"] == true' "$(getj "/冻结旁读/$TID2")"
expect_jq "旁观臂漂移册有可核账（放行结论=放行）" \
  '.["漂移"][] | select(.id=='"$DRIFT2"') | .["放行结论"]["放行"] == true' "$(getj /漂移)"

finish
