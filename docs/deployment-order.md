# Deployment order

Layers are applied in the order below. Layers in the same step share no data and can run in parallel; each reads what the previous steps published to Parameter Store under `/platform/tf/<env>/<region>/<layer>/`. No root reads another root's state file.

Out of scope here: PostgreSQL and Valkey (the `data` layer, backups, failover runbooks) live in the data repository, which consumes the outputs in [`data-repository-contract.md`](./data-repository-contract.md). Nothing in this repository depends on those layers existing.

```
0  bootstrap        scripts/bootstrap-state.sh <prod|dev>        (once per account, administrator credentials)
1  global/iam       CI roles, permission boundary, OIDC          (needs only the state bucket)
2  global/security  CloudTrail, GuardDuty, Security Hub, Config  (parallel with 3)
3  network x3       KMS, VPC, NAT, security groups               (three regions in parallel)
4  global/ecr       registry, replication, pull-through cache    (needs the three KMS keys from 3)
   connectivity     peering mesh, private zones                  (needs the three VPCs from 3)
5  k3s x3           server, agents, join-token secret, DNS names (needs 4: connectivity for zones)
   ecs x3           ALB, ECS cluster, frontend, backend, Kong    (needs 3, 4; independent of k3s)
6  k3s-bootstrap x3 Argo CD + root Application, add-on IRSA roles (needs k3s)
7  observability x3 Loki/Tempo storage, alerts, Spot fallback    (needs ecs, k3s)
```

Prep and dev follow the same order inside their own trees. Prep lives in the production account and reuses the production VPC, NAT gateway, ALB and KMS keys, so its `network` layer only adds subnets and security groups and **needs production's `network` and `ecs` layers to exist first**. Dev is a self-contained stack in its own account.

## Prerequisites

| Item | Where |
| --- | --- |
| Two AWS accounts: production (also holds prep) and dev | PRD "Confirmed on 16 November" |
| State buckets | `scripts/bootstrap-state.sh prod` then `dev` |
| GitHub environments `dev`, `prep`, `prod` with required reviewers (two for prod) | repository settings |
| Repository secrets `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` (stop-gap until the workflows move to the OIDC roles from `global/iam`) | already set |
| Repository variables `GH_ORG` (optional), `DOMAIN_NAME`, `GITOPS_REPO_URL`, `ARGOCD_CHART_VERSION`, and per environment `FRONTEND_IMAGE`, `BACKEND_IMAGE`, `KONG_IMAGE` (digests) | see README |
| A built Kong OSS 3.9.x image in `platform/kong`, and frontend and backend images in `apps/` | prod: the build pipeline pushes to us-east-2 and waits for replication |
| Node AMI (arm64) from the monthly image pipeline; until it exists the `k3s` roots fall back to public Amazon Linux 2023 arm64 | `var.ami_id` |

## First deployment of production

The first pass is run from a workstation or a one-off pipeline because later steps need the earlier layers' Parameter Store entries. After that, merges to `main` apply changed roots in this order automatically (`scripts/changed-roots.py` sorts them by layer).

1. `live/prod/global/iam`. Put the printed role ARNs into the GitHub environments and secrets.
2. `live/prod/global/security` (parallel with step 3).
3. `live/prod/{ap-south-1,eu-north-1,us-east-2}/network`.
4. `live/prod/global/ecr` and `live/prod/connectivity`. Run `scripts/update-cloudflare-ips.sh prod` once if the prefix lists were created with a stale range set.
5. `live/prod/*/k3s`, and `live/prod/*/ecs`. Before `ecs`: mirror the aws-cli image through the pull-through cache (`docker pull <acct>.dkr.ecr.<region>.amazonaws.com/mirror/ecr-public/aws-cli/aws-cli:<tag>` once per region), push the Kong image to `platform/kong`, and pass the image digests.
6. Populate the GitOps credential parameter printed by the `k3s` layer (`gitops_credentials_secret_arn`; `aws ssm put-parameter --name /platform/secret/<env>/<region>/gitops-repo-credentials --type SecureString --key-id <secrets key> --value '{"username":"...","password":"..."}'`; skip for a public repo), then `live/prod/*/k3s-bootstrap`. The bootstrap runs on the server through Systems Manager; follow it with `aws ssm list-command-invocations`.
7. `live/prod/*/observability`.
8. In Cloudflare, by hand: add the proxied app and API records (or a load balancer) pointing at each regional ALB DNS name. This repository does not manage Cloudflare.

Then, for prep and dev, apply `network`, `k3s`, `ecs`, `k3s-bootstrap` in that order.

## Order-sensitive facts

- `connectivity` fails with `ParameterNotFound` until all three `network` layers have published.
- The `ecs` layer waits up to 45 minutes for ACM validation. Terraform does not touch DNS: when the apply starts waiting, copy the validation CNAME from the ACM console (or `aws acm describe-certificate`) into the Cloudflare zone once, DNS only (grey cloud). The record is the same in every region.
- `k3s-bootstrap` applies the Argo CD manifests through k3s' manifest controller. The `Application` resource is accepted once the Argo CD CRDs exist, usually within five minutes of the HelmChart being applied.
- `observability` needs the `ecs` and `k3s` outputs.

## Destroy order

Reverse of the above, region by region, after draining the region at Cloudflare. Persistent volumes, state buckets, the audit archive and the etcd snapshot bucket are `force_destroy = false` and must be emptied deliberately. See [`runbooks/add-or-remove-region.md`](./runbooks/add-or-remove-region.md).

## Application pipelines and S3 env files (dev)

`app-xelta-frontend`, `app-xelta` and `xlt-kong` each carry `.github/workflows/deploy-dev-ecs.yml`: build, push to ECR (`apps/app-xelta-frontend`, `apps/app-xelta`, `platform/kong`, ap-south-1), register a task definition revision and roll the service. They assume `xelta-dev-global-iam-ci-build` and `xelta-dev-global-iam-ecs-deploy` through GitHub OIDC; the repositories are listed in `CI_GITHUB_REPOS` in `scripts/render-roots.py` (`ci_github_repos` in `global/iam`).

Setup, once:

1. Apply `live/dev/global/iam` (trust now covers the three repos) and then `live/dev/ap-south-1/ecs`.
2. In each of the three repositories create the GitHub environment `dev` with the variable `AWS_ACCOUNT_ID` (the dev account).
3. Upload each service's environment file before the first deploy. ECS reads it at task start, so a missing object stops the task from starting:
   - `s3://xelta-dev-aps1-ecs-env-<account>/services/frontend/.env`
   - `s3://xelta-dev-aps1-ecs-env-<account>/services/backend/.env`
   - `s3://xelta-dev-aps1-ecs-env-<account>/services/kong/.env` (the variables in `xlt-kong/.env.example`)

Kong runs the `xlt-kong` image (`image_renders_config = true`): the image carries the `xelta-session` plugin and renders its configuration from the environment at start, so the S3 `kong.yml` init container is not used.

## Valkey (Redis) on k3s for dev and prep

PostgreSQL stays out of this repository. Dev and prep run one Valkey node (Redis-compatible, `valkey/valkey` 8, pinned by digest) on the k3s server; prod's data tier lives in the data repository.

- `k3s` layer: adds `redis-rw.<region>.platform.internal` and `redis-ro.<region>.platform.internal` (same address as `k3s.<zone>`, the server's fixed IP).
- `k3s-bootstrap` layer: needs the `ecs` layer applied first (it reads the env bucket name), allows 6379 from the Kong and backend security groups to the k3s server, and delivers the manifest through the same SSM association as Argo CD. The password is kept like every other env file, in the ECS env bucket at `services/valkey/.env` (`REDIS_PASSWORD=...`). Create that object yourself to choose the password, or let the server generate it on first run. It is mirrored into the `data/valkey-auth` Kubernetes Secret on every run. No Secrets Manager is used.
- Runtime: a single Deployment pinned to the server node, `hostPort` 6379, AOF persistence on `/var/lib/rancher/valkey` (the persistent data volume), `maxmemory` 1gb with no eviction, auth required. In-cluster clients use `valkey.data.svc:6379`.

Apply `k3s` first, then `k3s-bootstrap`. Put these in the service `.env` files:

```
REDIS_HOST=redis-rw.ap-south-1.platform.internal
REDIS_PORT=6379
REDIS_PASSWORD=<the value in s3://xelta-<env>-aps1-ecs-env-<account>/services/valkey/.env>
```

Kong uses `SESSION_REDIS_HOST`, `RATELIMIT_REDIS_HOST` (and the `_PORT` pair) with `XELTA_REDIS_PASSWORD`; TLS stays off (`*_SSL=false`).
