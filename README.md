# Xelta infrastructure (Terraform)

Per region (Mumbai `ap-south-1`, Frankfurt `eu-central-1`, N. Virginia `us-east-1`):

| Layer | What runs | Capacity |
|---|---|---|
| **ECS Fargate** | Frontend + backend behind an ALB | First task On-Demand, then 20% OD / 80% Spot. Min 2 tasks. Scales at 80% CPU |
| **k3s server** | 1 node: control plane **and** workloads | On-Demand, ASG min=max=1 (self-healing). State on a persistent EBS volume with daily snapshots |
| **k3s agents** | Extra nodes, added only under load | ASG min 0, **50% Spot**, scaled by cluster-autoscaler |
| **ECR** | The region's own image repositories | No cross-region replication; push to each region |

**Machines:** memory-optimised Graviton4 (`r8g`, 8 GiB per vCPU) with `r7g`/`r8gd`/`r7gd` of the same shape as Spot fallbacks. Every region in an env uses **identical** instance types: they're set once in `k3s` and can't be overridden per region.

| Env | Server (1 per region, On-Demand) | Agents (0..N, 50% Spot) |
|---|---|---|
| dev (Mumbai only) | r8g.medium (1 vCPU / 8 GiB) | r8g/r7g/r8gd/r7gd .medium, max 3 |
| prep (Mumbai only) | r8g.large (2 vCPU / 16 GiB) | same family .large, max 3 |
| prod (3 regions) | r8g.xlarge (4 vCPU / 32 GiB) | same family .xlarge, max 10 |

**Not managed here:** Cloudflare, MongoDB Atlas, databases (Postgres/Redis). Private subnets and optional VPC peering exist so you can attach your DBs.

## Layout

```
bootstrap/          one-time: S3 state bucket + DynamoDB lock table
live/               the root module (one copy for all envs)
envs/<env>/         backend.hcl + terraform.tfvars  (dev | prep | prod)
modules/network     VPC, public/private subnets, optional NAT, S3 endpoint
modules/ecs         cluster, ALB, Fargate services, autoscaling
modules/k3s         server/agent ASGs, IAM, bootstrap scripts, autoscaler, spot handler
modules/region      network + ecr + ecs + k3s for one region
```

## Usage

```bash
# 1. once per AWS account
cd bootstrap && terraform init && terraform apply
#    -> put the printed bucket name into envs/*/backend.hcl

# 2. per environment
cd live
terraform init -reconfigure -backend-config=../envs/prod/backend.hcl
terraform plan  -var-file=../envs/prod/terraform.tfvars
terraform apply -var-file=../envs/prod/terraform.tfvars
```

Always `init -reconfigure` when switching envs: each env has its own state file.

## Changing sizes and types

Everything is in `envs/<env>/terraform.tfvars`:

- **Env-wide:** the `ecs_services.<svc>.*` and `k3s.*` blocks.
- **One region only:** `regions["eu-central-1"].k3s.*` (counts and disk size, not instance types) / `.ecs_services.<svc>.*`. Fields you leave out inherit the env-wide value.
- **Turn a region on or off:** `regions["us-east-1"].enabled`.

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
- **ECR:** every enabled region gets its own repos (`ecr.repositories`), with no replication. CI must push each image to every region's registry (`<account>.dkr.ecr.<region>.amazonaws.com/<repo>`). Repo names are per account+region: if envs share an account, enable ECR in one env, or give each env a `repository_prefix` such as `"prep/"`. k3s nodes pull through the kubelet `ecr-credential-provider` (installed automatically).
- **App secrets:** `ecs_services.<svc>.secrets = { ENV = "/xelta/prod/..." }` reads SSM parameters. Create them in **every** enabled region; the ECS execution role can read `/<project>/<env>/*`.
- **Fargate Spot is x86_64 only.** Validation stops you from combining Spot with ARM64. k3s nodes default to Graviton (`arm64`), so build multi-arch images for k3s services.
- **HTTPS:** set `regions.<r>.certificate_arn` (ACM in that region, e.g. an imported Cloudflare origin cert). Without it the ALB serves HTTP only. To accept traffic only from Cloudflare, put Cloudflare's IP ranges in `ecs.alb_ingress_cidrs`.
- **Off-hours (dev/prep):** `schedule.enabled = true` scales ECS services and both k3s ASGs to 0 at night. ASG crons use Unix syntax; ECS crons use AWS syntax (day 1 = Sunday).
- **Pinned versions** (k3s 1.37 line): k3s `v1.37.2+k3s1`, cluster-autoscaler chart `9.60.0`, NTH chart `0.21.0`, ecr-credential-provider `v1.37.0`. Bump them together via the `k3s` tfvars block.
