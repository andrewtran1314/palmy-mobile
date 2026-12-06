/// Free-plan cloud file retention: R2 copies expire 7 days after upload
/// (per file), and 7 days after Pro lapses (grace). Local device files are
/// never touched; item records keep syncing.
import { fileObjectKey } from "./userSync";

export const FILE_RETENTION_MS = 7 * 24 * 3600 * 1000;

export interface PlanRow {
  tier: string;
  expires_at: number;
}

/// The cloud-expiry timestamp for a file uploaded `atMs` under `plan`.
/// Pro → null (kept while subscribed); free → upload + 7d.
export function expiresAtFor(plan: { tier: string }, atMs: number): number | null {
  return plan.tier === "pro" ? null : atMs + FILE_RETENTION_MS;
}

/// Recompute every file's expires_at when the user's plan changes, and
/// record grace_until on the plan row when Pro lapses:
///   upgrade (pro, not expired)   → expires_at = NULL
///   downgrade / expired pro      → expires_at = max(created_at + 7d, grace)
///   plain free (no plan row)     → expires_at = created_at + 7d
/// `grace` = plan_expiry + 7d — files younger than the lapse keep their own
/// 7-day window if that's later.
export async function recomputeFileExpiry(env: Env, userId: string): Promise<void> {
  const now = Date.now();
  const plan = await env.DB
    .prepare("SELECT tier, expires_at FROM plans WHERE user_id = ?")
    .bind(userId)
    .first<PlanRow>();
  const isPro = !!plan && plan.tier === "pro" && plan.expires_at > now;
  if (isPro) {
    await env.DB.batch([
      env.DB.prepare("UPDATE files SET expires_at = NULL WHERE user_id = ?").bind(userId),
      env.DB.prepare("UPDATE plans SET grace_until = NULL WHERE user_id = ?").bind(userId),
    ]);
    return;
  }
  let grace: number | null = null;
  if (plan) {
    grace = plan.expires_at + FILE_RETENTION_MS;
    await env.DB
      .prepare("UPDATE plans SET grace_until = ? WHERE user_id = ?")
      .bind(grace, userId)
      .run();
  }
  await env.DB
    .prepare(
      "UPDATE files SET expires_at = MAX(created_at + ?, COALESCE(?, created_at + ?)) " +
        "WHERE user_id = ?"
    )
    .bind(FILE_RETENTION_MS, grace, FILE_RETENTION_MS, userId)
    .run();
}

/// Daily cron: delete expired R2 objects and flag their rows. The row keeps
/// (user_id, key, mime, created_at, expires_at) so a client asking later can
/// be told the cloud copy expired — not just 404.
export async function expireFiles(env: Env, nowMs: number): Promise<number> {
  if (!env.FILES) return 0;
  let total = 0;
  // Bounded loop so a large backlog (first run after rollout) still drains.
  for (let i = 0; i < 20; i++) {
    const { results } = await env.DB
      .prepare(
        "SELECT user_id, key FROM files " +
          "WHERE expired = 0 AND expires_at IS NOT NULL AND expires_at < ? LIMIT 500"
      )
      .bind(nowMs)
      .all<{ user_id: string; key: string }>();
    if (!results.length) break;
    await env.FILES.delete(
      results.map((r) => {
        const thumb = r.key.endsWith("/thumb");
        const id = thumb ? r.key.slice(0, -"/thumb".length) : r.key;
        return fileObjectKey(r.user_id, id, thumb);
      })
    );
    await env.DB.batch(
      results.map((r) =>
        env.DB
          .prepare(
            "UPDATE files SET expired = 1, size = 0, sha256 = NULL " +
              "WHERE user_id = ? AND key = ?"
          )
          .bind(r.user_id, r.key)
      )
    );
    total += results.length;
    if (results.length < 500) break;
  }
  return total;
}
