#!/usr/bin/env bash
# 空闲态登记不得误触发暂停闸：没有在途单时登记漂移只记账，不冻结、不拦后续开单拧表。
# 覆盖：空闲态登记、随后开单拧表可推进、换单不继承冻结、对读漂移格/放行结论同口径。
set -u
source "$(dirname "$0")/_lib.sh"
start_server

getj() { local r; r="$(api GET "$1")"; body_of "$r"; }

api PATCH /放行口径 '{"arm":"暂停","close_action":"保持冻结"}' >/dev/null

echo "########## 一、空闲态登记：只记账，不冻结 ##########"
# 设备 2 当前空闲、无在途单。
expect_jq "设备空闲" '.sync_state == "空闲"' "$(getj /设备/2)"
resp="$(api POST /漂移 '{"device_id":2,"gap_ms":450,"note":"空闲巡检"}')"
expect_code "空闲态登记漂移" 200 "$resp"
DID="$(body_of "$resp" | jq -r '.["漂移"].id')"
expect_jq "空闲态不冻结" '.["冻结"] == false' "$(body_of "$resp")"
expect_jq "空闲态放行结论=放行" '.["放行结论"]["放行"] == true' "$(body_of "$resp")"
expect_jq "原因指明未触发暂停闸" '.["放行结论"]["原因"] | contains("未触发暂停闸")' "$(body_of "$resp")"
expect_jq "空闲态对读格=放行" '.["放行结论"]["对读漂移格"] == "未冻结/拧拨放行"' "$(body_of "$resp")"

echo
echo "########## 二、随后开单：不被空闲态登记误拦 ##########"
resp="$(api POST /校时单 '{"device_id":2,"source_id":2,"mode":"缓变"}')"
expect_code "空闲后开单成功" 200 "$resp"
TID="$(body_of "$resp" | jq -r '.["校时单"].id')"
expect_jq "新单未继承冻结" '.["放行结论"]["冻结"] == false and .["放行结论"]["放行"] == true' "$(body_of "$resp")"
BEFORE="$(getj /设备/2 | jq -r '.local_ms')"
resp="$(api POST "/拧表/$TID" '{"apply_ms":100}')"
expect_code "开单后拧表放行" 200 "$resp"
AFTER="$(getj /设备/2 | jq -r '.local_ms')"
CASE_NO=$((CASE_NO + 1))
if [[ "$BEFORE" != "$AFTER" ]]; then
  printf '  ✔ 空闲态登记后钟可推进：%s → %s\n' "$BEFORE" "$AFTER"
else
  printf '  ✘ 空闲态登记误拦了推进\n'
  FAILED=$((FAILED + 1))
fi
expect_jq "空闲登记的漂移仍留可核账" \
  '.["漂移"][] | select(.id=='"$DID"') | .["放行结论"]["放行"] == true' "$(getj /漂移)"

echo
echo "########## 三、真正校时中登记才冻结（对照） ##########"
resp="$(api POST /漂移 '{"device_id":2,"gap_ms":600,"note":"校时中巡检"}')"
expect_code "校时中登记" 200 "$resp"
expect_jq "校时中登记才冻结" '.["冻结"] == true' "$(body_of "$resp")"
resp="$(api POST "/拧表/$TID" '{"apply_ms":100}')"
expect_code "校时中登记后拧表被拒" 409 "$resp"

finish
