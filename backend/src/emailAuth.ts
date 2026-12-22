import { jsonError } from "./auth";
import { emailDeliveryReady, sendSignInCode, welcomeNewUser } from "./emailDelivery";
import { linkVerifiedIdentity, mintSession, sha256Hex } from "./userSync";
import type { UserDeps } from "./userSync";

const CODE_TTL_MS = 10 * 60_000;
const RESEND_SECONDS = 60;
const WINDOW_MS = 15 * 60_000;
const MAX_ATTEMPTS = 5;

export function normalizeEmail(email: string): string {
  return email.trim().toLowerCase();
}

async function readInput(request: Request) {
  try {
    const body: unknown = await request.json();
    return body && typeof body === "object" && !Array.isArray(body)
      ? body as Record<string, unknown> : null;
  } catch {
    return null;
  }
}

function emailFrom(body: Record<string, unknown>): string | null {
  const email = typeof body.email === "string" ? normalizeEmail(body.email) : "";
  return email.length <= 254 && /^[^\s@<>,;"]+@[a-z0-9.-]+\.[a-z]{2,}$/u.test(email) ? email : null;
}

function throttled(seconds: number): Response {
  return Response.json({ error: "rate_limited" }, { status: 429, headers: { "Retry-After": String(seconds) } });
}

async function emailRateLimit(request: Request, deps: UserDeps, email: string, now: number,
                              operation: "send" | "verify"): Promise<Response | null> {
  const bucket = `otp-${operation}`;
  const window = String(Math.floor(now / WINDOW_MS));
  const ip = request.headers.get("CF-Connecting-IP") ?? "unknown";
  const [emailCount, ipCount] = await Promise.all([
    deps.counter.increment(`otp-email:${await sha256Hex(email)}`, bucket, window),
    deps.counter.increment(`otp-ip:${ip}`, bucket, window),
  ]);
  const [emailMax, ipMax] = operation === "send" ? [5, 20] : [15, 60];
  return emailCount > emailMax || ipCount > ipMax
    ? throttled(Math.ceil((WINDOW_MS - now % WINDOW_MS) / 1000)) : null;
}

function generateCode(): string {
  const random = new Uint32Array(1);
  do { crypto.getRandomValues(random); } while (random[0] >= 4_294_000_000);
  return String(random[0] % 1_000_000).padStart(6, "0");
}

async function digestCode(env: Env, email: string, challenge: string, code: string): Promise<string> {
  const encode = new TextEncoder();
  const key = await crypto.subtle.importKey("raw", encode.encode(env.RESEND_API_KEY!.trim()),
    { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const mac = await crypto.subtle.sign("HMAC", key, encode.encode(JSON.stringify(["palmy-email-code-v1", email, challenge, code])));
  return btoa(String.fromCharCode(...new Uint8Array(mac)));
}

export async function requestEmailCode(request: Request, deps: UserDeps): Promise<Response> {
  const body = await readInput(request);
  if (!body) return jsonError(400, "invalid_json_body");
  const email = emailFrom(body);
  if (!email) return jsonError(400, "invalid_email");
  if (!emailDeliveryReady(deps.env)) return jsonError(503, "email_unavailable");
  const now = deps.now().getTime();
  const limit = await emailRateLimit(request, deps, email, now, "send");
  if (limit) return limit;

  const challenge = crypto.randomUUID();
  const code = generateCode();
  const digest = await digestCode(deps.env, email, challenge, code);
  const saved = await deps.env.DB.prepare(`
    INSERT INTO email_codes (email, challenge_id, digest, created_at, expires_at, attempts)
    VALUES (?, ?, ?, ?, ?, 0)
    ON CONFLICT(email) DO UPDATE SET challenge_id = excluded.challenge_id, digest = excluded.digest,
      created_at = excluded.created_at, expires_at = excluded.expires_at, attempts = 0
    WHERE email_codes.created_at <= ?
    RETURNING challenge_id
  `).bind(email, challenge, digest, now, now + CODE_TTL_MS, now - RESEND_SECONDS * 1000).first();
  if (!saved) {
    const active = await deps.env.DB.prepare("SELECT created_at FROM email_codes WHERE email = ?")
      .bind(email).first<{ created_at: number }>();
    return throttled(Math.max(1, RESEND_SECONDS - Math.floor((now - (active?.created_at ?? now)) / 1000)));
  }

  const sent = await sendSignInCode(deps, email, code, challenge, body.language === "vi");
  if (!sent) {
    await deps.env.DB.prepare("DELETE FROM email_codes WHERE email = ? AND challenge_id = ?")
      .bind(email, challenge).run();
    return jsonError(503, "email_unavailable");
  }
  return Response.json({ challengeId: challenge, resendAfter: RESEND_SECONDS });
}

export async function verifyEmailCode(request: Request, deps: UserDeps): Promise<Response> {
  const body = await readInput(request);
  if (!body) return jsonError(400, "invalid_json_body");
  const email = emailFrom(body);
  if (!email) return jsonError(400, "invalid_email");
  if (!emailDeliveryReady(deps.env)) return jsonError(503, "email_unavailable");
  const code = body.code;
  const challenge = body.challengeId;
  if (typeof code !== "string" || !/^[0-9]{6}$/.test(code) ||
      typeof challenge !== "string" || !/^[0-9a-f-]{36}$/.test(challenge)) {
    return jsonError(400, "invalid_code");
  }
  const now = deps.now().getTime();
  const limit = await emailRateLimit(request, deps, email, now, "verify");
  if (limit) return limit;
  const digest = await digestCode(deps.env, email, challenge, code);

  // Update and return under one write lock so parallel guesses share the same budget.
  const attempt = await deps.env.DB.prepare(`
    UPDATE email_codes SET attempts = attempts + 1
    WHERE email = ? AND challenge_id = ? AND expires_at > ? AND attempts < ?
    RETURNING attempts, digest = ? AS matches
  `).bind(email, challenge, now, MAX_ATTEMPTS, digest).first<{ attempts: number; matches: number }>();
  if (!attempt) return jsonError(401, "code_expired");
  if (!attempt.matches) return jsonError(401, attempt.attempts === MAX_ATTEMPTS ? "code_expired" : "invalid_code");
  const consumed = await deps.env.DB.prepare("DELETE FROM email_codes WHERE email = ? AND challenge_id = ? RETURNING email")
    .bind(email, challenge).first();
  if (!consumed) return jsonError(401, "code_expired");

  const { userId, created } = await linkVerifiedIdentity(deps.env, "email", email, email, null, now);
  const deviceId = typeof body.deviceId === "string" ? body.deviceId : null;
  const response = await mintSession(request, deps, userId, deviceId);
  if (created && response.ok) welcomeNewUser(deps, email, userId);
  return response;
}

export async function purgeEmailCodes(env: Env, now: number): Promise<void> {
  await env.DB.prepare("DELETE FROM email_codes WHERE expires_at <= ?").bind(now).run();
}
