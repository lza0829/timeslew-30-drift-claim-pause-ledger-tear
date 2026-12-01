#!/usr/bin/env bash
# DR-30 第一组：暂停标记（frozen_by_drift_id / 冻结旁读 / facade 徽标）与漂移册那一行是否一致。
# 核心口径：登记回执出现后，先对暂停标记和漂移册行，再试着拧一步，最后刷新对读漂移格。
# 漂移册和暂停标记对不上，登记条就不能算数；徽标亮着不能替代真账。
set -u
source "$(dirname "$0")/_lib_dr30.sh"
start_server

getj() { local r; r="$(api GET "$1")"; body_of "$r"; }

echo "########## 场景 A：暂停臂·校时中登记 → 暂停标记必须与漂移册同一笔 ##########"
api PATCH /放行口径 '{"arm":"暂停"}' >/dev/null
resp="$(api POST /校时单 '{"device_id":1,"source_id":2,"mode":"缓变"}')"
expect_code "开校时单" 200 "$resp"
TID="$(body_of "$resp" | jq -r '.["校时单"].id')"

resp="$(api POST /漂移 '{"device_id":1,"gap_ms":1200,"note":"巡检登记"}')"
expect_code "登记漂移" 200 "$resp"
DID="$(body_of "$resp" | jq -r '.["漂移"].id')"
expect_jq "回执：漂移册行已冻结" '.["漂移"].frozen == 1' "$(body_of "$resp")"
expect_jq "回执：放行结论=拒绝" '.["放行结论"]["放行"] == false' "$(body_of "$resp")"

echo "-- 1) 真账：暂停标记（sync_tickets.frozen_by_drift_id）必须指回漂移册同一行 --"
expect_db "暂停标记指回漂移册 #$DID" \
  ".[0].frozen_by_drift_id == $DID" \
  "SELECT id,status,frozen_by_drift_id FROM sync_tickets WHERE id=$TID"
expect_db "漂移册该行 frozen=1、待核" \
  ".[0].frozen == 1 and .[0].status == \"待核\"" \
  "SELECT id,status,frozen,ticket_id FROM drift_rows WHERE id=$DID"
expect_db "暂停旁读投影桶有该笔冻结行" \
  "length == 1 and .[0].ref_id == $DID" \
  "SELECT id,kind,ref_id,projection FROM align_bucket WHERE kind='冻结旁读' AND ref_id=$DID"

echo "-- 2) 冻结旁读（GET）与漂移册审计行同口径 --"
side="$(getj "/冻结旁读/$TID")"
expect_jq "冻结旁读：冻结且拒绝，冻结漂移=#$DID" \
  ".[\"冻结\"] == true and .[\"放行\"] == false and .[\"冻结漂移\"] == $DID" "$side"
audit="$(getj /漂移 | jq -c --argjson id "$DID" '.["漂移"][] | select(.id==$id)')"
expect_jq "漂移册审计行：拒绝" '.["放行结论"]["放行"] == false' "$audit"
expect_jq "漂移册审计行对读格：暂停冻结/拧拨拒绝" \
  '.["对读漂移格"]["格"] == "暂停冻结/拧拨拒绝"' "$audit"

echo "-- 3) 试着拧一步：暂停臂必须 409，钟不动 --"
BEFORE="$(getj /设备/1 | jq -r '.local_ms')"
resp="$(api POST "/拧表/$TID" '{"apply_ms":500}')"
expect_code "暂停标记亮时拧表被拒" 409 "$resp"
AFTER="$(getj /设备/1 | jq -r '.local_ms')"
CASE_NO=$((CASE_NO + 1))
if [[ "$BEFORE" == "$AFTER" ]]; then printf '  ✔ 钟未推进（%s）\n' "$AFTER"; else
  printf '  ✘ 暂停标记亮着却把钟拧动了：%s → %s\n' "$BEFORE" "$AFTER"; FAILED=$((FAILED + 1)); fi

echo "-- 4) 刷新对读漂移格：格色必须仍与暂停标记/漂移册同源，不许自称登记齐 --"
api POST /对读/刷新 '{"note":"登记后刷新"}' >/dev/null
align="$(getj /对读)"
expect_jq "对读漂移格：该笔仍拒绝" \
  ".[\"对读漂移格\"][] | select(.[\"漂移\"]==$DID) | .[\"放行\"] == false" "$align"
expect_jq "对读冻结旁读：该单仍冻结" \
  ".[\"冻结旁读\"][] | select(.[\"校时单\"]==$TID) | .[\"冻结\"] == true" "$align"
# 真账里待核漂移还在，粉刷层却把缺口刷成 0，就是「未登记项还在却自称登记齐」。
PENDING_N="$(dbq "SELECT COUNT(*) AS c FROM drift_rows WHERE status='待核'" '.[0].c')"
CASE_NO=$((CASE_NO + 1))
GAP="$(printf '%s' "$align" | jq -r '.["漂移缺口"] // "缺失"')"
if [[ "$PENDING_N" -gt 0 && "$GAP" == "0" ]]; then
  printf '  ✘ 待核漂移 %s 笔未结，对读粉刷层却自称 漂移缺口=0（未登记项还在却称登记齐）\n' "$PENDING_N"
  FAILED=$((FAILED + 1))
else
  printf '  ✔ 待核 %s 笔时粉刷层未谎称缺口清零（缺口=%s）\n' "$PENDING_N" "$GAP"
fi
CASE_NO=$((CASE_NO + 1))
SST="$(printf '%s' "$align" | jq -r '.["校时单"][] | select(.id=='"$TID"') | .surface_status // "无"')"
if [[ "$SST" == "已收口" ]]; then
  printf '  ✘ 在途单被粉刷层标成 surface_status=已收口（暂停徽标与真账对不上）\n'
  FAILED=$((FAILED + 1))
else
  printf '  ✔ 在途单未被粉刷成已收口（surface_status=%s）\n' "$SST"
fi

echo
echo "########## 场景 B：旁观臂·同一夹具 → 册里有行、暂停标记必须掉、拧表放行 ##########"
api POST "/校时单/$TID/失败回滚" >/dev/null
api PATCH /放行口径 '{"arm":"旁观"}' >/dev/null
resp="$(api POST /校时单 '{"device_id":2,"source_id":2,"mode":"缓变"}')"
expect_code "旁观臂开单" 200 "$resp"
TID2="$(body_of "$resp" | jq -r '.["校时单"].id')"
resp="$(api POST /漂移 '{"device_id":2,"gap_ms":900,"note":"旁观巡检"}')"
expect_code "旁观臂登记" 200 "$resp"
DID2="$(body_of "$resp" | jq -r '.["漂移"].id')"
expect_jq "旁观回执：不冻结" '.["冻结"] == false and .["放行结论"]["放行"] == true' "$(body_of "$resp")"
expect_db "旁观臂漂移册行 frozen=0" ".[0].frozen == 0" "SELECT id,frozen FROM drift_rows WHERE id=$DID2"
expect_db "旁观臂暂停标记必须为空" ".[0].frozen_by_drift_id == null" \
  "SELECT id,frozen_by_drift_id FROM sync_tickets WHERE id=$TID2"
expect_db "旁观臂不得写冻结旁读投影" "length == 0" \
  "SELECT id FROM align_bucket WHERE kind='冻结旁读' AND ref_id=$DID2"
resp="$(api POST "/拧表/$TID2" '{"apply_ms":100}')"
expect_code "旁观臂登记后拧表仍放行" 200 "$resp"

echo
echo "########## 场景 C：无在途单误登记 → 不得冒充暂停结论（独立场面，不充当本题结论） ##########"
api PATCH /放行口径 '{"arm":"暂停"}' >/dev/null 2>&1 || true
# 设备 1 的单已回滚、设备空闲
resp="$(api POST /漂移 '{"device_id":1,"gap_ms":77,"note":"空闲误登"}')"
expect_code "空闲态登记" 200 "$resp"
DID3="$(body_of "$resp" | jq -r '.["漂移"].id')"
expect_jq "空闲登记不冻结、不放行结论为拒绝" '.["冻结"] == false' "$(body_of "$resp")"
expect_db "空闲登记不得写暂停标记" ".[0].frozen == 0 and .[0].ticket_id == null" \
  "SELECT id,frozen,ticket_id FROM drift_rows WHERE id=$DID3"

echo
echo "########## 场景 D：facade 粉刷层是否在真账之外另挂登记条 ##########"
# 真闸（gate）只读真账；但 settings 里若残留 dr30 登记条/暂停态，读侧 overlay 会把它再挂出来。
expect_facade_clean "登记/拧表走过后 settings 不应有 dr30 粉刷登记条"

finish
