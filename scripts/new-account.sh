#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"

usage() { echo "usage: $0 <name> <dev|test|prod> <account_id> [owner]" >&2; exit 2; }
[ $# -ge 3 ] || usage
name=$1 env=$2 id=$3 owner=${4:-platform-team}

[[ $name =~ ^nsa-[a-z0-9-]+$ ]] || { echo "name must look like nsa-<app>-<env>" >&2; exit 2; }
[[ $id =~ ^[0-9]{12}$ ]] || { echo "account_id must be 12 digits" >&2; exit 2; }
case $env in
  dev) base=10.10 ;;
  test) base=10.20 ;;
  prod) base=10.30 ;;
  *) usage ;;
esac

file="$ROOT/config/accounts/$name.yaml"
[ ! -e "$file" ] || { echo "$name already exists" >&2; exit 1; }
if grep -qs "account_id: \"$id\"" "$ROOT"/config/accounts/*.yaml; then
  echo "account_id $id is already used" >&2
  exit 1
fi

last=$(sed -n "s/^vpc_cidr: *$base\.\([0-9]*\)\..*/\1/p" "$ROOT"/config/accounts/*.yaml | sort -n | tail -1)
next=$(( ${last:--16} + 16 ))
[ "$next" -lt 256 ] || { echo "no free /20 left in $base.0.0/16" >&2; exit 1; }

cat > "$file" <<YAML
name: $name
account_id: "$id"
email: aws+${name#nsa-}@northstar-airlines.example
environment: $env
owner: $owner
cost_center: ${COST_CENTER:-CC-0000}
vpc_cidr: $base.$next.0/20
tags:
  application: $(echo "$name" | cut -d- -f2)
YAML
echo "created config/accounts/$name.yaml (vpc_cidr $base.$next.0/20)"
cat "$file"
