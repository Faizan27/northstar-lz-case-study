#!/usr/bin/env bash
set -uo pipefail
. "$(dirname "$0")/lib.sh"
export AWS_ENDPOINT_URL="${AWS_ENDPOINT_URL:-http://localhost:5555}"
export AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test

base=${BASE_REF:?set BASE_REF to the base branch ref}
affected=$(BASE="${DIFF:-$base}" "$ROOT/scripts/affected.sh")
echo "Affected accounts: ${affected:-none}"
[ -n "$affected" ] || exit 0

"$ROOT/scripts/bootstrap.sh" $affected >/dev/null

wt=$(mktemp -d)
git -C "$ROOT" worktree add -q --detach "$wt" "$base"
existing=""
for a in $affected; do [ -f "$wt/config/accounts/$a.yaml" ] && existing="$existing $a"; done
if [ -n "$existing" ]; then
  echo "Applying the base branch to:$existing"
  JOBS=1 ACCOUNTS="${existing# }" "$wt/scripts/rollout.sh" >/dev/null || echo "base rollout reported failures"
fi
git -C "$ROOT" worktree remove --force "$wt"

rc=0
for a in $affected; do
  echo; echo "### $a"
  scripts/plan.sh "$a" 2>&1 | grep -E "^(Plan:|No changes|Error)|^  [~+-] |^    [~+-] |must be replaced" | head -40
  r=${PIPESTATUS[0]}
  [ "$r" -ne 1 ] || { echo "plan failed for $a"; rc=1; }
done
exit $rc
