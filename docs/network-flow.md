# Xelta production network flow

> Derived from the Terraform configuration in this repository. This is the intended production topology from code, not a live AWS inventory or a Terraform state export.

## Global topology

```mermaid
flowchart TB
    U["Global users / browsers"] --> CF["Cloudflare CDN / DNS / WAF\nExternal service — not provisioned here"]
    CICD["External CI/CD pipeline — not provisioned here"] -.->|"Push image to regional registry"| ECR1
    CICD -.->|"Push image to regional registry"| ECR2
    CICD -.->|"Push image to regional registry"| ECR3
    CF -.->|"Intended origin path; Cloudflare config is external"| A1
    CF -.->|"Intended origin path; Cloudflare config is external"| A2
    CF -.->|"Intended origin path; Cloudflare config is external"| A3
    U -->|"Direct public ALB access is also possible"| A1
    U -->|"Direct public ALB access is also possible"| A2
    U -->|"Direct public ALB access is also possible"| A3

    subgraph AWS["AWS account — production"]
      direction TB

      subgraph R1["Mumbai — ap-south-1 | VPC 10.10.0.0/16"]
        direction TB
        A1["Internet-facing ALB\nPublic subnets · HTTP :80\nNo HTTPS listener in current prod tfvars"]
        subgraph V1["Regional VPC — 2 Availability Zones"]
          direction TB
          E1["ECS Fargate tasks\nFrontend :3000 · Backend :5000\nPublic workload subnets + public IPs"]
          K1["k3s nodes\n1 On-Demand server + 0–10 agents\nPublic workload subnets + public IPs\nAPI :6443 not open to public CIDRs by default"]
          P1["Private subnets\nAvailable for manually managed DBs\nNo database provisioned"]
          ECR1["Mumbai ECR repositories"]
          S1["S3 Gateway VPC Endpoint"]
          CW1["CloudWatch Logs\n30-day retention"]
          SSM1["Regional SSM Parameter Store\nECS execution role reads configured secrets"]
          IGW1["Internet Gateway"]
          A1 -->|"HTTP host/path listener rules → target groups"| E1
          E1 <-->|"TCP service ports allowed by SG rules"| K1
          A1 -.->|"SG permits NodePorts :30000–32767\nNo k3s ALB listener/target in this repo"| K1
          ECR1 -->|"Image pulls by ECS / k3s"| E1
          ECR1 -->|"Image pulls by ECS / k3s"| K1
          E1 --> CW1
          E1 --> SSM1
          K1 --> SSM1
          E1 --> S1
          K1 --> S1
          A1 -->|"Public subnet default route"| IGW1
          E1 -->|"Public subnet route / public IP"| IGW1
          K1 -->|"Public subnet route / public IP"| IGW1
        end
      end

      subgraph R2["Frankfurt — eu-central-1 | VPC 10.20.0.0/16"]
        direction TB
        A2["Internet-facing ALB\nHTTP :80 · HTTPS absent in current prod tfvars"]
        E2["ECS Fargate tasks\nFrontend :3000 · Backend :5000\nPublic workload subnets + public IPs"]
        K2["k3s server + autoscaled agents\nPublic workload subnets + public IPs"]
        P2["Private subnets\nAvailable for manually managed DBs"]
        ECR2["Frankfurt ECR repositories"]
        S2["S3 Gateway VPC Endpoint"]
        IGW2["Internet Gateway"]
        A2 -->|"HTTP listener → target groups"| E2
        E2 <-->|"TCP service ports allowed by SG rules"| K2
        ECR2 -->|"Regional image pulls"| E2
        ECR2 -->|"Regional image pulls"| K2
        A2 -.->|"NodePorts :30000–32767 allowed by SG only"| K2
        E2 --> IGW2
        K2 --> IGW2
      end

      subgraph R3["N. Virginia — us-east-1 | VPC 10.30.0.0/16"]
        direction TB
        A3["Internet-facing ALB\nHTTP :80 · HTTPS absent in current prod tfvars"]
        E3["ECS Fargate tasks\nFrontend :3000 · Backend :5000\nPublic workload subnets + public IPs"]
        K3["k3s server + autoscaled agents\nPublic workload subnets + public IPs"]
        P3["Private subnets\nAvailable for manually managed DBs"]
        ECR3["N. Virginia ECR repositories"]
        S3["S3 Gateway VPC Endpoint"]
        IGW3["Internet Gateway"]
        A3 -->|"HTTP listener → target groups"| E3
        E3 <-->|"TCP service ports allowed by SG rules"| K3
        ECR3 -->|"Regional image pulls"| E3
        ECR3 -->|"Regional image pulls"| K3
        A3 -.->|"NodePorts :30000–32767 allowed by SG only"| K3
        E3 --> IGW3
        K3 --> IGW3
      end

      R1 <-->|"VPC peering + reciprocal routes\nMumbai ↔ Frankfurt"| R2
      R1 <-->|"VPC peering + reciprocal routes\nMumbai ↔ N. Virginia"| R3
      R2 ---|"No direct peering configured"| R3
    end

    NOTE["Cloudflare is not provisioned here.\nProduction ALB ingress defaults to 0.0.0.0/0,\nso origin access is not restricted to Cloudflare by this repo."]
    CF -.-> NOTE

    classDef external fill:#f5f5f5,stroke:#666,color:#222;
    classDef net fill:#eaf2ff,stroke:#3973ac,color:#123;
    classDef compute fill:#e9f5ec,stroke:#3a8b55,color:#123;
    classDef caution fill:#fff4df,stroke:#c78b24,color:#542;
    class U,CF,NOTE external;
    class A1,A2,A3,IGW1,IGW2,IGW3 net;
    class E1,E2,E3,K1,K2,K3 compute;
    class P1,P2,P3 caution;
```

## Regional request path

1. A browser can resolve the application through Cloudflare only if DNS/origin configuration is managed outside this repository. The dotted Cloudflare-to-ALB arrows are the intended external origin path, not Terraform-managed resources.
2. Each regional ALB is internet-facing. The current default ALB security-group ingress CIDR is `0.0.0.0/0`, and the production tfvars do not override it. Therefore clients can reach the ALB directly and are not forced through Cloudflare by this repository.
3. The production tfvars leave the regional ACM certificate unset. The ALB therefore has an HTTP listener on port 80 and no HTTPS listener. HTTP host-header rules route `app.example.com` to the frontend target group and `api.example.com` to the backend target group; these are placeholders and must be replaced with real hostnames. Unmatched hosts receive the listener's fixed 404 response.
4. The ALB forwards to Fargate task ENIs on frontend TCP/3000 and backend TCP/5000.
5. ECS and k3s have explicit regional security-group permissions: k3s nodes may reach ECS task container ports; ECS task security groups may reach k3s NodePorts TCP/30000–32767. The repository adds ALB-to-k3s NodePort ingress permission, but does not configure an ALB listener rule or target group for k3s services.
6. ECS container logs are sent to regional CloudWatch Log Groups. ECS execution roles can read configured secrets from regional SSM Parameter Store.

## Inter-region connectivity

- Mumbai ↔ Frankfurt: VPC peering connection with reciprocal route entries.
- Mumbai ↔ N. Virginia: VPC peering connection with reciprocal route entries.
- Frankfurt ↔ N. Virginia: no direct peering/transit route is created by this repository.
- Peering makes VPC-CIDR routing possible; it does not itself grant application access. Security-group rules, NACLs, and receiving-service/database allow rules must permit traffic.
- The comments and README describe using peering to reach a manually managed primary database in Mumbai. No database, Redis, MongoDB Atlas, database replication, or failover mechanism is provisioned here.

## Subnet and egress characteristics

- Each regional VPC creates public and private subnets across the configured Availability Zones.
- The public route table has a default `0.0.0.0/0` route to its Internet Gateway.
- Production sets `network.nat_mode = "none"`: no NAT Gateway or private-subnet default internet route is created.
- **Important: production ECS tasks and k3s nodes are placed in public subnets, not private subnets.** The network module returns public subnet IDs as `workload_subnet_ids` when NAT is disabled and sets `assign_public_ip = true`. This means workload ENIs receive public IP addressing; security groups remain the inbound control.
- Private subnets are created but are not used for ECS or k3s in this production configuration. They can host manually managed databases if route/security requirements are configured.
- An S3 Gateway VPC Endpoint is enabled by default and associated with public and private route tables.
- Each enabled region creates its own ECR repositories. ECR cross-region replication is not configured; CI/CD must push each image to all enabled regional registries. ECS and k3s pull from their local region's registry.
- No ECR API or ECR Docker registry interface VPC endpoints are created in this repository. ECR registry/API access therefore relies on the configured public egress path; S3 image layers can use the S3 Gateway Endpoint where applicable.
- k3s API ingress defaults to an empty public CIDR allow-list; node-to-node traffic is allowed within the cluster security group. Use SSM Session Manager and port forwarding for administration as documented in README.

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

- Solid arrow: configured resource path or routing relationship.
- Dashed arrow: external/unmanaged origin path or security-group permission without complete listener/target wiring.
- Grey node: external service or note.
- Amber node: private subnet / externally managed database placement.

## Important verification and security notes

This diagram describes Terraform intent. Compare it with deployed Terraform state and AWS configuration before treating it as an as-built diagram. Key items to address:

- Restrict ALB ingress to Cloudflare's published IP ranges (or another approved ingress path) if Cloudflare must be mandatory. The current default is `0.0.0.0/0`.
- Configure Cloudflare DNS/origin settings and origin TLS outside this repository; consider authenticated origin pulls or an equivalent origin-verification control.
- Set an ACM certificate ARN in **each enabled region** and verify HTTP-to-HTTPS redirect behavior. Current production tfvars leave certificates unset.
- Replace the placeholder hostnames `app.example.com` and `api.example.com` with actual application hostnames.
- Ensure CI/CD publishes each image to every enabled region's ECR registry; there is no cross-region ECR replication.
- Reassess public IP assignment and public-subnet placement for ECS and k3s. A no-NAT design currently puts workloads in public subnets with public IPs; consider VPC endpoints and a controlled egress design if private workloads are the security objective.
- Add and validate DB security-group rules, route entries, database HA/replication, and application failover separately; none are provisioned here.
- Add ALB listener rules/target groups if ALB-to-k3s NodePort exposure is intended.
