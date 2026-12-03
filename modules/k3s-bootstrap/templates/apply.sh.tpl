#!/bin/bash
# Runs on the k3s server through SSM Run Command. Idempotent: rewrites the
# manifests, which k3s re-applies when they change.
set -euo pipefail

REGION="${region}"
MANIFESTS=/var/lib/rancher/k3s/server/manifests
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml

for i in $(seq 1 60); do
  /usr/local/bin/k3s kubectl get --raw /readyz >/dev/null 2>&1 && break
  sleep 10
done

%{ if join_token_arn != "" ~}
# Publish the server's join token to Parameter Store when the parameter is missing
# (first run after moving the token to Parameter Store, or after the parameter was deleted).
JOIN_PARAM="${join_token_arn}"
JOIN_NAME="/$${JOIN_PARAM#*:parameter/}"
JOIN_CUR=$(aws ssm get-parameter --region "$REGION" --name "$JOIN_NAME" --with-decryption \
  --query Parameter.Value --output text 2>/dev/null || true)
if { [ -z "$JOIN_CUR" ] || [ "$JOIN_CUR" = "None" ]; } && [ -s /var/lib/rancher/k3s/server/token ]; then
  aws ssm put-parameter --region "$REGION" --name "$JOIN_NAME" --type SecureString \
    --key-id "${secrets_key}" --value "$(sed 's/.*://' /var/lib/rancher/k3s/server/token)" --overwrite >/dev/null \
    || echo "WARN: could not publish the join token to Parameter Store" >&2
fi
%{ endif ~}

mkdir -p "$MANIFESTS"
aws s3 cp --region "$REGION" "s3://${bucket}/${prefix}/argocd.yaml" "$MANIFESTS/10-argocd.yaml"
%{ if traefik_host_port ~}
aws s3 cp --region "$REGION" "s3://${bucket}/${prefix}/traefik.yaml" "$MANIFESTS/12-traefik-config.yaml"
%{ endif ~}

# Git credentials come from Parameter Store (SecureString) at apply time and never touch Terraform.
GIT_PARAM="${git_secret_arn}"
CREDS=$(aws ssm get-parameter --region "$REGION" --name "/$${GIT_PARAM#*:parameter/}" --with-decryption \
  --query Parameter.Value --output text 2>/dev/null || true)
if [ -n "$CREDS" ] && [ "$CREDS" != "None" ]; then
  /usr/local/bin/k3s kubectl -n argocd get ns argocd >/dev/null 2>&1 || sleep 30
  printf '%s' "$CREDS" | python3 -c '
import json, sys
c = json.load(sys.stdin)
data = {"type": "git", "url": "${git_repo_url}"}
data.update({k: v for k, v in c.items() if k in ("username", "password", "sshPrivateKey")})
secret = {
    "apiVersion": "v1", "kind": "Secret",
    "metadata": {"name": "gitops-repo", "namespace": "argocd",
                 "labels": {"argocd.argoproj.io/secret-type": "repository"}},
    "stringData": data,
}
print(json.dumps(secret))' | /usr/local/bin/k3s kubectl apply -f -
fi

%{ if valkey_enabled ~}
# Valkey: the password lives in the env bucket (services/valkey/.env, REDIS_PASSWORD=...),
# like every other .env. It is generated once if the object is missing, and mirrored
# into the in-cluster Secret on every run. Nothing goes through Terraform state.
KUBECTL="/usr/local/bin/k3s kubectl"
$KUBECTL create namespace data --dry-run=client -o yaml | $KUBECTL apply -f -
VALKEY_ENV="s3://${valkey_env_bucket}/services/valkey/.env"
VPW=$(aws s3 cp --region "$REGION" "$VALKEY_ENV" - 2>/dev/null | sed -n 's/^REDIS_PASSWORD=//p' | head -1 || true)
if [ -z "$VPW" ]; then
  VPW=$(openssl rand -hex 24)
  printf 'REDIS_PASSWORD=%s\n' "$VPW" | aws s3 cp --region "$REGION" - "$VALKEY_ENV" >/dev/null
fi
$KUBECTL -n data create secret generic valkey-auth --from-literal=password="$VPW" --dry-run=client -o yaml | $KUBECTL apply -f -
aws s3 cp --region "$REGION" "s3://${bucket}/${prefix}/valkey.yaml" "$MANIFESTS/15-valkey.yaml"
%{ endif ~}

aws s3 cp --region "$REGION" "s3://${bucket}/${prefix}/root-app.yaml" "$MANIFESTS/20-root-app.yaml"
