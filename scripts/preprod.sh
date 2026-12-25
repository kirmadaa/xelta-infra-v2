#!/usr/bin/env bash
# preprod.sh - operator steps for the throwaway preprod environment (docs/preprod.md).
# Run it yourself with dev-account credentials (CloudShell works). Nothing calls it.
#
#   preprod.sh env     fill preprod-env/{frontend,backend,kong}.env per region, upload
#                      them and restart the services
#   preprod.sh smoke   check that databases and Redis are separate, that every Kong
#                      reaches the other two and (optionally) Kong auth
#   preprod.sh clean   after the destroy workflow: delete the generated passwords
set -euo pipefail

CMD="${1:-}"
declare -A CELL=([ap-south-1]=in [eu-north-1]=eu [us-east-2]=us)
REGIONS=("ap-south-1:aps1" "eu-north-1:eun1" "us-east-2:use2")
SECRETS=/platform/secret/preprod
ENV_DIR="${ENV_DIR:-preprod-env}"

secret() { aws ssm get-parameter --region "$1" --name "$2" --with-decryption --query Parameter.Value --output text; }

# Runs a shell script on a region's data node through Systems Manager; prints its output.
on_node() { # region short script
  local id cmd status
  id=$(aws ec2 describe-instances --region "$1" \
    --filters "Name=tag:NodeGroup,Values=xelta-preprod-$2-data" Name=instance-state-name,Values=running \
    --query 'Reservations[0].Instances[0].InstanceId' --output text)
  [ "$id" != None ] || { echo "no running data node in $1" >&2; return 1; }
  cmd=$(aws ssm send-command --region "$1" --instance-ids "$id" --document-name AWS-RunShellScript \
    --parameters "$(jq -n --arg s "$3" '{commands: [$s]}')" --query Command.CommandId --output text)
  for _ in $(seq 1 30); do
    sleep 2
    status=$(aws ssm get-command-invocation --region "$1" --command-id "$cmd" --instance-id "$id" \
      --query Status --output text 2>/dev/null || echo Pending)
    case "$status" in Pending | InProgress | Delayed) ;; *) break ;; esac
  done
  aws ssm get-command-invocation --region "$1" --command-id "$cmd" --instance-id "$id" \
    --query '[StandardOutputContent,StandardErrorContent]' --output text
  [ "$status" = Success ]
}

do_env() {
  local account pair region short vk pg out svc
  for svc in frontend backend kong; do
    [ -f "$ENV_DIR/$svc.env" ] || { echo "missing $ENV_DIR/$svc.env (see docs/preprod.md)" >&2; exit 1; }
  done
  account=$(aws sts get-caller-identity --query Account --output text)
  for pair in "${REGIONS[@]}"; do
    region="${pair%%:*}" short="${pair##*:}"
    pg=$(secret "$region" "$SECRETS/$region/postgres-password")
    vk=$(secret "$region" "$SECRETS/$region/valkey-password")
    for svc in frontend backend kong; do
      out=$(sed -e "s/__REGION__/$region/g" \
        -e "s/__CELL__/${CELL[$region]}/g" \
        -e "s/__PG_HOST__/pg-regional.$region.platform.internal/g" \
        -e "s/__PG_PASSWORD__/$pg/g" \
        -e "s/__REDIS_RW_HOST__/redis-rw.$region.platform.internal/g" \
        -e "s/__REDIS_RO_HOST__/redis-ro.$region.platform.internal/g" \
        -e "s/__REDIS_PASSWORD__/$vk/g" \
        -e "s/__BACKEND_HOST__/backend.ecs.preprod.$region.platform.internal/g" "$ENV_DIR/$svc.env")
      if grep -Eq '__[A-Z_]+__' <<<"$out"; then
        echo "$ENV_DIR/$svc.env has an unknown placeholder: $(grep -Eo '__[A-Z_]+__' <<<"$out" | sort -u | tr '\n' ' ')" >&2
        exit 1
      fi
      aws s3 cp --region "$region" - "s3://xelta-preprod-$short-ecs-env-$account/services/$svc/.env" <<<"$out" >/dev/null
      aws ecs update-service --region "$region" --cluster "xelta-preprod-$short-ecs" \
        --service "xelta-preprod-$short-ecs-$svc" --force-new-deployment --query service.serviceName --output text
    done
  done
}

do_smoke() {
  local pair region short out fail=0 q
  local head='set -eu
export PGPASSWORD=$(aws ssm get-parameter --region $R --name '"$SECRETS"'/$R/postgres-password --with-decryption --query Parameter.Value --output text)
export VALKEYCLI_AUTH=$(aws ssm get-parameter --region $R --name '"$SECRETS"'/$R/valkey-password --with-decryption --query Parameter.Value --output text)
export REDISCLI_AUTH=$VALKEYCLI_AUTH
pg() { psql -h pg-regional.$R.platform.internal -U xelta xelta -v ON_ERROR_STOP=1 -qAt -c "$1"; }
'
  echo "== write a marker in every region"
  for pair in "${REGIONS[@]}"; do
    region="${pair%%:*}" short="${pair##*:}"
    on_node "$region" "$short" "R=$region
$head"'pg "CREATE TABLE IF NOT EXISTS smoke (region text PRIMARY KEY)"
pg "INSERT INTO smoke VALUES ('"'$region'"') ON CONFLICT DO NOTHING"
valkey-cli -h redis-rw.$R.platform.internal set smoke:$R $R ex 600' >/dev/null || { echo "FAIL $region: could not write"; fail=1; }
  done
  sleep 2
  echo "== read back"
  for pair in "${REGIONS[@]}"; do
    region="${pair%%:*}" short="${pair##*:}"
    out=$(on_node "$region" "$short" "R=$region
$head"'echo "pg=$(pg "SELECT string_agg(region, chr(44) ORDER BY region) FROM smoke")"
echo "redis=$(for k in ap-south-1 eu-north-1 us-east-2; do valkey-cli -h redis-ro.$R.platform.internal get smoke:$k; done | paste -sd,)"
for p in ap-south-1 eu-north-1 us-east-2; do [ $p = $R ] || echo "kong-$p=$(curl -s -m 10 -o /dev/null -w "%{http_code}" http://kong.ecs.preprod.$p.platform.internal:8000/healthz || true)"; done') || true
    if grep -qx "pg=$region" <<<"$out"; then echo "ok   $region PostgreSQL holds only its own rows"
    else echo "FAIL $region PostgreSQL: $out"; fail=1; fi
    case "$region" in
      ap-south-1) want="ap-south-1,," ;;
      eu-north-1) want=",eu-north-1," ;;
      us-east-2) want=",,us-east-2" ;;
    esac
    if grep -qx "redis=$want" <<<"$out"; then echo "ok   $region Redis holds only its own keys"
    else echo "FAIL $region Redis: $out"; fail=1; fi
    # Any HTTP status proves the path; 000 means no connection.
    if [ "$(grep -Ec '^kong-[a-z0-9-]+=[1-5][0-9][0-9]$' <<<"$out")" = 2 ]; then echo "ok   $region reaches the other two regions' Kong"
    else echo "FAIL $region Kong to Kong: $out"; fail=1; fi
  done

  # Kong: API_HOST and KONG_PATH name a protected route, SESSION_COOKIE a logged-in session
  # ("name=value"). Every region must accept the session (forwarding it to
  # the home region) and refuse a request without one.
  if [ -n "${API_HOST:-}" ] && [ -n "${KONG_PATH:-}" ]; then
    echo "== Kong authentication on https://$API_HOST$KONG_PATH"
    for pair in "${REGIONS[@]}"; do
      region="${pair%%:*}" short="${pair##*:}"
      q=$(printf 'curl -s -m 10 -o /dev/null -w "%%{http_code}\\n" -H %q -H "X-Forwarded-Proto: https"' "Host: $API_HOST")
      out=$(on_node "$region" "$short" "$(printf 'U=%q; C=%q\n' "http://kong.ecs.preprod.$region.platform.internal:8000$KONG_PATH" "${SESSION_COOKIE:-}")
echo \"anonymous=\$($q \"\$U\")\"
[ -z \"\$C\" ] || echo \"session=\$($q -H \"Cookie: \$C\" \"\$U\")\"") || true
      if grep -Eqx 'anonymous=(401|403|302)' <<<"$out"; then echo "ok   $region rejects an anonymous request"
      else echo "FAIL $region anonymous: $out"; fail=1; fi
      if [ -n "${SESSION_COOKIE:-}" ]; then
        if grep -Eqx 'session=2[0-9][0-9]' <<<"$out"; then echo "ok   $region accepts the session"
        else echo "FAIL $region session: $out"; fail=1; fi
      fi
    done
  else
    echo "== Kong skipped (set API_HOST, KONG_PATH and SESSION_COOKIE)"
  fi
  return "$fail"
}

do_clean() {
  local pair region
  for pair in "${REGIONS[@]}"; do
    region="${pair%%:*}"
    aws ssm delete-parameters --region "$region" --query DeletedParameters --output text \
      --names "$SECRETS/$region/postgres-password" "$SECRETS/$region/valkey-password"
  done
}

case "$CMD" in
  env) do_env ;;
  smoke) do_smoke ;;
  clean) do_clean ;;
  *) sed -n '2,10p' "$0"; exit 2 ;;
esac
