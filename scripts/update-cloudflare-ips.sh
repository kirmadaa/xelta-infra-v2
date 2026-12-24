#!/usr/bin/env bash
# update-cloudflare-ips.sh - refresh the Cloudflare managed prefix lists that lock
# each ALB to Cloudflare (PRD s16 "Origin protection").
#
# Terraform creates the lists (modules/security-groups) and ignores their entries;
# this script keeps the entries current. Run weekly from CI (cloudflare-ip-refresh.yml).
#
# Usage: scripts/update-cloudflare-ips.sh <prod|preprod|dev> [--dry-run]
#   prod, preprod  covers ap-south-1, eu-north-1 and us-east-2 (prep shares the prod ALB)
#   dev   covers ap-south-1 only
set -euo pipefail

ENVIRONMENT="${1:?usage: $0 <prod|preprod|dev> [--dry-run]}"
DRY_RUN="${2:-}"
ORG="${ORG:-xelta}"

case "$ENVIRONMENT" in
  prod|preprod) REGIONS=("ap-south-1:aps1" "eu-north-1:eun1" "us-east-2:use2") ;;
  dev)  REGIONS=("ap-south-1:aps1") ;;
  *) echo "environment must be prod, preprod or dev" >&2; exit 2 ;;
esac

echo "Fetching Cloudflare IPv4 ranges"
CF_IPS=$(curl -sSf --retry 3 https://www.cloudflare.com/ips-v4)
COUNT=$(printf '%s\n' "$CF_IPS" | grep -c . || true)
# A truncated or hijacked response must never empty the allow-list.
if [ "$COUNT" -lt 10 ]; then
  echo "Refusing to update: only $COUNT ranges returned" >&2
  exit 1
fi
echo "Got $COUNT ranges"
WANTED=$(printf '%s\n' "$CF_IPS" | sort)

for pair in "${REGIONS[@]}"; do
  region="${pair%%:*}"
  short="${pair##*:}"
  name="${ORG}-${ENVIRONMENT}-${short}-cloudflare-ips"

  PL_ID=$(aws ec2 describe-managed-prefix-lists --region "$region" \
    --filters "Name=prefix-list-name,Values=${name}" \
    --query 'PrefixLists[0].PrefixListId' --output text)
  if [ -z "$PL_ID" ] || [ "$PL_ID" = "None" ]; then
    echo "Prefix list ${name} not found in ${region}: apply the network layer first" >&2
    exit 1
  fi

  VERSION=$(aws ec2 describe-managed-prefix-lists --region "$region" --prefix-list-ids "$PL_ID" \
    --query 'PrefixLists[0].Version' --output text)
  CURRENT=$(aws ec2 get-managed-prefix-list-entries --region "$region" --prefix-list-id "$PL_ID" \
    --query 'Entries[].Cidr' --output text | tr '\t' '\n' | grep . | sort || true)

  ADD=$(comm -13 <(printf '%s\n' "$CURRENT") <(printf '%s\n' "$WANTED") | grep . || true)
  REMOVE=$(comm -23 <(printf '%s\n' "$CURRENT") <(printf '%s\n' "$WANTED") | grep . || true)

  if [ -z "$ADD" ] && [ -z "$REMOVE" ]; then
    echo "${name} (${region}): up to date"
    continue
  fi
  echo "${name} (${region}): add $(printf '%s' "$ADD" | grep -c . || true), remove $(printf '%s' "$REMOVE" | grep -c . || true)"
  [ -n "$DRY_RUN" ] && continue

  # One call for additions and removals so the list is never empty in between.
  args=(--region "$region" --prefix-list-id "$PL_ID" --current-version "$VERSION")
  if [ -n "$ADD" ]; then
    args+=(--add-entries "$(printf '%s\n' "$ADD" | jq -R '{Cidr: ., Description: "Cloudflare edge"}' | jq -sc .)")
  fi
  if [ -n "$REMOVE" ]; then
    args+=(--remove-entries "$(printf '%s\n' "$REMOVE" | jq -R '{Cidr: .}' | jq -sc .)")
  fi
  aws ec2 modify-managed-prefix-list "${args[@]}" >/dev/null
  echo "updated ${name}"
done
