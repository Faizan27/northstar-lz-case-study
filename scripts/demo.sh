#!/usr/bin/env bash
# Runs the whole demo with every command and its output printed. Used by `make demo` and by ci.yml.
# DEMO_PAUSE=1 waits for Enter between steps. SKIP_TESTS=1 skips terraform test. Config edits are reverted on exit.
set -uo pipefail
cd "$(dirname "$0")/.."
export PATH="$PWD/.bin:$PATH"
export AWS_ENDPOINT_URL="${AWS_ENDPOINT_URL:-http://localhost:5555}" AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test AWS_DEFAULT_REGION=us-east-1

NEW_ACCOUNT=nsa-crewops-dev
BACKUP=$(mktemp -d)
cp config/global.yaml "$BACKUP/global.yaml"
cp config/accounts/nsa-booking-dev.yaml "$BACKUP/nsa-booking-dev.yaml"
started=$SECONDS
open_group=0

cleanup() {
  cp "$BACKUP/global.yaml" config/global.yaml
  cp "$BACKUP/nsa-booking-dev.yaml" config/accounts/nsa-booking-dev.yaml
  rm -f "config/accounts/$NEW_ACCOUNT.yaml"
  rm -rf "$BACKUP"
  [ "$open_group" -eq 1 ] && echo "::endgroup::"
  echo
  echo "Config restored. Moto is still running: use 'make down' to stop it."
}
trap cleanup EXIT

step() {
  [ "$open_group" -eq 1 ] && echo "::endgroup::"
  n=$((${n:-0} + 1))
  if [ -n "${GITHUB_ACTIONS:-}" ]; then echo "::group::Step $n: $1"; open_group=1; fi
  echo
  echo "=============================================================="
  echo "Step $n: $1"
  [ -n "${2:-}" ] && echo "$2"
  echo "=============================================================="
  if [ -n "${DEMO_PAUSE:-}" ] && [ -t 0 ]; then read -r -p "Press Enter to run... " _; fi
}

run() {
  echo "\$ $*"
  "$@"
  local rc=$?
  echo "(exit $rc)"
  return $rc
}

expect() {
  local want=$1; shift
  run "$@"
  local rc=$?
  if [ "$want" = "nonzero" ]; then
    [ "$rc" -ne 0 ] || { echo "UNEXPECTED: wanted a non-zero exit"; exit 1; }
  else
    [ "$rc" -eq "$want" ] || { echo "UNEXPECTED: wanted exit $want, got $rc"; exit 1; }
  fi
}

step "Environment" "Terraform, the account files and the three config layers."
run terraform version | head -1
run ls config/accounts
run ls config/envs
echo "Environment-specific configuration: dev against prod, same module:"
run bash -c 'diff config/envs/dev.yaml config/envs/prod.yaml || true'

if [ -z "${SKIP_TESTS:-}" ]; then
  step "Unit tests" "The same module is tested per environment, and a locked-guardrail override must fail the plan."
  expect 0 make test
fi

step "Start the simulated AWS" "Moto stands in for AWS. The seed creates the state bucket and the shared flow log bucket."
expect 0 scripts/moto.sh up
expect 0 scripts/seed.sh

step "Bootstrap the member accounts" "Creates PlatformTerraformExecution and PlatformTerraformPlan in each account. The StackSet does this in a real organisation."
expect 0 scripts/bootstrap.sh

step "Roll out the baseline ring by ring" "Canary, dev, test, prod. A ring that fails stops the rollout. One state file per account. The first account of each ring also lists every resource in its state."
SHOW_RESOURCES=1 expect 0 scripts/rollout.sh

step "Drift check after the rollout" "Every account should plan clean. The exit code is 0 when all are clean."
expect 0 scripts/drift.sh
echo "State, one object per account, in the shared state bucket:"
run aws s3 ls "s3://${STATE_BUCKET:-nsa-tfstate}/baseline/" --recursive

step "Try to override a locked guardrail" "An account file turns off EBS default encryption, which global.yaml locks. The plan must fail before any change."
run grep -A3 '^locked:' config/global.yaml
printf 'baseline:\n  ebs_default_encryption: false\n' >> config/accounts/nsa-booking-dev.yaml
run tail -3 config/accounts/nsa-booking-dev.yaml
expect nonzero scripts/plan.sh nsa-booking-dev
cp "$BACKUP/nsa-booking-dev.yaml" config/accounts/nsa-booking-dev.yaml
echo "The account file is restored:"
run git diff --stat config/accounts

step "Make one organisation-wide change" "One edit in config/global.yaml. No account file is touched."
run grep password_min_length config/global.yaml
run sed -i.bak 's/password_min_length: 14/password_min_length: 16/' config/global.yaml
rm -f config/global.yaml.bak
run grep password_min_length config/global.yaml
echo "Affected accounts for this file:"
run scripts/affected.sh config/global.yaml
echo "The full plan for one account (exit 2 means changes are pending):"
VERBOSE_PLAN=1 run scripts/plan.sh nsa-booking-prod
expect nonzero scripts/drift.sh

step "Roll the change out to the canary first" "Only the canary account gets it. The other accounts still show a pending change."
VERBOSE_PLAN=1 expect 0 scripts/rollout.sh canary
expect nonzero scripts/drift.sh

step "Finish the rollout" "The remaining rings apply the same change. Every account converges."
expect 0 scripts/rollout.sh
expect 0 scripts/drift.sh

step "Detect and repair drift" "EBS default encryption is switched off by hand in one prod account, then found and re-applied."
expect 0 scripts/tamper.sh nsa-booking-prod
expect nonzero scripts/drift.sh
VERBOSE_PLAN=1 expect 0 scripts/apply.sh nsa-booking-prod
expect 0 scripts/drift.sh

step "Add a new account" "One account file, printed as it is created, then bootstrapped and rolled out on its own. The new account lists every resource in its state."
SHOW_RESOURCES=1 expect 0 make add-account NAME=$NEW_ACCOUNT ENVIRONMENT=dev ID=200000000041

step "Done" "Total time $((SECONDS - started)) seconds."
run scripts/drift.sh
