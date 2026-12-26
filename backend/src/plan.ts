/// Plan + usage endpoints: GET /v1/usage, POST /v1/usage/voice,
/// POST /v1/revenuecat/webhook (RevenueCat → plans), POST /v1/plan/refresh
/// (pulls the subscriber from the RevenueCat REST API).
import { jsonError } from "./auth";
import { sha256Hex, isSessionLive } from "./userSync";
import {
  ANON_AI_LIMIT, PLAN_LIMITS, VOICE_MAX_SECONDS_PER_CALL, VOICE_MAX_WORDS_PER_CALL,
  addUsage, effectiveAi, limitsFor, planFor, quotaError, readUsage, resolveSubject,
  type Plan, type UsageRow,
  validTimeZone, weekInfo,
} from "./usage";
import { recomputeFileExpiry } from "./retention";

/// Session when present; unlike requireSession this doesn't 401 — device
/// subjects need the same endpoints. `null` = signed out.
export async function optionalUserId(request: Request, env: Env): Promise<string | null> {
  const token = request.headers.get("Authorization")?.replace(/^Bearer\s+/i, "") ?? "";
  if (!token) return null;
  const row = await env.DB
    .prepare("SELECT user_id, expires_at FROM sessions WHERE token_hash = ?")
    .bind(await sha256Hex(token))
    .first<{ user_id: string; expires_at: number }>();
  return row && isSessionLive(row.expires_at, Date.now()) ? row.user_id : null;
}

export async function requireUserId(request: Request, env: Env): Promise<string | Response> {
  const uid = await optionalUserId(request, env);
  return uid ?? jsonError(401, "session_invalid");
}

// ---------- GET /v1/usage ----------

export async function usageGet(request: Request, env: Env, now: () => Date): Promise<Response> {
  const subject = await resolveSubject(request, env);
  if (!subject.userId && subject.subject === "device:") {
    return jsonError(401, "missing_device_token");
  }
  const info = weekInfo(now(), validTimeZone(request.headers.get("X-Time-Zone")));
  // One D1 batch: the plan row (cache check AND plan data) and the usage
  // row — two sequential round-trips collapse into one.
  const [planRows, usageRows] = await env.DB.batch([
    env.DB.prepare(
      "SELECT tier, expires_at, updated_at FROM plans WHERE user_id = ?"
    ).bind(subject.userId ?? ""),
    env.DB.prepare(
      "SELECT ai, ai_half, voice_words, voice_seconds FROM usage WHERE subject = ? AND week = ?"
    ).bind(subject.subject, info.week),
  ]);
  let planRow = planRows.results?.[0] as
    | { tier: string; expires_at: number; updated_at: number } | undefined;
  // Lazy plan refresh: no row yet (or stale) and the secret is configured.
  if (subject.userId && env.RC_SECRET_KEY
      && (!planRow || planRow.updated_at < Date.now() - REFRESH_CACHE_MS)) {
    await refreshFromRevenueCat(env, subject.userId);
    planRow = (await env.DB
      .prepare("SELECT tier, expires_at, updated_at FROM plans WHERE user_id = ?")
      .bind(subject.userId)
      .first<{ tier: string; expires_at: number; updated_at: number }>()) ?? undefined;
  }
  const nowMs = Date.now();
  const plan: Plan = {
    tier: planRow && planRow.tier === "pro" && planRow.expires_at > nowMs ? "pro" : "free",
    expiresAt: planRow ? planRow.expires_at : null,
  };
  const limits = subject.userId && !subject.unverified
    ? await limitsFor(env, plan, subject.userId)
    : subject.unverified
      ? { ...PLAN_LIMITS[plan.tier], ai: ANON_AI_LIMIT }
      : PLAN_LIMITS[plan.tier];
  const usage = (usageRows.results?.[0] as UsageRow | undefined)
    ?? { ai: 0, ai_half: 0, voice_words: 0, voice_seconds: 0 };
  return Response.json({
    plan: plan.tier,
    expiresAt: plan.expiresAt ? new Date(plan.expiresAt).toISOString() : null,
    week: { start: info.start, resetsAt: info.resetsAt },
    ai: { used: Math.min(effectiveAi(usage), limits.ai), limit: limits.ai },
    voice: {
      words: Math.min(usage.voice_words, limits.voiceWords), wordLimit: limits.voiceWords,
      seconds: Math.min(usage.voice_seconds, limits.voiceSeconds), secondLimit: limits.voiceSeconds,
    },
  });
}

// ---------- POST /v1/usage/voice ----------

export async function usageVoice(request: Request, env: Env, now: () => Date): Promise<Response> {
  const subject = await resolveSubject(request, env);
  if (!subject.userId && subject.subject === "device:") {
    return jsonError(401, "missing_device_token");
  }
  let body: { words?: unknown; seconds?: unknown };
  try {
    body = await request.json();
  } catch {
    return jsonError(400, "invalid_json_body");
  }
  const words = Math.min(VOICE_MAX_WORDS_PER_CALL,
    Math.max(0, Math.floor(Number(body.words) || 0)));
  const seconds = Math.min(VOICE_MAX_SECONDS_PER_CALL,
    Math.max(0, Math.floor(Number(body.seconds) || 0)));
  const info = weekInfo(now(), validTimeZone(request.headers.get("X-Time-Zone")));
  const plan = await planFor(env, subject.userId);
  const limits = await limitsFor(env, plan,
    subject.unverified ? null : subject.userId);
  const row = await addUsage(env, subject.subject, info.week, 0, words, seconds);
  if (row.voice_words > limits.voiceWords || row.voice_seconds > limits.voiceSeconds) {
    return quotaError("voice", info.resetsAt);
  }
  return Response.json({
    voice: {
      words: row.voice_words, wordLimit: limits.voiceWords,
      seconds: row.voice_seconds, secondLimit: limits.voiceSeconds,
    },
  });
}

// ---------- plans upsert ----------

/// 2100-01-01: sentinel for a non-expiring entitlement (expires_at is NOT NULL).
const NON_EXPIRING_MS = Date.UTC(2100, 0, 1);

/// `expiresAt` in the past reads as free (planFor checks it).
async function upsertPlan(env: Env, userId: string, expiresAt: number): Promise<void> {
  await env.DB
    .prepare(
      "INSERT INTO plans (user_id, tier, expires_at, original_transaction_id, environment, updated_at) " +
        "VALUES (?, 'pro', ?, NULL, 'revenuecat', ?) " +
        "ON CONFLICT (user_id) DO UPDATE SET " +
        "tier = 'pro', expires_at = excluded.expires_at, " +
        "environment = excluded.environment, updated_at = excluded.updated_at"
    )
    .bind(userId, expiresAt, Date.now())
    .run();
  // Retention follows the plan: pro clears expiries, a lapse re-adds them
  // with the 7-day grace counted from the lapse.
  await recomputeFileExpiry(env, userId);
}

// ---------- POST /v1/revenuecat/webhook ----------

const RC_ACTIVE_EVENTS = new Set([
  "INITIAL_PURCHASE", "RENEWAL", "UNCANCELLATION", "PRODUCT_CHANGE", "TRANSFER",
]);
/// Still-active-until-expiry events: keep pro while expiration_at_ms is
/// in the future (CANCELLATION is a cancel, not a refund; BILLING_ISSUE
/// keeps pro through the grace period).
const RC_GRACE_EVENTS = new Set(["CANCELLATION", "BILLING_ISSUE"]);

interface RcEvent {
  id?: string;
  type?: string;
  app_user_id?: string;
  expiration_at_ms?: number | null;
}

export async function revenuecatWebhook(request: Request, env: Env): Promise<Response> {
  if (!env.RC_WEBHOOK_SECRET) return jsonError(503, "webhook_not_configured");
  const auth = (request.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "").trim();
  if (auth !== env.RC_WEBHOOK_SECRET.trim()) {
    return jsonError(401, "webhook_unauthorized");
  }
  let body: { event?: RcEvent };
  try {
    body = await request.json();
  } catch {
    return jsonError(400, "invalid_json_body");
  }
  const event = body.event ?? {};
  const userId = event.app_user_id ?? "";
  if (!userId || userId.startsWith("$RCAnonymousID:")) {
    return Response.json({ ok: true, ignored: true });
  }
  // Idempotent by event id.
  if (event.id) {
    const seen = await env.DB
      .prepare("SELECT id FROM rc_events WHERE id = ?").bind(event.id)
      .first<{ id: string }>();
    if (seen) return Response.json({ ok: true, duplicate: true });
    await env.DB
      .prepare("INSERT INTO rc_events (id, at) VALUES (?, ?)")
      .bind(event.id, Date.now()).run();
  }
  const expiresAt = event.expiration_at_ms ? Number(event.expiration_at_ms) : NON_EXPIRING_MS;
  if (event.type && RC_ACTIVE_EVENTS.has(event.type)) {
    await upsertPlan(env, userId, expiresAt);
  } else if (event.type && RC_GRACE_EVENTS.has(event.type)) {
    // Keep pro until the paid-through date; past → expired.
    if (expiresAt > Date.now()) await upsertPlan(env, userId, expiresAt);
  } else if (event.type === "EXPIRATION") {
    await upsertPlan(env, userId, event.expiration_at_ms ? Number(event.expiration_at_ms) : Date.now());
  }
  return Response.json({ ok: true });
}

// ---------- POST /v1/plan/refresh ----------

const REFRESH_CACHE_MS = 10 * 60 * 1000;

type Fetcher = (input: string, init?: RequestInit) => Promise<Response>;

/// GET the RevenueCat subscriber and upsert plans. No secret configured →
/// a no-op, so self-hosted/dev builds behave as Free without crashing.
export async function refreshFromRevenueCat(
  env: Env, userId: string, fetcher: Fetcher = fetch
): Promise<void> {
  if (!env.RC_SECRET_KEY) return;
  let res: Response;
  try {
    res = await fetcher(`https://api.revenuecat.com/v1/subscribers/${encodeURIComponent(userId)}`, {
      headers: { Authorization: `Bearer ${env.RC_SECRET_KEY}` },
    });
  } catch {
    return;
  }
  if (!res.ok) return;
  const body = await res.json().catch(() => null) as {
    subscriber?: { entitlements?: Record<string, { expires_date?: string | null } | null> | null };
  } | null;
  // Entitlement id is "pro" by convention; match case-insensitively.
  const ents = body?.subscriber?.entitlements ?? {};
  const pro = Object.entries(ents).find(([k]) => k.toLowerCase() === "pro")?.[1];
  // expires_date null = non-expiring entitlement → store NULL, not epoch 0
  // (epoch reads as expired). No entitlement → drop the row so planFor
  // reads free.
  if (!pro) {
    // Keep the plans row when it exists: its expiry anchors the 7-day file
    // grace. planFor already reads a lapsed row as free.
    await recomputeFileExpiry(env, userId);
    // Sentinel row marks "checked, no entitlement" — without it usageGet's
    // lazy refresh bypasses REFRESH_CACHE_MS and hits RC on every call.
    // ON CONFLICT only bumps updated_at so a lapsed-pro expiry survives.
    await env.DB
      .prepare("INSERT INTO plans (user_id, tier, expires_at, updated_at) " +
               "VALUES (?, 'free', 0, ?) " +
               "ON CONFLICT (user_id) DO UPDATE SET updated_at = excluded.updated_at")
      .bind(userId, Date.now())
      .run();
    return;
  }
  const expires = pro.expires_date ?? null;
  const expiresAt = expires ? Date.parse(expires) : NON_EXPIRING_MS;
  await upsertPlan(env, userId, Number.isFinite(expiresAt) ? expiresAt : NON_EXPIRING_MS);
}

export async function planRefresh(request: Request, env: Env,
                                  fetcher: Fetcher = fetch): Promise<Response> {
  const userId = await requireUserId(request, env);
  if (userId instanceof Response) return userId;
  // Explicit refresh (post-purchase): always hit RevenueCat; the 10-minute
  // cache only applies to the lazy path in GET /v1/usage.
  await refreshFromRevenueCat(env, userId, fetcher);
  const plan = await planFor(env, userId);
  return Response.json({
    plan: plan.tier,
    expiresAt: plan.expiresAt ? new Date(plan.expiresAt).toISOString() : null,
  });
}
