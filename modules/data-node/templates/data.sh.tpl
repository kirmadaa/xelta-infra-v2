# PostgreSQL and Valkey. Runs on every instance launch: a replacement after a Spot
# interruption finds the data directories on the volume and only starts the services.
SECRETS="${secret_prefix}"
MOUNT="${mount_path}"
DB="${database}"
PGDATA="$MOUNT/pgsql"
VKDATA="$MOUNT/valkey"

# 1 GiB of swap: the smallest types run out of memory during package installs.
if [ ! -f /swapfile ]; then
  dd if=/dev/zero of=/swapfile bs=1M count=1024 status=none
  chmod 600 /swapfile
  mkswap /swapfile >/dev/null
  echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi
swapon -a

dnf install -y -q "postgresql${postgres_major}-server" "postgresql${postgres_major}-contrib" 'valkey-8.0*' openssl

# get-or-create, so a replacement node keeps the password the services already use.
secret() { # region name
  local v
  for _ in $(seq 1 30); do
    v=$(aws ssm get-parameter --region "$1" --name "$2" --with-decryption --query Parameter.Value --output text 2>/dev/null) \
      && [ -n "$v" ] && { echo "$v"; return 0; }
    aws ssm put-parameter --region "$1" --name "$2" --type SecureString --no-overwrite \
      --value "$(openssl rand -hex 24)" >/dev/null 2>&1 || sleep 5
  done
  echo "cannot read or create $2 in $1" >&2
  return 1
}
PG_PASSWORD=$(secret "$REGION" "$SECRETS/$REGION/postgres-password")
VK_PASSWORD=$(secret "$REGION" "$SECRETS/$REGION/valkey-password")

chmod 711 "$MOUNT"

# ---- PostgreSQL ------------------------------------------------------------
install -d -o postgres -g postgres -m 700 "$PGDATA"
if [ ! -f "$PGDATA/PG_VERSION" ]; then
  runuser -u postgres -- initdb -D "$PGDATA" --encoding=UTF8 --locale=C.UTF-8 --data-checksums \
    --auth-local=peer --auth-host=scram-sha-256 >/dev/null
  runuser -u postgres -- openssl req -x509 -newkey rsa:2048 -nodes -days 365 \
    -subj "/CN=pg-regional.$REGION.platform.internal" \
    -keyout "$PGDATA/server.key" -out "$PGDATA/server.crt" 2>/dev/null
  chmod 600 "$PGDATA/server.key"
  echo "include 'xelta.conf'" >> "$PGDATA/postgresql.conf"
  echo "host all all ${vpc_cidr} scram-sha-256" >> "$PGDATA/pg_hba.conf"
fi
cat > "$PGDATA/xelta.conf" <<CONF
listen_addresses = '*'
password_encryption = scram-sha-256
ssl = on
max_connections = 100
shared_buffers = 128MB
effective_cache_size = 384MB
log_connections = on
log_min_duration_statement = 500
CONF
chown postgres:postgres "$PGDATA/xelta.conf"

mkdir -p /etc/systemd/system/postgresql.service.d
cat > /etc/systemd/system/postgresql.service.d/data.conf <<UNIT
[Unit]
RequiresMountsFor=$MOUNT
[Service]
Environment=PGDATA=$PGDATA
UNIT

# ---- Valkey ----------------------------------------------------------------
install -d -o valkey -g valkey -m 700 "$VKDATA"
install -o valkey -g valkey -m 600 /dev/null /etc/valkey/valkey.conf
cat > /etc/valkey/valkey.conf <<CONF
bind * -::*
port 6379
protected-mode no
dir $VKDATA
appendonly yes
save 60 1000
maxmemory 192mb
maxmemory-policy noeviction
requirepass $VK_PASSWORD
CONF
mkdir -p /etc/systemd/system/valkey.service.d
cat > /etc/systemd/system/valkey.service.d/data.conf <<UNIT
[Unit]
RequiresMountsFor=$MOUNT
[Service]
Restart=always
RestartSec=5
ReadWritePaths=$MOUNT
UNIT

systemctl daemon-reload
systemctl enable --now postgresql valkey

# ---- application role and database -----------------------------------------
psql_root() { runuser -u postgres -- psql -v ON_ERROR_STOP=1 -qAt "$@"; }
psql_root -c "SELECT 1 FROM pg_roles WHERE rolname = '$DB'" | grep -q 1 || psql_root -c "CREATE ROLE $DB LOGIN"
psql_root <<SQL
ALTER ROLE $DB PASSWORD '$PG_PASSWORD';
SQL
psql_root -c "SELECT 1 FROM pg_database WHERE datname = '$DB'" | grep -q 1 || psql_root -c "CREATE DATABASE $DB OWNER $DB"

touch /var/lib/xelta-data-ready
echo "data node ready"
