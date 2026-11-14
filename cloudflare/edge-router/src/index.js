/**
 * xelta edge router (Cloudflare Worker)
 *
 * test.xelta.ai / testapi.xelta.ai  ->  nearest region's ALB  ->  Kong  ->  FE / BE / xelta-view
 *
 * - Region choice: affinity cookie (or X-Xelta-Region header) > visitor's continent.
 *   Asia / Oceania / Middle East -> aps1 (Mumbai), Europe / Africa -> euw3 (Paris),
 *   Americas -> use1 (N. Virginia).
 * - Affinity: jobs and their status live in the region's own Valkey, so once a visitor
 *   is served by a region we pin them to it with a cookie on the parent domain (sent
 *   by test.xelta.ai and testapi.xelta.ai alike).
 * - Failover: if a region answers 502/503/504 or the connection fails, the request is
 *   retried on the next region and that region is skipped for DOWN_TTL_SECONDS (per
 *   host, per Worker isolate). Requests that change state (POST, PATCH, ...) are
 *   retried only on 503 (the request never reached the app) and only if their body
 *   is small enough to replay; otherwise the error is returned as is.
 * - The upstream keeps the original URL and Host (Kong routes on Host). The region's
 *   ALB is reached via resolveOverride -> proxied DNS record origin-<region>.xelta.ai.
 * - Upstream gets X-Xelta-Region so apps can tag job IDs with their region.
 */

const FAILOVER_ORDER = {
  aps1: ["aps1", "euw3", "use1"],
  euw3: ["euw3", "aps1", "use1"],
  use1: ["use1", "euw3", "aps1"],
};
const IDEMPOTENT = new Set(["GET", "HEAD", "OPTIONS"]);
const MAX_REPLAY_BYTES = 1024 * 1024; // buffer bodies up to 1 MB so they can be retried
const REGION_HEADER = "x-xelta-region";

// host|region -> epoch ms until which the region is skipped (per isolate, best effort)
const downUntil = new Map();

function config(env = {}) {
  const enabled = String(env.REGIONS ?? "aps1,euw3,use1")
    .split(",")
    .map((s) => s.trim())
    .filter((r) => r in FAILOVER_ORDER);
  return {
    enabled: enabled.length ? enabled : Object.keys(FAILOVER_ORDER),
    originTemplate: env.ORIGIN_TEMPLATE ?? "origin-{region}.xelta.ai",
    cookieName: env.COOKIE_NAME ?? "xelta_region",
    cookieDomain: env.COOKIE_DOMAIN ?? "",
    affinityTtl: Number(env.AFFINITY_TTL_SECONDS ?? 21600),
    downTtlMs: Number(env.DOWN_TTL_SECONDS ?? 30) * 1000,
  };
}

/** Region for a visitor's location (request.cf). */
export function geoRegion(cf) {
  switch (cf?.continent) {
    case "EU":
    case "AF":
      return "euw3";
    case "NA":
    case "SA":
      return "use1";
    default:
      return "aps1"; // AS (incl. Middle East), OC, AN, unknown
  }
}

export function readCookie(header, name) {
  if (!header) return null;
  for (const part of header.split(";")) {
    const [k, ...v] = part.trim().split("=");
    if (k === name) return v.join("=");
  }
  return null;
}

/** Ordered list of regions to try for this request. */
export function regionOrder(request, cfg, now = Date.now()) {
  const host = new URL(request.url).hostname;
  const wanted =
    [request.headers.get(REGION_HEADER), readCookie(request.headers.get("cookie"), cfg.cookieName)].find(
      (r) => r && cfg.enabled.includes(r),
    ) ?? (cfg.enabled.includes(geoRegion(request.cf)) ? geoRegion(request.cf) : cfg.enabled[0]);

  const order = FAILOVER_ORDER[wanted].filter((r) => cfg.enabled.includes(r));
  const healthy = order.filter((r) => (downUntil.get(`${host}|${r}`) ?? 0) <= now);
  // Everything marked down: try them all anyway rather than fail outright.
  return healthy.length ? healthy : order;
}

function markDown(host, region, cfg) {
  downUntil.set(`${host}|${region}`, Date.now() + cfg.downTtlMs);
}

function shouldFailOver(method, replayable, status) {
  if (status === 503) return replayable;
  if (status === 502 || status === 504) return IDEMPOTENT.has(method);
  return false;
}

async function bodyFor(request) {
  if (request.method === "GET" || request.method === "HEAD" || request.body === null) {
    return { body: null, replayable: true };
  }
  const len = Number(request.headers.get("content-length"));
  if (Number.isFinite(len) && len > 0 && len <= MAX_REPLAY_BYTES) {
    return { body: await request.arrayBuffer(), replayable: true };
  }
  return { body: request.body, replayable: false }; // large / chunked: stream once
}

function withRegion(response, region, request, cfg) {
  const out = new Response(response.body, response);
  out.headers.set(REGION_HEADER, region);
  if (readCookie(request.headers.get("cookie"), cfg.cookieName) !== region) {
    const domain = cfg.cookieDomain ? `; Domain=${cfg.cookieDomain}` : "";
    out.headers.append(
      "set-cookie",
      `${cfg.cookieName}=${region}; Path=/${domain}; Max-Age=${cfg.affinityTtl}; Secure; HttpOnly; SameSite=Lax`,
    );
  }
  return out;
}

export async function handle(request, env, fetchImpl = fetch) {
  const cfg = config(env);
  const host = new URL(request.url).hostname;
  const regions = regionOrder(request, cfg);
  const websocket = (request.headers.get("upgrade") ?? "").toLowerCase() === "websocket";
  const { body, replayable } = websocket ? { body: null, replayable: false } : await bodyFor(request);

  let lastError;
  for (let i = 0; i < regions.length; i++) {
    const region = regions[i];
    const last = i === regions.length - 1;
    const headers = new Headers(request.headers);
    headers.set(REGION_HEADER, region);
    const upstream = new Request(request.url, {
      method: request.method,
      headers,
      body,
      redirect: "manual",
      ...(replayable ? {} : { duplex: "half" }), // streamed body (needed by the fetch spec; ignored by Workers)
    });

    let response;
    try {
      response = await fetchImpl(upstream, {
        cf: { resolveOverride: cfg.originTemplate.replace("{region}", region) },
      });
    } catch (err) {
      lastError = err;
      markDown(host, region, cfg);
      if (!last && replayable && IDEMPOTENT.has(request.method)) continue;
      break;
    }

    if (websocket) return response; // 101: pass through untouched
    if (!last && shouldFailOver(request.method, replayable, response.status)) {
      markDown(host, region, cfg);
      await response.body?.cancel();
      continue;
    }
    return withRegion(response, region, request, cfg);
  }

  console.error(`edge-router: no region answered ${request.method} ${host}: ${lastError}`);
  return new Response("Service temporarily unavailable", {
    status: 503,
    headers: { "retry-after": "5", "content-type": "text/plain" },
  });
}

export default {
  fetch(request, env) {
    return handle(request, env);
  },
};

// for tests
export function _resetHealth() {
  downUntil.clear();
}
