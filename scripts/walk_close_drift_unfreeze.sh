#!/usr/bin/env bash
# 关闭漂移后是否自动解冻：必须按选定口径明示，禁止默默解冻。
# 覆盖：暂停臂默认「保持冻结」→ 关闭不解冻；显式「自动解冻」→ 关闭即解冻；
#       旁观臂无解冻动作，关闭仍不打断校时。
set -u
source "$(dirname "$0")/_lib.sh"

getj() { local r; r="$(api GET "$1")"; body_of "$r"; }

echo "########## 一、默认口径：保持冻结，关闭漂移不解冻 ##########"
start_server
resp="$(api PATCH /放行口径 '{"arm":"暂停","close_action":"保持冻结"}')"
expect_code "设置暂停臂 + 保持冻结" 200 "$resp"
expect_jq "口径明示解冻策略" '.["解冻策略"] == "关闭漂移不解冻，须显式解冻"' "$(body_of "$resp")"

resp="$(api POST /校时单 '{"device_id":1,"source_id":2,"mode":"缓变"}')"
TID="$(body_of "$resp" | jq -r '.["校时单"].id')"
resp="$(api POST /漂移 '{"device_id":1,"gap_ms":1200,"note":"巡检"}')"
DID="$(body_of "$resp" | jq -r '.["漂移"].id')"
expect_jq "登记即冻结" '.["冻结"] == true' "$(body_of "$resp")"

resp="$(api POST "/漂移/$DID/关闭" '')"
expect_code "关闭漂移" 200 "$resp"
expect_jq "关闭不解冻（明示）" '.["解冻"] == false' "$(body_of "$resp")"
expect_jq "审计行写明须显式解冻" '.["漂移"].release_note | contains("不解冻")' "$(body_of "$resp")"
expect_jq "漂移行仍冻结" '.["漂移"].frozen == 1' "$(body_of "$resp")"
resp="$(api POST "/拧表/$TID" '{"apply_ms":500}')"
expect_code "关闭后拧表仍被拒" 409 "$resp"

echo
echo "########## 二、显式「自动解冻」口径：关闭即解冻 ##########"
resp="$(api POST "/漂移/$DID/解冻" '{"note":"收口前解冻"}')"
expect_code "为切口径先解冻" 200 "$resp"
api POST "/校时单/$TID/收口" >/dev/null
resp="$(api PATCH /放行口径 '{"close_action":"自动解冻"}')"
expect_code "切口径为自动解冻" 200 "$resp"
expect_jq "口径明示自动解冻" '.["解冻策略"] == "关闭漂移按口径自动解冻"' "$(body_of "$resp")"

resp="$(api POST /校时单 '{"device_id":2,"source_id":2,"mode":"缓变"}')"
TID2="$(body_of "$resp" | jq -r '.["校时单"].id')"
resp="$(api POST /漂移 '{"device_id":2,"gap_ms":800,"note":"巡检"}')"
DID2="$(body_of "$resp" | jq -r '.["漂移"].id')"
resp="$(api POST "/拧表/$TID2" '{"apply_ms":100}')"
expect_code "冻结中拧表被拒" 409 "$resp"
resp="$(api POST "/漂移/$DID2/关闭" '')"
expect_code "关闭漂移" 200 "$resp"
expect_jq "关闭即解冻（口径明示）" '.["解冻"] == true' "$(body_of "$resp")"
expect_jq "漂移行已解冻" '.["漂移"].frozen == 0' "$(body_of "$resp")"
resp="$(api POST "/拧表/$TID2" '{"apply_ms":100}')"
expect_code "自动解冻后拧表放行" 200 "$resp"

echo
echo "########## 三、旁观臂：无冻结、关闭不解冻不打断校时 ##########"
api POST "/校时单/$TID2/收口" >/dev/null
resp="$(api PATCH /放行口径 '{"arm":"旁观"}')"
expect_code "切口径为旁观" 200 "$resp"
expect_jq "旁观口径明示无解冻动作" '.["解冻策略"] == "旁观臂不冻结，无解冻动作"' "$(body_of "$resp")"

resp="$(api POST /校时单 '{"device_id":1,"source_id":2,"mode":"缓变"}')"
TID3="$(body_of "$resp" | jq -r '.["校时单"].id')"
resp="$(api POST /漂移 '{"device_id":1,"gap_ms":700,"note":"旁观巡检"}')"
DID3="$(body_of "$resp" | jq -r '.["漂移"].id')"
expect_jq "旁观不冻结" '.["冻结"] == false' "$(body_of "$resp")"
resp="$(api POST "/漂移/$DID3/关闭" '')"
expect_code "旁观臂关闭漂移" 200 "$resp"
expect_jq "旁观臂关闭无解冻动作" '.["解冻"] == false and .["漂移"].frozen == 0' "$(body_of "$resp")"
resp="$(api POST "/拧表/$TID3" '{"apply_ms":100}')"
expect_code "旁观臂关闭后校时仍推进" 200 "$resp"

finish
