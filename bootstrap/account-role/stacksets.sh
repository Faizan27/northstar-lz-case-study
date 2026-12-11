#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

CICD_ACCOUNT_ID="${CICD_ACCOUNT_ID:-100000000004}"
root=$(aws organizations list-roots --query 'Roots[0].Id' --output text)

workloads=$(aws organizations list-organizational-units-for-parent --parent-id "$root" \
  --query "OrganizationalUnits[?Name=='Workloads'].Id" --output text)

for ring in dev test prod; do
  ou_name="$(echo "${ring:0:1}" | tr a-z A-Z)${ring:1}"
  ou=$(aws organizations list-organizational-units-for-parent --parent-id "$workloads" \
    --query "OrganizationalUnits[?Name=='$ou_name'].Id" --output text)
  aws cloudformation describe-stack-set --stack-set-name "lz-execution-role-$ring" >/dev/null 2>&1 || \
  aws cloudformation create-stack-set --stack-set-name "lz-execution-role-$ring" \
    --template-body file://template.yaml --permission-model SERVICE_MANAGED \
    --auto-deployment Enabled=true,RetainStacksOnAccountRemoval=false \
    --capabilities CAPABILITY_NAMED_IAM \
    --parameters ParameterKey=CicdAccountId,ParameterValue="$CICD_ACCOUNT_ID" ParameterKey=ApplyRoleName,ParameterValue="LandingZoneApply-$ring" >/dev/null
  aws cloudformation create-stack-instances --stack-set-name "lz-execution-role-$ring" \
    --deployment-targets OrganizationalUnitIds="$ou" --regions us-east-1 >/dev/null
  echo "stackset lz-execution-role-$ring -> OU $ou_name ($ou)"
done
