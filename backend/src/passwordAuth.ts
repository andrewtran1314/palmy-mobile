/// Email + password sign-in: PBKDF2-SHA256 via WebCrypto, rate-limited in the
/// UsageCounter DO, and the same session shape as Google/Apple.
/// Passwords are never logged or stored — only hash + salt + iterations.

import { jsonError } from "./auth";
import {
  UserDeps, newSessionToken, sha256Hex, SESSION_TTL_MS,
} from "./userSync";
import { mergeDeviceUsage } from "./usage";

export const PBKDF2_ITERATIONS = 210_000;

/// Small bundled common-password denylist (top offenders only).
const COMMON = new Set([
  "password", "12345678", "123456789", "1234567890", "qwerty123", "11111111",
  "iloveyou", "password1", "12345678910", "00000000", "qwertyuiop", "abc12345",
  "letmein123", "trustno1", "dragon123", "baseball", "football", "monkey123",
  "sunshine", "princess", "admin1234", "welcome1", "login1234", "solo12345",
  "whatever", "freedom1", "qazwsxedc", "master123", "superman", "michael1",
]);

export function normalizeEmail(s: string): string {
  return s.trim().toLowerCase();
}

const EMAIL_RE = /^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/;

export function passwordError(password: string): string | null {
  if (password.length < 8) return "password_too_short";
  if (COMMON.has(password.toLowerCase())) return "password_too_common";
  return null;
}

/// Workers WebCrypto caps PBKDF2 at 100k iterations per deriveBits call, so
/// >100k is chained: each chunk's digest feeds the next round as the input.
/// The stored `iterations` is the TOTAL across chunks — stays ≥210k.
const PBKDF2_CHUNK_MAX = 100_000;

export async function pbkdf2(password: string, salt: Uint8Array,
                             iterations: number): Promise<string> {
  let input = password;
  let remaining = iterations;
  while (remaining > 0) {
    const n = Math.min(remaining, PBKDF2_CHUNK_MAX);
    const key = await crypto.subtle.importKey(
      "raw", new TextEncoder().encode(input), "PBKDF2", false, ["deriveBits"]);
    const bits = await crypto.subtle.deriveBits(
      { name: "PBKDF2", hash: "SHA-256", salt: salt as BufferSource, iterations: n },
      key, 256);
    input = btoa(String.fromCharCode(...new Uint8Array(bits)));
    remaining -= n;
  }
  return input;
}

function b64ToBytes(s: string): Uint8Array {
  const bin = atob(s);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

/// Constant-time compare of two base64 digests.
export function safeEqual(a: string, b: string): boolean {
  const x = b64ToBytes(a), y = b64ToBytes(b);
  if (x.length !== y.length) return false;
  let diff = 0;
  for (let i = 0; i < x.length; i++) diff |= x[i] ^ y[i];
  return diff === 0;
}

// ---------- rate limiting (UsageCounter DO) ----------

/// 15-minute window key — login limits are counted per window.
function quarterHour(now: Date): string {
  const m = Math.floor(now.getTime() / 900_000) * 15;
  return `w${m}`;
}

async function bump(deps: UserDeps, doKey: string, bucket: string,
                    period: string): Promise<number> {
  return deps.counter.increment(doKey, bucket, period);
}

async function loginRateLimited(request: Request, deps: UserDeps,
                                email: string): Promise<boolean> {
  const ip = request.headers.get("CF-Connecting-IP") ?? "";
  const w = quarterHour(deps.now());
  const emailKey = `login:${await sha256Hex(email)}`;
  const [byEmail, byIp] = await Promise.all([
    bump(deps, emailKey, "login", w),
    ip ? bump(deps, `ip:${ip}`, "login", w) : Promise.resolve(0),
  ]);
  return byEmail > 10 || byIp > 30;
}

/// Identifier-first email step: same windowed pattern as the login limiter
/// (per email-hash + per IP) in its own bucket so checks don't burn the
/// login budget.
async function checkRateLimited(request: Request, deps: UserDeps,
                                email: string): Promise<boolean> {
  const ip = request.headers.get("CF-Connecting-IP") ?? "";
  const w = quarterHour(deps.now());
  const emailKey = `emailcheck:${await sha256Hex(email)}`;
  const [byEmail, byIp] = await Promise.all([
    bump(deps, emailKey, "emailcheck", w),
    ip ? bump(deps, `ip:${ip}`, "emailcheck", w) : Promise.resolve(0),
  ]);
  return byEmail > 10 || byIp > 30;
}

async function signupRateLimited(request: Request,
                                 deps: UserDeps): Promise<boolean> {
  const ip = request.headers.get("CF-Connecting-IP") ?? "";
  if (!ip) return false;
  const day = deps.now().toISOString().slice(0, 10);
  const n = await bump(deps, `ip:${ip}`, "signup", day);
  return n > 3;
}

// ---------- shared session mint ----------

async function mintSession(request: Request, deps: UserDeps, userId: string,
                           deviceId: string | null) {
  const token = newSessionToken();
  const hash = await sha256Hex(token);
  const now = Date.now();
  await deps.env.DB
    .prepare("INSERT INTO sessions (token_hash, user_id, device_id, created_at, expires_at) VALUES (?, ?, ?, ?, ?)")
    .bind(hash, userId, deviceId, now, now + SESSION_TTL_MS).run();
  await mergeDeviceUsage(
    deps.env, deviceId ?? request.headers.get("X-Device-Token"), userId,
    request.headers.get("X-Time-Zone"), deps.now);
  const user = await deps.env.DB
    .prepare("SELECT id, email, name FROM users WHERE id = ?")
    .bind(userId).first();
  return Response.json({ sessionToken: token, user });
}

// ---------- endpoints ----------

/// POST /v1/auth/email/check {email}
/// Identifier-first flow: whether an account exists for this email, whether
/// it has a password, and which providers are linked — so the client can
/// show the right step (password, create-account, or Apple/Google only).
export async function emailCheck(request: Request,
                                 deps: UserDeps): Promise<Response> {
  let body: { email?: unknown };
  try { body = await request.json(); } catch { return jsonError(400, "invalid_json_body"); }
  const email = typeof body.email === "string" ? normalizeEmail(body.email) : "";
  if (!EMAIL_RE.test(email)) return jsonError(400, "invalid_email");
  if (await checkRateLimited(request, deps, email)) {
    return jsonError(429, "rate_limited");
  }

  const rows = await deps.env.DB
    .prepare("SELECT i.provider, (c.user_id IS NOT NULL) AS has_pw " +
             "FROM identities i LEFT JOIN credentials c ON c.user_id = i.user_id " +
             "WHERE i.email = ?")
    .bind(email)
    .all<{ provider: string; has_pw: number }>();
  const found = rows.results ?? [];
  const providers = [...new Set(found.map((r) => r.provider))];
  return Response.json({
    exists: providers.length > 0,
    hasPassword: found.some((r) => r.has_pw === 1),
    providers,
  });
}

/// POST /v1/auth/password/signup {email, password, name?}
/// Creates an unverified account (email_verified=0 → anonymous AI limit until
/// verification ships — TODO: wire an email service, then flip verified on).
export async function passwordSignup(request: Request,
                                     deps: UserDeps): Promise<Response> {
  let body: { email?: unknown; password?: unknown; name?: unknown; deviceId?: unknown };
  try { body = await request.json(); } catch { return jsonError(400, "invalid_json_body"); }
  if (await signupRateLimited(request, deps)) return jsonError(429, "rate_limited");

  const email = typeof body.email === "string" ? normalizeEmail(body.email) : "";
  const password = typeof body.password === "string" ? body.password : "";
  const name = typeof body.name === "string" && body.name.trim() ? body.name.trim().slice(0, 120) : null;
  if (!EMAIL_RE.test(email)) return jsonError(400, "invalid_email");
  const pErr = passwordError(password);
  if (pErr) return jsonError(400, pErr);

  // Duplicate check across every identity with this email — keeps one user
  // per address so a later Google/Apple sign-in lands on the same account.
  const existing = await deps.env.DB
    .prepare("SELECT user_id FROM identities WHERE email = ?")
    .bind(email).first();
  if (existing) return jsonError(409, "email_in_use");

  const salt = new Uint8Array(16);
  crypto.getRandomValues(salt);
  const saltB64 = btoa(String.fromCharCode(...salt));
  const hash = await pbkdf2(password, salt, PBKDF2_ITERATIONS);
  const userId = crypto.randomUUID();
  const now = Date.now();
  await deps.env.DB.batch([
    deps.env.DB.prepare(
      "INSERT INTO users (id, email, name, created_at, email_verified) VALUES (?, ?, ?, ?, 0)")
      .bind(userId, email, name, now),
    deps.env.DB.prepare(
      "INSERT INTO identities (provider, subject, user_id, email, created_at) VALUES ('password', ?, ?, ?, ?)")
      .bind(email, userId, email, now),
    deps.env.DB.prepare(
      "INSERT INTO credentials (user_id, password_hash, salt, iterations, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?)")
      .bind(userId, hash, saltB64, PBKDF2_ITERATIONS, now, now),
  ]);

  const deviceId = typeof body.deviceId === "string" ? body.deviceId : null;
  return mintSession(request, deps, userId, deviceId);
}

/// POST /v1/auth/password/login {email, password}
/// One generic error for every failure — no user enumeration.
export async function passwordLogin(request: Request,
                                    deps: UserDeps): Promise<Response> {
  let body: { email?: unknown; password?: unknown; deviceId?: unknown };
  try { body = await request.json(); } catch { return jsonError(400, "invalid_json_body"); }
  const email = typeof body.email === "string" ? normalizeEmail(body.email) : "";
  const password = typeof body.password === "string" ? body.password : "";
  if (await loginRateLimited(request, deps, email)) {
    return jsonError(401, "invalid_credentials");
  }

  const cred = await deps.env.DB
    .prepare("SELECT c.user_id, c.password_hash, c.salt, c.iterations " +
             "FROM credentials c JOIN identities i ON i.user_id = c.user_id " +
             "WHERE i.provider = 'password' AND i.subject = ?")
    .bind(email)
    .first<{ user_id: string; password_hash: string; salt: string; iterations: number }>();
  if (!cred) {
    // Keep the timing class: run the same PBKDF2 work on a fake salt.
    await pbkdf2(password || "x", b64ToBytes("AAAAAAAAAAAAAAAAAAAAAA=="),
                 PBKDF2_ITERATIONS);
    return jsonError(401, "invalid_credentials");
  }
  const calc = await pbkdf2(password, b64ToBytes(cred.salt), cred.iterations);
  if (!safeEqual(calc, cred.password_hash)) {
    return jsonError(401, "invalid_credentials");
  }
  const deviceId = typeof body.deviceId === "string" ? body.deviceId : null;
  return mintSession(request, deps, cred.user_id, deviceId);
}
