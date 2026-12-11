#!/usr/bin/env bash
set -uo pipefail
. "$(dirname "$0")/lib.sh"

drifted=0
for f in "$ROOT"/config/accounts/*.yaml; do
  name=$(basename "$f" .yaml)
  if [ -n "${ACCOUNTS:-}" ]; then
    case " $ACCOUNTS " in *" $name "*) ;; *) continue ;; esac
  fi
  TF_ROLE=PlatformTerraformPlan tf "$name" plan -detailed-exitcode -lock=false >/dev/null 2>&1
  case $? in
    0) echo "clean  $name" ;;
    2) echo "DRIFT  $name"; drifted=1 ;;
    *) echo "ERROR  $name"; drifted=1 ;;
  esac
done
exit $drifted
