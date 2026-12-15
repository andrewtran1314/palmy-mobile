import { describe, it, expect } from "vitest";
import {
  PBKDF2_ITERATIONS, emailCheck, normalizeEmail, passwordError, passwordLogin,
  passwordSignup, pbkdf2, safeEqual,
} from "../src/passwordAuth";
import { SESSION_TTL_MS, me, sha256Hex } from "../src/userSync";
import type { UserDeps } from "../src/userSync";
import { InMemoryUsageCounter } from "../src/rateLimit";
import { D1SyncStore } from "../src/syncStore";
import { resolveSubject } from "../src/usage";
import { fakeD1, fakeR2 } from "./fakeD1";

function makeEnv() {
  return { DB: fakeD1(), FILES: fakeR2() } as unknown as Env;
}

function deps(env: Env): UserDeps {
  return {
    env,
    syncStore: new D1SyncStore(env.DB),
    counter: new InMemoryUsageCounter(),
    now: () => new Date(),
    fetchFn: fetch,
  };
}

function req(path: string, body: unknown, headers: Record<string, string> = {}) {
  return new Request(`https://w${path}`, {
    method: "POST",
    headers: { "content-type": "application/json", "CF-Connecting-IP": "1.2.3.4", ...headers },
    body: JSON.stringify(body),
  });
}

const CREDS = { email: "Test@Palmy.dev ", password: "Sup3r-secret!", name: "T" };

describe("password auth primitives", () => {
  it("hash verifies and safeEqual compares", async () => {
    const salt = crypto.getRandomValues(new Uint8Array(16));
    const h1 = await pbkdf2("hunter2-ok", salt, PBKDF2_ITERATIONS);
    expect(safeEqual(h1, h1)).toBe(true);
    const h2 = await pbkdf2("hunter2-nope", salt, PBKDF2_ITERATIONS);
    expect(safeEqual(h1, h2)).toBe(false);
  });

  it("normalizes email and rejects weak passwords", () => {
    expect(normalizeEmail("  A@B.COM ")).toBe("a@b.com");
    expect(passwordError("short")).toBe("password_too_short");
    expect(passwordError("password")).toBe("password_too_common");
    expect(passwordError("9k!ZxQw$p2L")).toBeNull();
  });
});

describe("signup", () => {
  it("creates a user + credentials and returns a session", async () => {
    const env = makeEnv();
    const res = await passwordSignup(req("/v1/auth/password/signup", CREDS), deps(env));
    expect(res.status).toBe(200);
    const body = (await res.json()) as { sessionToken: string; user: { email: string } };
    expect(body.sessionToken.length).toBeGreaterThan(20);
    expect(body.user.email).toBe("test@palmy.dev");
    const cred = await env.DB
      .prepare("SELECT iterations, salt FROM credentials c JOIN users u ON u.id=c.user_id WHERE u.email='test@palmy.dev'")
      .first<{ iterations: number; salt: string }>();
    expect(cred!.iterations).toBe(PBKDF2_ITERATIONS);
    const u = await env.DB
      .prepare("SELECT email_verified FROM users WHERE email='test@palmy.dev'")
      .first<{ email_verified: number }>();
    expect(u!.email_verified).toBe(0);
  });

  it("rejects duplicate email with email_in_use", async () => {
    const env = makeEnv();
    await passwordSignup(req("/v1/auth/password/signup", CREDS), deps(env));
    const res = await passwordSignup(req("/v1/auth/password/signup", CREDS), deps(env));
    expect(res.status).toBe(409);
    expect(((await res.json()) as { error: string }).error).toBe("email_in_use");
  });

  it("rejects invalid email and weak password", async () => {
    const env = makeEnv();
    const d = deps(env);
    let res = await passwordSignup(req("/s", { email: "nope", password: "9k!ZxQw$p2L" }), d);
    expect(((await res.json()) as { error: string }).error).toBe("invalid_email");
    res = await passwordSignup(req("/s", { email: "a@b.co", password: "password" }), d);
    expect(((await res.json()) as { error: string }).error).toBe("password_too_common");
  });

  it("rate-limits signup by IP (3/day)", async () => {
    const env = makeEnv();
    const d = deps(env);
    for (let i = 0; i < 3; i++) {
      await passwordSignup(req("/s", { email: `u${i}@x.co`, password: "9k!ZxQw$p2L" }), d);
    }
    const res = await passwordSignup(req("/s", { email: "u9@x.co", password: "9k!ZxQw$p2L" }), d);
    expect(res.status).toBe(429);
  });
});

describe("login", () => {
  async function seeded() {
    const env = makeEnv();
    await passwordSignup(req("/v1/auth/password/signup", CREDS), deps(env));
    return env;
  }

  it("logs in with the right password and mints a session", async () => {
    const env = await seeded();
    const res = await passwordLogin(
      req("/l", { email: "test@palmy.dev", password: "Sup3r-secret!" }), deps(env));
    expect(res.status).toBe(200);
    expect(((await res.json()) as { sessionToken: string }).sessionToken).toBeTruthy();
  });

  it("no enumeration: wrong password and unknown email share the error", async () => {
    const env = await seeded();
    const d = deps(env);
    const wrong = await passwordLogin(
      req("/l", { email: "test@palmy.dev", password: "nope-nope-9" }), d);
    const missing = await passwordLogin(
      req("/l", { email: "ghost@palmy.dev", password: "nope-nope-9" }), d);
    expect(wrong.status).toBe(401);
    expect(missing.status).toBe(401);
    expect(((await wrong.json()) as { error: string }).error)
      .toBe(((await missing.json()) as { error: string }).error);
  });

  it("rate-limits login by email (10/15min)", async () => {
    const env = await seeded();
    const d = deps(env);
    for (let i = 0; i < 10; i++) {
      await passwordLogin(req("/l", { email: "test@palmy.dev", password: "x-nope-999" }), d);
    }
    // 11th attempt — even the correct password is refused.
    const res = await passwordLogin(
      req("/l", { email: "test@palmy.dev", password: "Sup3r-secret!" }), d);
    expect(res.status).toBe(401);
  });
});

describe("session renewal", () => {
  it("an active session slides forward instead of expiring", async () => {
    const env = makeEnv();
    const res = await passwordSignup(req("/v1/auth/password/signup", CREDS), deps(env));
    const { sessionToken } = (await res.json()) as { sessionToken: string };
    const hash = await sha256Hex(sessionToken);
    const soon = Date.now() + 60_000;
    await env.DB.prepare("UPDATE sessions SET expires_at = ? WHERE token_hash = ?")
      .bind(soon, hash).run();

    const auth = { headers: { authorization: `Bearer ${sessionToken}` } };
    const r = await me(new Request("https://w/v1/me", auth), deps(env));
    expect(r.status).toBe(200);
    expect(await r.json()).toEqual({
      user: { id: expect.any(String), email: "test@palmy.dev", name: "T" } });
    const row = await env.DB.prepare("SELECT expires_at FROM sessions WHERE token_hash = ?")
      .bind(hash).first<{ expires_at: number }>();
    expect(row!.expires_at).toBeGreaterThan(Date.now() + SESSION_TTL_MS - 60_000);
  });
});

describe("unverified limits", () => {
  it("password sessions resolve as unverified → anonymous cap", async () => {
    const env = makeEnv();
    const res = await passwordSignup(req("/v1/auth/password/signup", CREDS), deps(env));
    const { sessionToken } = (await res.json()) as { sessionToken: string };
    const subject = await resolveSubject(
      new Request("https://w/x", { headers: { authorization: `Bearer ${sessionToken}` } }), env);
    expect(subject.userId).toBeTruthy();
    expect(subject.unverified).toBe(true);
  });
});

describe("email check", () => {
  const check = (body: unknown, d: UserDeps) =>
    emailCheck(req("/v1/auth/email/check", body), d);

  it("new email → exists:false", async () => {
    const env = makeEnv();
    const res = await check({ email: "new@palmy.dev" }, deps(env));
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({
      exists: false, hasPassword: false, providers: [] });
  });

  it("password user → exists + hasPassword + providers", async () => {
    const env = makeEnv();
    await passwordSignup(req("/v1/auth/password/signup", CREDS), deps(env));
    const res = await check({ email: " TEST@palmy.dev " }, deps(env));
    expect(await res.json()).toEqual({
      exists: true, hasPassword: true, providers: ["password"] });
  });

  it("apple-only identity → exists, no password", async () => {
    const env = makeEnv();
    await env.DB.prepare(
      "INSERT INTO users (id, email, created_at) VALUES ('u1', 'apple@palmy.dev', 1)").run();
    await env.DB.prepare(
      "INSERT INTO identities (provider, subject, user_id, email, created_at) " +
      "VALUES ('apple', 'sub-1', 'u1', 'apple@palmy.dev', 1)").run();
    const res = await check({ email: "apple@palmy.dev" }, deps(env));
    expect(await res.json()).toEqual({
      exists: true, hasPassword: false, providers: ["apple"] });
  });

  it("400 on invalid email", async () => {
    const env = makeEnv();
    for (const bad of ["", "nope", "a@b", "a b@c.com", 42]) {
      const res = await check({ email: bad }, deps(env));
      expect(res.status).toBe(400);
      expect(((await res.json()) as { error: string }).error).toBe("invalid_email");
    }
  });

  it("429 after 10 checks for the same email in a window", async () => {
    const env = makeEnv();
    const d = deps(env);
    for (let i = 0; i < 10; i++) {
      await check({ email: "probe@palmy.dev" }, d);
    }
    const res = await check({ email: "probe@palmy.dev" }, d);
    expect(res.status).toBe(429);
    // A different email is still fine — the limit is per email-hash.
    const other = await check({ email: "other@palmy.dev" }, d);
    expect(other.status).toBe(200);
  });
});
