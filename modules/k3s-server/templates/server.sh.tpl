# ---- k3s server ------------------------------------------------------------
REGION="${region}"
FIXED_IP="${fixed_ip}"
SECRET_ARN="${join_token_secret_arn}"
SECRET_NAME="/$${SECRET_ARN#*:parameter/}"
SECRETS_KEY="${secrets_kms_key_arn}"

mkdir -p /etc/rancher/k3s /var/lib/rancher/credentialprovider/bin
chmod 700 /etc/rancher/k3s

# Join token: generated here on first boot and kept in Parameter Store (SecureString,
# Standard tier), never in Terraform state. Later boots (replacement servers) reuse
# the stored value; if the parameter is missing but the data volume already holds a
# token, that one is published so existing agents keep working.
TOKEN_VALUE=$(aws ssm get-parameter --region "$REGION" --name "$SECRET_NAME" --with-decryption \
  --query Parameter.Value --output text 2>/dev/null || true)
if [ -z "$TOKEN_VALUE" ] || [ "$TOKEN_VALUE" = "None" ]; then
  if [ -s /var/lib/rancher/k3s/server/token ]; then
    TOKEN_VALUE=$(sed 's/.*://' /var/lib/rancher/k3s/server/token)
  else
    TOKEN_VALUE=$(openssl rand -hex 32)
  fi
  aws ssm put-parameter --region "$REGION" --name "$SECRET_NAME" --type SecureString \
    --key-id "$SECRETS_KEY" --value "$TOKEN_VALUE" --overwrite >/dev/null
fi

cat > /etc/rancher/k3s/audit-policy.yaml <<'AUDIT'
apiVersion: audit.k8s.io/v1
kind: Policy
omitStages: ["RequestReceived"]
rules:
  - level: None
    users: ["system:kube-proxy"]
    verbs: ["watch"]
    resources:
      - group: ""
        resources: ["endpoints", "services", "services/status"]
  - level: None
    nonResourceURLs: ["/healthz*", "/readyz*", "/livez*", "/version", "/metrics"]
  - level: Metadata
    resources:
      - group: ""
        resources: ["secrets", "configmaps", "serviceaccounts/token"]
  - level: RequestResponse
    verbs: ["create", "update", "patch", "delete", "deletecollection"]
  - level: Metadata
AUDIT

cat > /etc/rancher/k3s/psa.yaml <<'PSA'
apiVersion: apiserver.config.k8s.io/v1
kind: AdmissionConfiguration
plugins:
  - name: PodSecurity
    configuration:
      apiVersion: pod-security.admission.config.k8s.io/v1
      kind: PodSecurityConfiguration
      defaults:
        enforce: restricted
        enforce-version: latest
        audit: restricted
        audit-version: latest
        warn: restricted
        warn-version: latest
      exemptions:
        usernames: []
        runtimeClasses: []
        namespaces: [${psa_namespaces}]
PSA

cat > /var/lib/rancher/credentialprovider/config.yaml <<'CRED'
apiVersion: kubelet.config.k8s.io/v1
kind: CredentialProviderConfig
providers:
  - name: ecr-credential-provider
    matchImages:
      - "*.dkr.ecr.*.amazonaws.com"
    defaultCacheDuration: "12h"
    apiVersion: credentialprovider.kubelet.k8s.io/v1
CRED

%{ if ecr_credential_provider_url != "" ~}
curl -sSfL -o /var/lib/rancher/credentialprovider/bin/ecr-credential-provider "${ecr_credential_provider_url}"
%{ else ~}
if [ -x /usr/local/bin/ecr-credential-provider ]; then
  ln -sf /usr/local/bin/ecr-credential-provider /var/lib/rancher/credentialprovider/bin/ecr-credential-provider
fi
%{ endif ~}
chmod 755 /var/lib/rancher/credentialprovider/bin/* 2>/dev/null || true

# The kubelet fails to start if it is told to use a credential provider whose
# binary is missing, so the flags are written only when the plugin is installed.
# Without it the node can still pull public images; set ecr_credential_provider_url
# (or bake the plugin into the AMI) before deploying workloads from private ECR.
CRED_ARGS=""
if [ -x /var/lib/rancher/credentialprovider/bin/ecr-credential-provider ]; then
  CRED_ARGS=$'  - "image-credential-provider-config=/var/lib/rancher/credentialprovider/config.yaml"\n  - "image-credential-provider-bin-dir=/var/lib/rancher/credentialprovider/bin"'
else
  # k3s loads this file on its own whenever it exists, so a config without its
  # binary stops the kubelet ("plugin binary executable did not exist"). The file
  # also persists on the data volume across instance replacements.
  rm -f /var/lib/rancher/credentialprovider/config.yaml
  echo "WARNING: ecr-credential-provider not installed; private ECR image pulls will fail" >&2
fi

# The AWS cloud controller is not installed (disable-cloud-controller), so the
# kubelet must not wait for one ("cloud-provider=external" leaves the node tainted
# uninitialized and every pod Pending). The provider ID is set directly instead; the
# cluster autoscaler and node termination handler match nodes by it.
IMDS_TOKEN=$(curl -sS -X PUT http://169.254.169.254/latest/api/token -H 'X-aws-ec2-metadata-token-ttl-seconds: 120')
PROVIDER_ID="aws:///$(curl -sS -H "X-aws-ec2-metadata-token: $IMDS_TOKEN" http://169.254.169.254/latest/meta-data/placement/availability-zone)/$(curl -sS -H "X-aws-ec2-metadata-token: $IMDS_TOKEN" http://169.254.169.254/latest/meta-data/instance-id)"

cat > /etc/rancher/k3s/config.yaml <<CONFIG
cluster-init: true
token: "$TOKEN_VALUE"
node-name: "$(hostname -f)"
node-ip: "$FIXED_IP"
advertise-address: "$FIXED_IP"
tls-san: [${tls_sans}]
cluster-cidr: "${pod_cidr}"
service-cidr: "${service_cidr}"
flannel-backend: vxlan
write-kubeconfig-mode: "0600"
secrets-encryption: true
disable:
  - servicelb
  - local-storage
disable-cloud-controller: true
node-label:
  - "node-role.platform/server=true"
  - "lifecycle=on-demand"
kubelet-arg:
  - "provider-id=$PROVIDER_ID"
  - "system-reserved=cpu=250m,memory=1Gi"
  - "kube-reserved=cpu=250m,memory=1Gi"
  - "eviction-hard=memory.available<500Mi,nodefs.available<10%"
$CRED_ARGS
kube-apiserver-arg:
  - "service-account-issuer=${oidc_issuer_url}"
  - "service-account-jwks-uri=${oidc_issuer_url}/keys.json"
  - "audit-log-path=/var/lib/rancher/k3s/server/logs/audit.log"
  - "audit-policy-file=/etc/rancher/k3s/audit-policy.yaml"
  - "audit-log-maxage=7"
  - "audit-log-maxbackup=3"
  - "audit-log-maxsize=100"
  - "admission-control-config-file=/etc/rancher/k3s/psa.yaml"
etcd-snapshot-schedule-cron: "0 * * * *"
etcd-snapshot-retention: ${snapshot_retention}
etcd-s3: true
etcd-s3-bucket: "${snapshot_bucket}"
etcd-s3-region: "$REGION"
etcd-s3-folder: "${cluster_name}"
CONFIG
chmod 600 /etc/rancher/k3s/config.yaml

# Install the pinned release unless the node image already carries it.
if ! /usr/local/bin/k3s --version 2>/dev/null | grep -q "${k3s_version}"; then
  curl -sSfL https://get.k3s.io | INSTALL_K3S_VERSION="${k3s_version}" INSTALL_K3S_SKIP_START=true sh -s - server
fi
systemctl enable --now k3s

# Publish the service-account signing keys so IAM can verify pod tokens (IRSA).
cat > /usr/local/bin/publish-oidc-jwks.sh <<'JWKS'
#!/bin/bash
set -euo pipefail
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
/usr/local/bin/k3s kubectl get --raw /openid/v1/jwks \
  | aws s3 cp - "s3://${oidc_bucket}/keys.json" --region "${region}" --content-type application/json
JWKS
chmod 755 /usr/local/bin/publish-oidc-jwks.sh

cat > /etc/systemd/system/publish-oidc-jwks.service <<'UNIT'
[Unit]
Description=Publish k3s service-account JWKS to S3
After=k3s.service

[Service]
Type=oneshot
ExecStart=/usr/local/bin/publish-oidc-jwks.sh
UNIT

cat > /etc/systemd/system/publish-oidc-jwks.timer <<'UNIT'
[Unit]
Description=Publish k3s JWKS every 15 minutes

[Timer]
OnBootSec=2min
OnUnitActiveSec=15min
Persistent=true

[Install]
WantedBy=timers.target
UNIT

# There is only ever one server. When the instance is replaced, the old Node
# object (and its etcd member) stay behind in the restored data; remove them.
cat > /usr/local/bin/remove-stale-servers.sh <<'STALE'
#!/bin/bash
set -uo pipefail
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
me=$(hostname -f)
/usr/local/bin/k3s kubectl get nodes -l node-role.platform/server=true -o name 2>/dev/null \
  | sed 's|^node/||' | grep -vx "$me" \
  | xargs -r /usr/local/bin/k3s kubectl delete node
STALE
chmod 755 /usr/local/bin/remove-stale-servers.sh

cat > /etc/systemd/system/remove-stale-servers.service <<'UNIT'
[Unit]
Description=Remove Node objects of replaced k3s servers
After=k3s.service

[Service]
Type=oneshot
ExecStart=/usr/local/bin/remove-stale-servers.sh
UNIT

cat > /etc/systemd/system/remove-stale-servers.timer <<'UNIT'
[Unit]
Description=Remove stale k3s server nodes every 5 minutes

[Timer]
OnBootSec=3min
OnUnitActiveSec=5min

[Install]
WantedBy=timers.target
UNIT

systemctl daemon-reload
systemctl enable --now publish-oidc-jwks.timer remove-stale-servers.timer
