import { describe, it, expect } from "vitest";
import {
  PBKDF2_ITERATIONS, normalizeEmail, passwordError, passwordLogin,
  passwordSignup, pbkdf2, safeEqual,
} from "../src/passwordAuth";
import { sha256Hex } from "../src/userSync";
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
