#!/usr/bin/env bash
set -uo pipefail
. "$(dirname "$0")/lib.sh"
acct=$1
for attempt in 1 2 3; do
  if out=$(tf "$acct" apply -auto-approve 2>&1); then
    [ -n "${VERBOSE_PLAN:-}" ] && echo "$out"
    id=$(acct_field "$acct" account_id)
    summary=$(echo "$out" | grep -E '^Apply complete|^No changes' | head -1)
    count=$(aws s3 cp "s3://$STATE_BUCKET/baseline/$id.tfstate" - 2>/dev/null | "$ROOT/.venv/bin/python" -c 'import json,sys; print(sum(len(r["instances"]) for r in json.load(sys.stdin)["resources"]))' 2>/dev/null)
    printf 'ok     %s\n       %s state  s3://%s/baseline/%s.tfstate, %s resources in state\n       %s result %s\n' "$acct" "$acct" "$STATE_BUCKET" "$id" "${count:-?}" "$acct" "${summary:-applied}"
    exit 0
  fi
  echo "$out" | grep -qE 'Throttling|RequestLimitExceeded|timeout' || break
  sleep $((attempt * 5))
done
echo "FAILED $acct"
echo "$out" | grep -E '^Error|error_message|overrides' | head -3 | sed 's/^/       /'
exit 1
