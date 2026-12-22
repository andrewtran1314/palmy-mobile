// @ts-nocheck — node:sqlite + openssl fixtures; loose typing like the others.
import { describe, it, expect, vi } from "vitest";
import { createHandler } from "../src/index";
import { InMemoryUsageCounter } from "../src/rateLimit";
import { fakeD1 } from "./fakeD1";
import { planRefresh, revenuecatWebhook } from "../src/plan";
import { mergeDeviceUsage, weekInfo, PLAN_LIMITS, readUsage } from "../src/usage";
import { sha256Hex } from "../src/userSync";

const TZ = { "X-Time-Zone": "Asia/Ho_Chi_Minh" };
const NOW = () => new Date("2026-12-07T10:00:00+07:00"); // Mon, HCMC
const WK = weekInfo(NOW(), "Asia/Ho_Chi_Minh").week;

function post(path: string, body: unknown, headers: Record<string, string> = {}) {
  return new Request(`https://x${path}`, {
    method: "POST",
    headers: { "X-Device-Token": "dev1", ...headers },
    body: JSON.stringify(body),
  });
}
function get(path: string, headers: Record<string, string> = {}) {
  return new Request(`https://x${path}`, {
    method: "GET",
    headers: { "X-Device-Token": "dev1", ...headers },
  });
}

function llmFetch() {
  return vi.fn(async () =>
    new Response(JSON.stringify({
      choices: [{ message: { content: JSON.stringify({
        schemaVersion: 1, kind: "note", title: "t", summary: "s",
        language: "en", fields: [],
      }) } }],
    }), { status: 200, headers: { "content-type": "application/json" } }));
}

function handler(env: any, fetch = llmFetch(), now = NOW) {
  return createHandler({ fetch: fetch as any, counter: new InMemoryUsageCounter(), now, env });
}

function envWithDb() {
  return { APP_ATTEST_MODE: "off", LLM_PROVIDER: "deepseek", LLM_API_KEY: "k",
           SONIOX_API_KEY: "sk", DB: fakeD1() } as any;
}

const sonioxFetch = () => vi.fn(async (url: string) =>
  new Response(JSON.stringify({ api_key: "tmp", expires_at: "x" }), { status: 200 }));

// ---------- week keys ----------

describe("weekInfo — ISO week of the local Monday boundary", () => {
  it("Sunday 23:59 and Monday 00:01 in Asia/Ho_Chi_Minh land in different weeks", () => {
    // 2026-12-07 is a Monday. Sunday night still belongs to the prior week.
    const sun = weekInfo(new Date("2026-12-06T23:59:00+07:00"), "Asia/Ho_Chi_Minh");
    const mon = weekInfo(new Date("2026-12-07T00:01:00+07:00"), "Asia/Ho_Chi_Minh");
    expect(sun.week).not.toBe(mon.week);
    expect(mon.week).toBe("2026-W50");
    expect(mon.start).toBe("2026-12-06T17:00:00.000Z"); // Mon 00:00 +07
    expect(mon.resetsAt).toBe("2026-12-13T17:00:00.000Z");
  });

  it("a UTC instant near the boundary differs by zone", () => {
    // Sun 17:30 UTC = Mon 00:30 in +07 → new week in HCMC, old week in UTC.
    const t = new Date("2026-12-06T17:30:00Z");
    expect(weekInfo(t, "Asia/Ho_Chi_Minh").week).toBe("2026-W50");
    expect(weekInfo(t, "UTC").week).toBe("2026-W49");
  });

  it("invalid zones fall back to UTC", () => {
    const t = new Date("2026-12-06T17:30:00Z");
    expect(weekInfo(t, "Mars/Olympus").week).toBe("2026-W49");
  });
});

// ---------- counting rules ----------

describe("counting rules per endpoint/purpose", () => {
  it("extract counts 1 ai; purpose backfill is free", async () => {
    const env = envWithDb();
    const h = handler(env);
    let res = await h.fetch(post("/v1/extract", { text: "hi" }, TZ));
    expect(res.status).toBe(200);
    let row = await readUsage(env, "device:dev1", WK);
    expect(row.ai).toBe(1);
    res = await h.fetch(post("/v1/extract", { text: "hi", purpose: "backfill" }, TZ));
    expect(res.status).toBe(200);
    row = await readUsage(env, "device:dev1", WK);
    expect(row.ai).toBe(1);
  });

  it("embed purpose query counts, index is free", async () => {
    const env = envWithDb();
    // embed hits Workers AI — stub via env.AI missing → embed_not_configured,
    // but counting happens first, so the row still increments.
    const h = handler(env);
    await h.fetch(post("/v1/embed", { texts: ["a"], purpose: "query" }, TZ));
    await h.fetch(post("/v1/embed", { texts: ["a"], purpose: "index" }, TZ));
    const row = await readUsage(env, "device:dev1", WK);
    expect(row.ai).toBe(1);
  });

  it("parse mode query counts, reminder is free", async () => {
    const env = envWithDb();
    const f = llmFetch();
    const h = handler(env, f);
    await h.fetch(post("/v1/parse", { text: "bills", mode: "query" }, TZ));
    await h.fetch(post("/v1/parse", { text: "tomorrow", mode: "reminder" }, TZ));
    const row = await readUsage(env, "device:dev1", WK);
    expect(row.ai).toBe(1);
  });
});

describe("402 at the limit", () => {
  it("returns the AI quota error before parsing an Ask query", async () => {
    const env = envWithDb();
    await env.DB.prepare(
      "INSERT INTO usage (subject, week, ai, updated_at) VALUES (?, ?, ?, ?)")
      .bind("device:dev1", WK, PLAN_LIMITS.free.ai, Date.now()).run();
    const fetch = llmFetch();
    const res = await handler(env, fetch).fetch(
      post("/v1/parse", { text: "coffee", mode: "query" }, TZ));
    expect(res.status).toBe(402);
    expect(await res.json()).toMatchObject({ error: "quota_exceeded", kind: "ai" });
    expect(fetch).not.toHaveBeenCalled();
  });

  it("returns quota_exceeded with kind + resetsAt once past the free cap", async () => {
    const env = envWithDb();
    const week = WK;
    await env.DB.prepare(
      "INSERT INTO usage (subject, week, ai, updated_at) VALUES (?, ?, ?, ?)")
      .bind("device:dev1", week, PLAN_LIMITS.free.ai, Date.now()).run();
    const h = handler(env);
    const res = await h.fetch(post("/v1/extract", { text: "hi" }, TZ));
    expect(res.status).toBe(402);
    const json = await res.json() as any;
    expect(json.error).toBe("quota_exceeded");
    expect(json.kind).toBe("ai");
    expect(json.resetsAt).toBe("2026-12-13T17:00:00.000Z");
  });

  it("a rejected request doesn't count — the meter never passes the limit", async () => {
    const env = envWithDb();
    await env.DB.prepare(
      "INSERT INTO usage (subject, week, ai, updated_at) VALUES (?, ?, ?, ?)")
      .bind("device:dev1", WK, PLAN_LIMITS.free.ai, Date.now()).run();
    const h = handler(env);
    for (let i = 0; i < 3; i++) {
      expect((await h.fetch(post("/v1/extract", { text: "hi" }, TZ))).status).toBe(402);
    }
    expect((await readUsage(env, "device:dev1", WK)).ai).toBe(PLAN_LIMITS.free.ai);
  });

  it("a failed model call gives the use back", async () => {
    const env = envWithDb();
    const failing = vi.fn(async () => new Response("boom", { status: 500 }));
    const res = await handler(env, failing).fetch(post("/v1/extract", { text: "hi" }, TZ));
    expect(res.status).toBe(502);
    expect((await readUsage(env, "device:dev1", WK)).ai).toBe(0);
  });

  it("stt-token is refused at the voice limit", async () => {
    const env = envWithDb();
    const week = WK;
    await env.DB.prepare(
      "INSERT INTO usage (subject, week, voice_words, voice_seconds, updated_at) VALUES (?, ?, ?, ?, ?)")
      .bind("device:dev1", week, PLAN_LIMITS.free.voiceWords, 0, Date.now()).run();
    const h = handler(env, sonioxFetch() as any);
    const res = await h.fetch(post("/v1/stt-token", {}, TZ));
    expect(res.status).toBe(402);
    expect((await res.json() as any).kind).toBe("voice");
  });
});

// ---------- usage endpoints ----------

describe("GET /v1/usage + POST /v1/usage/voice", () => {
  it("counts streamed silence (positive seconds with zero recognized words)", async () => {
    const env = envWithDb();
    const h = handler(env);
    const result = await h.fetch(post("/v1/usage/voice", { words: 0, seconds: 17 }, TZ));
    expect(result.status).toBe(200);
    expect(await result.json()).toMatchObject({ voice: { words: 0, seconds: 17 } });
    expect(await readUsage(env, "device:dev1", WK)).toMatchObject({ voice_words: 0, voice_seconds: 17 });
  });
  it("reports plan, week window and both meters", async () => {
    const env = envWithDb();
    const h = handler(env);
    const res = await h.fetch(get("/v1/usage", TZ));
    expect(res.status).toBe(200);
    const json = await res.json() as any;
    expect(json.plan).toBe("free");
    expect(json.ai.limit).toBe(50);
    expect(json.voice.wordLimit).toBe(1500);
    expect(json.week.resetsAt).toBeDefined();
  });

  it("voice clamps per call and counts words+seconds", async () => {
    const env = envWithDb();
    const h = handler(env);
    let res = await h.fetch(post("/v1/usage/voice", { words: 300, seconds: 120 }, TZ));
    expect(res.status).toBe(200);
    let json = await res.json() as any;
    expect(json.voice.words).toBe(300);
    expect(json.voice.seconds).toBe(120);
    // Clamp keeps it under the per-call cap — and the call can still 402.
    res = await h.fetch(post("/v1/usage/voice", { words: 99999, seconds: 99999 }, TZ));
    expect(res.status).toBe(402);
    const row = await readUsage(env, "device:dev1",
      WK);
    expect(row.voice_words).toBe(2300); // 300 + clamp(99999 → 2000)
    expect(row.voice_seconds).toBe(720);
  });
});

it("passes only bounded photo address context to the Ask parser", async () => {
  const model = vi.fn(async (_url, init) => {
    const messages = JSON.parse(init.body).messages;
    const context = JSON.parse(messages[1].content);
    expect(context.photoLocations).toEqual(["Hải Châu, Đà Nẵng", "b".repeat(240), "c", "d", "e"]);
    return Response.json({ choices: [{ message: { content: JSON.stringify({
      keywords: "", kind: "receipt", dateFrom: null, dateTo: null,
      fieldEquals: {}, photoLocation: "Đà Nẵng", offTopic: false,
    }) } }] });
  });
  const h = handler(envWithDb(), model);
  const res = await h.fetch(post("/v1/parse", { mode: "query", text: "Receipts taken in Da Nang",
    photoLocations: [" Hải Châu, Đà Nẵng ", 123, "", "b".repeat(260), "c", "d", "e", "f"] }, TZ));
  expect(res.status).toBe(200);
  expect(await res.json()).toMatchObject({ photoLocation: "Đà Nẵng" });
  expect(model).toHaveBeenCalledTimes(1);
});

// ---------- device → user merge ----------

describe("mergeDeviceUsage", () => {
  it("adds the device row onto the user subject and deletes it", async () => {
    const env = envWithDb();
    const week = WK;
    await env.DB.prepare(
      "INSERT INTO usage (subject, week, ai, voice_words, updated_at) VALUES (?, ?, ?, ?, ?)")
      .bind("device:dev1", week, 7, 100, Date.now()).run();
    await mergeDeviceUsage(env, "dev1", "u1", "Asia/Ho_Chi_Minh", NOW);
    const dev = await readUsage(env, "device:dev1", week);
    const usr = await readUsage(env, "user:u1", week);
    expect(dev.ai).toBe(0);
    expect(usr.ai).toBe(7);
    expect(usr.voice_words).toBe(100);
  });
});

// ---------- plan verify (JWS) ----------

function b64url(b: Uint8Array | string): string {
  const bytes = typeof b === "string" ? new TextEncoder().encode(b) : b;
  let s = "";
  for (const c of bytes) s += String.fromCharCode(c);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

async function seedUserSession(env: any): Promise<string> {
  await env.DB.prepare("INSERT INTO users (id, email, created_at) VALUES (?, ?, ?)")
    .bind("u1", "a@b.c", Date.now()).run();
  const token = "sess-token-1";
  await env.DB.prepare(
    "INSERT INTO sessions (token_hash, user_id, created_at, expires_at) VALUES (?, ?, ?, ?)")
    .bind(await sha256Hex(token), "u1", Date.now(), Date.now() + 3600_000).run();
  return token;
}

function authed(path: string, body: unknown, token: string) {
  return new Request(`https://x${path}`, {
    method: "POST",
    headers: { Authorization: `Bearer ${token}` },
    body: JSON.stringify(body),
  });
}

describe("POST /v1/revenuecat/webhook", () => {
  const SECRET = "whsec-1";
  function hook(body: unknown, auth: string | null = SECRET) {
    return new Request("https://x/v1/revenuecat/webhook", {
      method: "POST",
      headers: auth ? { Authorization: auth } : {},
      body: JSON.stringify(body),
    });
  }
  const evt = (extra: Record<string, unknown> = {}) => ({
    event: {
      id: "ev-1", type: "INITIAL_PURCHASE", app_user_id: "u1",
      product_id: "palmy.pro.monthly",
      expiration_at_ms: Date.now() + 30 * 86400000, ...extra,
    },
  });
  function envRc() {
    const env = envWithDb();
    env.RC_WEBHOOK_SECRET = SECRET;
    return env;
  }

  it("rejects bad and missing auth", async () => {
    const env = envRc();
    expect((await revenuecatWebhook(hook(evt(), "wrong"), env)).status).toBe(401);
    expect((await revenuecatWebhook(hook(evt(), ""), env)).status).toBe(401);
    expect((await revenuecatWebhook(hook(evt(), null), env)).status).toBe(401);
  });

  it("503 without the configured secret", async () => {
    const res = await revenuecatWebhook(hook(evt()), envWithDb());
    expect(res.status).toBe(503);
  });

  it("INITIAL_PURCHASE grants pro until expiration", async () => {
    const env = envRc();
    const res = await revenuecatWebhook(hook(evt()), env);
    expect(res.status).toBe(200);
    const row = await env.DB.prepare("SELECT tier, expires_at, environment FROM plans WHERE user_id='u1'").first();
    expect(row.tier).toBe("pro");
    expect(row.environment).toBe("revenuecat");
    expect(row.expires_at).toBeGreaterThan(Date.now());
  });

  it("CANCELLATION keeps pro while expiration is in the future; EXPIRATION ends it", async () => {
    const env = envRc();
    await revenuecatWebhook(hook(evt()), env);
    await revenuecatWebhook(
      hook(evt({ id: "ev-2", type: "CANCELLATION" })), env);
    let row = await env.DB.prepare("SELECT expires_at FROM plans WHERE user_id='u1'").first();
    expect(row.expires_at).toBeGreaterThan(Date.now());
    await revenuecatWebhook(
      hook(evt({ id: "ev-3", type: "EXPIRATION", expiration_at_ms: Date.now() - 1000 })), env);
    row = await env.DB.prepare("SELECT expires_at FROM plans WHERE user_id='u1'").first();
    expect(row.expires_at).toBeLessThanOrEqual(Date.now());
    const token = await seedUserSession(env);
    const usage = await handler(env).fetch(get("/v1/usage", { Authorization: `Bearer ${token}` }));
    expect((await usage.json() as any).plan).toBe("free");
  });

  it("BILLING_ISSUE with a past expiration does not extend pro", async () => {
    const env = envRc();
    await revenuecatWebhook(
      hook(evt({ type: "BILLING_ISSUE", expiration_at_ms: Date.now() - 1000 })), env);
    const row = await env.DB.prepare("SELECT tier FROM plans WHERE user_id='u1'").first();
    expect(row).toBeNull();
  });

  it("is idempotent by event id", async () => {
    const env = envRc();
    await revenuecatWebhook(hook(evt()), env);
    const res = await revenuecatWebhook(hook(evt()), env);
    expect((await res.json() as any).duplicate).toBe(true);
    const rows = await env.DB.prepare("SELECT COUNT(*) c FROM rc_events").first();
    expect(rows.c).toBe(1);
  });

  it("ignores $RCAnonymousID app_user_ids", async () => {
    const env = envRc();
    const res = await revenuecatWebhook(
      hook(evt({ app_user_id: "$RCAnonymousID:abc" })), env);
    expect((await res.json() as any).ignored).toBe(true);
    const row = await env.DB.prepare("SELECT COUNT(*) c FROM plans").first();
    expect(row.c).toBe(0);
  });
});

describe("POST /v1/plan/refresh", () => {
  it("parses the pro entitlement and always refetches (post-purchase)", async () => {
    const env = envWithDb();
    env.RC_SECRET_KEY = "sk_test";
    const token = await seedUserSession(env);
    const expires = new Date(Date.now() + 30 * 86400000).toISOString();
    const f = vi.fn(async () => new Response(JSON.stringify({
      subscriber: { entitlements: { pro: { expires_date: expires } } },
    }), { status: 200 }));
    let res = await planRefresh(authed("/v1/plan/refresh", {}, token), env, f);
    expect((await res.json() as any).plan).toBe("pro");
    // Explicit refresh is not cached: a purchase must not be masked by a
    // stale pre-purchase row.
    res = await planRefresh(authed("/v1/plan/refresh", {}, token), env, f);
    expect(f).toHaveBeenCalledTimes(2);
  });

  it("null expires_date = non-expiring → pro", async () => {
    const env = envWithDb();
    env.RC_SECRET_KEY = "sk_test";
    const token = await seedUserSession(env);
    const f = vi.fn(async () => new Response(JSON.stringify({
      subscriber: { entitlements: { pro: { expires_date: null } } },
    }), { status: 200 }));
    const res = await planRefresh(authed("/v1/plan/refresh", {}, token), env, f);
    expect((await res.json() as any).plan).toBe("pro");
    const row = await env.DB.prepare("SELECT expires_at FROM plans").first();
    expect(row.expires_at).toBeGreaterThan(Date.now());
  });

  it("no entitlement → free; no secret → still works", async () => {
    const env = envWithDb();
    env.RC_SECRET_KEY = "sk_test";
    const token = await seedUserSession(env);
    const f = vi.fn(async () => new Response(JSON.stringify({ subscriber: { entitlements: {} } }), { status: 200 }));
    const res = await planRefresh(authed("/v1/plan/refresh", {}, token), env, f);
    expect((await res.json() as any).plan).toBe("free");
    const env2 = envWithDb(); // no secret at all
    const token2 = await seedUserSession(env2);
    const res2 = await planRefresh(authed("/v1/plan/refresh", {}, token2), env2, vi.fn());
    expect((await res2.json() as any).plan).toBe("free");
  });

  it("requires a session", async () => {
    const res = await planRefresh(post("/v1/plan/refresh", {}), envWithDb());
    expect(res.status).toBe(401);
  });
});
