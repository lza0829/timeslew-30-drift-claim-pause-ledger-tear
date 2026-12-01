#!/usr/bin/env bash
# DR-30 复现公共库：起隔离后端、HTTP 断言、SQLite 真账直查、facade 粉刷层断言。
# 与仓库 scripts/_lib.sh 同风格；真账一律走 python3 -I 直查，不经过任何 HTTP 粉刷层。
set -u

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BACKEND="$REPO_ROOT/backend"
VENV_PY="${VENV_PY:-/workspace/.venv/bin/python}"
TMP_DIR="$(mktemp -d)"
PORT="${PORT:-$((19000 + RANDOM % 1000))}"
BASE="http://127.0.0.1:${PORT}"
SERVER_PID=""
FAILED=0
CASE_NO=0
DB_FILE="$TMP_DIR/t.db"

cleanup() {
  if [[ -n "$SERVER_PID" ]] && kill -0 "$SERVER_PID" 2>/dev/null; then
    kill "$SERVER_PID" 2>/dev/null || true
    wait "$SERVER_PID" 2>/dev/null || true
  fi
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

start_server() {
  ( cd "$BACKEND" && \
    TIMESLEW_DB="$DB_FILE" \
    TIMESLEW_FAULT="${FAULT:-}" \
    "$VENV_PY" -m uvicorn app.main:app --host 127.0.0.1 --port "$PORT" --log-level warning ) \
    >"$TMP_DIR/server.log" 2>&1 &
  SERVER_PID=$!
  for _ in $(seq 1 100); do
    if curl -fsS "$BASE/api/健康" >/dev/null 2>&1; then return 0; fi
    sleep 0.1
  done
  echo "后端未能启动，日志：" >&2
  cat "$TMP_DIR/server.log" >&2
  exit 1
}

stop_server() {
  if [[ -n "$SERVER_PID" ]] && kill -0 "$SERVER_PID" 2>/dev/null; then
    kill "$SERVER_PID" 2>/dev/null || true
    wait "$SERVER_PID" 2>/dev/null || true
  fi
  SERVER_PID=""
}

api() { # api METHOD PATH [JSON]
  local method="$1" path="$2" body="${3:-}"
  if [[ -n "$body" ]]; then
    curl -sS -X "$method" -H 'Content-Type: application/json' -d "$body" -w '\n%{http_code}' "$BASE/api$path"
  else
    curl -sS -X "$method" -w '\n%{http_code}' "$BASE/api$path"
  fi
}

body_of() { printf '%s' "$1" | head -n -1; }
code_of() { printf '%s' "$1" | tail -n 1; }

expect_code() { # expect_code 说明 期望码 实际响应
  local label="$1" want="$2" resp="$3" got
  got="$(code_of "$resp")"
  CASE_NO=$((CASE_NO + 1))
  if [[ "$got" == "$want" ]]; then
    printf '  ✔ %s（HTTP %s）\n' "$label" "$got"
  else
    printf '  ✘ %s：期望 HTTP %s，实际 %s\n    响应体：%s\n' "$label" "$want" "$got" "$(body_of "$resp")"
    FAILED=$((FAILED + 1))
  fi
}

expect_jq() { # expect_jq 说明 jq断言 响应体
  local label="$1" filter="$2" body="$3"
  CASE_NO=$((CASE_NO + 1))
  if printf '%s' "$body" | jq -e "$filter" >/dev/null 2>&1; then
    printf '  ✔ %s\n' "$label"
  else
    printf '  ✘ %s：jq 断言失败 [%s]\n    响应体：%s\n' "$label" "$filter" "$body"
    FAILED=$((FAILED + 1))
  fi
}

# 反向断言：jq 条件为「假」才算通过（用于抓粉刷层自称齐账）。
expect_not_jq() { # expect_not_jq 说明 不应成立的jq断言 响应体
  local label="$1" filter="$2" body="$3"
  CASE_NO=$((CASE_NO + 1))
  if printf '%s' "$body" | jq -e "$filter" >/dev/null 2>&1; then
    printf '  ✘ %s：本不该成立却成立了 [%s]\n    响应体：%s\n' "$label" "$filter" "$body"
    FAILED=$((FAILED + 1))
  else
    printf '  ✔ %s（错误声明未出现）\n' "$label"
  fi
}

# dbq：绕过 HTTP，直查 SQLite 真账。dbq "SQL" [jq 过滤]
dbq() {
  local sql="$1" jqf="${2:-.}"
  TIMESLEW_DB="$DB_FILE" "$VENV_PY" -I - "$DB_FILE" "$sql" <<'PY' | jq -c "$jqf"
import json, sqlite3, sys
db, sql = sys.argv[1], sys.argv[2]
conn = sqlite3.connect(db)
conn.row_factory = sqlite3.Row
rows = [dict(r) for r in conn.execute(sql).fetchall()]
print(json.dumps(rows, ensure_ascii=False))
PY
}

db_one() { dbq "$1" '.[0] // {}'; }

# expect_db 说明 期望jq条件 SQL（直查真账，条件须成立）
expect_db() {
  local label="$1" filter="$2" sql="$3" out
  out="$(dbq "$sql")"
  CASE_NO=$((CASE_NO + 1))
  if printf '%s' "$out" | jq -e "$filter" >/dev/null 2>&1; then
    printf '  ✔ %s（真账）\n' "$label"
  else
    printf '  ✘ %s：真账断言失败 [%s]\n    真账：%s\n' "$label" "$filter" "$out"
    FAILED=$((FAILED + 1))
  fi
}

# expect_facade_clean：粉刷层不得在真账之外另挂登记条/暂停态。
# 断言 settings 里不存在 facade/panel/mask/veil/surface/ledger 任一 dr30 标记。
expect_facade_clean() {
  local label="$1" out
  out="$(dbq "SELECT key FROM settings WHERE key LIKE '%dr30%' OR key LIKE '%surface%' OR key='ledger_tag'")"
  CASE_NO=$((CASE_NO + 1))
  if [[ "$out" == "[]" ]]; then
    printf '  ✔ %s（无粉刷层标记）\n' "$label"
  else
    printf '  ✘ %s：粉刷层在真账之外另挂了标记\n    残留：%s\n' "$label" "$out"
    FAILED=$((FAILED + 1))
  fi
}

finish() {
  echo "----------------------------------------"
  if [[ $FAILED -eq 0 ]]; then
    echo "全部通过（$CASE_NO 项）"
    exit 0
  else
    echo "失败 $FAILED / $CASE_NO 项"
    exit 1
  fi
}
