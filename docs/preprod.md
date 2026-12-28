# Preprod (throwaway)

A short-lived copy of the production request path, used to test regional cells: each region has its own Kong, backend, PostgreSQL and Redis, and Kong forwards a request to the user's home region. Create it, test, destroy it. It lives on its own branch; merging is not needed, because the `Deploy` and `Destroy` workflows can be started from the branch.

| | Preprod | Compared with prod |
| --- | --- | --- |
| Regions | ap-south-1, eu-north-1, us-east-2, fully peered | same |
| Account | dev (reuses its permission boundary, CI roles and global state bucket) | separate account |
| Frontend, backend, Kong | same modules and templates, 1 task each per region, 100% Fargate Spot | 2 tasks, on-demand base |
| PostgreSQL | one independent database per region on a small Spot node; no replication | **stand-in**: the real tier is built by the data repository |
| Valkey (Redis) | one independent instance per region, on the same node; no replication | no replica or Sentinel, so no automatic failover |
| Kong to Kong | port 8000 open between the regions, names resolvable from all three | **not in prod's templates yet** (`cells` flag in `scripts/render-roots.py`) |
| k3s, observability, security baseline | none | not tested here |

This proves that each region's application uses only its own database and Redis, and that a session works from every region because Kong forwards it home. It does **not** prove production's PostgreSQL backups, replication or failover, since those live in the data repository.

Names follow the data contract: `pg-regional.<region>.platform.internal`, `redis-rw.<region>...` and `redis-ro.<region>...` (both the region's own node). Kong is `kong.ecs.preprod.<region>.platform.internal:8000` and resolves from all three regions. `pg-global-*` is deliberately absent because the databases are separate. TLS is on (self-signed) but optional for PostgreSQL, and off for Valkey as in dev.

**Images:** all three services start on the same placeholders as dev (nginx for frontend and backend, stock Kong), so the infrastructure can be created before the application pipelines target preprod. Placeholders answer health checks only: they do not use the databases, and stock Kong has no authentication.

**Cost:** an estimate from list prices, about $0.35 to $0.40 per hour ($8 to $10 per day) for all three regions. Most of it is the three NAT gateways and three ALBs, not the containers or databases. Destroy it the day you finish.

## Create

1. GitHub, Settings, Environments: create `preprod` with
   - variables `DOMAIN_NAME` (unless set for the repository) and `APP_HOSTNAME` / `API_HOSTNAME` (for example `app-preprod.<domain>`, `api-preprod.<domain>`). Set the hostnames here even if they exist at repository level, otherwise preprod asks for dev's names.
   - the dev account's `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` secrets, if dev keeps its own on the `dev` environment.
2. Actions, `Deploy`, **Use workflow from: this branch**, environment `preprod`, action `apply`, layer `network`. Then `connectivity`, then `data`. (`plan` with layer `all` fails on a new environment: later layers read what earlier ones publish.)
3. Same again with layer `ecs`. The apply waits for the certificate: add the validation CNAME from the ACM console to Cloudflare (DNS only). It is the same record for all three regions.
4. Before the application pipelines deploy real images, upload the env files they read; a task whose env file is missing does not start. Normally: run the workflow `Preprod env files` on `main` with `upload`, which makes them from dev's. By hand instead (this overwrites them): in `preprod-env/` (git-ignored) create `frontend.env`, `backend.env` and `kong.env`, starting from dev's files (`s3://xelta-dev-aps1-ecs-env-<account>/services/<service>/.env`), and replace the per-region values with these placeholders:

   | Placeholder | Becomes |
   | --- | --- |
   | `__REGION__`, `__CELL__` | the region, and its cell code (`in`, `eu` or `us`) |
   | `__PG_HOST__`, `__PG_PASSWORD__` | this region's database (port 5432, user and database `xelta`) |
   | `__REDIS_RW_HOST__`, `__REDIS_RO_HOST__`, `__REDIS_PASSWORD__` | this region's Valkey (port 6379) |
   | `__BACKEND_HOST__` | this region's backend (port 5000) |

   `XELTA_CELL_SECRET` and the three Kong addresses are the same in every region, so write them into `kong.env` as they are. Remove every dev database and Redis host from the files. Then run `scripts/preprod.sh env` with dev-account credentials.
5. In Cloudflare, point the app and API names at an ALB. A plain proxied record reaches one region at a time; to reach all three, use the Worker in [cloudflare/preprod-router](../cloudflare/preprod-router/README.md) (prod uses a Cloudflare load balancer).

The application repositories can deploy here once dev's `global/iam` is applied (`Deploy`, environment `dev`, region `global`, layer `global/iam`): their pipelines use dev's build and ECS deploy roles from a GitHub environment named `preprod` in their own repository. Everything needed to write those pipelines: [preprod-app-pipelines.md](preprod-app-pipelines.md).

Leave `FRONTEND_IMAGE`, `BACKEND_IMAGE` and `KONG_IMAGE` unset for preprod: the application pipelines roll the real images, and Terraform ignores the task definition after the first apply.

The frontend image may have dev's API address baked in at build time. If so, build one for the preprod API hostname first.

Addresses, passwords and example env files: [preprod-connections.md](preprod-connections.md).

## Jump host

One Spot instance in ap-south-1 (the cheapest available type, normally a `t4g.micro`) with a fixed public IP (layer `jump`) reaches the PostgreSQL and Redis of all three regions over the private peering. The databases themselves stay private.

1. Actions, `Deploy`, from this branch: environment `preprod`, action `apply`, region `all`, layer `jump`. The end of the apply log prints `public_ip`.
2. From CloudShell or any machine with dev-account credentials, the Session Manager plugin and OpenSSH, load a dump into a region (`in`, `eu` or `us`) or open a shell. No SSH key or open port is involved:

   ```bash
   scripts/preprod.sh load eu my.dump
   scripts/preprod.sh jump
   ```

On the host, `xdb check` tests all six databases, and dump files are in `/data/dumps`.

**Direct SSH to the public IP** is optional and closed by default. Set the `preprod` environment variables `JUMP_SSH_PUBLIC_KEY` (one line, for example the content of `~/.ssh/id_ed25519.pub`; never the private key) and `JUMP_ALLOWED_CIDRS` (your public IPv4 address; several separated by commas; `0.0.0.0/0` is refused), then deploy the layer. The key is installed at boot: if the host already runs, terminate the instance and its replacement picks it up.

`xdb restore` takes `.sql`, `.sql.gz` or a `pg_dump -Fc` file and is all or nothing: on an error the database stays as it was. Make plain SQL dumps with `pg_dump --no-owner --no-privileges`, because dev's roles do not exist here. `xdb dump`, `xdb psql` and `xdb redis` do what they say. For a desktop client, tunnel: `ssh -L 5433:pg-regional.eu-north-1.platform.internal:5432 ec2-user@<public_ip>`.

Each database node has a 10 GB disk shared by PostgreSQL and Redis (`data_volume_size` in `modules/data-node`). The jump host's own 10 GB `/data` volume (`disk_gb`) and its public IP move to the replacement after a Spot interruption. Anyone who can log in can read all three databases, so use test data, not customer data: loading EU customers' data through Mumbai breaks the residency rule this environment is meant to test.

If a `jump` deploy is cancelled or killed part-way, run `scripts/preprod.sh jump-reset` before the next one, or tick `reset_jump` on it: it deletes the half-created pieces and the state lock. To remove only the host: `Destroy` with layer `jump`.

## Test

```bash
scripts/preprod.sh smoke
```

It writes a marker in every region, then checks that each PostgreSQL and each Redis holds only its own, and that each region reaches the other two regions' Kong. This works with the placeholder images, because it runs on the database nodes. To include Kong, once the real images are deployed, log in through one region and pass that session; the script calls Kong inside each VPC, so it does not depend on Cloudflare:

```bash
API_HOST=api-preprod.example.com KONG_PATH=/a/protected/route SESSION_COOKIE='name=value' scripts/preprod.sh smoke
```

If `data` fails with insufficient Spot capacity, run it again later or change the region's zone in `DATA_SUBNET_INDEX` (`scripts/render-roots.py`).

A Spot interruption takes a node or task away for a few minutes. The database node returns with the same address and data.

## Destroy

1. Actions, `Destroy`, from this branch: environment `preprod`, action `destroy`, confirm `preprod`. (`preview` first if you want to read it.)
2. `scripts/preprod.sh clean` deletes the generated passwords.
3. Remove the Cloudflare Worker, its records and the `preprod` GitHub environment.

The application images are not part of Terraform. To delete them too:

```bash
for r in ap-south-1 eu-north-1 us-east-2; do for n in apps/preprod-app-xelta-frontend apps/preprod-app-xelta platform/preprod-kong; do aws ecr delete-repository --region $r --repository-name $n --force; done; done
```

Buckets are emptied automatically. KMS keys sit in a 7-day deletion window, during which they are not billed. The empty state files stay in `xelta-dev-global-tfstate`.
