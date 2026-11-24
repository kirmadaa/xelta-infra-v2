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
| A built Kong OSS 3.9.x image in `platform/kong`, and frontend and backend images in `apps/` | the build pipeline pushes to us-east-2 and waits for replication |
| Node AMI (arm64) from the monthly image pipeline; until it exists the `k3s` roots fall back to public Amazon Linux 2023 arm64 | `var.ami_id` |

## First deployment of production

The first pass is run from a workstation or a one-off pipeline because later steps need the earlier layers' Parameter Store entries. After that, merges to `main` apply changed roots in this order automatically (`scripts/changed-roots.py` sorts them by layer).

1. `live/prod/global/iam`. Put the printed role ARNs into the GitHub environments and secrets.
2. `live/prod/global/security` (parallel with step 3).
3. `live/prod/{ap-south-1,eu-north-1,us-east-2}/network`.
4. `live/prod/global/ecr` and `live/prod/connectivity`. Run `scripts/update-cloudflare-ips.sh prod` once if the prefix lists were created with a stale range set.
5. `live/prod/*/k3s`, and `live/prod/*/ecs`. Before `ecs`: mirror the aws-cli image through the pull-through cache (`docker pull <acct>.dkr.ecr.<region>.amazonaws.com/mirror/ecr-public/aws-cli/aws-cli:<tag>` once per region), push the Kong image to `platform/kong`, and pass the image digests.
6. Populate the GitOps credential secret printed by the `k3s` layer (`gitops-repo-credentials`), then `live/prod/*/k3s-bootstrap`. The bootstrap runs on the server through Systems Manager; follow it with `aws ssm list-command-invocations`.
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
