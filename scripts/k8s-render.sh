#!/usr/bin/env bash
# Render k8s/ into plain manifests for one environment + region.
#
#   scripts/k8s-render.sh <env> <region> <account_id> <out_dir> [app=tag ...]
#
# Output (one file per unit, all prefixed "xelta-" so the server only ever
# touches its own files in k3s' auto-deploy directory):
#   xelta-platform-<name>.yaml   k8s/platform/*.yaml with ${VARS} from k8s/envs/<env>.env
#   xelta-app-<app>.yaml         helm template of k8s/charts/xelta-service for each
#                                app given as app=tag (the tag the build pushed to ECR)
set -euo pipefail

usage() { echo "usage: $0 <env> <region> <account_id> <out_dir> [app=tag ...]" >&2; exit 2; }
[ $# -ge 4 ] || usage
ENV_NAME=$1 REGION=$2 ACCOUNT_ID=$3 OUT=$4
shift 4

ROOT=$(cd "$(dirname "$0")/.." && pwd)
K8S="$ROOT/k8s"
CONF="$K8S/envs/$ENV_NAME.env"

[[ "$ENV_NAME" =~ ^(dev|prep|prod)$ ]] || { echo "unknown env: $ENV_NAME" >&2; exit 2; }
[[ "$REGION" =~ ^[a-z]{2}-[a-z]+-[0-9]$ ]] || { echo "bad region: $REGION" >&2; exit 2; }
[[ "$ACCOUNT_ID" =~ ^[0-9]{12}$ ]] || { echo "bad account id" >&2; exit 2; }
[ -f "$CONF" ] || { echo "missing $CONF" >&2; exit 1; }
mkdir -p "$OUT"

# ---------------------------------------------------------------- platform
# Only KEY=VALUE lines; everything is exported for envsubst, and only these
# names are substituted (so $(VAR) / $VAR inside manifests stay untouched).
VARS=""
while IFS= read -r line || [ -n "$line" ]; do
  [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
  [[ "$line" =~ ^([A-Z][A-Z0-9_]*)=(.*)$ ]] || { echo "bad line in $CONF: $line" >&2; exit 1; }
  export "${BASH_REMATCH[1]}=${BASH_REMATCH[2]}"
  VARS="$VARS \${${BASH_REMATCH[1]}}"
done < "$CONF"

for f in "$K8S"/platform/*.yaml; do
  name=$(basename "$f" .yaml)
  envsubst "$VARS" < "$f" > "$OUT/xelta-platform-$name.yaml"
  if grep -nE '\$\{[A-Z][A-Z0-9_]*\}' "$OUT/xelta-platform-$name.yaml"; then
    echo "unresolved variable in $f (add it to $CONF)" >&2; exit 1
  fi
done

# ---------------------------------------------------------------- apps
REGISTRY="$ACCOUNT_ID.dkr.ecr.$REGION.amazonaws.com"
for spec in "$@"; do
  [[ "$spec" =~ ^([a-z0-9][a-z0-9-]*)=([A-Za-z0-9._-]+)$ ]] || { echo "bad app spec: $spec (want app=tag)" >&2; exit 2; }
  app=${BASH_REMATCH[1]} tag=${BASH_REMATCH[2]}
  dir="$K8S/apps/$app"
  [ -f "$dir/values.yaml" ] || { echo "unknown app: $app" >&2; exit 1; }
  [ -f "$dir/values-$ENV_NAME.yaml" ] || { echo "$app is not enabled in $ENV_NAME (no values-$ENV_NAME.yaml)" >&2; exit 1; }
  helm template "$app" "$K8S/charts/xelta-service" \
    --namespace apps \
    -f "$dir/values.yaml" -f "$dir/values-$ENV_NAME.yaml" \
    --set-string image.registry="$REGISTRY" \
    --set-string image.tag="$tag" \
    > "$OUT/xelta-app-$app.yaml"
done

ls -1 "$OUT"
