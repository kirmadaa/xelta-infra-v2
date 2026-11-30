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

mkdir -p "$MANIFESTS"
aws s3 cp --region "$REGION" "s3://${bucket}/${prefix}/argocd.yaml" "$MANIFESTS/10-argocd.yaml"

# Git credentials come from Secrets Manager at apply time and never touch Terraform.
CREDS=$(aws secretsmanager get-secret-value --region "$REGION" --secret-id "${git_secret_arn}" \
  --query SecretString --output text 2>/dev/null || true)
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
# Valkey: the password is generated once into Secrets Manager (never in Terraform)
# and mirrored into the in-cluster Secret on every run.
KUBECTL="/usr/local/bin/k3s kubectl"
$KUBECTL create namespace data --dry-run=client -o yaml | $KUBECTL apply -f -
VPW=$(aws secretsmanager get-secret-value --region "$REGION" --secret-id "${valkey_secret_arn}" \
  --query SecretString --output text 2>/dev/null || true)
if [ -z "$VPW" ] || [ "$VPW" = "None" ]; then
  VPW=$(openssl rand -hex 24)
  aws secretsmanager put-secret-value --region "$REGION" --secret-id "${valkey_secret_arn}" --secret-string "$VPW" >/dev/null
fi
$KUBECTL -n data create secret generic valkey-auth --from-literal=password="$VPW" --dry-run=client -o yaml | $KUBECTL apply -f -
aws s3 cp --region "$REGION" "s3://${bucket}/${prefix}/valkey.yaml" "$MANIFESTS/15-valkey.yaml"
%{ endif ~}

aws s3 cp --region "$REGION" "s3://${bucket}/${prefix}/root-app.yaml" "$MANIFESTS/20-root-app.yaml"
