#!/usr/bin/env bash
set -uo pipefail
. "$(dirname "$0")/lib.sh"
acct=$1
for attempt in 1 2 3; do
  if out=$(tf "$acct" apply -auto-approve 2>&1); then
    echo "ok     $acct"
    exit 0
  fi
  echo "$out" | grep -qE 'Throttling|RequestLimitExceeded|timeout' || break
  sleep $((attempt * 5))
done
echo "FAILED $acct"
echo "$out" | grep -E '^Error|error_message|overrides' | head -3 | sed 's/^/       /'
exit 1
