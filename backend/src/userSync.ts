/// Account, session, sync and file endpoints. Data lives in D1; files in R2.
/// No E2E encryption for now — only Cloudflare's at-rest encryption.

import { jsonError } from "./auth";
import { AuthError, verifyGoogleIdToken } from "./googleAuth";
import { verifyAppleIdToken } from "./appleAuth";
import { retryAfterSeconds, utcDay } from "./rateLimit";
import type { UsageCounter } from "./rateLimit";
import type { SyncStore, PushRecord } from "./syncStore";
import { mergeDeviceUsage, planFor } from "./usage";
import { carryUsageBeforeDeletion, restoreCarriedUsage } from "./usageCarryover";
import { expiresAtFor } from "./retention";
import { welcomeNewUser } from "./emailDelivery";

export const SESSION_TTL_MS = 365 * 24 * 3600 * 1000;
/// Sliding expiry: an authenticated request pushes expires_at back to a
/// full TTL, written at most once per this interval.
export const SESSION_RENEW_AFTER_MS = 24 * 3600 * 1000;
export const MAX_PUSH_RECORDS = 500;
export const MAX_PUSH_BODY = 1024 * 1024; // 1 MB
/// One file cap for every plan — 25 MB, matching the STT ceiling. Large
/// uploads are refused outright (413); we don't tier the file size.
export const MAX_FILE_BYTES = 25 * 1024 * 1024;
/// Uploads/day and the absolute request ceilings per plan tier.
export const USER_LIMITS: Record<string, { sync: number; files: number }> = {
  free: { sync: 2000, files: 30 },
  pro: { sync: 2000, files: 1000 },
};

export interface UserDeps {
  env: Env;
  syncStore?: SyncStore;
  counter: UsageCounter;
  now: () => Date;
  fetchFn: typeof fetch;
  waitUntil?: (task: Promise<unknown>) => void;
}

// ---------- helpers ----------

export function newSessionToken(): string {
  const bytes = new Uint8Array(32);
  crypto.getRandomValues(bytes);
  return btoa(String.fromCharCode(...bytes))
    .replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

export async function sha256Hex(s: string): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s));
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

/// R2 object key — the user prefix is what isolates tenants.
export function fileObjectKey(userId: string, attachmentId: string, thumb: boolean): string {
  return `u/${userId}/${attachmentId}${thumb ? "/thumb" : ""}`;
}

export function parseFilePath(pathname: string): { attachmentId: string; thumb: boolean } | null {
  const m = /^\/v1\/files\/([A-Za-z0-9_-]+)(\/thumb)?$/.exec(pathname);
  if (!m) return null;
  return { attachmentId: m[1], thumb: m[2] === "/thumb" };
}

interface Session {
  userId: string;
  tokenHash: string;
}

/// expires_at is stored in ms; a session is valid strictly before it.
export function isSessionLive(expiresAt: number, nowMs: number): boolean {
  return expiresAt > nowMs;
}

/// New expires_at when the session is due for renewal, else null.
export function renewedExpiry(expiresAt: number, nowMs: number): number | null {
  return expiresAt - nowMs < SESSION_TTL_MS - SESSION_RENEW_AFTER_MS
    ? nowMs + SESSION_TTL_MS
    : null;
}

async function touchSession(env: Env, tokenHash: string, expiresAt: number, nowMs: number) {
  const next = renewedExpiry(expiresAt, nowMs);
  if (next === null) return;
  await env.DB.prepare("UPDATE sessions SET expires_at = ? WHERE token_hash = ?")
    .bind(next, tokenHash).run();
}

export async function requireSession(request: Request, env: Env): Promise<Session | Response> {
  const token = request.headers.get("Authorization")?.replace(/^Bearer\s+/i, "") ?? "";
  if (!token) return jsonError(401, "session_invalid");
  const hash = await sha256Hex(token);
  const row = await env.DB
    .prepare("SELECT user_id, expires_at FROM sessions WHERE token_hash = ?")
    .bind(hash)
    .first<{ user_id: string; expires_at: number }>();
  const nowMs = Date.now();
  if (!row || !isSessionLive(row.expires_at, nowMs)) {
    return jsonError(401, "session_invalid");
  }
  await touchSession(env, hash, row.expires_at, nowMs);
  return { userId: row.user_id, tokenHash: hash };
}

async function userCap(
  userId: string, bucket: "sync" | "files", tier: string, deps: UserDeps
): Promise<Response | null> {
  // Pro has no daily sync/files ceiling — the caps brake free farming.
  if (tier === "pro") return null;
  const used = await deps.counter.increment(`u:${userId}`, bucket, utcDay(deps.now()));
  if (used > (USER_LIMITS[tier] ?? USER_LIMITS.free)[bucket]) {
    return Response.json(
      { error: "rate_limited" },
      { status: 429, headers: { "Retry-After": String(retryAfterSeconds(deps.now())) } }
    );
  }
  return null;
}

// ---------- auth ----------

export async function authGoogle(request: Request, deps: UserDeps): Promise<Response> {
  let body: { idToken?: unknown; deviceId?: unknown };
  try {
    body = await request.json();
  } catch {
    return jsonError(400, "invalid_json_body");
  }
  if (typeof body.idToken !== "string" || !body.idToken) return jsonError(400, "missing_id_token");
  const deviceId = typeof body.deviceId === "string" ? body.deviceId : null;

  const auds = (deps.env.GOOGLE_CLIENT_IDS ?? "")
    .split(",").map((s) => s.trim()).filter(Boolean);
  if (!auds.length) return jsonError(503, "auth_not_configured");

  let claims;
  try {
    claims = await verifyGoogleIdToken(body.idToken, auds, { fetch: deps.fetchFn });
  } catch (e) {
    if (e instanceof AuthError) return jsonError(401, e.code);
    throw e;
  }

  return verifiedOAuthSession(request, deps, "google", claims.sub, claims.email ?? null,
                              claims.name ?? null, deviceId);
}

export async function mintSession(request: Request, deps: UserDeps, userId: string,
                                  deviceId: string | null, passwordHash?: string): Promise<Response> {
  const token = newSessionToken();
  const hash = await sha256Hex(token);
  const now = deps.now().getTime();
  const session = deps.env.DB.prepare(`
    INSERT INTO sessions (token_hash, user_id, device_id, created_at, expires_at)
    SELECT ?, id, ?, ?, ? FROM users WHERE id = ?
      AND (? IS NULL OR EXISTS (SELECT 1 FROM credentials WHERE user_id = users.id AND password_hash = ?))
    RETURNING token_hash
  `).bind(hash, deviceId, now, now + SESSION_TTL_MS, userId, passwordHash ?? null, passwordHash ?? null);
  if (!await session.first()) return jsonError(401, "invalid_credentials");
  await restoreCarriedUsage(deps.env, userId, new Date(now));
  // Fold the device subject's current-week usage into the user subject.
  await mergeDeviceUsage(
    deps.env, deviceId ?? request.headers.get("X-Device-Token"), userId,
    request.headers.get("X-Time-Zone"), deps.now);
  const user = await deps.env.DB
    .prepare("SELECT id, email, name FROM users WHERE id = ?")
    .bind(userId)
    .first<{ id: string; email: string | null; name: string | null }>();
  return Response.json({ sessionToken: token, user });
}

export async function linkVerifiedIdentity(env: Env, provider: string, subject: string,
                                           email: string | null, name: string | null,
                                           now: number): Promise<{ userId: string; created: boolean }> {
  const normalized = email?.trim().toLowerCase() || null;
  const candidate = crypto.randomUUID();
  const identity = "SELECT user_id FROM identities WHERE provider = ? AND subject = ?";
  const byEmail = `SELECT i.user_id FROM identities i JOIN users u ON i.user_id = u.id
    WHERE lower(i.email) = ? ORDER BY u.email_verified DESC, u.created_at, u.id LIMIT 1`;
  const unverified = `SELECT id FROM users WHERE id = (${identity}) AND email_verified = 0`;
  const result = await env.DB.batch<{ user_id: string }>([
    env.DB.prepare(`
      INSERT INTO users (id, email, name, created_at, email_verified)
      SELECT ?, ?, ?, ?, 1 WHERE NOT EXISTS (${identity}) AND NOT EXISTS (${byEmail})
    `).bind(candidate, email ?? "", name, now, provider, subject, normalized),
    env.DB.prepare(`
      INSERT OR IGNORE INTO identities (provider, subject, user_id, email, created_at)
      VALUES (?, ?, COALESCE((${byEmail}), ?), ?, ?)
    `).bind(provider, subject, normalized, candidate, normalized, now),
    // First proof of ownership must not grant an old, unverified password
    // or pre-existing session access to the now verified mailbox account.
    env.DB.prepare(`DELETE FROM sessions WHERE user_id IN (${unverified}) AND ? IS NOT NULL`)
      .bind(provider, subject, normalized),
    env.DB.prepare(`DELETE FROM credentials WHERE user_id IN (${unverified}) AND ? IS NOT NULL`)
      .bind(provider, subject, normalized),
    env.DB.prepare(`DELETE FROM identities WHERE provider = 'password' AND user_id IN (${unverified}) AND ? IS NOT NULL`)
      .bind(provider, subject, normalized),
    env.DB.prepare(`UPDATE users SET email_verified = 1, name = COALESCE(NULLIF(name, ''), ?)
      WHERE id = (${identity}) AND ? IS NOT NULL`).bind(name, provider, subject, normalized),
    env.DB.prepare(identity).bind(provider, subject),
  ]);
  const userId = result.at(-1)?.results[0]?.user_id;
  if (!userId) throw new Error("Verified identity did not return a user");
  return { userId, created: userId === candidate };
}

async function verifiedOAuthSession(request: Request, deps: UserDeps, provider: string,
                                    subject: string, email: string | null, name: string | null,
                                    deviceId: string | null): Promise<Response> {
  const { userId, created } = await linkVerifiedIdentity(deps.env, provider, subject, email, name, deps.now().getTime());
  const response = await mintSession(request, deps, userId, deviceId);
  if (created && response.ok) welcomeNewUser(deps, email, userId);
  return response;
}

/// POST /v1/auth/apple {identityToken, nonce, name?}
/// Apple-verified sign-in; first-time names come from the credential.
export async function authApple(request: Request, deps: UserDeps): Promise<Response> {
  let body: { identityToken?: unknown; nonce?: unknown; name?: unknown; deviceId?: unknown };
  try {
    body = await request.json();
  } catch {
    return jsonError(400, "invalid_json_body");
  }
  if (typeof body.identityToken !== "string" || !body.identityToken) {
    return jsonError(400, "missing_identity_token");
  }
  if (typeof body.nonce !== "string" || !body.nonce) return jsonError(400, "missing_nonce");
  const deviceId = typeof body.deviceId === "string" ? body.deviceId : null;

  let claims;
  try {
    claims = await verifyAppleIdToken(body.identityToken, body.nonce,
                                      { fetch: deps.fetchFn });
  } catch (e) {
    if (e instanceof AuthError) return jsonError(401, e.code);
    throw e;
  }

  const name = typeof body.name === "string" && body.name.trim()
    ? body.name.trim().slice(0, 120) : null;
  const verified = claims.email_verified === true || claims.email_verified === "true";
  const email = verified && typeof claims.email === "string" ? claims.email : null;
  return verifiedOAuthSession(request, deps, "apple", claims.sub, email, name, deviceId);
}

export async function authLogout(request: Request, deps: UserDeps): Promise<Response> {
  const session = await requireSession(request, deps.env);
  if (session instanceof Response) return session;
  await deps.env.DB.prepare("DELETE FROM sessions WHERE token_hash = ?")
    .bind(session.tokenHash).run();
  return Response.json({ ok: true });
}

export async function me(request: Request, deps: UserDeps): Promise<Response> {
  const token = request.headers.get("Authorization")?.replace(/^Bearer\s+/i, "") ?? "";
  if (!token) return jsonError(401, "session_invalid");
  const hash = await sha256Hex(token);
  const nowMs = Date.now();
  // One query: the session row plus its user.
  const row = await deps.env.DB
    .prepare("SELECT u.id, u.email, u.name, s.expires_at FROM sessions s " +
             "JOIN users u ON u.id = s.user_id " +
             "WHERE s.token_hash = ? AND s.expires_at > ?")
    .bind(hash, nowMs)
    .first<{ id: string; email: string; name: string | null; expires_at: number }>();
  if (!row) return jsonError(401, "session_invalid");
  await touchSession(deps.env, hash, row.expires_at, nowMs);
  return Response.json({ user: { id: row.id, email: row.email, name: row.name } });
}

export async function deleteAccount(request: Request, deps: UserDeps): Promise<Response> {
  const session = await requireSession(request, deps.env);
  if (session instanceof Response) return session;
  const uid = session.userId;

  // R2 objects under the user prefix.
  if (deps.env.FILES) {
    let cursor: string | undefined;
    do {
      const page = await deps.env.FILES.list({ prefix: `u/${uid}/`, cursor });
      if (page.objects.length) {
        await deps.env.FILES.delete(page.objects.map((o) => o.key));
      }
      cursor = page.truncated ? page.cursor : undefined;
    } while (cursor);
  }
  // rc_events has no user column (webhook idempotency by event id) — nothing
  // per-user to remove there.
  await deps.env.DB.batch([
    ...await carryUsageBeforeDeletion(deps.env, uid, deps.now()),
    deps.env.DB.prepare("DELETE FROM records WHERE user_id = ?").bind(uid),
    deps.env.DB.prepare("DELETE FROM files WHERE user_id = ?").bind(uid),
    deps.env.DB.prepare("DELETE FROM sessions WHERE user_id = ?").bind(uid),
    deps.env.DB.prepare("DELETE FROM identities WHERE user_id = ?").bind(uid),
    deps.env.DB.prepare("DELETE FROM credentials WHERE user_id = ?").bind(uid),
    deps.env.DB.prepare("DELETE FROM plans WHERE user_id = ?").bind(uid),
    deps.env.DB.prepare("DELETE FROM usage WHERE subject = ?").bind(`user:${uid}`),
    deps.env.DB.prepare("DELETE FROM usage_carry_claims WHERE user_id = ?").bind(uid),
    deps.env.DB.prepare("DELETE FROM user_sync_state WHERE user_id = ?").bind(uid),
    deps.env.DB.prepare("DELETE FROM users WHERE id = ?").bind(uid),
  ]);
  return Response.json({ ok: true });
}

// ---------- sync ----------

export async function syncPush(request: Request, deps: UserDeps): Promise<Response> {
  const session = await requireSession(request, deps.env);
  if (session instanceof Response) return session;
  if (!deps.syncStore) return jsonError(503, "sync_not_configured");
  const plan = await planFor(deps.env, session.userId);
  const used = plan.tier === "pro"
    ? 0 // Pro: no daily sync ceiling — the cap brakes free farming only.
    : await deps.counter.increment(`u:${session.userId}`, "sync", utcDay(deps.now()));
  if (used > (USER_LIMITS[plan.tier] ?? USER_LIMITS.free).sync) {
    return Response.json(
      { error: "rate_limited" },
      { status: 429, headers: { "Retry-After": String(retryAfterSeconds(deps.now())) } }
    );
  }

  const len = Number(request.headers.get("content-length") ?? 0);
  if (len > MAX_PUSH_BODY) return jsonError(413, "body_too_large");
  let body: { records?: unknown };
  try {
    body = await request.json();
  } catch {
    return jsonError(400, "invalid_json_body");
  }
  if (!Array.isArray(body.records) || body.records.length > MAX_PUSH_RECORDS) {
    return jsonError(400, "invalid_records");
  }
  const records: PushRecord[] = [];
  for (const r of body.records as Record<string, unknown>[]) {
    if (typeof r?.tbl !== "string" || typeof r?.id !== "string"
        || typeof r?.updatedAt !== "number") {
      return jsonError(400, "invalid_records");
    }
    records.push({
      tbl: r.tbl,
      id: r.id,
      updatedAt: r.updatedAt,
      deletedAt: typeof r.deletedAt === "number" ? r.deletedAt : null,
      deviceId: typeof r.deviceId === "string" ? r.deviceId : undefined,
      data: r.data ?? {},
    });
  }
  const result = await deps.syncStore.push(session.userId, records);
  await removeAttachmentFiles(deps, session.userId, records, result.applied);
  return Response.json(result);
}

/// When a pushed attachment record is a tombstone, its binaries and the
/// files index rows must go too — nothing of a deleted record is retained.
/// Idempotent: re-pushing an already-deleted record lands in `stale`, not
/// `applied`, so this only ever runs once per delete.
async function removeAttachmentFiles(
  deps: UserDeps, userId: string, records: PushRecord[], applied: string[]
): Promise<void> {
  const doomed = records.filter(
    (r) => r.tbl === "attachment" && r.deletedAt != null && applied.includes(r.id)
  );
  if (!doomed.length) return;
  if (deps.env.FILES) {
    const keys = doomed.flatMap((r) => [
      fileObjectKey(userId, r.id, false),
      fileObjectKey(userId, r.id, true),
    ]);
    await deps.env.FILES.delete(keys);
  }
  const fileKeys = doomed.flatMap((r) => [r.id, `${r.id}/thumb`]);
  await deps.env.DB
    .prepare(
      `DELETE FROM files WHERE user_id = ? AND key IN (${fileKeys.map(() => "?").join(",")})`
    )
    .bind(userId, ...fileKeys)
    .run();
}

export async function syncPull(request: Request, deps: UserDeps): Promise<Response> {
  const session = await requireSession(request, deps.env);
  if (session instanceof Response) return session;
  if (!deps.syncStore) return jsonError(503, "sync_not_configured");
  const plan = await planFor(deps.env, session.userId);
  const used = plan.tier === "pro"
    ? 0 // Pro: no daily sync ceiling — the cap brakes free farming only.
    : await deps.counter.increment(`u:${session.userId}`, "sync", utcDay(deps.now()));
  if (used > (USER_LIMITS[plan.tier] ?? USER_LIMITS.free).sync) {
    return Response.json(
      { error: "rate_limited" },
      { status: 429, headers: { "Retry-After": String(retryAfterSeconds(deps.now())) } }
    );
  }

  const url = new URL(request.url);
  const cursor = Math.max(0, Number(url.searchParams.get("cursor") ?? "0") || 0);
  const limit = Math.min(500, Math.max(1, Number(url.searchParams.get("limit") ?? "500") || 500));
  // The client's cursor points at purged rows — it can never see the
  // tombstones it missed, so it must resync from scratch and drop orphans.
  if (cursor > 0 && cursor < (await deps.syncStore.purgedBeforeSeq(session.userId))) {
    return Response.json({ resync: true });
  }
  const result = await deps.syncStore.pull(session.userId, cursor, limit);
  return Response.json(result);
}

// ---------- tombstone purge (daily cron) ----------

export const TOMBSTONE_TTL_MS = 30 * 24 * 3600 * 1000;

/// Hard-delete tombstones older than 30 days and remember the highest
/// server_seq dropped per user, so stale cursors can be told to resync.
export async function purgeTombstones(env: Env, nowMs: number): Promise<void> {
  const cutoff = nowMs - TOMBSTONE_TTL_MS;
  await env.DB.batch([
    env.DB.prepare(
      "INSERT INTO user_sync_state (user_id, purged_before_seq) " +
        "SELECT user_id, MAX(server_seq) FROM records " +
        "WHERE deleted_at IS NOT NULL AND deleted_at < ? GROUP BY user_id " +
        "ON CONFLICT (user_id) DO UPDATE SET " +
        "purged_before_seq = MAX(user_sync_state.purged_before_seq, excluded.purged_before_seq)"
    ).bind(cutoff),
    env.DB.prepare(
      "DELETE FROM records WHERE deleted_at IS NOT NULL AND deleted_at < ?"
    ).bind(cutoff),
  ]);
}

// ---------- files ----------

const HEIC_BRANDS = new Set(["heic", "heix", "heis", "hevc", "hevx", "mif1", "msf1"]);

/// MIME whitelist by magic bytes, not the client header — the cloud bucket
/// only ever holds what the app captures: jpeg, heic, png, pdf.
export function sniffMime(bytes: Uint8Array): string | null {
  if (bytes.length >= 3 && bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) {
    return "image/jpeg";
  }
  if (bytes.length >= 4 && bytes[0] === 0x89 && bytes[1] === 0x50
      && bytes[2] === 0x4e && bytes[3] === 0x47) {
    return "image/png";
  }
  if (bytes.length >= 5 && bytes[0] === 0x25 && bytes[1] === 0x50
      && bytes[2] === 0x44 && bytes[3] === 0x46 && bytes[4] === 0x2d) {
    return "application/pdf";
  }
  // ISO-BMFF: "....ftyp<brand>" — heic/heix/hevc/heis family.
  if (bytes.length >= 12
      && bytes[4] === 0x66 && bytes[5] === 0x74 && bytes[6] === 0x79 && bytes[7] === 0x70) {
    const brand = String.fromCharCode(...bytes.slice(8, 12));
    if (HEIC_BRANDS.has(brand)) return "image/heic";
  }
  return null;
}

export async function filePut(request: Request, deps: UserDeps,
                              attachmentId: string, thumb: boolean): Promise<Response> {
  const session = await requireSession(request, deps.env);
  if (session instanceof Response) return session;
  if (!deps.env.FILES) return jsonError(503, "files_not_configured");
  const plan = await planFor(deps.env, session.userId);
  const capped = await userCap(session.userId, "files", plan.tier, deps);
  if (capped) return capped;

  const maxBytes = MAX_FILE_BYTES;
  const len = Number(request.headers.get("content-length") ?? 0);
  if (len > maxBytes) return jsonError(413, "file_too_large");
  const sha256 = request.headers.get("x-file-sha256") ?? null;
  if (!request.body) return jsonError(400, "missing_body");

  // Read the body to verify magic bytes — the declared mime is not trusted.
  const bytes = new Uint8Array(await request.arrayBuffer());
  if (bytes.length > maxBytes) return jsonError(413, "file_too_large");
  if (!bytes.length) return jsonError(400, "missing_body");
  const mime = sniffMime(bytes);
  if (!mime) return jsonError(415, "unsupported_file_type");

  const key = fileObjectKey(session.userId, attachmentId, thumb);
  await deps.env.FILES.put(key, bytes, {
    httpMetadata: { contentType: mime },
    customMetadata: sha256 ? { sha256 } : undefined,
  });
  const nowMs = Date.now();
  await deps.env.DB
    .prepare(
      "INSERT INTO files (user_id, key, size, mime, sha256, created_at, expires_at) " +
        "VALUES (?, ?, ?, ?, ?, ?, ?) " +
        "ON CONFLICT (user_id, key) DO UPDATE SET size = excluded.size, mime = excluded.mime, " +
        "sha256 = excluded.sha256, created_at = excluded.created_at, " +
        "expires_at = excluded.expires_at, expired = 0"
    )
    .bind(session.userId, `${attachmentId}${thumb ? "/thumb" : ""}`, bytes.length,
          mime, sha256, nowMs, expiresAtFor(plan, nowMs))
    .run();
  return Response.json({ ok: true, key });
}

/// The files-index row for an attachment key; used by GET + status to answer
/// 410 instead of 404 once the cloud copy is gone.
async function fileRow(env: Env, userId: string, key: string) {
  return env.DB
    .prepare("SELECT expires_at, expired FROM files WHERE user_id = ? AND key = ?")
    .bind(userId, key)
    .first<{ expires_at: number | null; expired: number }>();
}

export function fileExpiredResponse(): Response {
  return Response.json({ error: "cloud_copy_expired", plan: "free" }, { status: 410 });
}

export async function fileGet(request: Request, deps: UserDeps,
                              attachmentId: string, thumb: boolean): Promise<Response> {
  const session = await requireSession(request, deps.env);
  if (session instanceof Response) return session;
  if (!deps.env.FILES) return jsonError(503, "files_not_configured");
  const plan = await planFor(deps.env, session.userId);
  const capped = await userCap(session.userId, "files", plan.tier, deps);
  if (capped) return capped;

  const fileKey = `${attachmentId}${thumb ? "/thumb" : ""}`;
  const row = await fileRow(deps.env, session.userId, fileKey);
  if (row && (row.expired === 1 || (row.expires_at !== null && row.expires_at <= Date.now()))) {
    return fileExpiredResponse();
  }

  const key = fileObjectKey(session.userId, attachmentId, thumb);
  const obj = await deps.env.FILES.get(key);
  if (!obj) return jsonError(404, "file_not_found");
  return new Response(obj.body, {
    headers: {
      "Content-Type": obj.httpMetadata?.contentType ?? "application/octet-stream",
      "Content-Length": String(obj.size),
    },
  });
}

/// POST /v1/files/status {ids:[…]} — per-attachment cloud state so the app
/// can caption "kept until <date>" or show the expired state upfront.
export async function filesStatus(request: Request, deps: UserDeps): Promise<Response> {
  const session = await requireSession(request, deps.env);
  if (session instanceof Response) return session;
  let body: { ids?: unknown };
  try {
    body = await request.json();
  } catch {
    return jsonError(400, "invalid_json_body");
  }
  if (!Array.isArray(body.ids) || body.ids.length > 100
      || !body.ids.every((i) => typeof i === "string" && /^[A-Za-z0-9_-]+$/.test(i))) {
    return jsonError(400, "invalid_ids");
  }
  const now = Date.now();
  const out: Record<string, { state: string; expiresAt?: string }> = {};
  for (const id of body.ids as string[]) {
    const row = await fileRow(deps.env, session.userId, id);
    if (!row) {
      out[id] = { state: "missing" };
    } else if (row.expired === 1 || (row.expires_at !== null && row.expires_at <= now)) {
      out[id] = { state: "expired" };
    } else if (row.expires_at !== null) {
      out[id] = { state: "expiring", expiresAt: new Date(row.expires_at).toISOString() };
    } else {
      out[id] = { state: "available" };
    }
  }
  return Response.json(out);
}
