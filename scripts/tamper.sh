#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"
acct=$1
id=$(acct_field "$acct" account_id)
read -r k s t < <(AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test aws sts assume-role \
  --role-arn "arn:aws:iam::$id:role/PlatformTerraformExecution" --role-session-name tamper \
  --query 'Credentials.[AccessKeyId,SecretAccessKey,SessionToken]' --output text)
AWS_ACCESS_KEY_ID=$k AWS_SECRET_ACCESS_KEY=$s AWS_SESSION_TOKEN=$t aws ec2 disable-ebs-encryption-by-default >/dev/null
echo "disabled EBS default encryption in $acct"
