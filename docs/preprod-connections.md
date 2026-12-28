# Preprod: connect to PostgreSQL and Redis

How people connect, and what to give the applications. Preprod only. No password is written here: they are generated on the database servers and live in Parameter Store.

## Addresses

Every region has its own PostgreSQL and its own Redis (Valkey). Nothing is shared or copied between regions.

| Region | Code | PostgreSQL (port 5432) | Redis (port 6379) |
| --- | --- | --- | --- |
| Mumbai | `in` | `pg-regional.ap-south-1.platform.internal` | `redis-rw.ap-south-1.platform.internal` |
| Stockholm | `eu` | `pg-regional.eu-north-1.platform.internal` | `redis-rw.eu-north-1.platform.internal` |
| Ohio | `us` | `pg-regional.us-east-2.platform.internal` | `redis-rw.us-east-2.platform.internal` |

- PostgreSQL: user `xelta`, database `xelta`.
- Redis: password only, no username, no TLS. `redis-ro.<region>...` also exists and is the same server.
- The names work only inside the private network. The databases have no public address.

## Passwords

AWS console, dev account, **the region of the database**, Systems Manager, Parameter Store:

- `/platform/secret/preprod/<region>/postgres-password`
- `/platform/secret/preprod/<region>/valkey-password` (Redis)

Or from CloudShell. The region appears twice, change both:

```bash
aws ssm get-parameter --region eu-north-1 --name /platform/secret/preprod/eu-north-1/postgres-password --with-decryption --query Parameter.Value --output text
```

All six passwords are different. They contain only letters and digits, so they need no escaping in a URL. Do not put them in Git or chat.

## Connect as a person

### From the jump host (simplest)

From CloudShell, in a checkout of this branch:

```bash
scripts/preprod.sh jump
```

`xdb` finds the address and password by itself. Use `in`, `eu` or `us`:

```bash
xdb check
xdb psql eu
xdb redis eu
```

To load a dump, from CloudShell and not from the jump host: `scripts/preprod.sh load eu my.dump`.

### From a desktop client (DBeaver, pgAdmin, RedisInsight)

Needs the AWS CLI with dev-account credentials and the Session Manager plugin on your computer. No SSH key or open port. Find the jump host:

```bash
ID=$(aws ec2 describe-instances --region ap-south-1 --filters Name=tag:NodeGroup,Values=xelta-preprod-aps1-jump Name=instance-state-name,Values=running --query 'Reservations[0].Instances[0].InstanceId' --output text)
```

Open a tunnel and leave it running. `--region` stays `ap-south-1`, where the jump host is; only `host` changes:

```bash
aws ssm start-session --region ap-south-1 --target "$ID" --document-name AWS-StartPortForwardingSessionToRemoteHost --parameters host=pg-regional.eu-north-1.platform.internal,portNumber=5432,localPortNumber=5433
```

Then connect the client to `localhost`, port `5433`, user and database `xelta`, that region's password, SSL mode `require` (not `verify-full`: the certificate is self-signed). For Redis use the `redis-rw` host, `portNumber=6379` and `localPortNumber=6380`, without TLS.

## What to give the applications

**Each region's application gets that region's address and password. Never one region's values in another.** User data then stays in its home region; a request for a user of another region is forwarded by Kong, not by a database connection. The firewall also refuses it.

| Service | PostgreSQL | Redis |
| --- | --- | --- |
| Backend | yes | yes |
| Kong | no | yes |
| Frontend | no | no (it calls the API) |

The values, here for Stockholm:

```bash
# PostgreSQL as one URL, or in parts
postgresql://xelta:<postgres password>@pg-regional.eu-north-1.platform.internal:5432/xelta
# Redis as one URL, or in parts
redis://:<redis password>@redis-rw.eu-north-1.platform.internal:6379/0
```

PostgreSQL accepts connections with or without TLS from the backend. If the driver insists on TLS, it must accept a self-signed certificate: `?sslmode=require` for libpq and Prisma, `?sslmode=no-verify` for node-postgres.

### Already done from dev's settings

The workflow `Preprod env files` on `main` (action `upload`) makes all nine files from dev's and is the normal way. The template method below is an alternative that **overwrites** them; use one or the other.

### Alternative: one template per service

`scripts/preprod.sh env` fills in the right address and password for each region and uploads the files the services read at start. Write each file once, with placeholders, in `preprod-env/` (git-ignored).

1. Get dev's files as a starting point, from `s3://xelta-dev-aps1-ecs-env-<account>/services/<service>/.env`. Keep their variable **names** and remove every dev database and Redis value.
2. `preprod-env/backend.env`. The PostgreSQL name below is an example: this repository does not define it, so use the name in dev's file.

   ```bash
   DATABASE_URL=postgresql://xelta:__PG_PASSWORD__@__PG_HOST__:5432/xelta
   REDIS_HOST=__REDIS_RW_HOST__
   REDIS_PORT=6379
   REDIS_PASSWORD=__REDIS_PASSWORD__
   ```

3. `preprod-env/kong.env`:

   ```bash
   SESSION_REDIS_HOST=__REDIS_RW_HOST__
   SESSION_REDIS_PORT=6379
   SESSION_REDIS_SSL=false
   RATELIMIT_REDIS_HOST=__REDIS_RW_HOST__
   RATELIMIT_REDIS_PORT=6379
   RATELIMIT_REDIS_SSL=false
   XELTA_REDIS_PASSWORD=__REDIS_PASSWORD__
   ```

   Kong also needs `XELTA_CELL_SECRET` (the same value in all three regions), the region code (`__CELL__` becomes `in`, `eu` or `us`), the backend address (`http://__BACKEND_HOST__:5000`) and the other Kongs (`http://kong.ecs.preprod.<region>.platform.internal:8000`). Take the variable names from the Kong repository.
4. `preprod-env/frontend.env`: the public API address, no database or Redis values.
5. From a machine or CloudShell with dev-account credentials:

   ```bash
   scripts/preprod.sh env
   ```

   It uploads nine files (three services, three regions) and restarts the services. Run it again after any change.

The placeholder images (nginx, stock Kong) ignore these files. They take effect when the application pipelines deploy the real images.

## If it does not connect

| Message | Cause |
| --- | --- |
| `could not translate host name` | You are outside the private network. Use the jump host or the tunnel. |
| Timeout | The firewall refuses this source: only that region's backend, Kong (Redis only) and the jump host may connect. |
| `password authentication failed`, `WRONGPASS` | Another region's password, or PostgreSQL's used for Redis. |
| `no pg_hba.conf entry` | From the jump host: TLS is off. Use SSL mode `require`. |
| `self-signed certificate` | The client verifies the certificate. See the TLS note above. |
