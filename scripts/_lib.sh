#!/usr/bin/env bash
# 公共库：起临时后端、断言工具。每个走查脚本自带一份库，互不污染。
set -u

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BACKEND="$REPO_ROOT/backend"
TMP_DIR="$(mktemp -d)"
PORT="${PORT:-$((18000 + RANDOM % 1000))}"
BASE="http://127.0.0.1:${PORT}"
SERVER_PID=""
FAILED=0
CASE_NO=0

cleanup() {
  if [[ -n "$SERVER_PID" ]] && kill -0 "$SERVER_PID" 2>/dev/null; then
    kill "$SERVER_PID" 2>/dev/null || true
    wait "$SERVER_PID" 2>/dev/null || true
  fi
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

start_server() {
  # 允许通过 FAULT 注入登记半截故障。
  ( cd "$BACKEND" && \
    TIMESLEW_DB="$TMP_DIR/t.db" \
    TIMESLEW_FAULT="${FAULT:-}" \
    python3 -m uvicorn app.main:app --host 127.0.0.1 --port "$PORT" --log-level warning ) \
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
