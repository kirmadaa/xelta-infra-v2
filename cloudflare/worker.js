// Cloudflare Worker for test.xelta.ai/* and testapi.xelta.ai/*
// Only picks the region (nearest, sticky, failover). Kong in that region does the
// service routing by host/path (gateway_routes in envs/prod/terraform.tfvars).
const ORIGIN = { aps1: "origin-aps1.xelta.ai", euw3: "origin-euw3.xelta.ai", use1: "origin-use1.xelta.ai" };
const ORDER = { aps1: ["aps1", "euw3", "use1"], euw3: ["euw3", "aps1", "use1"], use1: ["use1", "euw3", "aps1"] };
const GEO = { EU: "euw3", AF: "euw3", NA: "use1", SA: "use1" }; // everything else -> Mumbai

export default {
  async fetch(req) {
    // Sticky: jobs live in one region's Valkey, so keep a visitor where they started.
    const sticky = /(?:^|;\s*)xelta_region=(aps1|euw3|use1)/.exec(req.headers.get("cookie") || "")?.[1];
    const order = ORDER[sticky || GEO[req.cf?.continent] || "aps1"];
    // Only reads are retried in another region; writes go to one region once.
    const tries = ["GET", "HEAD", "OPTIONS"].includes(req.method) ? order : [order[0]];

    for (const [i, region] of tries.entries()) {
      const last = i === tries.length - 1;
      try {
        const res = await fetch(req, { cf: { resolveOverride: ORIGIN[region] } });
        if (!last && res.status >= 502 && res.status <= 504) continue; // region down: next
        if (res.status === 101) return res; // WebSocket
        const out = new Response(res.body, res);
        out.headers.set("x-xelta-region", region);
        if (sticky !== region) {
          out.headers.append("set-cookie", `xelta_region=${region}; Domain=xelta.ai; Path=/; Max-Age=21600; Secure; HttpOnly; SameSite=Lax`);
        }
        return out;
      } catch {
        if (last) break;
      }
    }
    return new Response("Service unavailable", { status: 503, headers: { "retry-after": "5" } });
  },
};
