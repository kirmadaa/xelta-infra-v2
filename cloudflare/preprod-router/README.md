# Preprod edge router (Cloudflare Worker)

One Worker for both hostnames: `app-test.xelta.ai` (frontend) and `api-test.xelta.ai` (Kong, then backend). It sends each visitor to the nearest region. Deployed by hand; nothing in this repository deploys it.

| Visitor in | Region |
| --- | --- |
| EU countries, rest of Europe | Stockholm (`eu`) |
| North and South America | Ohio (`us`) |
| Asia, Africa, Oceania, unknown | Mumbai (`in`) |

- It does not read tokens. A user away from home reaches the nearest Kong, and Kong forwards to the home region.
- Region down (502, 503, 504, 52x): frontend page loads (GET, HEAD) try the other two regions. The API and all writes return the error, because a retried write could run twice.
- Kong picks a new user's home region from the country in `CF-IPCountry`, not from the region the Worker chose. `x-test-region` does not change that country.
- Every response except a WebSocket upgrade carries `x-edge-region`, the region the Worker chose.

## Set up

1. DNS, zone `xelta.ai`, five CNAME records, all **Proxied** (orange cloud):

   | Name | Target |
   | --- | --- |
   | `origin-in-test` | Mumbai ALB |
   | `origin-eu-test` | Stockholm ALB |
   | `origin-us-test` | Ohio ALB |
   | `app-test`, `api-test` | Mumbai ALB (a route needs a proxied record; edit them if they exist) |

   The ALB names are `alb_dns_name` at the end of each region's `ecs` apply log, and change when preprod is recreated.
2. SSL/TLS must be **Full (strict)** for `app-test` and `api-test`: the ALB listens on 443 only. If the zone uses another mode, set it with a Configuration Rule for these two hostnames, not zone-wide.
3. Workers & Pages, create a Worker named `xelta-preprod-router`, paste `worker.js`, deploy. Under Settings, Domains & Routes, add the **routes** (not custom domains) `app-test.xelta.ai/*` and `api-test.xelta.ai/*` in zone `xelta.ai`. Set the API route to fail closed: otherwise, past the plan's daily request limit, everyone's API calls go to Mumbai.

   Or, with a Cloudflare login, from this directory: `npx wrangler deploy` (it creates the routes too).

## Test

```bash
curl -sI https://app-test.xelta.ai/ | grep -i x-edge-region
curl -sI -H 'x-test-region: eu' https://app-test.xelta.ai/ | grep -i x-edge-region
```

`x-test-region` (`in`, `eu`, `us`) forces a region without a VPN. In a browser, add it with a header extension. Set `ALLOW_TEST_REGION` to `false` before real users.

The header shows what the Worker chose, not what Cloudflare did: if an `origin-*` record is missing or not proxied, Cloudflare ignores the choice and uses Mumbai. Check once that each ALB's request count (EC2, Load Balancers, Monitoring) rises when its region is forced.

Unit tests: `node --test cloudflare/preprod-router/worker.test.mjs`. After destroying preprod, delete the Worker and the five records.
