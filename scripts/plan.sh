#!/usr/bin/env bash
set -uo pipefail
. "$(dirname "$0")/lib.sh"
TF_ROLE=PlatformTerraformPlan tf "$1" plan -detailed-exitcode -lock=false
