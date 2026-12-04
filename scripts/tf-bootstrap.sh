#!/usr/bin/env bash
# One-time (per AWS account) setup before `terraform init`:
#   - a private, versioned S3 bucket for the Terraform state (locking: S3 native lock file);
#   - terraform/backend.hcl pointing at it (not committed);
#   - the private ops bucket (backups, incident reports): Terraform manages its settings but cannot
#     own the bucket in the Learner Lab (see terraform/storage.tf);
#   - a $10 monthly cost budget (skipped with a warning if the Learner Lab refuses it).
# Safe to re-run.   BUDGET_EMAIL=you@example.com  -> also email budget alerts.
set -euo pipefail
REGION=${AWS_REGION:-us-east-1}
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
BUCKET="merchantpay-tfstate-$ACCOUNT"
ROOT=$(cd "$(dirname "$0")/.." && pwd)

if aws s3api head-bucket --bucket "$BUCKET" 2>/dev/null; then
  echo "state bucket $BUCKET exists"
else
  aws s3api create-bucket --bucket "$BUCKET" --region "$REGION" >/dev/null
  aws s3api put-bucket-versioning --bucket "$BUCKET" --versioning-configuration Status=Enabled
  aws s3api put-bucket-encryption --bucket "$BUCKET" --server-side-encryption-configuration \
    '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'
  aws s3api put-public-access-block --bucket "$BUCKET" --public-access-block-configuration \
    BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
  echo "state bucket $BUCKET created (versioned, encrypted, private)"
fi

OPS="merchantpay-ops-$ACCOUNT"
if aws s3api head-bucket --bucket "$OPS" 2>/dev/null; then
  echo "ops bucket $OPS exists"
else
  aws s3api create-bucket --bucket "$OPS" --region "$REGION" >/dev/null
  aws s3api put-public-access-block --bucket "$OPS" --public-access-block-configuration \
    BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
  echo "ops bucket $OPS created (private; encryption and lifecycle set by Terraform)"
fi

cat > "$ROOT/terraform/backend.hcl" <<HCL
bucket       = "$BUCKET"
key          = "merchantpay/terraform.tfstate"
region       = "$REGION"
encrypt      = true
use_lockfile = true
HCL
echo "wrote terraform/backend.hcl"

BUDGET='{"BudgetName":"merchantpay-monthly","BudgetLimit":{"Amount":"10","Unit":"USD"},"TimeUnit":"MONTHLY","BudgetType":"COST"}'
if aws budgets describe-budget --account-id "$ACCOUNT" --budget-name merchantpay-monthly >/dev/null 2>&1; then
  echo "budget merchantpay-monthly exists"
else
  NOTIF=()
  if [ -n "${BUDGET_EMAIL:-}" ]; then
    NOTIF=(--notifications-with-subscribers "[{\"Notification\":{\"NotificationType\":\"ACTUAL\",\"ComparisonOperator\":\"GREATER_THAN\",\"Threshold\":80,\"ThresholdType\":\"PERCENTAGE\"},\"Subscribers\":[{\"SubscriptionType\":\"EMAIL\",\"Address\":\"$BUDGET_EMAIL\"}]}]")
  fi
  aws budgets create-budget --account-id "$ACCOUNT" --budget "$BUDGET" "${NOTIF[@]}" \
    && echo "budget merchantpay-monthly (10 USD) created" \
    || echo "WARNING: could not create the budget (Learner Lab restriction?): watch the lab's spend meter"
fi
