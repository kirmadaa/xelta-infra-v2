#!/usr/bin/env bash
# Temporary app-xelta-frontend-v2 + app-xelta (both deploy/staging) on their own ECS cluster,
# behind dev's load balancer. Not Terraform on purpose: "down" removes everything "up" made.
#   up     create or update. Services start once both env files are in the bucket.
#   down   delete it all, the env files included. Dev's own resources are never deleted.
# Env files: s3://$BUCKET/services/{frontend,backend}/.env
set -euo pipefail

export AWS_REGION=ap-south-1 AWS_DEFAULT_REGION=ap-south-1 AWS_PAGER=""
HOST=${HOST:-app-v2.xelta.ai}
NAME=xelta-dev-aps1-tmpv2          # every resource carries this name
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
BUCKET=$NAME-config-$ACCOUNT       # matches what dev's ecs-deploy role may write (xelta-dev-*-config*)
DEPLOY=${DEPLOY-backend frontend}      # services "up" rolls out; empty = none
BACKEND_DNS=backend-v2             # in dev's Cloud Map namespace
TAGS='Key=Project,Value=xelta Key=Environment,Value=dev Key=Component,Value=temp-v2 Key=ManagedBy,Value=temp-v2-script'

param() { aws ssm get-parameter --name "/platform/tf/dev/ap-south-1/$1" --query Parameter.Value --output text; }
none() { [ -z "$1" ] || [ "$1" = None ]; }
sg_id() { aws ec2 describe-security-groups --filters "Name=vpc-id,Values=$VPC" "Name=group-name,Values=$1" --query 'SecurityGroups[0].GroupId' --output text; }
tg_arn() { aws elbv2 describe-target-groups --names "$NAME-fe" --query 'TargetGroups[0].TargetGroupArn' --output text 2>/dev/null || true; }
sd_id() { aws servicediscovery list-services --filters "Name=NAMESPACE_ID,Values=$NS,Condition=EQ" --query "Services[?Name=='$BACKEND_DNS']|[0].Id" --output text; }
rule_arn() { aws elbv2 describe-rules --listener-arn "$LISTENER" --query "Rules[?Conditions[?Field=='host-header' && contains(HostHeaderConfig.Values, '$HOST')]]|[0].RuleArn" --output text; }
own_cert() { aws acm list-certificates --includes keyTypes=RSA_2048,EC_prime256v1 --query "CertificateSummaryList[?DomainName=='$HOST']|[0].CertificateArn" --output text; }
image() { # by digest, so a task never picks up a moved tag
  local d; d=$(aws ecr describe-images --repository-name "apps/tmpv2-$1" --image-ids imageTag=staging --query 'imageDetails[0].imageDigest' --output text 2>/dev/null) || return 0
  none "$d" || echo "$ACCOUNT.dkr.ecr.ap-south-1.amazonaws.com/apps/tmpv2-$1@$d"
}
allow() { # direction group peer-group port
  local out
  out=$(aws ec2 "authorize-security-group-$1" --group-id "$2" --ip-permissions "IpProtocol=tcp,FromPort=$4,ToPort=$4,UserIdGroupPairs=[{GroupId=$3,Description=$NAME}]" 2>&1) ||
    grep -q InvalidPermission.Duplicate <<<"$out" || { echo "$out" >&2; return 1; }
}

VPC=$(param network/vpc_id); LISTENER=$(param ecs/listener_arn); NS=$(param ecs/namespace_id)
ALB_SG=$(param security-groups/alb)

ensure_role() { # service
  local role=$NAME-$1
  aws iam get-role --role-name "$role-execution" >/dev/null 2>&1 || NEW_ROLE=1
  for kind in execution task; do
    aws iam get-role --role-name "$role-$kind" >/dev/null 2>&1 ||
      aws iam create-role --role-name "$role-$kind" \
        --permissions-boundary "arn:aws:iam::$ACCOUNT:policy/xelta-dev-global-permission-boundary" \
        --assume-role-policy-document '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"ecs-tasks.amazonaws.com"},"Action":"sts:AssumeRole","Condition":{"StringEquals":{"aws:SourceAccount":"'"$ACCOUNT"'"}}}]}' \
        --tags $TAGS >/dev/null
  done
  aws iam attach-role-policy --role-name "$role-execution" --policy-arn arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy
  aws iam put-role-policy --role-name "$role-execution" --policy-name env-file --policy-document "$(jq -nc \
    --arg b "arn:aws:s3:::$BUCKET" --arg s "$1" '{Version:"2012-10-17",Statement:[
      {Effect:"Allow",Action:"s3:GetObject",Resource:"\($b)/services/\($s)/*"},
      {Effect:"Allow",Action:"s3:GetBucketLocation",Resource:$b}]}')"
}

ensure_ci_role() { # service github-subject: lets that repo's deploy/staging branch deploy this one service, nothing else
  local role=$NAME-$1-ci trust ecs="arn:aws:ecs:ap-south-1:$ACCOUNT"
  trust=$(jq -nc --arg p "arn:aws:iam::$ACCOUNT:oidc-provider/token.actions.githubusercontent.com" --arg s "$2:ref:refs/heads/deploy/staging" \
    '{Version:"2012-10-17",Statement:[{Effect:"Allow",Principal:{Federated:$p},Action:"sts:AssumeRoleWithWebIdentity",
      Condition:{StringEquals:{"token.actions.githubusercontent.com:aud":"sts.amazonaws.com","token.actions.githubusercontent.com:sub":$s}}}]}')
  if aws iam get-role --role-name "$role" >/dev/null 2>&1; then
    aws iam update-assume-role-policy --role-name "$role" --policy-document "$trust"
  else
    aws iam create-role --role-name "$role" --permissions-boundary "arn:aws:iam::$ACCOUNT:policy/xelta-dev-global-permission-boundary" \
      --assume-role-policy-document "$trust" --tags $TAGS >/dev/null
  fi
  aws iam put-role-policy --role-name "$role" --policy-name deploy --policy-document "$(jq -nc --arg n "$NAME" --arg s "$1" --arg e "$ecs" \
    --arg r "arn:aws:ecr:ap-south-1:$ACCOUNT:repository/apps/tmpv2-$1" --arg i "arn:aws:iam::$ACCOUNT:role/$NAME-$1" '{Version:"2012-10-17",Statement:[
      {Effect:"Allow",Action:["ecr:GetAuthorizationToken","ecs:DescribeTaskDefinition"],Resource:"*"},
      {Effect:"Allow",Action:["ecr:BatchCheckLayerAvailability","ecr:BatchGetImage","ecr:CompleteLayerUpload","ecr:GetDownloadUrlForLayer","ecr:InitiateLayerUpload","ecr:PutImage","ecr:BatchDeleteImage","ecr:ListImages","ecr:UploadLayerPart"],Resource:$r},
      {Effect:"Allow",Action:"ecs:RegisterTaskDefinition",Resource:"\($e):task-definition/\($n)-\($s):*"},
      {Effect:"Allow",Action:["ecs:DescribeServices","ecs:UpdateService"],Resource:"\($e):service/\($n)/\($n)-\($s)"},
      {Effect:"Allow",Action:"ecs:DescribeTasks",Resource:"\($e):task/\($n)/*"},
      {Effect:"Allow",Action:"ecs:ListTasks",Resource:"*",Condition:{ArnEquals:{"ecs:cluster":"\($e):cluster/\($n)"}}},
      {Effect:"Allow",Action:"iam:PassRole",Resource:["\($i)-execution","\($i)-task"],Condition:{StringEquals:{"iam:PassedToService":"ecs-tasks.amazonaws.com"}}}]}')"
  echo "pipeline role ready: $role"
}

ensure_service() { # service port cpu memory image health-path security-group extra-container-json service-args...
  local svc=$1 port=$2 cpu=$3 mem=$4 image=$5 path=$6 sg=$7 extra=$8 td status; shift 8
  aws logs create-log-group --log-group-name "/ecs/$NAME-$svc" 2>/dev/null || true
  aws logs put-retention-policy --log-group-name "/ecs/$NAME-$svc" --retention-in-days 7
  td=$(aws ecs register-task-definition --family "$NAME-$svc" --requires-compatibilities FARGATE --network-mode awsvpc \
    --cpu "$cpu" --memory "$mem" --runtime-platform cpuArchitecture=X86_64,operatingSystemFamily=LINUX \
    --execution-role-arn "arn:aws:iam::$ACCOUNT:role/$NAME-$svc-execution" --task-role-arn "arn:aws:iam::$ACCOUNT:role/$NAME-$svc-task" \
    --container-definitions "$(jq -nc --arg n "$svc" --arg i "$image" --argjson p "$port" --arg h "$path" --arg b "$BUCKET" --arg l "/ecs/$NAME-$svc" --argjson x "$extra" \
      '[{name:$n,image:$i,essential:true,stopTimeout:30,portMappings:[{containerPort:$p,protocol:"tcp"}],
         environmentFiles:[{type:"s3",value:"arn:aws:s3:::\($b)/services/\($n)/.env"}],
         linuxParameters:{initProcessEnabled:true},
         healthCheck:{command:["CMD-SHELL","wget -qO- http://127.0.0.1:\($p)\($h) >/dev/null || exit 1"],interval:15,timeout:5,retries:4,startPeriod:120},
         logConfiguration:{logDriver:"awslogs",options:{"awslogs-group":$l,"awslogs-region":"ap-south-1","awslogs-stream-prefix":$n}}} + $x]')" \
    --query taskDefinition.taskDefinitionArn --output text)
  status=$(aws ecs describe-services --cluster "$NAME" --services "$NAME-$svc" --query 'services[0].status' --output text)
  if [ "$status" = ACTIVE ]; then
    aws ecs update-service --cluster "$NAME" --service "$NAME-$svc" --task-definition "$td" --force-new-deployment >/dev/null
  else
    aws ecs create-service --cluster "$NAME" --service-name "$NAME-$svc" --task-definition "$td" --desired-count 1 \
      --capacity-provider-strategy capacityProvider=FARGATE_SPOT,weight=1 \
      --deployment-configuration 'deploymentCircuitBreaker={enable=true,rollback=true},minimumHealthyPercent=100,maximumPercent=200' \
      --network-configuration "awsvpcConfiguration={subnets=[$SUBNETS],securityGroups=[$sg],assignPublicIp=DISABLED}" "$@" >/dev/null
  fi
  echo "$svc: deploying ${td##*/}"
}

report() { # service: why it is not running (events and stop reasons only, never the environment)
  aws ecs describe-services --cluster "$NAME" --services "$NAME-$1" --query 'services[0].events[:6].message' --output text | tr '\t' '\n'
  local t; t=$(aws ecs list-tasks --cluster "$NAME" --service-name "$NAME-$1" --desired-status STOPPED --query 'taskArns[:2]' --output text)
  none "$t" || aws ecs describe-tasks --cluster "$NAME" --tasks $t --query 'tasks[].[stoppedReason,containers[0].reason,containers[0].exitCode]' --output text
}

up() {
  local fe_sg be_sg tg cert sd NEW_ROLE="" missing=0
  SUBNETS=$(param network/private_app_subnet_ids)

  if ! aws s3api head-bucket --bucket "$BUCKET" 2>/dev/null; then
    aws s3api create-bucket --bucket "$BUCKET" --create-bucket-configuration LocationConstraint=ap-south-1 >/dev/null
  fi
  aws s3api put-public-access-block --bucket "$BUCKET" --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
  aws s3api put-bucket-policy --bucket "$BUCKET" --policy '{"Version":"2012-10-17","Statement":[{"Sid":"DenyInsecureTransport","Effect":"Deny","Principal":"*","Action":"s3:*","Resource":["arn:aws:s3:::'"$BUCKET"'","arn:aws:s3:::'"$BUCKET"'/*"],"Condition":{"Bool":{"aws:SecureTransport":"false"}}}]}'
  echo "env bucket: $BUCKET"

  for s in fe be; do
    none "$(sg_id "$NAME-$s")" && aws ec2 create-security-group --group-name "$NAME-$s" --description "$NAME" --vpc-id "$VPC" >/dev/null
  done
  fe_sg=$(sg_id "$NAME-fe"); be_sg=$(sg_id "$NAME-be")
  allow ingress "$fe_sg" "$ALB_SG" 3000
  allow egress "$ALB_SG" "$fe_sg" 3000   # the one rule added to a dev security group
  allow ingress "$be_sg" "$fe_sg" 5000

  tg=$(tg_arn)
  none "$tg" && tg=$(aws elbv2 create-target-group --name "$NAME-fe" --protocol HTTP --port 3000 --vpc-id "$VPC" --target-type ip \
    --health-check-path /api/health --health-check-interval-seconds 15 --healthy-threshold-count 2 --unhealthy-threshold-count 4 --matcher HttpCode=200 \
    --query 'TargetGroups[0].TargetGroupArn' --output text)
  aws elbv2 modify-target-group-attributes --target-group-arn "$tg" --attributes Key=deregistration_delay.timeout_seconds,Value=30 >/dev/null
  if none "$(rule_arn)"; then
    local used prio=300
    used=" $(aws elbv2 describe-rules --listener-arn "$LISTENER" --query 'Rules[].Priority' --output text | tr '\t\n' '  ') "
    while [[ $used == *" $prio "* ]]; do prio=$((prio + 1)); done
    aws elbv2 create-rule --listener-arn "$LISTENER" --priority "$prio" --conditions "Field=host-header,Values=$HOST" \
      --actions "Type=forward,TargetGroupArn=$tg" >/dev/null
  fi

  cert=$(own_cert)
  none "$cert" && cert=$(aws acm request-certificate --domain-name "$HOST" --validation-method DNS --tags $TAGS --query CertificateArn --output text) && sleep 8
  if [ "$(aws acm describe-certificate --certificate-arn "$cert" --query Certificate.Status --output text)" = ISSUED ]; then
    aws elbv2 add-listener-certificates --listener-arn "$LISTENER" --certificates "CertificateArn=$cert" >/dev/null
    echo "certificate: issued and attached"
  else
    echo "certificate: waiting for this DNS record in Cloudflare (DNS only, not proxied)"
    aws acm describe-certificate --certificate-arn "$cert" --query 'Certificate.DomainValidationOptions[0].ResourceRecord.[Name,Type,Value]' --output text
  fi
  echo "load balancer: $(param ecs/alb_dns_name)"

  sd=$(sd_id)
  none "$sd" && sd=$(aws servicediscovery create-service --name "$BACKEND_DNS" --namespace-id "$NS" \
    --dns-config 'RoutingPolicy=MULTIVALUE,DnsRecords=[{Type=A,TTL=10}]' --health-check-custom-config FailureThreshold=1 --query Service.Id --output text)
  echo "backend address: http://$BACKEND_DNS.$(aws servicediscovery get-namespace --id "$NS" --query Namespace.Name --output text):5000"

  [ "$(aws ecs describe-clusters --clusters "$NAME" --query 'clusters[0].status' --output text)" = ACTIVE ] ||
    aws ecs create-cluster --cluster-name "$NAME" --capacity-providers FARGATE FARGATE_SPOT >/dev/null

  for s in frontend backend; do
    ensure_role "$s"
    aws s3api head-object --bucket "$BUCKET" --key "services/$s/.env" >/dev/null 2>&1 || { echo "env file missing: services/$s/.env"; missing=1; }
  done
  # app-xelta-frontend-v2 is a newer repository: GitHub puts the owner and repository ids in its identity
  ensure_ci_role frontend repo:matchbest-group@236844258/app-xelta-frontend-v2@1425187792
  ensure_ci_role backend repo:matchbest-group/app-xelta
  local fe_img be_img
  fe_img=$(image frontend); be_img=$(image backend)
  for s in "frontend $fe_img" "backend $be_img"; do none "${s#* }" && { echo "image missing: ${s%% *}"; missing=1; }; done
  if [ "$missing" = 1 ]; then echo "services not started yet"; return 0; fi
  [ -z "$NEW_ROLE" ] || sleep 15   # new IAM roles take a moment to be usable

  # Staging's own backend uses the same databases, so its cron schedules (user emails among
  # them) must not run a second time here.
  # shellcheck disable=SC2016
  local nocron='{"command":["sh","-c","echo \"require('"'node-cron'"').schedule=()=>({start(){},stop(){}})\" > /app/nocron.js; export NODE_OPTIONS=\"$NODE_OPTIONS --require /app/nocron.js\"; node src/server.js & node src/modules/adTemplates/workers/adTemplate.worker.js & node src/modules/community/workers/communityMedia.worker.js & wait"],"environment":[{"name":"PORT","value":"5000"},{"name":"REFERRAL_RETRY_CRON_ENABLED","value":"false"}]}'
  [[ " $DEPLOY " != *" backend "* ]] || ensure_service backend 5000 2048 4096 "$be_img" /health "$be_sg" "$nocron" \
    --service-registries "registryArn=arn:aws:servicediscovery:ap-south-1:$ACCOUNT:service/$sd"
  [[ " $DEPLOY " != *" frontend "* ]] || ensure_service frontend 3000 2048 4096 "$fe_img" /api/health "$fe_sg" '{"environment":[{"name":"HOSTNAME","value":"0.0.0.0"},{"name":"PORT","value":"3000"}]}' \
    --load-balancers "targetGroupArn=$tg,containerName=frontend,containerPort=3000" --health-check-grace-period-seconds 180

  local failed=0
  for s in backend frontend; do
    if aws ecs wait services-stable --cluster "$NAME" --services "$NAME-$s"; then echo "$s: running"; else echo "$s: NOT stable"; report "$s"; failed=1; fi
  done
  echo "frontend target health: $(aws elbv2 describe-target-health --target-group-arn "$tg" --query 'TargetHealthDescriptions[].TargetHealth.State' --output text)"
  return "$failed"
}

down() {
  local rule tg cert sd id
  for s in frontend backend; do
    aws ecs delete-service --cluster "$NAME" --service "$NAME-$s" --force >/dev/null 2>&1 || true
  done
  aws ecs wait services-inactive --cluster "$NAME" --services "$NAME-frontend" "$NAME-backend" || true
  rule=$(rule_arn); none "$rule" || aws elbv2 delete-rule --rule-arn "$rule"
  tg=$(tg_arn); none "$tg" || aws elbv2 delete-target-group --target-group-arn "$tg"
  cert=$(own_cert)
  if ! none "$cert"; then
    aws elbv2 remove-listener-certificates --listener-arn "$LISTENER" --certificates "CertificateArn=$cert" || true
    for _ in 1 2 3 4 5 6; do aws acm delete-certificate --certificate-arn "$cert" 2>/dev/null && break; sleep 10; done
  fi
  sd=$(sd_id); none "$sd" || aws servicediscovery delete-service --id "$sd"
  aws ecs delete-cluster --cluster "$NAME" >/dev/null 2>&1 || true
  id=$(sg_id "$NAME-fe")
  none "$id" || aws ec2 revoke-security-group-egress --group-id "$ALB_SG" --ip-permissions "IpProtocol=tcp,FromPort=3000,ToPort=3000,UserIdGroupPairs=[{GroupId=$id}]" >/dev/null || true
  for s in be fe; do   # backend first: its rule points at the frontend group
    id=$(sg_id "$NAME-$s"); none "$id" && continue
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do aws ec2 delete-security-group --group-id "$id" >/dev/null 2>&1 && break; sleep 10; done
  done
  for s in frontend backend; do
    aws iam delete-role-policy --role-name "$NAME-$s-execution" --policy-name env-file 2>/dev/null || true
    aws iam detach-role-policy --role-name "$NAME-$s-execution" --policy-arn arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy 2>/dev/null || true
    aws iam delete-role-policy --role-name "$NAME-$s-ci" --policy-name deploy 2>/dev/null || true
    for kind in execution task ci; do aws iam delete-role --role-name "$NAME-$s-$kind" 2>/dev/null || true; done
    aws logs delete-log-group --log-group-name "/ecs/$NAME-$s" 2>/dev/null || true
    aws ecr delete-repository --repository-name "apps/tmpv2-$s" --force >/dev/null 2>&1 || true
  done
  aws s3 rb "s3://$BUCKET" --force >/dev/null 2>&1 || true
  echo "left over (should be empty): $(aws resourcegroupstaggingapi get-resources --tag-filters Key=Component,Values=temp-v2 --query 'ResourceTagMappingList[].ResourceARN' --output text)"
  echo "removed. Delete the $HOST and certificate records in Cloudflare by hand."
}

case "${1:-}" in up | down) "$1" ;; *) echo "usage: $0 up|down" >&2; exit 2 ;; esac
