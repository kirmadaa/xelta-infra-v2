# Xelta infrastructure (Terraform)

Per region (Mumbai `ap-south-1`, Paris `eu-west-3`, Ohio `us-east-2`; N. Virginia `us-east-1` is being retired and Frankfurt `eu-central-1` is still supported but not used in prod):

| Layer | What runs | Capacity |
|---|---|---|
| **ALB → Kong (ECS)** | Single entry point: the ALB forwards everything to Kong, which routes by host (`gateway_routes`) | Fargate, min 2 tasks (both On-Demand), multi-AZ, scales at 70% CPU. DB-less |
| **ECS Fargate** | Frontend + backend, reached by Kong through Cloud Map (`frontend.ecs.internal`, `backend.ecs.internal`) | First task On-Demand, then 20% OD / 80% Spot. Min 2 tasks. Scales at 80% CPU |
| **k3s server** | 1 node: control plane **and** workloads | On-Demand, ASG min=max=1 (self-healing). State on a persistent EBS volume with daily snapshots |
| **k3s agents** | Extra nodes, added only under load | ASG min 0, **50% Spot**, scaled by cluster-autoscaler |
| **Valkey** | Queues (BullMQ, Celery, RQ) and cache, on the k3s server node | AOF on its persistent EBS volume |
| **ECR** | The region's own image repositories | No cross-region replication; `build-image` pushes to each region |

**Network architecture:** [Production network flow diagram](docs/network-flow.md) — regional VPCs, ALB → Kong routing, ECS/Cloud Map, k3s/Valkey, inter-region peering, image publishing, and security caveats.

**Machines:** memory-optimised Graviton4 (`r8g`, 8 GiB per vCPU) with `r7g`/`r8gd`/`r7gd` of the same shape as Spot fallbacks. Every region in an env uses **identical** instance types: they're set once in `k3s` and can't be overridden per region.

| Env | Server (1 per region, On-Demand) | Agents (0..N, 50% Spot) |
|---|---|---|
| dev (Mumbai only) | r8g.medium (1 vCPU / 8 GiB) | r8g/r7g/r8gd/r7gd .medium, max 3 |
| prep (Mumbai only) | r8g.large (2 vCPU / 16 GiB) | same family .large, max 3 |
| prod (3 regions) | r8g.large (2 vCPU / 16 GiB), sized for the current 8-vCPU quota | same family .large, max 6 |

**Not managed here:** Cloudflare, MongoDB Atlas, Postgres. Private subnets and optional VPC peering exist so you can attach your DBs.

## Layout

```
.github/workflows/  terraform-ci (PR checks + plans), terraform-deploy (apply), bootstrap-state,
                    build-image (service image -> every region's ECR), argocd-bootstrap, env-sync, ops-status,
                    k3s-roll (replace a region's k3s nodes)
scripts/            bootstrap-state.sh (S3 state bucket); env-merge.py / env-strip.py (used by env-sync)
k8s/                GitOps (Argo CD): Helm charts, per-app values, Argo CD root app (see k8s/README.md)
live/               the root module (one copy for all envs)
envs/<env>/         backend.hcl + terraform.tfvars  (dev | prep | prod)
modules/network     VPC, subnets, optional NAT, S3 endpoint, flow logs, default-SG lockdown
modules/ecs         cluster, ALB (per-service rules or -> gateway), Fargate services, Cloud Map, env-file bucket, autoscaling
modules/k3s         server/agent ASGs, IAM, bootstrap scripts, autoscaler, spot handler
modules/region      network + ecr + ecs + k3s for one region
modules/private-bucket  hardened private S3 bucket (ECS env files)
```

## Deploying (GitHub Actions)

### One-time setup

1. **Repository secrets** (Settings → Secrets and variables → Actions):
   `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`. Use a dedicated IAM user for CI only.
   `SERVICE_REPOS_TOKEN` (for `build-image`): fine-grained PAT, read-only **Contents** on the
   `matchbest-group` service repos.
   For separate AWS accounts per env, add the same two secrets on each GitHub Environment instead (they override the repo-level ones for deploys).
2. **GitHub Environments** (Settings → Environments): create `dev`, `prep`, `prod`.
   Add **required reviewers** to `prep` and `prod` so every apply waits for approval.
3. **State bucket:** Actions → **bootstrap-state** → Run workflow. This creates `xelta-tfstate-<account_id>` in ap-south-1 (versioned, encrypted, public access blocked, TLS-only). Re-running is safe.
4. **Branch protection** on `main`: require PRs and the `terraform-ci` checks to pass.

### Day to day

| You do | What runs |
|---|---|
| Open a PR | `terraform-ci`: fmt, validate, tflint, checkov, shellcheck, actionlint, then a **plan for dev, prep and prod**, posted as PR comments |
| Merge to `main` | `terraform-deploy`: **apply dev** |
| Actions → terraform-deploy → Run (env + action) | plan / apply / destroy any env. prep/prod wait for reviewer approval. Destroy also needs `confirm = destroy-<env>` |

Locking uses S3-native lockfiles (`use_lockfile`), so there's no DynamoDB table.

### Running locally (optional)

Requires Terraform `1.17.2` (`.terraform-version`), plus tflint, checkov and shellcheck. Homebrew core ships only the old 1.5.7; use `brew install hashicorp/tap/terraform`.

```bash
make check            # fmt + validate + tflint + checkov (what CI runs)
make plan ENV=dev     # needs AWS credentials in your shell
make apply ENV=dev
pre-commit install    # run the same checks on every commit
```

## Quality gates

- **Versions pinned:** Terraform `>= 1.17, < 2`, AWS provider `~> 6.73`, every GitHub Action pinned to a commit SHA, lock file with Linux and macOS hashes.
- **tflint** (`.tflint.hcl`): the full `terraform` preset plus the AWS ruleset. Every variable and output has a type and description.
- **checkov** (`.checkov.yaml`): 0 failures. Intentional exceptions are written **inline** next to the resource as `#checkov:skip=<ID>:<reason>` (for example, public subnets in the no-NAT design, Cloudflare in front for WAF and logs, AWS-managed KMS keys). Nothing is skipped globally.
- **Hardening:** IMDSv2 required, EBS/ECR/SSM/log encryption, VPC flow logs, default SG with no rules, AZs allowlisted, ECR tags **immutable** with scan on push, and `"latest"` image tags rejected by validation.

## Changing sizes and types

Everything is in `envs/<env>/terraform.tfvars`:

- **Env-wide:** the `ecs_services.<svc>.*` and `k3s.*` blocks.
- **One region only:** `regions["eu-west-3"].k3s.*` (counts and disk size, not instance types) / `.ecs_services.<svc>.*`. Fields you leave out inherit the env-wide value.
- **Turn a region on or off:** `regions["us-east-2"].enabled`.

Full list of fields with defaults: `live/variables.tf`.

## How autoscaling works

**ECS:** target tracking at `cpu_target` (default 80%), between `min_count` and `max_count`.

**k3s:** the chain is pod-driven, not node-CPU-driven:

```
Pod CPU > 80% of its request -> HPA adds pods -> pods don't fit (Pending)
  -> cluster-autoscaler adds an agent node (50% Spot)
Load drops -> HPA removes pods -> CA drains and removes the idle node (after scale_down_unneeded_time)
```

Each Helm chart you deploy needs an HPA and realistic CPU requests (metrics-server ships with k3s):

```yaml
resources:
  requests: { cpu: 250m, memory: 256Mi }
autoscaling:              # -> HorizontalPodAutoscaler
  enabled: true
  minReplicas: 1
  maxReplicas: 10
  targetCPUUtilizationPercentage: 80
```

Node labels for scheduling: `role=server|agent`, `lifecycle=on-demand|spot`, `topology.kubernetes.io/zone`. Pin anything that must not be interrupted with `nodeSelector: { lifecycle: on-demand }`.

## Things to know

- **kubectl access** (no inbound ports are open):
  ```bash
  ID=$(aws autoscaling describe-auto-scaling-groups --region ap-south-1 \
        --auto-scaling-group-names xelta-prod-aps1-k3s-server \
        --query 'AutoScalingGroups[0].Instances[0].InstanceId' --output text)
  aws ssm start-session --region ap-south-1 --target $ID   # then: sudo cat /etc/rancher/k3s/k3s.yaml
  aws ssm start-session --region ap-south-1 --target $ID \
    --document-name AWS-StartPortForwardingSession --parameters portNumber=6443,localPortNumber=6443
  ```
- **Bootstrap log** on any node: `/var/log/k3s-bootstrap.log`.
- **Replacing the server:** terminate the instance. The ASG launches a new one, which re-attaches the data volume, updates `server.<cluster>.k3s.internal`, and agents reconnect. The volume is AZ-bound, so the server always stays in the first AZ.
- **ECR:** every enabled region gets its own repos (`ecr.repositories`), with no replication. Tags are **immutable**: service CI pushes a unique tag (release or git SHA) to every region's registry (`<account>.dkr.ecr.<region>.amazonaws.com/<repo>`), and you deploy it by setting `image_tag` in tfvars. Repo names are per account+region: if envs share an account, enable ECR in one env, or give each env a `repository_prefix` such as `"prep/"`. k3s nodes pull through the kubelet `ecr-credential-provider` (installed automatically).
- **App secrets (ECS):** with `env_file = true` a service loads `s3://<name>-env-<account>/<service>.env` in each region (see `k8s/README.md`). Individual SSM parameters also work: `ecs_services.<svc>.secrets = { ENV = "/xelta/prod/..." }` (the execution role can read `/<project>/<env>/*`).
- **App secrets (k3s):** a Kubernetes Secret `<app>-env` per app in namespace `apps` (see `k8s/README.md`).
- **Fargate Spot is x86_64 only.** Validation stops you from combining Spot with ARM64. k3s nodes default to Graviton (`arm64`), so build multi-arch images for k3s services.
- **HTTPS:** set `regions.<r>.certificate_arn` (ACM in that region, e.g. an imported Cloudflare origin cert). Without it the ALB serves HTTP only. To accept traffic only from Cloudflare, put Cloudflare's IP ranges in `ecs.alb_ingress_cidrs`.
- **VPC flow logs:** on by default (rejected traffic, 14 days). Prod logs all traffic for 30 days (`network.flow_logs`).
- **Off-hours (dev/prep):** `schedule.enabled = true` scales ECS services and both k3s ASGs to 0 at night. ASG crons use Unix syntax; ECS crons use AWS syntax (day 1 = Sunday).
- **Pinned versions** (k3s 1.37 line): k3s `v1.37.2+k3s1`, cluster-autoscaler chart `9.60.0`, NTH chart `0.21.0`, ecr-credential-provider `v1.37.0`. Bump them together via the `k3s` tfvars block.
