#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"
export AWS_ENDPOINT_URL="${AWS_ENDPOINT_URL:-http://localhost:5555}"

names=("$@")
if [ ${#names[@]} -eq 0 ]; then
  for f in "$ROOT"/config/accounts/*.yaml; do names+=("$(basename "$f" .yaml)"); done
fi

for name in "${names[@]}"; do
  id=$(acct_field "$name" account_id)
  ring=$(acct_field "$name" environment)
  read -r k s t < <(AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test aws sts assume-role \
    --role-arn "arn:aws:iam::$id:role/OrganizationAccountAccessRole" --role-session-name bootstrap \
    --query 'Credentials.[AccessKeyId,SecretAccessKey,SessionToken]' --output text)
  AWS_ACCESS_KEY_ID=$k AWS_SECRET_ACCESS_KEY=$s AWS_SESSION_TOKEN=$t aws cloudformation deploy \
    --stack-name landing-zone-execution-role \
    --template-file "$ROOT/bootstrap/account-role/template.yaml" \
    --capabilities CAPABILITY_NAMED_IAM \
    --parameter-overrides CicdAccountId=100000000004 ApplyRoleName="LandingZoneApply-$ring" >/dev/null
  roles=$(AWS_ACCESS_KEY_ID=$k AWS_SECRET_ACCESS_KEY=$s AWS_SESSION_TOKEN=$t aws iam list-roles --query "Roles[?starts_with(RoleName, 'PlatformTerraform')].RoleName" --output text | tr '\t' ' ')
  echo "bootstrapped $name (account $id): $roles"
done
