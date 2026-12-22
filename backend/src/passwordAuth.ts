import { jsonError } from "./auth";
import { normalizeEmail } from "./emailAuth";
import { mintSession, sha256Hex } from "./userSync";
import type { UserDeps } from "./userSync";

export const PBKDF2_ITERATIONS = 210_000;
const PBKDF2_CHUNK_MAX = 100_000;

export async function pbkdf2(password: string, salt: Uint8Array, iterations: number): Promise<string> {
  let input = password;
  let remaining = iterations;
  while (remaining > 0) {
    const n = Math.min(remaining, PBKDF2_CHUNK_MAX);
    const key = await crypto.subtle.importKey(
      "raw", new TextEncoder().encode(input), "PBKDF2", false, ["deriveBits"]);
    const bits = await crypto.subtle.deriveBits(
      { name: "PBKDF2", hash: "SHA-256", salt: salt as BufferSource, iterations: n }, key, 256);
    input = btoa(String.fromCharCode(...new Uint8Array(bits)));
    remaining -= n;
  }
  return input;
}

function b64ToBytes(s: string): Uint8Array {
  return Uint8Array.from(atob(s), (char) => char.charCodeAt(0));
}

export function safeEqual(a: string, b: string): boolean {
  const x = b64ToBytes(a), y = b64ToBytes(b);
  if (x.length !== y.length) return false;
  let diff = 0;
  for (let i = 0; i < x.length; i++) diff |= x[i] ^ y[i];
  return diff === 0;
}

async function loginRateLimited(request: Request, deps: UserDeps, email: string): Promise<boolean> {
  const ip = request.headers.get("CF-Connecting-IP") ?? "";
  const w = `w${Math.floor(deps.now().getTime() / 900_000) * 15}`;
  const emailKey = `login:${await sha256Hex(email)}`;
  const [byEmail, byIp] = await Promise.all([
    deps.counter.increment(emailKey, "login", w),
    ip ? deps.counter.increment(`ip:${ip}`, "login", w) : Promise.resolve(0),
  ]);
  return byEmail > 10 || byIp > 30;
}

/// Legacy login only. Unknown accounts and wrong passwords share one error.
export async function passwordLogin(request: Request, deps: UserDeps): Promise<Response> {
  let body: { email?: unknown; password?: unknown; deviceId?: unknown };
  try { body = await request.json(); } catch { return jsonError(400, "invalid_json_body"); }
  if (!body || typeof body !== "object") return jsonError(400, "invalid_json_body");
  const email = typeof body.email === "string" ? normalizeEmail(body.email) : "";
  const password = typeof body.password === "string" ? body.password : "";
  if (await loginRateLimited(request, deps, email)) return jsonError(401, "invalid_credentials");

  const cred = await deps.env.DB
    .prepare("SELECT c.user_id, c.password_hash, c.salt, c.iterations " +
             "FROM credentials c JOIN identities i ON i.user_id = c.user_id " +
             "WHERE i.provider = 'password' AND i.subject = ?")
    .bind(email).first<{ user_id: string; password_hash: string; salt: string; iterations: number }>();
  if (!cred) {
    await pbkdf2(password || "x", new Uint8Array(16), PBKDF2_ITERATIONS);
    return jsonError(401, "invalid_credentials");
  }
  const calc = await pbkdf2(password, b64ToBytes(cred.salt), cred.iterations);
  if (!safeEqual(calc, cred.password_hash)) return jsonError(401, "invalid_credentials");
  const deviceId = typeof body.deviceId === "string" ? body.deviceId : null;
  return mintSession(request, deps, cred.user_id, deviceId, cred.password_hash);
}
