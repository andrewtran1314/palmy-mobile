#!/usr/bin/env bash
# Exercises push/pull/files against a base URL (default local wrangler dev).
# Needs a minted session token — pass SESSION_TOKEN or run the DEBUG mint path.
set -u
BASE="${1:-http://localhost:8787}"
KEY="${PALMY_CLIENT_KEY:-}"
SESSION="${PALMY_SESSION_TOKEN:-}"
HDR_KEY=()
[ -n "$KEY" ] && HDR_KEY=(-H "X-Palmy-Key: $KEY")
HDR_AUTH=()
[ -n "$SESSION" ] && HDR_AUTH=(-H "Authorization: Bearer $SESSION")

fail=0

say() { printf '\n== %s ==\n' "$1"; }

say "pull without session → expect 401"
code=$(curl -s -o /tmp/palmy-pull.json -w '%{http_code}' \
    "${HDR_KEY[@]}" "$BASE/v1/sync/pull?cursor=0")
cat /tmp/palmy-pull.json; echo
[ "$code" = "401" ] || { echo "FAIL: got $code"; fail=1; }

if [ -n "$SESSION" ]; then
    say "push 2 records"
    code=$(curl -s -o /tmp/palmy-push.json -w '%{http_code}' -X POST \
        "${HDR_KEY[@]}" "${HDR_AUTH[@]}" -H 'Content-Type: application/json' \
        -d '{"records":[{"tbl":"item","id":"smoke-1","updatedAt":1700000000000,"deletedAt":null,"data":{"title":"smoke bill"}},{"tbl":"item","id":"smoke-2","updatedAt":1700000000000,"deletedAt":null,"data":{"title":"smoke note"}}]}' \
        "$BASE/v1/sync/push")
    cat /tmp/palmy-push.json; echo
    [ "$code" = "200" ] || { echo "FAIL: got $code"; fail=1; }

    say "pull them back"
    code=$(curl -s -o /tmp/palmy-pull2.json -w '%{http_code}' \
        "${HDR_KEY[@]}" "${HDR_AUTH[@]}" "$BASE/v1/sync/pull?cursor=0")
    cat /tmp/palmy-pull2.json; echo
    [ "$code" = "200" ] || { echo "FAIL: got $code"; fail=1; }

    say "PUT a small file + thumb"
    printf 'fake-jpeg-bytes' > /tmp/palmy-f.bin
    code=$(curl -s -o /tmp/palmy-f.json -w '%{http_code}' -X PUT \
        "${HDR_KEY[@]}" "${HDR_AUTH[@]}" \
        -H 'x-file-mime: image/jpeg' -H 'x-file-sha256: abc123' \
        --data-binary @/tmp/palmy-f.bin "$BASE/v1/files/smoke-att")
    cat /tmp/palmy-f.json; echo
    case "$code" in
        200) : ;;
        503) echo "note: R2 not configured yet" ;;
        *) echo "FAIL: got $code"; fail=1 ;;
    esac

    if [ "$code" = "200" ]; then
        say "GET it back"
        code=$(curl -s -o /tmp/palmy-f.out -w '%{http_code}' \
            "${HDR_KEY[@]}" "${HDR_AUTH[@]}" "$BASE/v1/files/smoke-att")
        cmp -s /tmp/palmy-f.bin /tmp/palmy-f.out && echo "round-trip OK" \
            || { echo "FAIL: body mismatch"; fail=1; }
        [ "$code" = "200" ] || { echo "FAIL: got $code"; fail=1; }
    fi
fi

exit $fail
