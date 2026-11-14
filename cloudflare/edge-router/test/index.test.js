// node --test cloudflare/edge-router/test
import assert from "node:assert/strict";
import { beforeEach, test } from "node:test";
import { _resetHealth, geoRegion, handle, readCookie } from "../src/index.js";

const ENV = { COOKIE_NAME: "xr", COOKIE_DOMAIN: "xelta.ai", ORIGIN_TEMPLATE: "origin-{region}.xelta.ai" };

function req(url, { continent, method = "GET", headers = {}, body } = {}) {
  const r = new Request(url, { method, headers, body });
  Object.defineProperty(r, "cf", { value: continent ? { continent } : undefined });
  return r;
}

// Fake fetch: answers by region from a table; records every call.
function upstream(table) {
  const calls = [];
  const f = async (request, init) => {
    const region = init.cf.resolveOverride.match(/origin-(\w+)\./)[1];
    calls.push({ region, method: request.method, url: request.url, header: request.headers.get("x-xelta-region"), body: request.body ? await request.text() : null });
    const v = table[region] ?? 200;
    if (v instanceof Error) throw v;
    return new Response(`from ${region}`, { status: v });
  };
  f.calls = calls;
  return f;
}

beforeEach(() => _resetHealth());

test("geo mapping", () => {
  assert.equal(geoRegion({ continent: "EU" }), "euw3");
  assert.equal(geoRegion({ continent: "AF" }), "euw3");
  assert.equal(geoRegion({ continent: "NA" }), "use1");
  assert.equal(geoRegion({ continent: "SA" }), "use1");
  assert.equal(geoRegion({ continent: "AS" }), "aps1");
  assert.equal(geoRegion({ continent: "OC" }), "aps1");
  assert.equal(geoRegion(undefined), "aps1");
});

test("cookie parsing", () => {
  assert.equal(readCookie("a=1; xr=euw3; b=2", "xr"), "euw3");
  assert.equal(readCookie("a=1", "xr"), null);
  assert.equal(readCookie(null, "xr"), null);
});

test("routes by continent, keeps Host/URL, tags region, sets affinity cookie", async () => {
  const f = upstream({});
  const res = await handle(req("https://testapi.xelta.ai/api/x?y=1", { continent: "EU" }), ENV, f);
  assert.equal(res.status, 200);
  assert.equal(await res.text(), "from euw3");
  assert.equal(f.calls[0].url, "https://testapi.xelta.ai/api/x?y=1");
  assert.equal(f.calls[0].header, "euw3");
  assert.equal(res.headers.get("x-xelta-region"), "euw3");
  assert.match(res.headers.get("set-cookie"), /^xr=euw3; Path=\/; Domain=xelta\.ai; Max-Age=\d+; Secure; HttpOnly; SameSite=Lax$/);
});

test("affinity cookie beats geo; no new cookie when unchanged", async () => {
  const f = upstream({});
  const res = await handle(req("https://test.xelta.ai/", { continent: "EU", headers: { cookie: "xr=use1" } }), ENV, f);
  assert.equal(f.calls[0].region, "use1");
  assert.equal(res.headers.get("set-cookie"), null);
});

test("unknown cookie value falls back to geo", async () => {
  const f = upstream({});
  await handle(req("https://test.xelta.ai/", { continent: "NA", headers: { cookie: "xr=nope" } }), ENV, f);
  assert.equal(f.calls[0].region, "use1");
});

test("GET fails over on 503 and 502, re-pins cookie to the serving region", async () => {
  const f = upstream({ euw3: 503, aps1: 502 });
  const res = await handle(req("https://testapi.xelta.ai/health", { continent: "EU" }), ENV, f);
  assert.deepEqual(f.calls.map((c) => c.region), ["euw3", "aps1", "use1"]);
  assert.equal(await res.text(), "from use1");
  assert.match(res.headers.get("set-cookie"), /^xr=use1;/);
});

test("a failed region is skipped on the next request (same host only)", async () => {
  const f = upstream({ euw3: 503 });
  await handle(req("https://testapi.xelta.ai/health", { continent: "EU" }), ENV, f);
  const f2 = upstream({});
  await handle(req("https://testapi.xelta.ai/health", { continent: "EU" }), ENV, f2);
  assert.equal(f2.calls[0].region, "aps1");
  const f3 = upstream({});
  await handle(req("https://test.xelta.ai/", { continent: "EU" }), ENV, f3);
  assert.equal(f3.calls[0].region, "euw3");
});

test("GET fails over on connection error", async () => {
  const f = upstream({ aps1: new Error("connect failed") });
  const res = await handle(req("https://test.xelta.ai/", { continent: "AS" }), ENV, f);
  assert.equal(await res.text(), "from euw3");
});

test("POST is NOT retried on 502 (may have reached the app)", async () => {
  const f = upstream({ aps1: 502 });
  const res = await handle(
    req("https://testapi.xelta.ai/api/gen", { continent: "AS", method: "POST", body: "{}", headers: { "content-length": "2" } }),
    ENV,
    f,
  );
  assert.equal(res.status, 502);
  assert.equal(f.calls.length, 1);
});

test("small POST is retried on 503 with the same body", async () => {
  const f = upstream({ aps1: 503 });
  const res = await handle(
    req("https://testapi.xelta.ai/api/gen", { continent: "AS", method: "POST", body: '{"a":1}', headers: { "content-length": "7" } }),
    ENV,
    f,
  );
  assert.equal(await res.text(), "from euw3");
  assert.deepEqual(f.calls.map((c) => c.body), ['{"a":1}', '{"a":1}']);
});

test("POST without content-length (streamed) is sent once", async () => {
  const f = upstream({ aps1: 503 });
  const res = await handle(req("https://testapi.xelta.ai/api/up", { continent: "AS", method: "POST", body: "xyz" }), ENV, f);
  assert.equal(res.status, 503);
  assert.equal(f.calls.length, 1);
});

test("404 / 500 are returned as is (no failover)", async () => {
  for (const status of [404, 500]) {
    _resetHealth();
    const f = upstream({ aps1: status });
    const res = await handle(req("https://test.xelta.ai/x", { continent: "AS" }), ENV, f);
    assert.equal(res.status, status);
    assert.equal(f.calls.length, 1);
  }
});

test("REGIONS env removes a region from rotation", async () => {
  const f = upstream({});
  await handle(req("https://test.xelta.ai/", { continent: "EU" }), { ...ENV, REGIONS: "aps1,use1" }, f);
  assert.equal(f.calls[0].region, "aps1");
});

test("all regions down: 503 from the edge", async () => {
  const f = upstream({ aps1: new Error("x"), euw3: new Error("x"), use1: new Error("x") });
  const res = await handle(req("https://test.xelta.ai/", { continent: "AS" }), ENV, f);
  assert.equal(res.status, 503);
  assert.equal(res.headers.get("retry-after"), "5");
});
