#!/usr/bin/env bash
set -uo pipefail
. "$(dirname "$0")/lib.sh"
acct=$1
for attempt in 1 2 3; do
  if out=$(tf "$acct" apply -auto-approve 2>&1); then
    [ -n "${VERBOSE_PLAN:-}" ] && echo "$out"
    key=$(state_key "$acct")
    summary=$(echo "$out" | grep -E '^Apply complete|^No changes' | head -1)
    state=$(aws s3 cp "s3://$STATE_BUCKET/$key" - 2>/dev/null)
    count=$(echo "$state" | "$ROOT/.venv/bin/python" -c 'import json,sys; print(sum(len(r["instances"]) for r in json.load(sys.stdin)["resources"]))' 2>/dev/null)
    block=$(printf 'ok     %s\n       %s state  s3://%s/%s, %s resources in state\n       %s result %s' "$acct" "$acct" "$STATE_BUCKET" "$key" "${count:-?}" "$acct" "${summary:-applied}")
    if [ "${SHOW_RESOURCES_FOR:-}" = "$acct" ]; then
      block+=$'\n'"       $acct resources in state:"$'\n'$(echo "$state" | "$ROOT/.venv/bin/python" -c '
import json, sys
for r in json.load(sys.stdin)["resources"]:
    base = (r.get("module", "") + "." if r.get("module") else "") + r["type"] + "." + r["name"]
    for i in r["instances"]:
        k = i.get("index_key")
        print("         " + base + ("" if k is None else "[" + json.dumps(k) + "]"))' 2>/dev/null)
    fi
    printf '%s\n' "$block"
    exit 0
  fi
  echo "$out" | grep -qE 'Throttling|RequestLimitExceeded|timeout' || break
  sleep $((attempt * 5))
done
echo "FAILED $acct"
echo "$out" | grep -E '^Error|error_message|overrides' | head -3 | sed 's/^/       /'
exit 1
