# Preprod (throwaway)

A short-lived copy of the production request path, used to test database segregation and Kong authentication across regions. Create it, test, destroy it. It lives on its own branch; merging is not needed, because the `Deploy` and `Destroy` workflows can be started from the branch.

| | Preprod | Compared with prod |
| --- | --- | --- |
| Regions | ap-south-1, eu-north-1, us-east-2, fully peered | same |
| Account | dev (reuses its permission boundary, ECR images and global state bucket) | separate account |
| Frontend, backend, Kong | same modules and templates, 1 task each per region, 100% Fargate Spot | 2 tasks, on-demand base |
| PostgreSQL | one independent database per region on a Spot `t4g.small`; no replication | **stand-in**: the real tier is built by the data repository |
| Valkey (Redis) | one shared dataset: primary in ap-south-1, a read replica in the other two | no Sentinel, so no automatic failover |
| k3s, observability, security baseline | none | not tested here |

This proves that each region's application uses only its own database, and that a Kong session works in every region. It does **not** prove production's PostgreSQL backups, replication or failover, since those live in the data repository.

Names follow the data contract: `pg-regional.<region>.platform.internal`, `redis-rw.<region>...` (the Mumbai primary everywhere) and `redis-ro.<region>...` (the local node). `pg-global-*` is deliberately absent because the databases are separate. TLS is on (self-signed) but optional for PostgreSQL, and off for Valkey as in dev.

**Images:** all three services start on the same placeholders as dev (nginx for frontend and backend, stock Kong), so the infrastructure can be created before the application pipelines target preprod. Placeholders answer health checks only: they do not use the databases, and stock Kong has no authentication.

**Cost:** an estimate from list prices, about $0.35 to $0.40 per hour ($8 to $10 per day) for all three regions. Most of it is the three NAT gateways and three ALBs, not the containers or databases. Destroy it the day you finish.

## Create

1. GitHub, Settings, Environments: create `preprod` with
   - variables `DOMAIN_NAME` (unless set for the repository) and `APP_HOSTNAME` / `API_HOSTNAME` (for example `app-preprod.<domain>`, `api-preprod.<domain>`). Set the hostnames here even if they exist at repository level, otherwise preprod asks for dev's names.
   - the dev account's `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` secrets, if dev keeps its own on the `dev` environment.
2. Actions, `Deploy`, **Use workflow from: this branch**, environment `preprod`, action `apply`, layer `network`. Then `connectivity`, then `data`. (`plan` with layer `all` fails on a new environment: later layers read what earlier ones publish.)
3. Same again with layer `ecs`. The apply waits for the certificate: add the validation CNAME from the ACM console to Cloudflare (DNS only). It is the same record for all three regions.
4. Before the application pipelines deploy real images, upload the env files they read; a task whose env file is missing does not start. In `preprod-env/` (git-ignored) create `frontend.env`, `backend.env` and `kong.env`, starting from dev's files (`s3://xelta-dev-aps1-ecs-env-<account>/services/<service>/.env`), and replace the per-region values with these placeholders:

   | Placeholder | Becomes |
   | --- | --- |
   | `__REGION__` | the region |
   | `__PG_HOST__`, `__PG_PASSWORD__` | this region's database (port 5432, user and database `xelta`) |
   | `__REDIS_RW_HOST__`, `__REDIS_RO_HOST__`, `__REDIS_PASSWORD__` | the shared Valkey (port 6379) |
   | `__BACKEND_HOST__` | this region's backend (port 5000) |

   Remove every dev database and Redis host from the files. Then run `scripts/preprod.sh env` with dev-account credentials.
5. In Cloudflare, point the app and API names at an ALB. A plain proxied record reaches one region at a time; reaching all three needs a load balancer, as in prod.

Leave `FRONTEND_IMAGE`, `BACKEND_IMAGE` and `KONG_IMAGE` unset for preprod: the application pipelines roll the real images, and Terraform ignores the task definition after the first apply.

The frontend image may have dev's API address baked in at build time. If so, build one for the preprod API hostname first.

## Test

```bash
scripts/preprod.sh smoke
```

It writes a marker in every region, then checks that each PostgreSQL holds only its own and that each Redis sees all three. This works with the placeholder images, because it runs on the database nodes. To include Kong, once the real images are deployed, log in through one region and pass that session; the script calls Kong inside each VPC, so it does not depend on Cloudflare:

```bash
API_HOST=api-preprod.example.com KONG_PATH=/a/protected/route SESSION_COOKIE='name=value' scripts/preprod.sh smoke
```

A Spot interruption takes a node or task away for a few minutes. The database node returns with the same address and data.

## Destroy

1. Actions, `Destroy`, from this branch: environment `preprod`, action `destroy`, confirm `preprod`. (`preview` first if you want to read it.)
2. `scripts/preprod.sh clean` deletes the generated passwords.
3. Remove the Cloudflare records and the `preprod` GitHub environment.

Buckets are emptied automatically. KMS keys sit in a 7-day deletion window, during which they are not billed. The empty state files stay in `xelta-dev-global-tfstate`.
