#!/bin/bash
# One-off: create the shared test account on the deployed worker and mark it
# verified (normal Free limits). Reads PALMY_TEST_EMAIL / PALMY_TEST_PASSWORD.
# Usage: PALMY_TEST_EMAIL=test@palmy.dev PALMY_TEST_PASSWORD=… ./scripts/create-test-account.sh
set -euo pipefail
cd "$(dirname "$0")/.."

WORKER="https://palmy-proxy.andrew-tran131415.workers.dev"
: "${PALMY_TEST_EMAIL:?set PALMY_TEST_EMAIL}"
: "${PALMY_TEST_PASSWORD:?set PALMY_TEST_PASSWORD}"

echo "== signup =="
curl -sS -X POST "$WORKER/v1/auth/password/signup" \
  -H 'content-type: application/json' \
  -d "{\"email\":\"$PALMY_TEST_EMAIL\",\"password\":\"$PALMY_TEST_PASSWORD\",\"name\":\"App Review\"}" | tee /tmp/palmy-signup.json | head -c 200; echo

echo "== mark verified in D1 =="
npx wrangler d1 execute palmy-db --remote \
  --command "UPDATE users SET email_verified=1 WHERE email='$PALMY_TEST_EMAIL'; SELECT email, email_verified FROM users WHERE email='$PALMY_TEST_EMAIL';"
