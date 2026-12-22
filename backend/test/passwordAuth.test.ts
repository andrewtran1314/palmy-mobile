import { describe, it, expect } from "vitest";
import { PBKDF2_ITERATIONS, passwordLogin, pbkdf2, safeEqual } from "../src/passwordAuth";
import { SESSION_TTL_MS, me, sha256Hex } from "../src/userSync";
import type { UserDeps } from "../src/userSync";
import { InMemoryUsageCounter } from "../src/rateLimit";
import { resolveSubject } from "../src/usage";
import { fakeD1 } from "./fakeD1";

function deps(): UserDeps {
  return {
    env: { DB: fakeD1() } as Env, counter: new InMemoryUsageCounter(),
    now: () => new Date(), fetchFn: fetch,
  };
}

function login(d: UserDeps, email: string, password: string) {
  return passwordLogin(new Request("https://w/v1/auth/password/login", {
    method: "POST", headers: { "CF-Connecting-IP": "1.2.3.4" },
    body: JSON.stringify({ email, password }),
  }), d);
}

const email = "test@example.test";
const password = "Sup3r-secret!";

async function seeded(verified = 1) {
  const d = deps();
  const salt = crypto.getRandomValues(new Uint8Array(16));
  const hash = await pbkdf2(password, salt, PBKDF2_ITERATIONS);
  await d.env.DB.batch([
    d.env.DB.prepare("INSERT INTO users (id, email, name, created_at, email_verified) VALUES ('u1', ?, 'T', 1, ?)").bind(email, verified),
    d.env.DB.prepare("INSERT INTO identities (provider, subject, user_id, email, created_at) VALUES ('password', ?, 'u1', ?, 1)").bind(email, email),
    d.env.DB.prepare("INSERT INTO credentials VALUES ('u1', ?, ?, ?, 1, 1)")
      .bind(hash, btoa(String.fromCharCode(...salt)), PBKDF2_ITERATIONS),
  ]);
  return d;
}

describe("legacy password login", () => {
  it("mints a session with the correct password and renews it when used", async () => {
    const d = await seeded();
    const response = await login(d, ` ${email.toUpperCase()} `, password);
    expect(response.status).toBe(200);
    const { sessionToken } = await response.json<{ sessionToken: string }>();
    const hash = await sha256Hex(sessionToken);
    const soon = Date.now() + 60_000;
    await d.env.DB.prepare("UPDATE sessions SET expires_at = ? WHERE token_hash = ?").bind(soon, hash).run();
    const r = await me(new Request("https://w/v1/me", { headers: { authorization: `Bearer ${sessionToken}` } }), d);
    expect(r.status).toBe(200);
    expect(await r.json()).toEqual({ user: { id: "u1", email, name: "T" } });
    const row = await d.env.DB.prepare("SELECT expires_at FROM sessions WHERE token_hash = ?")
      .bind(hash).first<{ expires_at: number }>();
    expect(row!.expires_at).toBeGreaterThan(Date.now() + SESSION_TTL_MS - 60_000);
  });

  it("returns the same error for unknown accounts and incorrect passwords", async () => {
    const d = await seeded();
    const wrong = await login(d, email, "not-the-password");
    const missing = await login(d, "ghost@example.test", "not-the-password");
    expect(wrong.status).toBe(401);
    expect(missing.status).toBe(401);
    expect(await wrong.json()).toEqual(await missing.json());
  });

  it("rate-limits login by email, even if the password is eventually correct", async () => {
    const d = await seeded();
    for (let i = 0; i < 10; i++) await login(d, email, "not-the-password");
    expect((await login(d, email, password)).status).toBe(401);
  });

  it("keeps the anonymous usage cap for a legacy account until email proof", async () => {
    const d = await seeded(0);
    const res = await login(d, email, password);
    const { sessionToken } = await res.json<{ sessionToken: string }>();
    const subject = await resolveSubject(new Request("https://w/x", {
      headers: { authorization: `Bearer ${sessionToken}` },
    }), d.env);
    expect(subject).toMatchObject({ userId: "u1", unverified: true });
  });

  it("checks existing PBKDF2 digests", async () => {
    const salt = new Uint8Array(16);
    const h = await pbkdf2(password, salt, PBKDF2_ITERATIONS);
    expect(safeEqual(h, h)).toBe(true);
    expect(safeEqual(h, await pbkdf2("different", salt, PBKDF2_ITERATIONS))).toBe(false);
  });
});
