#!/usr/bin/env bash
# Open a region's Argo CD UI in your browser through SSM (nothing is exposed publicly).
#
#   scripts/argocd-ui.sh <region> [env] [local-port]
#   scripts/argocd-ui.sh ap-south-1            # Mumbai, prod, http://localhost:8080
#   scripts/argocd-ui.sh eu-west-3 prod 8081   # Paris on another port, alongside Mumbai
#
# Needs: AWS CLI v2, the Session Manager plugin, credentials allowed to ssm:StartSession.
# Prints the admin password (read on the server, shown only in your terminal), then keeps
# the port-forward open until Ctrl-C.
set -euo pipefail

REGION="${1:?usage: $0 <region> [env] [local-port]}"
ENVIRONMENT="${2:-prod}"
PORT="${3:-8080}"
case "$REGION" in
  ap-south-1) SHORT=aps1 ;; eu-west-3) SHORT=euw3 ;; us-east-1) SHORT=use1 ;; us-east-2) SHORT=use2 ;; eu-central-1) SHORT=euc1 ;;
  *) echo "unknown region $REGION" >&2; exit 1 ;;
esac
NAME="xelta-${ENVIRONMENT}-${SHORT}"

# shellcheck disable=SC2016 # backticks are JMESPath literals
ID="$(aws autoscaling describe-auto-scaling-groups --region "$REGION" \
        --auto-scaling-group-names "${NAME}-k3s-server" \
        --query 'AutoScalingGroups[0].Instances[?LifecycleState==`InService`].InstanceId | [0]' --output text)"
if [ -z "$ID" ] || [ "$ID" = "None" ]; then echo "no running k3s server in $NAME" >&2; exit 1; fi
IP="$(aws ec2 describe-instances --region "$REGION" --instance-ids "$ID" \
        --query 'Reservations[0].Instances[0].PrivateIpAddress' --output text)"
echo "$NAME: server $ID ($IP)"

# Interactive command: the output goes to this terminal only, not to SSM command history.
echo "Argo CD login: admin / password:"
aws ssm start-session --region "$REGION" --target "$ID" \
  --document-name AWS-StartInteractiveCommand \
  --parameters command="sudo k3s kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath={.data.password} | base64 -d; echo" \
  | grep -vE '^(Starting session|Exiting session|$)' || true

URL="http://localhost:${PORT}"
( sleep 4; command -v open >/dev/null && open "$URL" || xdg-open "$URL" >/dev/null 2>&1 || true ) &
echo "Opening $URL (Ctrl-C to close the tunnel)"
exec aws ssm start-session --region "$REGION" --target "$ID" \
  --document-name AWS-StartPortForwardingSessionToRemoteHost \
  --parameters "host=${IP},portNumber=30090,localPortNumber=${PORT}"
