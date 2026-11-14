# Cloudflare: test.xelta.ai, testapi.xelta.ai

`worker.js` only picks the region (nearest by continent, sticky via the `xelta_region`
cookie, read requests fail over to the next region). **Kong** in that region routes to
the service by host/path: `gateway_routes` in `envs/prod/terraform.tfvars`.

| URL | Kong sends it to |
|---|---|
| `test.xelta.ai/*` | frontend |
| `testapi.xelta.ai/*` | backend |
| `testapi.xelta.ai/agent/*` | xelta-view (`/agent` stripped) |

New service = one `gateway_routes` entry (e.g. `paths = ["/dubbing"]`); the Worker never changes.

## Setup (zone xelta.ai)
1. DNS, all **Proxied**: `origin-aps1`, `origin-euw3`, `origin-use1` as CNAMEs to each region's
   ALB (Terraform output `regions.<region>.alb_dns_name`); `test` and `testapi` as CNAMEs to
   `origin-aps1.xelta.ai`. ACM validation CNAMEs (output `acm_validation_records`): **DNS only**.
2. Workers & Pages → Create → paste `worker.js` → Deploy → Settings → Domains & Routes:
   add routes `test.xelta.ai/*` and `testapi.xelta.ai/*`.
3. SSL/TLS: **Full (strict)** (the ALBs serve the ACM certificate for test/testapi on 443).
