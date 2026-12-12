#!/usr/bin/env bash
set -uo pipefail
. "$(dirname "$0")/lib.sh"

JOBS="${JOBS:-4}"
THRESHOLD="${FAILURE_THRESHOLD_PERCENT:-10}"
only_ring="${1:-}"

accounts_in_ring() {
  for f in "$ROOT"/config/accounts/*.yaml; do
    name=$(basename "$f" .yaml)
    ring=$(acct_field "$name" ring)
    [ -z "$ring" ] && ring=$(acct_field "$name" environment)
    [ "$ring" = "$1" ] && echo "$name"
  done
}

for ring in canary dev test prod; do
  [ -n "$only_ring" ] && [ "$ring" != "$only_ring" ] && continue
  list=$(accounts_in_ring "$ring")
  [ -n "${ACCOUNTS:-}" ] && list=$(comm -12 <(echo "$list" | sort) <(echo "$ACCOUNTS" | tr " " "\n" | sort))
  [ -z "$list" ] && continue
  total=$(echo "$list" | wc -l | tr -d ' ')
  echo "== ring $ring ($total accounts)"
  [ -n "${SHOW_RESOURCES:-}" ] && export SHOW_RESOURCES_FOR=$(echo "$list" | head -1)
  results=$(echo "$list" | xargs -P "$JOBS" -I{} "$ROOT/scripts/apply.sh" {} 2>&1)
  echo "$results"
  failed=$(echo "$results" | grep -c '^FAILED')
  limit=$((total * THRESHOLD / 100))
  [ "$ring" = prod ] && limit=0
  if [ "$failed" -gt "$limit" ]; then
    echo "ring $ring failed ($failed/$total), later rings skipped"
    exit 1
  fi
done
