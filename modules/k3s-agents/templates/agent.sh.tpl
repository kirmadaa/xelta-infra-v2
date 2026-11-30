#!/bin/bash
set -euo pipefail
exec > >(tee /var/log/k3s-agent-bootstrap.log) 2>&1

TOKEN=$(curl -sS -X PUT http://169.254.169.254/latest/api/token -H 'X-aws-ec2-metadata-token-ttl-seconds: 300')
LOCAL_IP=$(curl -sS -H "X-aws-ec2-metadata-token: $TOKEN" http://169.254.169.254/latest/meta-data/local-ipv4)
REGION="${region}"

mkdir -p /etc/rancher/k3s /var/lib/rancher/credentialprovider/bin
chmod 700 /etc/rancher/k3s

JOIN_PARAM="${join_token_secret_arn}"
JOIN_TOKEN=$(aws ssm get-parameter --region "$REGION" --name "/$${JOIN_PARAM#*:parameter/}" --with-decryption \
  --query Parameter.Value --output text)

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
server: "https://${server_ip}:6443"
token: "$JOIN_TOKEN"
node-name: "$(hostname -f)"
node-ip: "$LOCAL_IP"
node-label:
  - "node-role.platform/agent=true"
  - "lifecycle=spot"
kubelet-arg:
  - "provider-id=$PROVIDER_ID"
  - "system-reserved=cpu=100m,memory=512Mi"
  - "kube-reserved=cpu=100m,memory=512Mi"
  - "eviction-hard=memory.available<300Mi,nodefs.available<10%"
$CRED_ARGS
CONFIG
chmod 600 /etc/rancher/k3s/config.yaml

if ! /usr/local/bin/k3s --version 2>/dev/null | grep -q "${k3s_version}"; then
  curl -sSfL https://get.k3s.io | INSTALL_K3S_VERSION="${k3s_version}" INSTALL_K3S_SKIP_START=true sh -s - agent
fi
systemctl enable --now k3s-agent
