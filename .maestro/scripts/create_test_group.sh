#!/usr/bin/env bash
# Creates the group that flows/join_by_code.yaml joins, on the LOCAL
# Supabase stack only, and prints "invite_code=<token>" for $GITHUB_OUTPUT.
# Usage: SB_URL=http://127.0.0.1:54321 SB_KEY=<local key> create_test_group.sh
set -euo pipefail
: "${SB_URL:?SB_URL is required}" "${SB_KEY:?SB_KEY is required}"

# Never against production (CLAUDE.md): only a local URL is accepted.
case "$SB_URL" in
  http://127.0.0.1:*|http://localhost:*) ;;
  *) echo "refusing non-local SB_URL: $SB_URL" >&2; exit 1 ;;
esac

headers=(-H "apikey: $SB_KEY" -H "Content-Type: application/json")
# A legacy JWT key also goes in Authorization, as supabase-js sends it.
if [[ "$SB_KEY" == eyJ* ]]; then
  headers+=(-H "Authorization: Bearer $SB_KEY")
fi

resp=$(curl -fsS -X POST "$SB_URL/rest/v1/rpc/create_group" "${headers[@]}" \
  -d '{"p_name":"Host","p_device_id":"e2e-host","p_resort_id":"madarao"}')
token=$(jq -r '.group_token // empty' <<<"$resp")
if [ -z "$token" ]; then
  echo "create_group did not return a group_token: $resp" >&2
  exit 1
fi
echo "invite_code=$token"
