# Contract with the data repository

PostgreSQL and Valkey (nodes, backups, replication, failover) are built in a separate Terraform repository. This repository supplies the network, keys and names those nodes need and never creates or references a database resource, so the two can be applied independently.

## What this repository publishes (Parameter Store, per environment and region)

Prefix: `/platform/tf/<env>/<region>/`

| Parameter | Use by the data repository |
| --- | --- |
| `network/vpc_id`, `network/vpc_cidr` | Where the nodes live |
| `network/private_data_subnet_ids` | One /24 per AZ for data nodes (no route from the internet; NAT for patches, S3 gateway endpoint) |
| `network/private_data_route_table_id` | Already carries the peering routes to the other regions |
| `kms/data`, `kms/secrets`, `kms/logs` | EBS volumes and backup buckets; secrets; log groups |
| `security-groups/ecs_backend`, `ecs_frontend`, `ecs_kong`, `k3s_server`, `k3s_agent` | Source groups for `5432`, `6379` and `26379` ingress on the data groups |
| `private-dns/zone_id` | Private zone `<region>.platform.internal`, associated with all three VPCs |
| `secrets/*` | Pattern for secret containers (values are written by the owning workload) |

CIDRs for cross-region rules (security groups cannot be referenced across inter-region peering): 10.10.0.0/16 (ap-south-1), 10.20.0.0/16 (eu-north-1), 10.30.0.0/16 (us-east-2), 10.40.0.0/16 (dev, not peered). Prep uses subnets inside 10.10.0.0/16.

## What the data repository must provide

| Name | Resolves to | Created in |
| --- | --- | --- |
| `pg-regional.<region>.platform.internal` | local PostgreSQL primary | the region's private zone |
| `pg-global-rw.<region>.platform.internal` | the Mumbai primary | each region's zone |
| `pg-global-ro.<region>.platform.internal` | the local copy | each region's zone |
| `redis-rw` / `redis-ro` (plus Sentinel addresses) | Valkey writer and local node | each region's zone |

The PRD uses the same short names in every region (`pg-regional.data.platform.internal`); with one zone per region the full names differ only by the region label, and applications are configured with the region through `REGION`.

Records are written with the `private-dns` module's `records` input or `aws_route53_record` against `private-dns/zone_id`.

## Rules both repositories keep

- The data groups attach to the groups above; this repository never opens a port to a database it does not own.
- Roles created by the data repository carry the permission boundary `xelta-<env>-global-permission-boundary` from `global/iam`.
- Tags are the same eight (`Project`, `Environment`, `Region`, `Component`, `Owner`, `CostCenter`, `ManagedBy`, `Repository`).
- Regulated data (PRD s25) never leaves its home region, which includes the volumes' snapshots and backup buckets.
