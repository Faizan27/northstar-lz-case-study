#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"

size="${SHARD_SIZE:-25}"
ring_filter="${1:-}"
for want in ${ACCOUNTS:-}; do
  [ -f "$ROOT/config/accounts/$want.yaml" ] || { echo "unknown account: $want" >&2; exit 1; }
done
for f in "$ROOT"/config/accounts/*.yaml; do
  name=$(basename "$f" .yaml)
  [ -n "${ACCOUNTS:-}" ] && ! [[ " $ACCOUNTS " == *" $name "* ]] && continue
  ring=$(acct_field "$name" ring); [ -z "$ring" ] && ring=$(acct_field "$name" environment)
  echo "$ring $name"
done | sort | awk -v size="$size" -v only="$ring_filter" '
  only == "" || $1 == only { n[$1]++; shard = int((n[$1]-1)/size); key = $1 " " shard; acc[key] = acc[key] " " $2 }
  END { for (k in acc) { split(k, a, " "); printf "%s{\"ring\":\"%s\",\"shard\":%s,\"accounts\":\"%s\"}", (c++ ? "," : ""), a[1], a[2], substr(acc[k], 2) } }
' | { printf '{"include":['; cat; printf ']}\n'; }
