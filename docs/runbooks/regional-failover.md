# Runbook: Regional failover (PRD scenarios 1, 2, 3 for traffic)

**Applies when** one AWS region is down or degraded. User traffic must leave it; stateful recovery is a separate decision.

Cloudflare (configured by hand in the dashboard, not by this repository) does the traffic move by itself: the health monitor probes `/healthz` on the API hostname through Kong, and a pool that fails twice in a row (about 3 minutes at the 60 s interval) leaves rotation. Your job is to **confirm**, **help it along if it is slow**, **make room in the survivors**, and **decide on data**.

| Target | Value |
| --- | --- |
| RTO for user traffic | 5 minutes from the first failed check (NFR-2) |
| RPO | 0 for traffic. Stateful data is handled by the data repository's runbooks |

## 1. Confirm (2 minutes)

Two independent signals before acting:

- Cloudflare: pool `xelta-prod-pool-<aps1|eun1|use2>` unhealthy (dashboard, or the API call below).
- AWS: Health Dashboard incident for the region, or `HealthyHostCount` at 0 on the ALB target groups (alarm `xelta-prod-<short>-kong-no-healthy-hosts`).

```bash
curl -s -H "Authorization: Bearer $CF_API_TOKEN" \
  "https://api.cloudflare.com/client/v4/accounts/$CF_ACCOUNT_ID/load_balancers/pools" \
  | jq '.result[] | select(.name|startswith("xelta-prod-pool")) | {name, enabled, healthy}'
```

Do **not** fail over for a k3s-only fault with ECS healthy: the health endpoint includes a canary route into k3s, so Cloudflare drains such a region by itself, and that is the intended behaviour (see [k3s cluster loss](./k3s-cluster-loss.md)).

## 2. Announce

Open an incident, page on-call, post in `#incidents` with the region, your name and the start time.

## 3. Force the pool out if Cloudflare has not (optional)

```bash
curl -s -X PATCH -H "Authorization: Bearer $CF_API_TOKEN" -H "Content-Type: application/json" \
  "https://api.cloudflare.com/client/v4/accounts/$CF_ACCOUNT_ID/load_balancers/pools/$POOL_ID" \
  --data '{"enabled": false}'
```

This is a manual override of Terraform-managed state. Re-enable it in step 7 and expect one drift report in the nightly job.

## 4. Make room in the surviving regions

Two regions now carry 100% of traffic. Raise the autoscaling floor (a plain `update-service --desired-count` is overridden by autoscaling within a minute):

```bash
region=eu-north-1; short=eun1
for svc in frontend backend kong; do
  aws application-autoscaling register-scalable-target --region "$region" \
    --service-namespace ecs --scalable-dimension ecs:service:DesiredCount \
    --resource-id "service/xelta-prod-$short-ecs/xelta-prod-$short-ecs-$svc" \
    --min-capacity 4
done
```

k3s agents join by themselves when the server fills (headroom placeholder and Cluster Autoscaler). If you expect a long event, raise the agent ASG `max_size` in the `k3s` root through a pull request instead of editing it by hand.

Check the receiving region's limits first: Fargate vCPU quota, Spot availability, NAT port allocation (`ErrorPortAllocation` alarm).

## 5. Data decision

| Failed region | Consequence | Action |
| --- | --- | --- |
| ap-south-1 | Global writes (PostgreSQL) stop; Valkey elects a new writer in about 20 s; Argo CD hub is down but other regions keep deploying | Page the data owners: global publisher promotion runbook (data repository). Hub rebuild can wait: [Argo CD hub recovery](./argocd-hub-recovery.md) |
| eu-north-1 | EU users' personal data is unavailable until the region returns or an in-jurisdiction restore happens. **Do not** route EU users to another continent | Decide with counsel and the data owners whether to restore into the sibling EU region |
| us-east-2 | Americas users' personal data is unavailable; CI image pushes need the fallback path (push to all three registries) | Switch the build pipeline to the fallback push; see [`docs/deployment-order.md`](../deployment-order.md) |

## 6. Verify (5 minutes)

- Grafana "Global infrastructure": request rate split across the two survivors, 5xx under 1%.
- `HealthyHostCount` for the Kong and frontend target groups in both survivors.
- Synthetic check from each geography against `https://api.<domain>/healthz`.

## 7. Recover the region

1. Region healthy by AWS and by our own checks: ALB targets healthy, Fargate tasks at desired, k3s server `Ready`.
2. Re-enable the pool (`"enabled": true`). Cloudflare returns traffic after two good checks.
3. Lower the autoscaling floor back to 2.
4. Run the nightly drift job manually; resolve any drift by pull request.
5. Record the measured RTO in the DR test log; post-mortem within 48 hours.

## Related

- [k3s cluster loss](./k3s-cluster-loss.md) · [Spot capacity shortage](./ecs-spot-interruption.md) · [Argo CD hub recovery](./argocd-hub-recovery.md) · [Regional network partition](./network-partition.md)
- Data failover (PostgreSQL promotion, Valkey writer) lives in the data repository's runbooks.
