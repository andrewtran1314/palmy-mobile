#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 2 || ! -f $2 ]]; then
  printf 'Usage: bash %s https://worker.example.com config.json\n' "$0" >&2
  exit 2
fi
worker=${1%/}
if [[ $worker != https://* && ! $worker =~ ^http://(localhost|127\.0\.0\.1):[0-9]+$ ]]; then
  printf 'Use HTTPS (HTTP is allowed only on localhost).\n' >&2
  exit 2
fi
if [[ -z ${ADMIN_SECRET:-} ]]; then
  read -rsp 'Worker admin secret: ' ADMIN_SECRET
  printf '\n' >&2
fi
: "${ADMIN_SECRET:?Worker admin secret is required}"
if [[ $ADMIN_SECRET =~ [[:space:]] ]]; then
  printf 'The secret must not contain whitespace.\n' >&2
  exit 2
fi
printf 'Authorization: Bearer %s\n' "$ADMIN_SECRET" | curl --disable --silent --show-error --fail-with-body \
  --max-time 20 -X PUT "$worker/v1/admin/app-config" \
  -H @- -H 'Content-Type: application/json' --data-binary "@$2"
printf '\n'
