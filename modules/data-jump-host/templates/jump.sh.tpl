# Jump host: public address, database clients, the operator's SSH key and the xdb helper.
# Runs after the ec2-single-node prelude. Route: ${route}
# 1 GiB of swap: the smallest types run out of memory during package installs.
if [ ! -f /swapfile ]; then
  dd if=/dev/zero of=/swapfile bs=1M count=1024 status=none
  chmod 600 /swapfile
  mkswap /swapfile >/dev/null
  echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi
swapon -a

for i in $(seq 1 12); do
  aws ec2 associate-address --region "$REGION" --allocation-id "${allocation_id}" \
    --instance-id "$INSTANCE_ID" --allow-reassociation && break
  [ "$i" -lt 12 ] || exit 1
  sleep 5
done

chmod 755 /data
install -d -o ec2-user -g ec2-user -m 750 /data/dumps

%{ if ssh_public_key != "" ~}
install -d -o ec2-user -g ec2-user -m 700 /home/ec2-user/.ssh
echo '${ssh_public_key}' > /home/ec2-user/.ssh/authorized_keys
chown ec2-user:ec2-user /home/ec2-user/.ssh/authorized_keys
chmod 600 /home/ec2-user/.ssh/authorized_keys
%{ endif ~}

cat > /usr/local/bin/xdb <<'XDB'
#!/bin/bash
# xdb - reach the PostgreSQL and Redis of every region from the jump host.
#   xdb psql    <in|eu|us> [psql arguments]
#   xdb restore <in|eu|us> <file>     .sql, .sql.gz, or a pg_dump custom-format file
#   xdb dump    <in|eu|us> [file]     custom format; default <region>-<time>.dump
#   xdb redis   <in|eu|us> [valkey-cli arguments]
#   xdb check                         one line per region and service
set -euo pipefail
usage() { sed -n '2,7p' "$0" >&2; exit 2; }

region() {
  case "$1" in
    in) echo ap-south-1 ;;
    eu) echo eu-north-1 ;;
    us) echo us-east-2 ;;
    *) echo "unknown region '$1' (use in, eu or us)" >&2; return 1 ;;
  esac
}
password() { aws ssm get-parameter --region "$1" --name "${secrets}/$1/$2-password" --with-decryption --query Parameter.Value --output text; }
pg_env() {
  PGPASSWORD=$(password "$1" postgres)
  export PGPASSWORD PGHOST="pg-regional.$1.platform.internal" PGUSER=xelta PGDATABASE=xelta PGSSLMODE=require PGCONNECT_TIMEOUT=10
}
redis() { # region args...
  local r=$1; shift
  VALKEYCLI_AUTH=$(password "$r" valkey)
  export VALKEYCLI_AUTH REDISCLI_AUTH="$VALKEYCLI_AUTH"
  valkey-cli -h "redis-rw.$r.platform.internal" "$@"
}

cmd="$${1:-}"
case "$cmd" in
  psql | restore | dump | redis)
    [ $# -ge 2 ] || usage
    short=$2; r=$(region "$short"); shift 2 ;;
  check) ;;
  *) usage ;;
esac

case "$cmd" in
  psql) pg_env "$r"; exec psql "$@" ;;
  redis) redis "$r" "$@" ;;
  dump)
    out="$${1:-$short-$(date -u +%Y%m%dT%H%M%SZ).dump}"
    [ ! -e "$out" ] || { echo "$out already exists" >&2; exit 1; }
    pg_env "$r"; pg_dump -Fc --no-owner --no-privileges -f "$out"; ls -lh "$out" ;;
  restore)
    f="$${1:-}"; [ -r "$f" ] || { echo "cannot read '$f'" >&2; exit 1; }
    pg_env "$r"
    echo "loading $f into $short ($r)"
    # All or nothing: an error leaves the database as it was.
    case "$f" in
      *.sql) psql -v ON_ERROR_STOP=1 -q -1 -f "$f" ;;
      *.sql.gz) gzip -t "$f"; gunzip -c "$f" | psql -v ON_ERROR_STOP=1 -q -1 -f - ;;
      *) pg_restore --no-owner --no-privileges --exit-on-error --single-transaction -d "$PGDATABASE" "$f" ;;
    esac
    echo "done" ;;
  check)
    rc=0
    for short in in eu us; do
      r=$(region "$short")
      v=$(pg_env "$r" && psql -qAtc 'show server_version' 2>&1) && echo "ok   $short PostgreSQL $v" || { echo "FAIL $short PostgreSQL: $v"; rc=1; }
      v=$(redis "$r" ping 2>&1) && [ "$v" = PONG ] && echo "ok   $short Redis" || { echo "FAIL $short Redis: $v"; rc=1; }
    done
    exit "$rc" ;;
esac
XDB
chmod 755 /usr/local/bin/xdb

for i in 1 2 3 4 5; do
  dnf install -y -q postgresql17 'valkey-8.0*' && break
  [ "$i" -lt 5 ] || exit 1
  sleep 10
done
