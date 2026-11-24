# Implementation decisions and deviations from the PRD

The PRD is the source of truth. This page records where the build had to make a choice the PRD left open, or departs from it, and why. Each item has an owner to challenge it.

## Scope

| Item | Decision |
| --- | --- |
| Database layer (`data`, `backup`, PostgreSQL/Valkey runbooks, `postgres-node`, `valkey-sentinel-node`) | Not in this repository (explicit instruction). The contract is in [`data-repository-contract.md`](./data-repository-contract.md). The earlier stub module `backup` was removed. |
| `dr-automation` | Only the automation that needs no human: Fargate Spot fallback. Data failover scripts belong to the data repository. |

## Deviations

| # | PRD | Implementation | Reason |
| --- | --- | --- | --- |
| D1 | Terraform "exact version" and S3 native locking | Terraform 1.10.5 | `use_lockfile` needs 1.10 or later; the earlier 1.9.8 pin could not initialise the backend. |
| D2 | Parameter Store path `/platform/tf/<region>/<layer>/` | `/platform/tf/<env>/<region>/<layer>/` | Prep shares the production account and region; without `<env>` the two environments overwrite each other's parameters. |
| D3 | Alarm on running tasks below desired for 10 minutes flips a service to on-demand | EventBridge on `SERVICE_TASK_PLACEMENT_FAILURE` triggers a Lambda that checks running against desired | The running-count metric exists only with Container Insights, which the PRD leaves off because it bills per metric. |
| D4 | k3s server holds "a network interface with a fixed private IP" | Fixed secondary IP in the launch template of a terminate-before-launch ASG | An ASG cannot launch with a pre-existing ENI, and a second interface needs policy routing. Same guarantee: the address and the data volume survive replacement. |
| D5 | Argo CD installed by `k3s-bootstrap` | Delivered through Systems Manager and k3s' manifest controller | GitHub-hosted runners cannot reach a private API server; Terraform therefore holds no kubeconfig. |
| D6 | Authenticated Origin Pulls with a zone certificate | Dropped. The ALB accepts only Cloudflare's published IP ranges (managed prefix list, refreshed weekly) | Decision of the platform owner: nothing else of Cloudflare is managed from this repository. Cloudflare DNS, load balancing and WAF are set up by hand. |
| D7 | `ecs` layer depends on the k3s server IP | Kong uses a private DNS name (`k3s.<zone>`) | Lets `ecs` apply in parallel with `k3s` (PRD s27 says phases can run in parallel). |
| D8 | Hostnames identical in every region for data | Per-region private zone labels | See the data contract. |
| D9 | CI uses `plan` stored on the PR | Plan is re-run immediately before apply and that file is applied | A stored plan from the PR is stale by merge time. The reviewers approve the PR plan; the apply plan is the one that runs. |
| D10 | ECS task logs go to CloudWatch Logs, not Loki through FireLens | One `/ecs/<service>` log group per service, `awslogs` driver in non-blocking mode, 14-day retention, encrypted with the regional logs key | Decision of the platform owner: CloudWatch is the log viewer for ECS. Removes the Fluent Bit sidecar, its image and the `loki.<zone>` record. Loki stays on k3s for in-cluster workloads. 90-day audit retention is not met by the default; raise `log_retention_days` or export to S3 if audit logs are written by ECS tasks. |

## Choices the PRD left open

| Topic | Choice |
| --- | --- |
| ACM validation | Terraform creates the certificate and waits for it; the one validation CNAME is added to Cloudflare by hand. |
| Prep subnets | `10.10.64.0/24` to `10.10.67.0/24` (two AZs); production tiers occupy `10.10.0.0` to `10.10.34.255`. |
| OIDC issuer for IRSA | Private S3 bucket behind CloudFront (origin access control), CloudFront default certificate. |
| Object Lock | `GOVERNANCE` by default; switching the audit bucket to `COMPLIANCE` is irreversible and waits for counsel's sign-off (open item O2). |
| ALB access logs | SSE-S3 (ALB log delivery does not support CMKs). |
| ECR destinations | The `ecr` module declares aliases for exactly ap-south-1 and eu-north-1; a fourth region needs a module change. |

## Items that need a human decision before first apply

1. Domain name, Cloudflare account and zone IDs, GitHub organisation (repository variables).
2. Image tags used by the pull-through cache defaults: `aws-cli` `2.22.0` is set from memory and must be checked against the upstream registry.
3. `k3s_version` default `v1.31.4+k3s1` must match the release your node image targets.
4. The Cloudflare plan tier (monitor interval, steering mode) and, if health data will flow (PRD O1), the HIPAA edge decision.
5. Action pins: workflows use major-version tags. Pin them to commit SHAs (for example with `pinact`) before production use, as PRD s24 requires.
