import { describe, expect, it } from "vitest";
import { InMemoryUsageCounter } from "../src/rateLimit";
import { readUsage, weekInfo } from "../src/usage";
import { purgeCarriedUsage } from "../src/usageCarryover";
import { deleteAccount, linkVerifiedIdentity, mintSession } from "../src/userSync";
import { fakeD1 } from "./fakeD1";

const counts = { ai: 45, ai_half: 3, voice_words: 900, voice_seconds: 1234 };
const zero = { ai: 0, ai_half: 0, voice_words: 0, voice_seconds: 0 };

function setup(pepper: string | undefined = "test-only-high-entropy-pepper") {
  const env = { DB: fakeD1(), USAGE_CARRYOVER_PEPPER: pepper } as Env;
  let time = new Date("2090-04-20T12:00:00Z");
  const deps = { env, now: () => time, fetchFn: fetch, counter: new InMemoryUsageCounter() };
  const request = (method: string, token?: string) => new Request("https://worker.test/v1/account", {
    method, headers: { "X-Time-Zone": "Asia/Ho_Chi_Minh", ...(token ? { Authorization: `Bearer ${token}` } : {}) },
  });
  const link = (provider: string, subject: string, email: string | null) =>
    linkVerifiedIdentity(env, provider, subject, email, null, time.getTime());
  async function login(userId: string) {
    const res = await mintSession(request("POST"), deps, userId, null);
    expect(res.status).toBe(200);
    return (await res.json<{ sessionToken: string }>()).sessionToken;
  }
  const week = () => weekInfo(time, "Asia/Ho_Chi_Minh").week;
  const bill = (userId: string) => readUsage(env, `user:${userId}`, week());
  const erase = async (token: string) => expect((await deleteAccount(request("DELETE", token), deps)).status).toBe(200);
  async function setUsage(userId: string, row = counts, key = week()) {
    await env.DB.prepare(`INSERT OR REPLACE INTO usage (subject, week, ai, ai_half, voice_words, voice_seconds, updated_at)
      VALUES (?, ?, ?, ?, ?, ?, ?)`).bind(`user:${userId}`, key, row.ai, row.ai_half, row.voice_words, row.voice_seconds, time.getTime()).run();
  }
  return { env, link, login, bill, erase, setUsage, setTime: (date: string) => { time = new Date(date); } };
}

describe("account deletion weekly usage carryover", () => {
  it("deduplicates linked identities and repeated logins; repeated deletion retains new use without double charging", async () => {
    const s = setup();
    const email = "reader@example.test";
    const { userId } = await s.link("apple", "apple-opaque-id", email);
    expect((await s.link("google", "google-opaque-id", email)).userId).toBe(userId);
    await s.setUsage(userId);
    await s.erase(await s.login(userId));
    const aliases = (await s.env.DB.prepare("SELECT digest FROM usage_carry_aliases").all<{ digest: string }>()).results;
    expect(aliases).toHaveLength(3);
    expect(aliases.every((row) => /^[0-9a-f]{64}$/.test(row.digest))).toBe(true);
    expect(await s.env.DB.prepare("SELECT id FROM users WHERE id = ?").bind(userId).first()).toBeNull();
    expect(await s.env.DB.prepare("SELECT user_id FROM identities WHERE user_id = ?").bind(userId).first()).toBeNull();
    expect(await s.bill(userId)).toEqual(zero);

    const fresh = (await s.link("apple", "apple-opaque-id", null)).userId;
    expect(fresh).not.toBe(userId);
    const token = await s.login(fresh);
    expect(await s.bill(fresh)).toEqual(counts);
    await s.login(fresh);
    expect(await s.bill(fresh)).toEqual(counts);
    const more = { ...counts, ai: counts.ai + 3, voice_seconds: counts.voice_seconds + 10 };
    await s.setUsage(fresh, more);
    await s.erase(token);
    const otp = (await s.link("email", email.toUpperCase(), ` ${email.toUpperCase()} `)).userId;
    await s.login(otp);
    expect(await s.bill(otp)).toEqual(more);
    expect((await s.link("google", "google-opaque-id", email)).userId).toBe(otp);
    await s.login(otp);
    expect(await s.bill(otp)).toEqual(more);
  });

  it("recovers a provider subject without email and never carries it into a new week", async () => {
    const s = setup();
    const first = (await s.link("google", "stable-subject", null)).userId;
    await s.setUsage(first);
    await s.erase(await s.login(first));
    const second = (await s.link("google", "stable-subject", null)).userId;
    const token = await s.login(second);
    expect(await s.bill(second)).toEqual(counts);
    await s.erase(token);
    s.setTime("2090-04-29T13:00:00Z");
    const third = (await s.link("google", "stable-subject", null)).userId;
    await s.login(third);
    expect(await s.bill(third)).toEqual(zero);
    await purgeCarriedUsage(s.env, Date.parse("2090-04-29T13:00:00Z"));
    for (const table of ["usage_carry_aliases", "usage_carry_debits", "usage_carry_claims"]) {
      expect((await s.env.DB.prepare(`SELECT COUNT(*) AS count FROM ${table}`).first<{ count: number }>())?.count).toBe(0);
    }
  });

  it("does not retain raw identities or block deletion when the pepper is not configured", async () => {
    const s = setup("");
    const id = (await s.link("email", "reader@example.test", "reader@example.test")).userId;
    await s.setUsage(id);
    await s.erase(await s.login(id));
    expect(await s.env.DB.prepare("SELECT id FROM usage_carry_debits").first()).toBeNull();
    expect(await s.env.DB.prepare("SELECT id FROM users").first()).toBeNull();
  });
});
