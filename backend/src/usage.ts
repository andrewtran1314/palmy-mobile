/// Weekly usage + plan enforcement. Limits live here, in one module:
/// free is the real cap; pro is a high fair-use backstop — effectively unlimited, meters hidden on Pro.
import { jsonError } from "./auth";

export const PLAN_LIMITS = {
  free: { ai: 50, voiceWords: 1500, voiceSeconds: 1800 },
  // pro: "unlimited" marketed, backed by a high fair-use cap ≈ 30 h/week of
  // recorded audio — unreachable for real users, bounds deliberate burn to
  // roughly the subscription price itself (~$15/mo at Soniox rt pricing).
  pro: { ai: 20000, voiceWords: 500000, voiceSeconds: 108000 },
} as const;

/// Not-signed-in subjects get a small weekly AI allowance — device tokens
/// are rotatable, so it can't be the full Free tier.
export const ANON_AI_LIMIT = 10;

export type PlanTier = keyof typeof PLAN_LIMITS;

export const VOICE_MAX_WORDS_PER_CALL = 2000;
export const VOICE_MAX_SECONDS_PER_CALL = 600;

// ---------- time zone + week ----------

export function validTimeZone(tz: string | null | undefined): string {
  if (!tz) return "UTC";
  try {
    new Intl.DateTimeFormat("en-US", { timeZone: tz });
    return tz;
  } catch {
    return "UTC";
  }
}

const WD: Record<string, number> = {
  Sun: 0, Mon: 1, Tue: 2, Wed: 3, Thu: 4, Fri: 5, Sat: 6,
};

function tzParts(now: Date, tz: string) {
  const fmt = new Intl.DateTimeFormat("en-CA", {
    timeZone: tz,
    year: "numeric", month: "2-digit", day: "2-digit",
    hour: "2-digit", minute: "2-digit", second: "2-digit",
    hourCycle: "h23", weekday: "short",
  });
  const parts: Record<string, string> = {};
  for (const p of fmt.formatToParts(now)) parts[p.type] = p.value;
  return {
    year: +parts.year, month: +parts.month, day: +parts.day,
    hour: +parts.hour === 24 ? 0 : +parts.hour,
    minute: +parts.minute, second: +parts.second,
    weekday: WD[parts.weekday] ?? 0,
  };
}

/// Offset of `tz` at the UTC instant `utcMs` — the rendered local time
/// reinterpreted as UTC minus the real instant.
function tzOffsetMs(tz: string, utcMs: number): number {
  const p = tzParts(new Date(utcMs), tz);
  return Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute, p.second) - utcMs;
}

/// UTC instant of 00:00 local on the given local calendar date in `tz`.
/// One refinement pass absorbs a DST transition inside the day.
function localMidnightUtc(y: number, m: number, d: number, tz: string): number {
  const guess = Date.UTC(y, m - 1, d);
  let t = guess - tzOffsetMs(tz, guess);
  t = guess - tzOffsetMs(tz, t);
  return t;
}

function isoWeek(y: number, m: number, d: number): { year: number; week: number } {
  const date = new Date(Date.UTC(y, m - 1, d));
  const day = (date.getUTCDay() + 6) % 7; // Mon = 0
  date.setUTCDate(date.getUTCDate() - day + 3); // Thursday of this week
  const firstThursday = new Date(Date.UTC(date.getUTCFullYear(), 0, 4));
  const fday = (firstThursday.getUTCDay() + 6) % 7;
  firstThursday.setUTCDate(firstThursday.getUTCDate() - fday + 3);
  const week = 1 + Math.round((date.getTime() - firstThursday.getTime()) / (7 * 86400000));
  return { year: date.getUTCFullYear(), week };
}

export interface WeekInfo {
  week: string;
  start: string;
  resetsAt: string;
}

/// The ISO week of the Monday 00:00 boundary containing `now` in `tz`.
export function weekInfo(now: Date, tz: string): WeekInfo {
  tz = validTimeZone(tz);
  const p = tzParts(now, tz);
  const daysSinceMon = (p.weekday + 6) % 7;
  const monday = new Date(Date.UTC(p.year, p.month - 1, p.day) - daysSinceMon * 86400000);
  const y = monday.getUTCFullYear(), m = monday.getUTCMonth() + 1, d = monday.getUTCDate();
  const { year: iy, week: iw } = isoWeek(y, m, d);
  const start = localMidnightUtc(y, m, d, tz);
  const next = new Date(monday.getTime() + 7 * 86400000);
  const resetsAt = localMidnightUtc(
    next.getUTCFullYear(), next.getUTCMonth() + 1, next.getUTCDate(), tz);
  return {
    week: `${iy}-W${String(iw).padStart(2, "0")}`,
    start: new Date(start).toISOString(),
    resetsAt: new Date(resetsAt).toISOString(),
  };
}

// ---------- subject + plan ----------

export interface Subject {
  subject: string; // "user:<id>" or "device:<token>"
  userId: string | null;
  /// Password accounts before verification get the anonymous AI cap.
  unverified?: boolean;
}

/// `user:<id>` when the request carries a valid session, else
/// `device:<X-Device-Token>`. AI endpoints authenticate the device first,
/// so a missing/invalid session falls back to the device silently.
export async function resolveSubject(request: Request, env: Env): Promise<Subject> {
  const token = request.headers.get("Authorization")?.replace(/^Bearer\s+/i, "") ?? "";
  if (token) {
    const enc = new TextEncoder();
    const dig = await crypto.subtle.digest("SHA-256", enc.encode(token));
    const hash = [...new Uint8Array(dig)].map((b) => b.toString(16).padStart(2, "0")).join("");
    const row = await env.DB
      .prepare("SELECT s.user_id, s.expires_at, u.email_verified FROM sessions s " +
               "JOIN users u ON u.id = s.user_id WHERE s.token_hash = ?")
      .bind(hash)
      .first<{ user_id: string; expires_at: number; email_verified: number }>();
    if (row && row.expires_at > Date.now()) {
      return { subject: `user:${row.user_id}`, userId: row.user_id,
               unverified: row.email_verified === 0 };
    }
  }
  return { subject: `device:${request.headers.get("X-Device-Token") ?? ""}`, userId: null };
}

export interface Plan {
  tier: PlanTier;
  expiresAt: number | null;
}

// ---------- referral bonus ----------

/// Per redeemed friend (referee AND referrer get the same bonus). Capped so
/// the extra allowance stays a perk, not an exploit.
export const REFERRAL_BONUS = { ai: 25, voiceWords: 0, voiceSeconds: 0 } as const;
export const REFERRAL_MAX_REFERRALS = 10;

/// Bonus counters: capped count of friends the user referred + 1 if they
/// were referred themselves. Signed-out/device subjects get none.
export async function referralBonus(env: Env, userId: string | null) {
  if (!userId) return { ai: 0, voiceWords: 0, voiceSeconds: 0, joined: 0 };
  const row = await env.DB
    .prepare(
      "SELECT " +
        "(SELECT COUNT(*) FROM referral_redemptions WHERE referrer_id = ?) AS refs, " +
        "(SELECT COUNT(*) FROM referral_redemptions WHERE referee_id = ?) AS mine"
    )
    .bind(userId, userId)
    .first<{ refs: number; mine: number }>();
  const joined = row?.refs ?? 0;
  const n = Math.min(joined, REFERRAL_MAX_REFERRALS) + (row?.mine ? 1 : 0);
  return {
    ai: n * REFERRAL_BONUS.ai,
    voiceWords: n * REFERRAL_BONUS.voiceWords,
    voiceSeconds: n * REFERRAL_BONUS.voiceSeconds,
    joined,
  };
}

/// Plan limits + referral bonus. Only verified signed-in users earn bonus —
/// anonymous/device subjects keep the anonymous cap.
export async function limitsFor(env: Env, plan: Plan, userId: string | null) {
  const base = PLAN_LIMITS[plan.tier];
  const b = await referralBonus(env, userId);
  return {
    ai: base.ai + b.ai,
    voiceWords: base.voiceWords + b.voiceWords,
    voiceSeconds: base.voiceSeconds + b.voiceSeconds,
  };
}

/// Expired plans read as free. Devices have no plan row → free.
export async function planFor(env: Env, userId: string | null): Promise<Plan> {
  if (!userId) return { tier: "free", expiresAt: null };
  const row = await env.DB
    .prepare("SELECT tier, expires_at FROM plans WHERE user_id = ?")
    .bind(userId)
    .first<{ tier: string; expires_at: number }>();
  if (row && row.tier === "pro" && row.expires_at > Date.now()) {
    return { tier: "pro", expiresAt: row.expires_at };
  }
  return { tier: "free", expiresAt: row ? row.expires_at : null };
}

// ---------- counters ----------

export interface UsageRow {
  ai: number;
  ai_half: number;
  voice_words: number;
  voice_seconds: number;
}

/// Off-topic queries count 0.5 — two halves round up to one use.
export function effectiveAi(row: UsageRow): number {
  return row.ai + Math.ceil(row.ai_half / 2);
}

export async function readUsage(env: Env, subject: string, week: string): Promise<UsageRow> {
  const row = await env.DB
    .prepare("SELECT ai, ai_half, voice_words, voice_seconds FROM usage WHERE subject = ? AND week = ?")
    .bind(subject, week)
    .first<UsageRow>();
  return row ?? { ai: 0, ai_half: 0, voice_words: 0, voice_seconds: 0 };
}

/// Atomic add; returns the post-increment row. Call BEFORE the model call —
/// the increment is the check, so over-limit requests still consume nothing
/// extra (they add 1 and are rejected, matching the counted attempt).
export async function addUsage(
  env: Env, subject: string, week: string,
  ai: number, voiceWords: number, voiceSeconds: number
): Promise<UsageRow> {
  const row = await env.DB
    .prepare(
      "INSERT INTO usage (subject, week, ai, voice_words, voice_seconds, updated_at) " +
        "VALUES (?, ?, ?, ?, ?, ?) " +
        "ON CONFLICT (subject, week) DO UPDATE SET " +
        "ai = ai + excluded.ai, " +
        "voice_words = voice_words + excluded.voice_words, " +
        "voice_seconds = voice_seconds + excluded.voice_seconds, " +
        "updated_at = excluded.updated_at " +
        "RETURNING ai, ai_half, voice_words, voice_seconds"
    )
    .bind(subject, week, ai, voiceWords, voiceSeconds, Date.now())
    .first<UsageRow>();
  return row ?? { ai, ai_half: 0, voice_words: voiceWords, voice_seconds: voiceSeconds };
}

/// An off-topic query was already pre-charged a whole use by countAi —
/// swap it for a half.
export async function chargeHalfAi(gate: UsageGate): Promise<void> {
  await gate.env.DB
    .prepare(
      "UPDATE usage SET ai = MAX(0, ai - 1), ai_half = ai_half + 1 " +
        "WHERE subject = ? AND week = ?"
    )
    .bind(gate.subject.subject, gate.info.week)
    .run();
}

export function quotaError(kind: "ai" | "voice", resetsAt: string): Response {
  return Response.json({ error: "quota_exceeded", kind, resetsAt }, { status: 402 });
}

export interface UsageGate {
  env: Env;
  subject: Subject;
  info: WeekInfo;
  plan: Plan;
  /// Set once countAi charged this request (refundAi gives it back).
  charged?: boolean;
}

export async function usageGate(request: Request, env: Env, now: () => Date): Promise<UsageGate> {
  const subject = await resolveSubject(request, env);
  const info = weekInfo(now(), validTimeZone(request.headers.get("X-Time-Zone")));
  const plan = await planFor(env, subject.userId);
  return { env, subject, info, plan };
}

/// +1 AI read/search. Returns the 402 response when over the plan limit.
/// Anonymous (device) subjects are capped at ANON_AI_LIMIT regardless of plan.
export async function countAi(gate: UsageGate): Promise<Response | null> {
  const row = await addUsage(gate.env, gate.subject.subject, gate.info.week, 1, 0, 0);
  const limit = gate.subject.userId && !gate.subject.unverified
    ? (await limitsFor(gate.env, gate.plan, gate.subject.userId)).ai : ANON_AI_LIMIT;
  if (effectiveAi(row) > limit) {
    // Rejected attempts must not count — the meter never passes the limit.
    await addUsage(gate.env, gate.subject.subject, gate.info.week, -1, 0, 0);
    return quotaError("ai", gate.info.resetsAt);
  }
  gate.charged = true;
  return null;
}

/// The model call failed after countAi charged it — give the use back.
export async function refundAi(gate: UsageGate): Promise<void> {
  if (!gate.charged) return;
  gate.charged = false;
  await gate.env.DB
    .prepare("UPDATE usage SET ai = MAX(0, ai - 1) WHERE subject = ? AND week = ?")
    .bind(gate.subject.subject, gate.info.week)
    .run();
}

/// Read-only check used by /v1/stt-token: refuse at the voice limit.
export async function voiceExceeded(gate: UsageGate): Promise<boolean> {
  const row = await readUsage(gate.env, gate.subject.subject, gate.info.week);
  const limits = await limitsFor(gate.env, gate.plan,
    gate.subject.unverified ? null : gate.subject.userId);
  return row.voice_words >= limits.voiceWords || row.voice_seconds >= limits.voiceSeconds;
}

// ---------- device → user merge on sign-in ----------

/// Move the device subject's current-week usage onto the user subject:
/// add the counters, then drop the device row.
export async function mergeDeviceUsage(
  env: Env, deviceToken: string | null, userId: string, tz: string | null,
  now: () => Date = () => new Date()
): Promise<void> {
  if (!deviceToken) return;
  const info = weekInfo(now(), validTimeZone(tz));
  const dev = await readUsage(env, `device:${deviceToken}`, info.week);
  if (dev.ai === 0 && dev.ai_half === 0
      && dev.voice_words === 0 && dev.voice_seconds === 0) return;
  await env.DB.batch([
    env.DB.prepare(
      "INSERT INTO usage (subject, week, ai, ai_half, voice_words, voice_seconds, updated_at) " +
        "VALUES (?, ?, ?, ?, ?, ?, ?) " +
        "ON CONFLICT (subject, week) DO UPDATE SET " +
        "ai = ai + excluded.ai, ai_half = ai_half + excluded.ai_half, " +
        "voice_words = voice_words + excluded.voice_words, " +
        "voice_seconds = voice_seconds + excluded.voice_seconds, " +
        "updated_at = excluded.updated_at"
    ).bind(`user:${userId}`, info.week, dev.ai, dev.ai_half,
           dev.voice_words, dev.voice_seconds, Date.now()),
    env.DB.prepare("DELETE FROM usage WHERE subject = ? AND week = ?")
      .bind(`device:${deviceToken}`, info.week),
  ]);
}
