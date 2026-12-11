#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

check() {
  local want=$1; shift
  local got; got=$(scripts/affected.sh "$@")
  [ "$got" = "$want" ] || { echo "FAIL: $* -> '$got', want '$want'" >&2; exit 1; }
  echo "ok   $* -> ${got:-none}"
}

check "nsa-booking-dev" config/accounts/nsa-booking-dev.yaml
check "nsa-booking-test nsa-loyalty-test" config/envs/test.yaml
check "nsa-booking-dev nsa-loyalty-dev nsa-platform-canary" config/envs/dev.yaml
check "nsa-booking-dev nsa-booking-prod nsa-booking-test nsa-crewops-prod nsa-loyalty-dev nsa-loyalty-prod nsa-loyalty-test nsa-platform-canary" config/global.yaml
check "$(scripts/affected.sh config/global.yaml)" modules/baseline/main.tf
check "" README.md .github/workflows/ci.yml config/org.yaml
check "nsa-booking-dev nsa-loyalty-prod" config/accounts/nsa-booking-dev.yaml config/accounts/nsa-loyalty-prod.yaml config/accounts/nsa-gone.yaml README.md
