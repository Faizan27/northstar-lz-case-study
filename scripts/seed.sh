#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"
export AWS_ENDPOINT_URL="${AWS_ENDPOINT_URL:-http://localhost:5555}"
export AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test

aws s3 mb "s3://$STATE_BUCKET" >/dev/null
AWS_ACCESS_KEY_ID=100000000001 aws s3 mb s3://northstar-log-archive >/dev/null
