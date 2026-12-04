#!/usr/bin/env bash
# Smoke-test a deployed palmy-proxy. Usage:
#   PALMY_CLIENT_KEY=... backend/scripts/smoke.sh https://palmy-proxy.<acct>.workers.dev
# The key is read from PALMY_CLIENT_KEY and never echoed.
set -u

BASE="${1:-}"
if [ -z "$BASE" ]; then
  echo "usage: $0 <base-url>" >&2
  exit 2
fi

KEY_HEADER=()
if [ -n "${PALMY_CLIENT_KEY:-}" ]; then
  KEY_HEADER=(-H "X-Palmy-Key: ${PALMY_CLIENT_KEY}")
fi

post() {
  local path="$1" body="$2"
  curl -sS -w '\n__STATUS__%{http_code}' -X POST "$BASE$path" \
    -H 'content-type: application/json' \
    -H 'X-Device-Token: smoke-test' \
    "${KEY_HEADER[@]}" \
    --data "$body"
}

check() {
  local name="$1" out="$2"
  local status="${out##*__STATUS__}"
  local json="${out%__STATUS__*}"
  echo "== $name → HTTP $status"
  echo "$json" | python3 -m json.tool 2>/dev/null || echo "$json"
  [ "$status" = "200" ]
}

fail=0
check "/v1/extract" "$(post /v1/extract '{"text":"HÓA ĐƠN TIỀN ĐIỆN EVN tháng 11/2026. Số tiền: 1.284.500đ. Hạn thanh toán: 10/12/2026","locale":"vi","source":"text"}')" || fail=1
check "/v1/parse" "$(post /v1/parse '{"mode":"reminder","text":"nhắc tôi đóng tiền điện trước ngày 12","timeZone":"Asia/Ho_Chi_Minh"}')" || fail=1
exit $fail
