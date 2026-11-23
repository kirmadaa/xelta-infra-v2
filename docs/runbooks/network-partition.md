# Runbook: Cross-region network failure (PRD scenario 9)

Regions are joined by three VPC peering connections. A cut link isolates one region from another without taking either down.

## Detect

Cross-region probes from Prometheus, write-path errors in the cut-off region, replication lag and Sentinel alarms (data repository), and a failing Cloudflare health check if the health endpoint's write-path canary breaks.

## Decide

| Situation | Action |
| --- | --- |
| Peering shows `active`, routes present | The fault is below us (AWS); treat as a regional incident if it persists |
| Peering `failed` / `deleted`, or a route missing | Configuration fault: re-apply `live/prod/connectivity` (peering and routes are Terraform-managed) |
| ap-south-1 cut from both others | Valkey writer moves by Sentinel after 10 s (data repository). **Do not** promote PostgreSQL during a partition: the primary is still alive |

```bash
aws ec2 describe-vpc-peering-connections --region ap-south-1 \
  --query 'VpcPeeringConnections[].{id:VpcPeeringConnectionId,status:Status.Code,req:RequesterVpcInfo.Region,acc:AccepterVpcInfo.Region}'
aws ec2 describe-route-tables --region ap-south-1 --filters Name=route.vpc-peering-connection-id,Values=<pcx-id> \
  --query 'RouteTables[].RouteTableId'
```

A cut-off replica region fails its health check and is drained by Cloudflare. That is correct behaviour: it cannot reach the write path.

## Recover

Restore routing, wait for the health check to pass, confirm Cloudflare returns the pool. Replication catches up on its own; the data owners confirm lag is back under 5 seconds before closing.
