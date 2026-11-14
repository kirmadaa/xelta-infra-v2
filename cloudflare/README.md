# Cloudflare edge: test.xelta.ai, testapi.xelta.ai

```
visitor -> Cloudflare (WAF, TLS) -> Worker edge-router -> origin-<region>.xelta.ai (proxied CNAME -> ALB)
                                     (geo + affinity       -> Kong (routes on Host) -> FE / BE / xelta-view
                                      + failover)
```

| URL | Goes to |
|---|---|
| `https://test.xelta.ai/*` | frontend (ECS) |
| `https://testapi.xelta.ai/*` | backend (ECS) |
| `https://testapi.xelta.ai/agent/*` | xelta-view (k3s), `/agent` stripped |

Regions: Asia / Oceania / Middle East → Mumbai (`aps1`), Europe / Africa → Paris (`euw3`),
Americas → N. Virginia (`use1`). The cookie `xelta_test_region` (on `.xelta.ai`) pins a
visitor to the region that served them, since queued jobs live in that region's Valkey.
`X-Xelta-Region: <region>` on a request forces a region (testing), and every response
carries `x-xelta-region`. The upstream also gets `X-Xelta-Region`.

Failover: 502/503/504 or connection errors move the request to the next region (state-changing
requests only on 503 and only if their body is ≤ 1 MB) and skip that region for 30 s.
To take a region out, drop it from `REGIONS` in `edge-router/wrangler.toml` and merge.

## Cloudflare setup (zone xelta.ai)

**DNS** (all **Proxied**, orange cloud, unless noted):

| Type | Name | Target | Proxy |
|---|---|---|---|
| CNAME | `origin-aps1` | `xelta-prod-aps1-1193947496.ap-south-1.elb.amazonaws.com` | Proxied |
| CNAME | `origin-euw3` | `xelta-prod-euw3-489117402.eu-west-3.elb.amazonaws.com` | Proxied |
| CNAME | `origin-use1` | `xelta-prod-use1-2037611283.us-east-1.elb.amazonaws.com` | Proxied |
| CNAME | `test` | `origin-aps1.xelta.ai` | Proxied |
| CNAME | `testapi` | `origin-aps1.xelta.ai` | Proxied |
| CNAME | ACM validation (Terraform output `acm_validation_records`) | as given | **DNS only** |

`test` / `testapi` need a proxied record for the Worker route to fire; pointing them at
Mumbai means traffic still works (single region) if the Worker is ever removed.

**SSL/TLS:** while the ALBs are HTTP-only (`ecs.https = false`): encryption mode
**Flexible**, only to test. Once the certificate is issued and `https = true` is applied:
**Full (strict)**. Also: Always Use HTTPS on, Minimum TLS 1.2.

**Rules:** Cache Rule "bypass cache" for `testapi.xelta.ai`; Cache Rule "eligible for
cache" for `test.xelta.ai/_next/static/*`. WAF Managed Rules on.

**Limits:** requests through Cloudflare time out after 100 s (HTTP 524) on non-Enterprise
plans, so long jobs must stay async (queue + poll / WebSocket). Request bodies are limited to
100 MB (Free/Pro), so upload big media straight to R2.

## Deploy

GitHub repo secrets `CLOUDFLARE_API_TOKEN` (Workers Scripts: Edit, Workers Routes: Edit on
xelta.ai) and `CLOUDFLARE_ACCOUNT_ID`. `cloudflare-edge` then tests on PRs and deploys on
merge (or Actions → cloudflare-edge → Run).

Local: `cd cloudflare/edge-router && node --test test/*.test.js && npx wrangler@4.156.0 deploy`.
