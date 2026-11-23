#!/usr/bin/env bash
# bootstrap-state.sh - create the Terraform state buckets (PRD s19 "Remote state").
#
# Run ONCE per AWS account, with administrator credentials, before the first
# terraform init. Terraform cannot create its own state bucket.
#
#   production account:  ./scripts/bootstrap-state.sh prod     (prod + prep buckets)
#   dev account:         ./scripts/bootstrap-state.sh dev
#
# Buckets: <org>-<env>-<region_short>-tfstate for each region the environment uses,
# plus <org>-<env>-global-tfstate in us-east-2 for the global and connectivity roots.
# Each bucket is versioned, KMS-encrypted (a dedicated key per bucket, because the
# regional network layer does not exist yet), TLS-only and delete-protected.
#
# Locking uses S3 native lock files (use_lockfile = true); no DynamoDB table.
# Usage: scripts/bootstrap-state.sh <prod|dev> [--dry-run]
set -euo pipefail

ENVIRONMENT="${1:?usage: $0 <prod|dev> [--dry-run]}"
DRY_RUN="${2:-}"
ORG="${ORG:-xelta}"
GLOBAL_REGION="us-east-2"

case "$ENVIRONMENT" in
  prod) BUCKETS=("us-east-2:${ORG}-prod-global-tfstate" "ap-south-1:${ORG}-prod-aps1-tfstate" "eu-north-1:${ORG}-prod-eun1-tfstate" "us-east-2:${ORG}-prod-use2-tfstate" "ap-south-1:${ORG}-prep-aps1-tfstate") ;;
  dev)  BUCKETS=("us-east-2:${ORG}-dev-global-tfstate" "ap-south-1:${ORG}-dev-aps1-tfstate") ;;
  *) echo "environment must be prod or dev" >&2; exit 2 ;;
esac

run() { if [ -n "$DRY_RUN" ]; then echo "[dry-run] $*"; else "$@"; fi; }

ensure_key() {
  local region="$1" alias="$2" key_id
  key_id=$(aws kms describe-key --region "$region" --key-id "alias/${alias}" --query 'KeyMetadata.KeyId' --output text 2>/dev/null || true)
  if [ -z "$key_id" ] || [ "$key_id" = "None" ]; then
    [ -n "$DRY_RUN" ] && { echo "dry-run-key"; return; }
    key_id=$(aws kms create-key --region "$region" --description "Terraform state (${alias})" \
      --query 'KeyMetadata.KeyId' --output text)
    aws kms enable-key-rotation --region "$region" --key-id "$key_id"
    aws kms create-alias --region "$region" --alias-name "alias/${alias}" --target-key-id "$key_id"
  fi
  echo "$key_id"
}

create_state_bucket() {
  local region="$1" bucket="$2" key_id

  if aws s3api head-bucket --bucket "$bucket" --region "$region" 2>/dev/null; then
    echo "exists: $bucket"
    return
  fi
  echo "creating: $bucket ($region)"
  key_id=$(ensure_key "$region" "${bucket}")

  if [ "$region" = "us-east-1" ]; then
    run aws s3api create-bucket --bucket "$bucket" --region "$region" --object-ownership BucketOwnerEnforced
  else
    run aws s3api create-bucket --bucket "$bucket" --region "$region" \
      --create-bucket-configuration "LocationConstraint=${region}" --object-ownership BucketOwnerEnforced
  fi

  run aws s3api put-bucket-versioning --bucket "$bucket" --region "$region" \
    --versioning-configuration Status=Enabled
  run aws s3api put-bucket-encryption --bucket "$bucket" --region "$region" \
    --server-side-encryption-configuration "{\"Rules\":[{\"ApplyServerSideEncryptionByDefault\":{\"SSEAlgorithm\":\"aws:kms\",\"KMSMasterKeyID\":\"${key_id}\"},\"BucketKeyEnabled\":true}]}"
  run aws s3api put-public-access-block --bucket "$bucket" --region "$region" \
    --public-access-block-configuration "BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true"
  run aws s3api put-bucket-lifecycle-configuration --bucket "$bucket" --region "$region" \
    --lifecycle-configuration '{"Rules":[{"ID":"expire-old-state-versions","Status":"Enabled","Filter":{},"NoncurrentVersionExpiration":{"NoncurrentDays":365,"NewerNoncurrentVersions":100},"AbortIncompleteMultipartUpload":{"DaysAfterInitiation":7}}]}'
  # Block deletion of the bucket and refuse plain-HTTP access.
  run aws s3api put-bucket-policy --bucket "$bucket" --region "$region" --policy "{
    \"Version\":\"2012-10-17\",
    \"Statement\":[
      {\"Sid\":\"DenyInsecureTransport\",\"Effect\":\"Deny\",\"Principal\":\"*\",\"Action\":\"s3:*\",
       \"Resource\":[\"arn:aws:s3:::${bucket}\",\"arn:aws:s3:::${bucket}/*\"],
       \"Condition\":{\"Bool\":{\"aws:SecureTransport\":\"false\"}}},
      {\"Sid\":\"DenyBucketDeletion\",\"Effect\":\"Deny\",\"Principal\":\"*\",\"Action\":\"s3:DeleteBucket\",
       \"Resource\":\"arn:aws:s3:::${bucket}\"}
    ]}"
  echo "created: $bucket"
}

echo "== Bootstrapping Terraform state for ${ORG}/${ENVIRONMENT} =="
for entry in "${BUCKETS[@]}"; do
  create_state_bucket "${entry%%:*}" "${entry#*:}"
done

cat <<NEXT

Next steps (docs/deployment-order.md has the full sequence):
  1. live/${ENVIRONMENT}/global/iam            CI roles and permission boundary
  2. put the plan/apply role ARNs into the GitHub secrets and environments
  3. live/${ENVIRONMENT}/global/security       CloudTrail, GuardDuty, Security Hub
  4. regional network layers, then the rest
NEXT
