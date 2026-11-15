# Xelta production network flow

> Based on the current Terraform, production tfvars, Kubernetes manifests and GitHub Actions. This is a code-derived design diagram, not a live AWS inventory or Terraform-state export.

## Production regions

| Region | AWS region | VPC CIDR | Role |
|---|---|---|---|
| Mumbai | `ap-south-1` | `10.10.0.0/16` | Peering hub |
| Paris | `eu-west-3` | `10.40.0.0/16` | Spoke |
| N. Virginia | `us-east-1` | `10.30.0.0/16` | Spoke |

Frankfurt (`eu-central-1`) remains supported in the root module for retirement/cleanup, but is not enabled in the current production region map.

## 1. Global network topology

```mermaid
flowchart TB
  USERS["Global users / browsers"] --> CF["Cloudflare DNS · CDN · WAF\nExternal — not provisioned in this repo"]

  subgraph AWS["AWS account · production"]
    direction TB

    subgraph M["Mumbai · ap-south-1 · 10.10.0.0/16"]
      direction TB
      ALBM["Internet-facing ALB"]
      subgraph MV["Mumbai VPC · 2 AZs"]
        KM["Kong · ECS Fargate\nmin 2 tasks · proxy :8000 · status :8100"]
        FEM["Frontend · ECS Fargate :3000"]
        BEM["Backend · ECS Fargate :5000"]
        K3M["k3s · EC2 server ASG + agent ASG"]
        VM["Valkey · k3s StatefulSet\nClusterIP :6379 · NodePort :30379"]
        XM["xelta-view · k3s Service\nNodePort :30081"]
        CM["Cloud Map private DNS\nfrontend.ecs.internal\nbackend.ecs.internal"]
        EM["Regional ECR"]
        SM["Private S3 buckets\nECS env files · k3s manifests"]
        OBSM["CloudWatch Logs + VPC Flow Logs"]
        DBM["Private subnets\nDBs can be attached separately"]
        IGM["Internet Gateway"]
        ALBM -->|"HTTP :80 default action"| KM
        KM -->|"app host / api host"| CM
        CM --> FEM
        CM --> BEM
        KM -->|"agent host · server FQDN :30081"| XM
        XM --- K3M
        FEM -->|"server FQDN :30379"| VM
        BEM -->|"server FQDN :30379"| VM
        VM --- K3M
        EM -->|"regional image pulls"| KM
        EM --> FEM
        EM --> BEM
        EM --> K3M
        FEM -->|"S3 environment file"| SM
        BEM -->|"S3 environment file"| SM
        K3M -->|"read manifests"| SM
        KM --> OBSM
        FEM --> OBSM
        BEM --> OBSM
        ALBM --> IGM
        KM -->|"public workload subnet / public IP"| IGM
        K3M -->|"public workload subnet / public IP"| IGM
      end
    end

    subgraph P["Paris · eu-west-3 · 10.40.0.0/16"]
      direction TB
      ALBP["Internet-facing ALB"]
      subgraph PV["Paris VPC · 2 AZs"]
        KP["Kong · ECS Fargate"]
        FEP["Frontend · ECS Fargate"]
        BEP["Backend · ECS Fargate"]
        K3P["k3s · EC2 server + agents"]
        VP["Valkey :6379 / NodePort :30379"]
        XP["xelta-view · NodePort :30081"]
        CMP["Cloud Map private DNS"]
        EP["Paris ECR"]
        SP["Private S3 buckets"]
        DBP["Private subnets"]
        IGP["Internet Gateway"]
        ALBP -->|"HTTP :80"| KP
        KP -->|"Cloud Map"| FEP
        KP -->|"Cloud Map"| BEP
        KP -->|"server FQDN :30081"| XP
        XP --- K3P
        FEP -->|"server FQDN :30379"| VP
        BEP -->|"server FQDN :30379"| VP
        VP --- K3P
        EP --> KP
        EP --> FEP
        EP --> BEP
        EP --> K3P
        K3P --> SP
        FEP --> SP
        BEP --> SP
        ALBP --> IGP
        KP --> IGP
        K3P --> IGP
      end
    end

    subgraph N["N. Virginia · us-east-1 · 10.30.0.0/16"]
      direction TB
      ALBN["Internet-facing ALB"]
      subgraph NV["N. Virginia VPC · 2 AZs"]
        KN["Kong · ECS Fargate"]
        FEN["Frontend · ECS Fargate"]
        BEN["Backend · ECS Fargate"]
        K3N["k3s · EC2 server + agents"]
        VN["Valkey :6379 / NodePort :30379"]
        XN["xelta-view · NodePort :30081"]
        CMN["Cloud Map private DNS"]
        EN["N. Virginia ECR"]
        SN["Private S3 buckets"]
        DBN["Private subnets"]
        IGN["Internet Gateway"]
        ALBN -->|"HTTP :80"| KN
        KN -->|"Cloud Map"| FEN
        KN -->|"Cloud Map"| BEN
        KN -->|"server FQDN :30081"| XN
        XN --- K3N
        FEN -->|"server FQDN :30379"| VN
        BEN -->|"server FQDN :30379"| VN
        VN --- K3N
        EN --> KN
        EN --> FEN
        EN --> BEN
        EN --> K3N
        K3N --> SN
        FEN --> SN
        BEN --> SN
        ALBN --> IGN
        KN --> IGN
        K3N --> IGN
      end
    end

    M <-->|"VPC peering + reciprocal routes"| P
    M <-->|"VPC peering + reciprocal routes"| N
    P ---|"No direct peering"| N
  end

  CF -.->|"External origin config must point to regional ALBs"| ALBM
  CF -.-> ALBP
  CF -.-> ALBN

  classDef external fill:#f5f5f5,stroke:#666,color:#222;
  classDef edge fill:#eaf2ff,stroke:#3973ac,color:#123;
  classDef workload fill:#e9f5ec,stroke:#3a8b55,color:#123;
  classDef data fill:#fff4df,stroke:#c78b24,color:#542;
  class USERS,CF external;
  class ALBM,ALBP,ALBN,IGM,IGP,IGN edge;
  class KM,KP,KN,FEM,FEP,FEN,BEM,BEP,BEN,K3M,K3P,K3N,XM,XP,XN workload;
  class VM,VP,VN,CM,CMP,CMN,EM,EP,EN,SM,SP,SN,OBSM,DBM,DBP,DBN data;
```

Dashed Cloudflare arrows represent an externally managed origin relationship. This repository does not configure Cloudflare DNS, origin pools, health checks, load balancing or WAF policies.

## 2. Request path within each region

The current production edge mode is `gateway`. Kong is the only ALB target; the ALB does not directly route app traffic to frontend, backend or xelta-view.

```mermaid
flowchart LR
  CLIENT["Browser / API client"] --> CF["Cloudflare edge"]
  CF -->|"Origin HTTP request"| ALB["Regional ALB"]
  ALB -->|"HTTP :80 default forward\nHTTPS only if ACM cert is configured"| KONG["Kong DB-less · ECS Fargate\nproxy :8000 · status :8100"]
  KONG -->|"Host app.example.com"| CMFE["Cloud Map: frontend.ecs.internal:3000"]
  KONG -->|"Host api.example.com"| CMBE["Cloud Map: backend.ecs.internal:5000"]
  KONG -->|"Host agent.example.com"| DNS["Private Route 53 name\nserver.<cluster>.k3s.internal"]
  CMFE --> FE["Frontend Fargate tasks"]
  CMBE --> BE["Backend Fargate tasks"]
  DNS -->|"TCP :30081"| VIEW["xelta-view NodePort / pods"]
  FE -->|"TCP :30379"| VNP["Valkey NodePort"]
  BE -->|"TCP :30379"| VNP
  VNP --> VALKEY["Valkey StatefulSet\nplatform namespace · TCP :6379"]
```

### Kong host routing from production tfvars

| Request host | Kong upstream | Actual destination |
|---|---|---|
| `app.example.com` | `ecs:frontend` | `frontend.ecs.internal:3000` via Cloud Map |
| `api.example.com` | `ecs:backend` | `backend.ecs.internal:5000` via Cloud Map |
| `agent.example.com` | `k3s:30081` | `server.<cluster>.k3s.internal:30081` via private Route 53 DNS |

These are currently example hostnames in `envs/prod/terraform.tfvars`; replace them before DNS cutover.

### ALB and TLS

- An internet-facing ALB is created in each region's public subnets.
- Current production leaves each region's `certificate_arn` unset. The resulting listener is HTTP on TCP/80; no HTTPS listener on TCP/443 is created.
- In gateway mode, the HTTP listener's default action forwards to the Kong target group. If an ACM certificate is configured for a region, HTTP redirects to HTTPS and the HTTPS listener forwards to Kong.
- Kong's ALB target uses container port 8000; the target health check uses port 8100 and path `/status/ready`.
- ALB ingress inherits `0.0.0.0/0` unless `ecs.alb_ingress_cidrs` is explicitly overridden. Production currently leaves the Cloudflare CIDR override commented out; direct access to public ALB endpoints is therefore possible.

## 3. ECS, k3s and Valkey connectivity

- Each ECS service registers its task IPs in a regional Cloud Map private DNS namespace (default `ecs.internal`). Kong resolves frontend/backend service names directly, without another load balancer.
- Kong reaches xelta-view through the k3s server's private Route 53 FQDN and NodePort TCP/30081.
- Valkey is a single-replica StatefulSet pinned to the k3s server node (`role=server`):
  - ClusterIP service TCP/6379 for in-cluster pods.
  - NodePort TCP/30379 for ECS tasks at `server.<cluster>.k3s.internal:30379`.
  - Persistent storage via k3s `local-path` on the server's attached EBS-backed data directory. AOF is enabled and eviction policy is `noeviction`.
- Regional security-group rules allow ECS task security groups to reach k3s NodePorts TCP/30000–32767. k3s nodes are also allowed to reach ECS task container ports. These SG rules grant network permission; Kubernetes Services and Kong routes still govern actual application routing.
- The ALB security group is permitted to reach the k3s NodePort range for future use, but the current production Kong gateway route sends xelta-view traffic from Kong; there is no direct ALB listener rule or target group for xelta-view.

## 4. Subnets, egress and observability

- Each production region uses two Availability Zones and creates public and private subnets, an Internet Gateway and a public default route to the IGW.
- Production sets `network.nat_mode = "none"`; no NAT Gateway is created.
- With NAT disabled, the network module deliberately returns **public subnet IDs** as workload subnets and sets `assign_public_ip = true`. ECS tasks and k3s EC2 nodes therefore receive public IP addressing for outbound access.
- The private subnets are created but are not used for ECS/k3s workloads in this production configuration. They are available for separately managed databases or other private services.
- Workload security groups are intended to block unsolicited inbound access; public IP assignment is used for outbound internet connectivity. Review the actual security-group rules alongside any changes to the no-NAT design.
- A free S3 Gateway VPC Endpoint is attached to public and private route tables. No ECR API or ECR Docker registry interface endpoints are provisioned here, so ECR API/registry access uses the available public egress path; S3 image-layer/object traffic can use the S3 gateway endpoint.
- Production VPC Flow Logs capture `ALL` traffic with 30-day retention. ECS service logs go to regional CloudWatch Log Groups with 30-day retention.
- k3s nodes use SSM Session Manager for administration; SSH is not the intended access path and the k3s API ingress CIDR list defaults to empty.

## 5. Inter-region connectivity

Mumbai is the peering hub:

- Mumbai `10.10.0.0/16` ↔ Paris `10.40.0.0/16`
- Mumbai `10.10.0.0/16` ↔ N. Virginia `10.30.0.0/16`
- Paris ↔ N. Virginia: no direct peering or transit route is configured.

Terraform creates peer acceptors and reciprocal routes in every public/private route table. Peering provides IP routing only. It does not provision a database or open database ports; add destination-side security-group rules for any manually managed primary DB in Mumbai.

No PostgreSQL/MongoDB service, database replication, promotion, automatic failover or global application failover controller is provisioned in this repository.

## 6. Image publishing and deployment flows

```mermaid
flowchart TB
  SERVICE["matchbest-group service repository\n(or official Kong image)"] --> BUILD["GitHub Actions: build-image"]
  INFRA["xelta-infra-v2"] --> BUILD
  BUILD -->|"Build / mirror immutable image tag\nPush to every enabled region"| ECR["Regional ECR repositories"]
  ECR --> ECS["ECS Fargate tasks pull region-local images"]
  ECR --> K3S["k3s kubelet ECR credential provider\npulls region-local images"]

  K8S["xelta-infra-v2 · k8s/ manifests + Helm chart"] --> RENDER["GitHub Actions: k8s-deploy\nRender for each selected region"]
  RENDER -->|"Upload YAML"| S3["Regional private k3s manifests bucket"]
  RENDER -->|"SSM Run Command"| SERVER["Regional k3s server EC2"]
  SERVER -->|"Read files from S3 and copy into\n/var/lib/rancher/k3s/server/manifests"| AUTO["k3s auto-deploy directory"]
  AUTO --> APPLY["k3s applies Valkey / platform / app manifests"]

  TF["Terraform source + env tfvars"] --> TFCI["terraform-ci: fmt / validate / security checks / plans"]
  TFCI --> TFDEP["terraform-deploy: approved plan / apply"]
  TFDEP --> AWS["Regional AWS resources"]
```

- `build-image` builds application images or mirrors the official Kong image, then pushes an immutable tag to each enabled region's ECR. ECR replication is not configured.
- ECS services use `linux/amd64`; k3s app images use `linux/arm64` for Graviton.
- `terraform-deploy` provisions infrastructure after CI checks and environment approval controls.
- `k8s-deploy` renders per-region manifests, uploads them to the regional private S3 manifests bucket, then uses SSM Run Command to have the k3s server copy the files into the auto-deploy directory and waits for rollouts.
- ECS environment files are stored in a separate private S3 bucket per region. ECS execution roles read only the configured service objects. The manifests/env buckets are private, versioned, SSE-S3 encrypted and enforce TLS-only access.

## 7. Production regional capacity

| Component | Per enabled region |
|---|---|
| ALB | 1 internet-facing Application Load Balancer |
| Kong | 2–20 Fargate tasks; 2 On-Demand base; CPU target 70% |
| Frontend | 2–20 Fargate tasks; On-Demand/Spot weighted mix; CPU target 80% |
| Backend | 2–20 Fargate tasks; On-Demand/Spot weighted mix; CPU and memory targets 80% |
| k3s server | 1 On-Demand EC2 node; `r8g.large` (2 vCPU / 16 GiB) |
| k3s agents | 0–6 EC2 nodes; 50% On-Demand / 50% Spot above base |
| Valkey | 1 StatefulSet replica on the k3s server |
| xelta-view | Kubernetes workload exposed through NodePort 30081 |

## 8. Security and availability caveats

This is an architecture inferred from repository configuration. Verify it against Terraform state and deployed AWS resources before using it as an as-built diagram.

1. **Cloudflare origin restriction:** Cloudflare is not managed here. Restrict ALB ingress to Cloudflare's published IP ranges (or another approved ingress) if users must not bypass Cloudflare. Current production inherits `0.0.0.0/0` because the Cloudflare CIDR override is commented out.
2. **Origin TLS:** No production ACM certificate ARN is configured in the committed tfvars. Current ALB listeners are HTTP-only. Configure a certificate per region and verify Cloudflare-to-origin TLS mode.
3. **Kong trusted proxy:** Production sets `KONG_TRUSTED_IPS=0.0.0.0/0,::/0` and trusts `X-Forwarded-For`. Review this with ALB ingress restrictions; trusting every source while allowing direct ALB access weakens the client-IP trust boundary.
4. **Public workload addresses:** The no-NAT approach deliberately places ECS and k3s workloads in public subnets with public IPs. Keep workload security groups restrictive. Private subnets plus NAT or suitable VPC endpoints are alternatives if private workload addressing is required.
5. **Valkey HA:** Valkey is a single replica pinned to the single k3s server. Persistent data and snapshots help recovery but do not provide multi-node/multi-region HA; server failure interrupts Valkey until the server/volume is recovered.
6. **Database HA:** VPC peering is not database replication or failover. Database resources and destination SG rules must be designed separately.
7. **Global steering:** Regional ALBs exist, but Cloudflare DNS/load-balancing pools, origin health checks, regional traffic steering and failover are external to this repo.
8. **NodePort exposure:** The k3s SG permits NodePort range access from ECS task and ALB security groups. Keep NodePort services tightly scoped and avoid adding public CIDR ingress rules.

## Repository files used

- `envs/prod/terraform.tfvars`
- `live/main.tf`, `live/peering.tf`, `live/variables.tf`
- `modules/network/*`, `modules/region/*`, `modules/ecs/*`, `modules/k3s/*`, `modules/private-bucket/*`
- `k8s/README.md`, `k8s/platform/valkey.yaml`
- `.github/workflows/build-image.yml`, `.github/workflows/k8s-deploy.yml`, `.github/workflows/terraform-deploy.yml`
