// Preprod edge router. One Worker for both public hostnames:
//   app-test.xelta.ai -> frontend
//   api-test.xelta.ai -> Kong (never the backend directly)
// It sends each request to the region nearest to the visitor. It does not read
// tokens: Kong decides whether a request must be forwarded to the user's home region.

const APP_HOST = "app-test.xelta.ai";
const API_HOST = "api-test.xelta.ai";

// Proxied CNAME records in the same Cloudflare zone, one per region's ALB.
const ORIGINS = {
  in: "origin-in-test.xelta.ai",
  eu: "origin-eu-test.xelta.ai",
  us: "origin-us-test.xelta.ai",
};

// Where the frontend goes when a region is down, in order.
const FALLBACK = { in: ["eu", "us"], eu: ["us", "in"], us: ["eu", "in"] };

// Test only: "x-test-region: in|eu|us" picks the region. Set to false for real users.
const ALLOW_TEST_REGION = true;

const REGION_DOWN = new Set([502, 503, 504, 520, 521, 522, 523, 524, 525, 526, 530]);

export function nearestRegion(cf = {}) {
  if (cf.isEUCountry === "1") return "eu"; // before continent: some EU countries lie outside Europe
  switch (cf.continent) {
    case "EU":
      return "eu";
    case "NA":
    case "SA":
      return "us";
    default: // Asia, Africa, Oceania, unknown
      return "in";
  }
}

function pickRegion(request) {
  const forced = request.headers.get("x-test-region");
  if (ALLOW_TEST_REGION && forced && Object.hasOwn(ORIGINS, forced)) return forced;
  return nearestRegion(request.cf);
}

// The URL, and with it the Host header and TLS name, stays the public hostname,
// because the ALB routes on it. Only the address that is connected to changes.
function send(request, region) {
  const headers = new Headers(request.headers);
  headers.delete("x-test-region");
  return fetch(new Request(request, { headers, redirect: "manual" }), {
    cf: { resolveOverride: ORIGINS[region] },
  });
}

function tag(response, region) {
  if (response.status === 101) return response; // WebSocket: pass through untouched
  const out = new Response(response.body, response);
  out.headers.set("x-edge-region", region);
  return out;
}

export default {
  async fetch(request) {
    const { hostname } = new URL(request.url);
    if (hostname !== APP_HOST && hostname !== API_HOST) return new Response("Not found", { status: 404 });

    const region = pickRegion(request);

    // The API never moves to another region by itself: a retried write could run
    // twice. Kong answers 503 itself when it cannot reach a user's home region.
    const canRetry = hostname === APP_HOST && (request.method === "GET" || request.method === "HEAD");
    if (!canRetry) return tag(await send(request, region), region);

    let last;
    for (const r of [region, ...FALLBACK[region]]) {
      try {
        const response = await send(request, r);
        if (!REGION_DOWN.has(response.status)) return tag(response, r);
        await last?.response.body?.cancel();
        last = { response, r };
      } catch (error) {
        console.error(`region ${r} failed: ${error}`);
      }
    }
    return last ? tag(last.response, last.r) : new Response("All regions are unavailable", { status: 503 });
  },
};
