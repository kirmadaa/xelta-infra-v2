# Xelta Infrastructure v2

Multi-region hybrid ECS + k3s platform on AWS, built from the PRD *Multi-Region Hybrid ECS + k3s Platform on AWS* (revision 2). Three production regions (ap-south-1, eu-north-1, us-east-2) joined by VPC peering, running frontend, backend and Kong on Fargate and about 50 long-tail services on one k3s server per region. Prep and dev run in ap-south-1 only.

**Out of scope here:** PostgreSQL and Valkey (nodes, backups, replication, failover). They are built in a separate Terraform repository; see [docs/data-repository-contract.md](docs/data-repository-contract.md).

## Architecture

| Layer | Technology | Where |
| --- | --- | --- |
| Edge | Cloudflare (DNS, load balancing, WAF) is configured by hand in Cloudflare; this repository only restricts the ALB to Cloudflare's published IP ranges | `security-groups` module, `scripts/update-cloudflare-ips.sh` |
| Entry | Public ALB restricted to Cloudflare; host rules for the app and API hostnames | `ecs` layer, per region |
| Core services | ECS on Fargate: one on-demand task per service, then 20% on-demand and 80% Spot. Frontend, backend, Kong OSS (DB-less) | `ecs` layer |
| Long-tail services | k3s on one r8g.xlarge server (control plane and workloads), Spot agents from zero, Traefik as internal ingress | `k3s` layer |
| Delivery | Argo CD per cluster, hub in ap-south-1; ECS rolled by the release pipeline | `k3s-bootstrap` layer |
| Images | ECR in us-east-2 replicated to the other two regions, pull-through caches everywhere | `live/prod/global/ecr` |
| Connectivity | VPC peering full mesh, one private zone per region | `live/prod/connectivity` |
| Observability | Loki and Tempo storage, IRSA roles, alert topic, alarms independent of the k3s server | `observability` layer |
| Security | KMS per region, GuardDuty, Security Hub, Config, CloudTrail with Object Lock | `network`, `global/security` |

## Repository layout

```
modules/                 21 reusable modules, each with main/variables/outputs/versions and a generated README
live/
  prod/
    global/{iam,security,ecr}/
    connectivity/
    {ap-south-1,eu-north-1,us-east-2}/{network,k3s,ecs,k3s-bootstrap,observability}/
  prep/ap-south-1/{network,k3s,ecs,k3s-bootstrap}/     production account, shares VPC, NAT and ALB
  dev/{global/{iam,security},ap-south-1/{network,k3s,ecs,k3s-bootstrap}}/   separate account
scripts/
  render-roots.py        renders the thin roots from templates (CI checks they match)
  changed-roots.py       roots affected by a diff, in apply order
  gen-module-docs.py     module READMEs from the code
  bootstrap-state.sh     state buckets, once per account
  update-cloudflare-ips.sh
docs/                    deployment order, decisions, data contract, runbooks
.github/workflows/       validate, plan, apply, drift, Cloudflare range refresh
```

One root holds one layer; one state file per environment, region and layer. The roots under `live/` are generated from `scripts/templates/` because the three production regions, prep and dev share logic and differ only in constants. Edit the template, run `scripts/render-roots.py`, and commit both. `render-roots.py --check` fails CI on any difference.

## Standards

| Topic | Standard |
| --- | --- |
| Terraform | 1.10.5 pinned in `required_version`, `.terraform-version` and CI; AWS provider `~> 5.82`; S3 native state locking (`use_lockfile`), no DynamoDB |
| State | `<org>-<env>-<region_short>-tfstate` per region plus `<org>-<env>-global-tfstate`; key `<env>/<region>/<layer>/terraform.tfstate`; versioned, KMS-encrypted, TLS-only, deletion-denied |
| Dependencies | Layers publish to `/platform/tf/<env>/<region>/<layer>/*` in Parameter Store; no root reads another's state |
| Names | `<org>-<env>-<region_short>-<component>-<qualifier>` (`xelta-prod-aps1-ecs-backend`) |
| Tags | `Project`, `Environment`, `Region`, `Component`, `Owner`, `CostCenter`, `ManagedBy`, `Repository` via provider `default_tags` |
| Secrets | No secret values in variables, state or plan output. Secrets live in Parameter Store as SecureString (Standard tier) under `/platform/secret/<env>/<region>/`, created by their owner, never by Terraform and never in Secrets Manager; the k3s join token is generated on the server; Git credentials and env files are written by operators and CI |
| IAM | No users or long-lived keys. GitHub OIDC; plan role read-only; apply role limited to environments with required reviewers and to roles that carry the permission boundary; one execution and one task role per ECS service; IRSA per Kubernetes service account |
| Network | Only the ALB and NAT have public addresses; no SSH (Session Manager only); IMDSv2 with hop limit 1; TLS 1.2 or later; default security group has no rules |
| Encryption | Customer-managed KMS keys (data, logs, secrets, state) with rotation; EBS encryption by default on |
| Images | Deployed by digest only; immutable tags; scan on push plus continuous scanning |
| Change safety | Plan on every PR, apply only through the manual `deploy` run after environment approval (reviewers on `prod`), nightly drift detection |

## CI/CD

| Workflow | Trigger | Does |
| --- | --- | --- |
| `terraform-validate` | PR | fmt, roots-match-templates, `validate` for every module and root, tflint, Checkov |
| `terraform-plan` | PR | Plans only the affected roots (including roots that use a changed module) with the repository AWS keys, posts each plan as an updating PR comment |
| `deploy` | manual | Choose `dev`, `prep` or `prod`, then plan or apply, optionally narrowed to a region and a layer. Roots run one at a time in layer order; the GitHub environment of that name gates the run |
| `destroy` | manual | Choose `dev`, `prep` or `prod`, optionally a region and layer. `preview` (default) shows the destroy plan; `destroy` needs the environment name typed in `confirm`. Roots go in reverse layer order, gated by the same GitHub environment. State buckets, the audit and etcd snapshot buckets and prod ALB deletion protection are left for deliberate handling |
| `bootstrap-state` | manual, once per account | Creates the Terraform state buckets (dry run by default) |
| `drift-detection` | nightly | `plan -detailed-exitcode` on every root; opens or updates a `drift` issue |
| `cloudflare-ip-refresh` | weekly | Updates the managed prefix list of Cloudflare ranges that the ALB allows (no Cloudflare account access needed) |

GitHub configuration (also in [docs/deployment-order.md](docs/deployment-order.md)): environments `dev`, `prep`, `prod` (put required reviewers on `prod`); repository secrets `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY` (an environment secret of the same name overrides them, for example to give `dev` its own account's keys); repository variables `DOMAIN_NAME`, `GITOPS_REPO_URL`, `ARGOCD_CHART_VERSION`, optionally `GH_ORG` (defaults to the repository owner); per-environment variables `FRONTEND_IMAGE`, `BACKEND_IMAGE`, `KONG_IMAGE`.

Static access keys are a stop-gap. The `global/iam` layer already creates GitHub OIDC roles; moving the workflows to them removes long-lived keys.

**ECS capacity per environment:** dev and prep run 100% Fargate Spot. In prod each service keeps one task on-demand (`base = 1`) and splits the rest 20% on-demand, 80% Spot (weights 1 and 4).

## Cost targets (PRD s21)

| Environment | Monthly |
| --- | --- |
| Production | about $1,075 at idle, about $1,205 with one Spot agent per region all month; budget $1,500 |
| Prep | about $90 |
| Dev | about $145 |

Always-on items to watch: the three k3s servers, NAT gateways, ALBs, the on-demand Fargate base. The PostgreSQL and Valkey nodes are costed in the data repository.

## Operations

Runbooks in [docs/runbooks](docs/runbooks): regional failover, k3s cluster loss, Fargate Spot shortage, Argo CD hub recovery, cross-region network failure, adding or removing a region. Data failover runbooks are in the data repository.

| Scenario | Recovery |
| --- | --- |
| Regional failure | Users leave the region in about 5 minutes (Cloudflare health checks) |
| k3s server loss | ASG replaces it; region back in about 15 minutes with state intact |
| Spot shortage | On-demand base task keeps serving; fallback function switches the service to on-demand |
| Argo CD hub loss | Other regions keep deploying; hub rebuilt in about an hour |

## Further reading

- [docs/deployment-order.md](docs/deployment-order.md): apply order and first deployment
- [docs/architecture-decisions.md](docs/architecture-decisions.md): where the build departs from the PRD, and open items
- [docs/data-repository-contract.md](docs/data-repository-contract.md): what the database repository consumes and must provide
- [docs/preprod.md](docs/preprod.md): the throwaway three-region preprod: create, test, destroy
- [docs/preprod-app-pipelines.md](docs/preprod-app-pipelines.md): brief for the application repositories: pipelines that deploy frontend, backend and Kong to preprod
- [docs/preprod-connections.md](docs/preprod-connections.md): preprod PostgreSQL and Redis: how to connect, and what to give the applications
