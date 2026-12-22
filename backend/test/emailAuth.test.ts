import { describe, expect, it, vi } from "vitest";
import { createHandler } from "../src/index";
import { InMemoryUsageCounter } from "../src/rateLimit";
import { fakeD1 } from "./fakeD1";

function setup(configured = true) {
  const DB = fakeD1();
  const env = {
    DB, ...(configured ? { RESEND_API_KEY: "fake-resend-key", EMAIL_FROM: "Palmy <signin@example.test>" } : {}),
  } as Env;
  const messages: { to: string[]; text: string; subject: string; html: string }[] = [];
  const pending: Promise<unknown>[] = [];
  const fetchFn = vi.fn(async (_url: string, init: RequestInit) => {
    messages.push(JSON.parse(String(init.body)));
    return new Response(null, { status: 200 });
  });
  let now = Date.UTC(2026, 0, 1);
  const handler = createHandler({
    env, fetch: fetchFn as unknown as typeof fetch,
    counter: new InMemoryUsageCounter(), now: () => new Date(now),
    waitUntil: (task) => pending.push(task),
  });
  const post = (path: string, body: unknown, ip = "1.2.3.4") => handler.fetch(new Request(`https://worker.test/v1/auth/${path}`, {
    method: "POST", headers: { "CF-Connecting-IP": ip }, body: JSON.stringify(body),
  }));
  const email = "reader@example.test";
  const send = (address = email, ip?: string) => post("email/code", { email: address, language: "vi" }, ip);
  const verify = (challengeId: string, code: string, address = email, ip?: string) =>
    post("email/verify", { email: address, challengeId, code }, ip);
  async function getCode() {
    const r = await send();
    expect(r.status).toBe(200);
    const { challengeId, resendAfter } = await r.json<{ challengeId: string; resendAfter: number }>();
    expect(resendAfter).toBe(60);
    const code = messages.at(-1)!.text.match(/^[0-9]{6}/)![0];
    return { challengeId, code };
  }
  async function seed(provider: string, verified: number) {
    await DB.prepare("INSERT INTO users (id, email, created_at, email_verified) VALUES ('existing', ?, 1, ?)")
      .bind(email, verified).run();
    await DB.prepare("INSERT INTO identities VALUES (?, ?, 'existing', ?, 1)")
      .bind(provider, provider === "password" ? email : "subject", email.toUpperCase()).run();
  }
  return { DB, post, email, send, verify, getCode, messages, pending, fetchFn, seed, advance: (ms: number) => { now += ms; } };
}

describe("email one-time codes", () => {
  it("sends to the normalized address, stores a keyed digest, and creates nothing before verification", async () => {
    const s = setup();
    const result = await s.send(" READER@Example.test ");
    expect(result.status).toBe(200);
    expect(s.fetchFn.mock.calls[0][0]).toBe("https://api.resend.com/emails");
    expect(s.fetchFn.mock.calls[0][1].headers).toMatchObject({ Authorization: "Bearer fake-resend-key" });
    expect(s.messages[0]).toMatchObject({ to: [s.email], subject: "Mã đăng nhập Palmy" });
    const code = s.messages[0].text.match(/^[0-9]{6}/)![0];
    const challenge = await s.DB.prepare("SELECT * FROM email_codes").first<{ digest: string; expires_at: number; created_at: number }>();
    expect(challenge?.digest).not.toContain(code);
    expect(challenge!.expires_at - challenge!.created_at).toBe(600_000);
    expect(await s.DB.prepare("SELECT id FROM users").first()).toBeNull();
    expect(await s.DB.prepare("SELECT token_hash FROM sessions").first()).toBeNull();
    expect((await s.post("password/signup", { email: s.email, password: "password" })).status).toBe(410);
    expect((await s.post("email/check", { email: s.email })).status).toBe(410);
  });

  it("mints one verified session even under concurrent replay, and queues one bilingual welcome", async () => {
    const s = setup();
    const { challengeId, code } = await s.getCode();
    const responses = await Promise.all([s.verify(challengeId, code), s.verify(challengeId, code)]);
    expect(responses.map((r) => r.status).sort()).toEqual([200, 401]);
    const auth = await responses.find((r) => r.ok)!.json<{ sessionToken: string; user: { id: string } }>();
    expect(auth.sessionToken).toBeTruthy();
    expect(await s.DB.prepare("SELECT id, email_verified FROM users").first()).toEqual({ id: auth.user.id, email_verified: 1 });
    expect(s.pending).toHaveLength(1);
    await Promise.all(s.pending);
    expect(s.messages[1].text).toMatch(/Welcome to Palmy[\s\S]+Chào mừng bạn đến với Palmy/);
    const next = await s.getCode();
    expect((await s.verify(next.challengeId, next.code)).status).toBe(200);
    expect(s.pending).toHaveLength(1);
  });

  it.each(["apple", "google", "password"])("links a verified %s identity without creating a user or sending welcome mail", async (provider) => {
    const s = setup();
    await s.seed(provider, 1);
    const { challengeId, code } = await s.getCode();
    const r = await s.verify(challengeId, code);
    expect(r.status).toBe(200);
    expect(await r.json()).toMatchObject({ user: { id: "existing" } });
    expect(await s.DB.prepare("SELECT user_id FROM identities WHERE provider = 'email'").first()).toEqual({ user_id: "existing" });
    expect(s.messages).toHaveLength(1);
  });

  it("revokes legacy credentials and sessions when reclaiming an unverified account", async () => {
    const s = setup();
    await s.seed("password", 0);
    await s.DB.prepare("INSERT INTO credentials VALUES ('existing','old','salt',100,1,1)").run();
    await s.DB.prepare("INSERT INTO sessions VALUES ('old','existing',NULL,1,2)").run();
    const { challengeId, code } = await s.getCode();
    expect(await (await s.verify(challengeId, code)).json()).toMatchObject({ user: { id: "existing" } });
    expect(await s.DB.prepare("SELECT * FROM credentials").first()).toBeNull();
    expect(await s.DB.prepare("SELECT * FROM sessions WHERE token_hash = 'old'").first()).toBeNull();
    expect(await s.DB.prepare("SELECT email_verified FROM users").first()).toEqual({ email_verified: 1 });
  });

  it("expires exactly after ten minutes and rejects a code after five wrong guesses", async () => {
    const s = setup();
    const first = await s.getCode();
    s.advance(600_000);
    expect((await s.verify(first.challengeId, first.code)).status).toBe(401);
    const { challengeId, code } = await s.getCode();
    const wrong = code === "123456" ? "654321" : "123456";
    for (let i = 0; i < 5; i++) expect((await s.verify(challengeId, wrong)).status).toBe(401);
    expect(await (await s.verify(challengeId, code)).json()).toEqual({ error: "code_expired" });
    expect(await s.DB.prepare("SELECT id FROM users").first()).toBeNull();
  });

  it("enforces a resend cooldown, invalidates previous challenges, and limits by email across IPs", async () => {
    const s = setup();
    const first = await s.getCode();
    const resend = await s.send();
    expect(resend.status).toBe(429);
    expect(resend.headers.get("Retry-After")).toBe("60");
    s.advance(60_000);
    await s.getCode();
    expect(await (await s.verify(first.challengeId, first.code)).json()).toEqual({ error: "code_expired" });
    for (let i = 0; i < 2; i++) {
      s.advance(60_000);
      expect((await s.send(s.email, `1.2.3.${i}`)).status).toBe(200);
    }
    s.advance(60_000);
    expect((await s.send(s.email, "1.1.1.1")).status).toBe(429);
  });

  it("limits sends by IP across different email addresses", async () => {
    const s = setup();
    for (let i = 0; i < 20; i++) expect((await s.send(`a${i}@example.test`)).status).toBe(200);
    expect((await s.send("extra@example.test")).status).toBe(429);
    expect((await s.send("extra@example.test", "2.3.4.5")).status).toBe(200);
  });

  it("refuses unsupported delivery, and welcome API errors do not block verification", async () => {
    const unconfigured = setup(false);
    expect((await unconfigured.send()).status).toBe(503);
    expect(unconfigured.fetchFn).not.toHaveBeenCalled();
    const s = setup();
    s.fetchFn.mockResolvedValueOnce(new Response(null, { status: 500 }));
    expect((await s.send()).status).toBe(503);
    expect(await s.DB.prepare("SELECT email FROM email_codes").first()).toBeNull();
    const { challengeId, code } = await s.getCode();
    s.fetchFn.mockRejectedValueOnce(new Error("network"));
    expect((await s.verify(challengeId, code)).status).toBe(200);
    await expect(s.pending[0]).resolves.toBe(false);
  });
});
