#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"
export AWS_ENDPOINT_URL="${AWS_ENDPOINT_URL:-http://localhost:5555}"
export AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test

aws s3 mb s3://nsa-org-tfstate >/dev/null 2>&1 || true
aws organizations create-organization --feature-set ALL >/dev/null 2>&1 || true
cd "$ROOT/stacks/org"
TF_DATA_DIR="$ROOT/.demo/org" terraform init -input=false -no-color -reconfigure \
  -backend-config=bucket=nsa-org-tfstate -backend-config=key=org/terraform.tfstate \
  -backend-config=use_path_style=true -backend-config=use_lockfile=true >/dev/null
TF_DATA_DIR="$ROOT/.demo/org" terraform plan -input=false -no-color -lock=false "$@"
