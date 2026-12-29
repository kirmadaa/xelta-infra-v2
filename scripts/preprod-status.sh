#!/usr/bin/env bash
# preprod-status.sh - read-only report on preprod in all three regions. Changes nothing and
# prints no secrets. Used by .github/workflows/preprod-status.yml.
set -uo pipefail
export AWS_PAGER=""

# Services, memory and disk as seen on the server itself.
CHECK='for s in postgresql valkey; do systemctl cat $s >/dev/null 2>&1 && echo "$s: $(systemctl is-active $s)"; done; free -m | sed -n "2,3p"; df -h /var/lib/xelta-data /data 2>/dev/null | sed 1d; echo "out-of-memory kills: $(journalctl -k --no-pager | grep -c "Out of memory")"; echo "up since $(uptime -s)"'

group() { # region asg
  local id cmd i status
  echo "--- $2: servers"
  aws ec2 describe-instances --region "$1" --filters "Name=tag:NodeGroup,Values=$2" \
    --query 'Reservations[].Instances[].[InstanceId,InstanceType,InstanceLifecycle||`on-demand`,State.Name,LaunchTime,StateTransitionReason]' --output text
  echo "--- $2: last starts and stops, and why"
  aws autoscaling describe-scaling-activities --region "$1" --auto-scaling-group-name "$2" --max-items 12 \
    --query 'Activities[].[StartTime,StatusCode,Description,Cause,StatusMessage]' --output text | cut -c1-520
  echo "--- $2: server replacement by a deploy"
  aws autoscaling describe-instance-refreshes --region "$1" --auto-scaling-group-name "$2" --max-records 3 \
    --query 'InstanceRefreshes[].[StartTime,EndTime,Status,StatusReason]' --output text
  echo "--- $2: data volume"
  aws ec2 describe-volumes --region "$1" --filters "Name=tag:Name,Values=$2*" \
    --query 'Volumes[].[VolumeId,Size,State,Tags[?Key==`Name`]|[0].Value,Attachments[0].InstanceId]' --output text

  id=$(aws ec2 describe-instances --region "$1" --filters "Name=tag:NodeGroup,Values=$2" Name=instance-state-name,Values=running \
    --query 'Reservations[].Instances[].InstanceId' --output text | awk '{print $1}')
  echo "--- $2: on the server"
  [ -n "$id" ] || { echo "NO RUNNING SERVER"; return; }
  cmd=$(aws ssm send-command --region "$1" --instance-ids "$id" --document-name AWS-RunShellScript \
    --parameters "$(jq -nc --arg c "$CHECK" '{commands: [$c]}')" --query Command.CommandId --output text) || return
  for i in $(seq 1 12); do
    sleep 3
    status=$(aws ssm get-command-invocation --region "$1" --command-id "$cmd" --instance-id "$id" --query Status --output text 2>/dev/null)
    case "$status" in Success | Failed | TimedOut | Cancelled) break ;; esac
  done
  echo "check: ${status:-no answer}"
  aws ssm get-command-invocation --region "$1" --command-id "$cmd" --instance-id "$id" --query StandardOutputContent --output text
}

for pair in ap-south-1:aps1 eu-north-1:eun1 us-east-2:use2; do
  region="${pair%%:*}" short="${pair##*:}"
  echo
  echo "================ $region"
  group "$region" "xelta-preprod-$short-data"
  [ "$region" != ap-south-1 ] || group "$region" "xelta-preprod-$short-jump"
  echo "--- apps (service, wanted, running, image settings)"
  aws ecs describe-services --region "$region" --cluster "xelta-preprod-$short-ecs" \
    --services "xelta-preprod-$short-ecs-"{frontend,backend,kong} \
    --query 'services[].[serviceName,desiredCount,runningCount,taskDefinition,events[0].message]' --output text |
    sed -E 's#arn:aws:ecs:[^/]*/##'
done
exit 0
