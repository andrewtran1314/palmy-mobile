// @ts-nocheck — node:sqlite fixtures; loose typing like the others.
import { describe, it, expect, vi } from "vitest";
import { createHandler } from "../src/index";
import { InMemoryUsageCounter } from "../src/rateLimit";
import { fakeD1 } from "./fakeD1";
import { sha256Hex } from "../src/userSync";
import { PLAN_LIMITS, REFERRAL_BONUS } from "../src/usage";

const NOW = () => new Date("2026-12-07T10:00:00+07:00");

function envWithDb() {
  return { APP_ATTEST_MODE: "off", LLM_PROVIDER: "deepseek", LLM_API_KEY: "k",
           SONIOX_API_KEY: "sk", DB: fakeD1() } as any;
}

function handler(env: any) {
  return createHandler({ fetch: vi.fn() as any, counter: new InMemoryUsageCounter(), now: NOW, env });
}

async function makeUser(env: any, id: string): Promise<string> {
  await env.DB
    .prepare("INSERT INTO users (id, email, name, created_at, email_verified) VALUES (?, ?, 'T', 1, 1)")
    .bind(id, `${id}@x.co`).run();
  const token = `tok-${id}`;
  await env.DB
    .prepare("INSERT INTO sessions (token_hash, user_id, device_id, created_at, expires_at) VALUES (?, ?, NULL, 1, ?)")
    .bind(await sha256Hex(token), id, Date.now() + 3_600_000).run();
  return token;
}

const auth = (t: string) => ({ Authorization: `Bearer ${t}` });
const getRef = (t: string) =>
  new Request("https://x/v1/referral", { method: "GET", headers: auth(t) });
const redeem = (t: string, code: unknown) =>
  new Request("https://x/v1/referral/redeem", {
    method: "POST",
    headers: { ...auth(t), "Content-Type": "application/json" },
    body: JSON.stringify(code === undefined ? {} : { code }),
  });
const usage = (t: string) =>
  new Request("https://x/v1/usage", { headers: { ...auth(t), "X-Time-Zone": "UTC" } });

describe("referral", () => {
  it("issues a stable code and reports zero bonus until someone joins", async () => {
    const env = envWithDb();
    const h = handler(env);
    const t1 = await makeUser(env, "u1");
    const r1 = await (await h.fetch(getRef(t1))).json();
    expect(r1.code).toMatch(/^[A-Z2-9]{8}$/);
    expect(r1.joined).toBe(0);
    expect(r1.bonus.ai).toBe(0);
    const r2 = await (await h.fetch(getRef(t1))).json();
    expect(r2.code).toBe(r1.code); // same code on repeat calls
  });

  it("redeeming a friend's code grants both sides the bonus", async () => {
    const env = envWithDb();
    const h = handler(env);
    const t1 = await makeUser(env, "u1");
    const t2 = await makeUser(env, "u2");
    const { code } = await (await h.fetch(getRef(t1))).json();

    const res = await h.fetch(redeem(t2, code));
    expect(res.status).toBe(200);
    const body = await res.json();
    expect(body.ok).toBe(true);
    expect(body.bonus.ai).toBe(REFERRAL_BONUS.ai);

    const mine = await (await h.fetch(getRef(t1))).json();
    expect(mine.joined).toBe(1);
    expect(mine.bonus.ai).toBe(REFERRAL_BONUS.ai);

    // Bonus folds into the weekly AI limit both sides see.
    const u1Usage = await (await h.fetch(usage(t1))).json();
    const u2Usage = await (await h.fetch(usage(t2))).json();
    expect(u1Usage.ai.limit).toBe(PLAN_LIMITS.free.ai + REFERRAL_BONUS.ai);
    expect(u2Usage.ai.limit).toBe(PLAN_LIMITS.free.ai + REFERRAL_BONUS.ai);
  });

  it("rejects own code, double redemption and unknown codes", async () => {
    const env = envWithDb();
    const h = handler(env);
    const t1 = await makeUser(env, "u1");
    const t2 = await makeUser(env, "u2");
    const t3 = await makeUser(env, "u3");
    const { code } = await (await h.fetch(getRef(t1))).json();

    expect((await h.fetch(redeem(t1, code))).status).toBe(409);   // own code
    expect((await h.fetch(redeem(t2, "ZZZZZZZZ"))).status).toBe(404); // unknown
    expect((await h.fetch(redeem(t2, code))).status).toBe(200);   // first redeem ok
    expect((await h.fetch(redeem(t3, code))).status).toBe(200);   // u3 joins too

    // u2 already redeemed — cannot redeem another code.
    const { code: code3 } = await (await h.fetch(getRef(t3))).json();
    expect((await h.fetch(redeem(t2, code3))).status).toBe(409);

    const mine = await (await h.fetch(getRef(t1))).json();
    expect(mine.joined).toBe(2);
    expect(mine.bonus.ai).toBe(2 * REFERRAL_BONUS.ai);
  });

  it("requires a session", async () => {
    const env = envWithDb();
    const h = handler(env);
    expect((await h.fetch(getRef("nope"))).status).toBe(401);
    expect((await h.fetch(redeem("nope", "ABCDEFGH"))).status).toBe(401);
  });
});
