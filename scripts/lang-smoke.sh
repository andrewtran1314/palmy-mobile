#!/usr/bin/env bash
# Language-fidelity smoke test against the DEPLOYED /v1/extract.
# Prints title / summary / tags / language for 4 tiny samples.
# Usage: scripts/lang-smoke.sh
set -u
cd "$(dirname "$0")/.."

PROXY_URL=$(grep -E '^PALMY_PROXY_URL' Config/Local.xcconfig 2>/dev/null | tail -1 | sed 's/.*= *//' | sed 's|:/\$()/|://|')
CLIENT_KEY=$(grep -E '^PALMY_CLIENT_KEY' Config/Local.xcconfig 2>/dev/null | tail -1 | sed 's/.*= *//')
if [ -z "$PROXY_URL" ] || [ -z "$CLIENT_KEY" ]; then
  echo "need PALMY_PROXY_URL + PALMY_CLIENT_KEY in Config/Local.xcconfig" >&2
  exit 1
fi

run_sample() {
  local name="$1" text="$2" locale="$3" source="$4"
  echo "=== $name (locale=$locale, source=$source) ==="
  curl -sS -m 60 "$PROXY_URL/v1/extract" \
    -H "content-type: application/json" \
    -H "X-Palmy-Key: $CLIENT_KEY" \
    -H "X-Device-Token: lang-smoke" \
    -d "$(python3 -c 'import json,sys; print(json.dumps({"text":sys.argv[1],"locale":sys.argv[2],"source":sys.argv[3]}))' "$text" "$locale" "$source")" \
  | python3 -c '
import json,sys
d=json.load(sys.stdin)
if "error" in d: print("ERROR:", d); sys.exit(1)
print("title   :", d.get("title"))
print("summary :", d.get("summary"))
print("tags    :", d.get("tags"))
print("language:", d.get("language"))
print("vectors :", len(d.get("vectors") or []), "vectors,", (d.get("vectors") or [{}])[0].get("kind", "-"), len((d.get("vectors") or [{}])[0].get("values") or []), "dims")
'
  echo
}

run_sample "EN typed note" \
  "Meeting tomorrow at 3pm with Sarah about the Q3 budget. She wants the updated spreadsheet." \
  "en-US" "text"

run_sample "VI bill text" \
  "HOA DON DIEN. EVN. Ky thang 11/2026. Tong tien: 1.250.000 VND. Han thanh toan: 15/12/2026. Khach hang: Nguyen Van An." \
  "vi-VN" "camera"

run_sample "JA receipt line" \
  "セブン-イレブン 購入日時 2026年12月3日 合計 ¥1,280 お買い上げありがとうございました" \
  "ja-JP" "camera"

run_sample "EN note + VI name" \
  "Call Nguyen Thi Mai at 9am about the apartment lease renewal." \
  "en-US" "text"
