// node --test cloudflare/preprod-router/worker.test.mjs
import test from "node:test";
import assert from "node:assert/strict";
import worker, { nearestRegion } from "./worker.js";

const APP = "https://app-test.xelta.ai", API = "https://api-test.xelta.ai";
let calls, down;
globalThis.fetch = async (request, init) => {
  const region = init.cf.resolveOverride.match(/^origin-(..)-test\.xelta\.ai$/)[1];
  calls.push({ region, url: request.url, headers: request.headers, redirect: request.redirect, body: await request.text() });
  if (down[region] === "throw") throw new Error("connect");
  return new Response(region, { status: down[region] ?? 200 });
};
async function run(url, { cf, down: d = {}, ...init } = {}) {
  calls = []; down = d;
  const request = new Request(url, init);
  Object.defineProperty(request, "cf", { value: cf });
  const response = await worker.fetch(request);
  return { status: response.status, region: response.headers.get("x-edge-region"), tried: calls.map((c) => c.region) };
}
const EU = { continent: "EU" }, IN = { continent: "AS" }, US = { continent: "NA" };

test("nearest region", () => {
  assert.equal(nearestRegion(IN), "in");
  assert.equal(nearestRegion(EU), "eu");
  assert.equal(nearestRegion(US), "us");
  assert.equal(nearestRegion({ continent: "AF" }), "in");
  assert.equal(nearestRegion({ continent: "AS", isEUCountry: "1" }), "eu");
  assert.equal(nearestRegion(undefined), "in");
});
test("keeps hostname, path, body and token", async () => {
  await run(API + "/v1/x?a=1", { cf: IN, method: "POST", body: "hello", headers: { authorization: "Bearer xs_eu_1" } });
  assert.equal(calls[0].url, API + "/v1/x?a=1");
  assert.equal(calls[0].body, "hello");
  assert.equal(calls[0].redirect, "manual");
  assert.equal(calls[0].headers.get("authorization"), "Bearer xs_eu_1");
  assert.equal(calls[0].region, "in"); // an EU user in India: Kong forwards, not the Worker
});
test("test header picks the region and is not passed on", async () => {
  assert.equal((await run(API, { cf: IN, headers: { "x-test-region": "eu" } })).region, "eu");
  assert.equal(calls[0].headers.has("x-test-region"), false);
  assert.equal((await run(API, { cf: IN, headers: { "x-test-region": "constructor" } })).region, "in");
});
test("frontend fails over", async () => {
  assert.deepEqual(await run(APP, { cf: EU, down: { eu: 503 } }), { status: 200, region: "us", tried: ["eu", "us"] });
  assert.deepEqual(await run(APP, { cf: EU, down: { eu: "throw", us: 522 } }), { status: 200, region: "in", tried: ["eu", "us", "in"] });
  assert.equal((await run(APP, { cf: EU, down: { eu: 503, us: 503, in: 503 } })).status, 503);
  assert.equal((await run(APP, { cf: EU, down: { eu: "throw", us: "throw", in: "throw" } })).status, 503);
  assert.deepEqual((await run(APP, { cf: EU, down: { eu: 404 } })).tried, ["eu"]);
});
test("API and writes never change region", async () => {
  assert.deepEqual((await run(API, { cf: EU, down: { eu: 503 } })).tried, ["eu"]);
  assert.deepEqual((await run(APP, { cf: EU, method: "POST", body: "x", down: { eu: 503 } })).tried, ["eu"]);
});
test("other hostnames are refused", async () => {
  assert.equal((await run("https://app.xelta.ai/", { cf: IN })).status, 404);
  assert.equal(calls.length, 0);
});
