# Xelta production network flow

> Derived from the Terraform configuration in this repository. This is the intended production topology from code, not a live AWS inventory or a Terraform state export.

## Global topology

```mermaid
flowchart TB
    U["Global users / browsers"] --> CF["Cloudflare CDN / DNS / WAF\nExternal dependency — not provisioned here"]
    CF -->|"Origin HTTP/HTTPS"| A1
    CF -->|"Origin HTTP/HTTPS"| A2
    CF -->|"Origin HTTP/HTTPS"| A3

    subgraph AWS["AWS account — production"]
      direction TB

      subgraph R1["Mumbai — ap-south-1 | VPC 10.10.0.0/16"]
        direction TB
        A1["Internet-facing ALB\nPublic subnets · HTTP :80\nHTTPS :443 only when ACM certificate configured"]
        subgraph V1["VPC routing / security groups"]
          E1["ECS Fargate cluster\nFrontend :3000\nBackend :5000\nFARGATE + FARGATE_SPOT"]
          K1["k3s cluster\n1 On-Demand server + 0–10 agents\nPrivate API :6443"]
          S1["S3 Gateway VPC Endpoint"]
          P1["Private subnets\nDB placement possible; no DB provisioned"]
        end
        A1 -->|"Listener host/path rules → target groups"| E1
        E1 <-->|"Service ports / TCP"| K1
        A1 -.->|"NodePorts :30000–32767 allowed by SG\nlistener rules/targets not configured here"| K1
        E1 --> CW1["CloudWatch Logs · 30-day retention"]
        E1 --> SSM1["Regional SSM Parameter Store\nSecrets read by ECS execution role"]
        K1 --> SSM1
        E1 --> S1
        K1 --> S1
        A1 -->|"Public subnet route"| IGW1["Internet Gateway"]
      end

      subgraph R2["Frankfurt — eu-central-1 | VPC 10.20.0.0/16"]
        direction TB
        A2["Internet-facing ALB"]
        E2["ECS Fargate\nFrontend :3000 · Backend :5000"]
        K2["k3s server + autoscaled agents"]
        P2["Private subnets"]
        S2["S3 Gateway VPC Endpoint"]
        A2 -->|"Listener → target groups"| E2
        E2 <-->|"Service ports / TCP"| K2
        A2 -.->|"NodePorts :30000–32767 allowed by SG"| K2
      end

      subgraph R3["N. Virginia — us-east-1 | VPC 10.30.0.0/16"]
        direction TB
        A3["Internet-facing ALB"]
        E3["ECS Fargate\nFrontend :3000 · Backend :5000"]
        K3["k3s server + autoscaled agents"]
        P3["Private subnets"]
        S3["S3 Gateway VPC Endpoint"]
        A3 -->|"Listener → target groups"| E3
        E3 <-->|"Service ports / TCP"| K3
        A3 -.->|"NodePorts :30000–32767 allowed by SG"| K3
      end

      R1 <-->|"VPC Peering + routes\nMumbai ↔ Frankfurt"| R2
      R1 <-->|"VPC Peering + routes\nMumbai ↔ N. Virginia"| R3
      R2 ---|"No direct peering configured"| R3
    end

    CF -.->|"DNS / edge security and caching"| NOTE["Cloudflare is external to Terraform\nNo Route 53 public DNS / Cloudflare origin config in this repo"]
    classDef external fill:#f5f5f5,stroke:#666,color:#222;
    classDef net fill:#eaf2ff,stroke:#3973ac,color:#123;
    classDef compute fill:#e9f5ec,stroke:#3a8b55,color:#123;
    classDef caveat fill:#fff4df,stroke:#c78b24,color:#542;
    class CF,U,NOTE external;
    class A1,A2,A3,IGW1 net;
    class E1,E2,E3,K1,K2,K3 compute;
    class P1,P2,P3 caveat;
```

## Regional request path

1. A user request reaches Cloudflare (DNS/CDN/WAF is an external dependency; this repository does not provision it).
2. Cloudflare origin traffic reaches the regional internet-facing Application Load Balancer in public subnets.
3. ALB listener rules route by configured host header/path to ECS target groups. The production tfvars currently contain placeholder hostnames `app.example.com` and `api.example.com`.
4. ALB forwards to Fargate tasks using their private task ENIs and container ports: frontend TCP/3000 and backend TCP/5000.
5. ECS and k3s can communicate directly over the regional VPC: k3s node security group is permitted to reach ECS task ports, and ECS task security group is permitted to reach k3s NodePorts TCP/30000–32767.
6. Workloads write ECS container logs to regional CloudWatch Log Groups. ECS execution roles can read configured secrets from regional SSM Parameter Store.

## Inter-region connectivity

- Mumbai ↔ Frankfurt: VPC peering connection with reciprocal route entries.
- Mumbai ↔ N. Virginia: VPC peering connection with reciprocal route entries.
- Frankfurt ↔ N. Virginia: no direct peering/transit route is created by this repository.
- Peering makes private CIDR routing possible; it does not itself grant application access. Security-group rules, NACLs, and the receiving database/service configuration must allow the traffic.
- The comments and README describe using peering to reach a manually managed primary database in Mumbai. No database, Redis, MongoDB Atlas, or database failover/replication is provisioned in this repository.

## Subnet and egress characteristics

- Each regional VPC has public and private subnets across the configured Availability Zones.
- Internet Gateway and default `0.0.0.0/0` route are attached to the public route table.
- Production sets `network.nat_mode = "none"`: no NAT Gateway or private-subnet default internet route is created.
- An S3 Gateway VPC Endpoint is enabled by default; it is associated with public and private route tables.
- Production passes the regional private subnets to ECS and k3s, while the network module's `assign_public_ip` output is tied to NAT mode. With `nat_mode = "none"`, the workloads are configured for public IP assignment despite being placed in the module's workload/private subnet list. Validate this carefully against the actual subnet/route configuration and desired security posture before deployment.
- k3s API ingress defaults to no public CIDRs; node-to-node traffic is allowed within the cluster security group. Use SSM Session Manager and port forwarding for administration as documented in README.

## Regional capacity (production tfvars)

| Component | Per enabled region |
|---|---:|
| ECS frontend | 2–20 tasks |
| ECS backend | 2–20 tasks |
| ECS capacity mix | First On-Demand base; remaining weighted 1:4 On-Demand:Spot |
| k3s server | 1 On-Demand node |
| k3s agents | 0–10 nodes, 50% On-Demand above base / 50% Spot |
| k3s instance shape | r8g.xlarge server and r8g/r7g/r8gd/r7gd.xlarge agent candidates |

## Diagram legend

- Solid arrow: resource path or explicit configured connection.
- Dashed arrow: security-group permission or dependency whose listener/target wiring is not fully configured.
- Grey external node: service not managed by this Terraform repository.

## Important verification notes

This diagram describes Terraform intent. Before using it as an as-built diagram, compare it with the deployed Terraform state and AWS configuration. In particular verify:
- Cloudflare origin destinations, allowed IP ranges, DNS records, and TLS mode.
- Whether ACM certificates are set in all three production regions. Without a certificate, the HTTPS listener is not created; the HTTP listener returns a fixed 404 response.
- Real ALB hostnames and listener rules (the committed tfvars still show example hostnames).
- The public-IP assignment and no-NAT behavior for ECS and k3s workload ENIs.
- Any externally managed DB, Redis, MongoDB Atlas, and its security-group/allow-list rules.
- Whether k3s NodePort targets/listener rules have been added outside this repository.
