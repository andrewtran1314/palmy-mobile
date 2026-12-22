import { weekInfo } from "./usage";

const COUNTERS = ["ai", "ai_half", "voice_words", "voice_seconds"];
const COLUMNS = COUNTERS.join(", ");
const VERIFIED = "(i.provider IN ('apple', 'google', 'email') OR (i.provider = 'password' AND u.email_verified = 1))";
const IDENTITIES = `FROM identities i JOIN users u ON u.id = i.user_id WHERE u.id = ? AND ${VERIFIED}`;

async function identityDigests(env: Env, uid: string): Promise<string[]> {
  if (!env.USAGE_CARRYOVER_PEPPER?.trim()) return [];
  const { results } = await env.DB.prepare(`SELECT i.provider, i.subject, i.email ${IDENTITIES}`)
    .bind(uid).all<{ provider: string; subject: string; email: string | null }>();
  const aliases = new Set<string>();
  for (const identity of results) {
    const subject = identity.subject;
    if (subject) aliases.add(`${identity.provider}:${identity.provider === "email" || identity.provider === "password" ? subject.trim().toLowerCase() : subject}`);
    const email = (identity.email ?? (identity.provider === "email" || identity.provider === "password" ? subject : null))
      ?.trim().toLowerCase();
    if (email) aliases.add(`mail:${email}`);
  }
  const encoder = new TextEncoder();
  const key = await crypto.subtle.importKey("raw", encoder.encode(env.USAGE_CARRYOVER_PEPPER), {
    name: "HMAC", hash: "SHA-256",
  }, false, ["sign"]);
  return Promise.all([...aliases].map(async (alias) => {
    const bytes = await crypto.subtle.sign("HMAC", key, encoder.encode(`palmy:weekly-usage:v1:${alias}`));
    return [...new Uint8Array(bytes)].map((byte) => byte.toString(16).padStart(2, "0")).join("");
  }));
}

function currentWeeks(now: Date) {
  // A timezone supplied by the client cannot choose which still-current week
  // to retain. A week expires when its last timezone reaches the next Monday.
  const lastZone = "Etc/GMT+12";
  const last = weekInfo(now, lastZone);
  const first = weekInfo(now, "Pacific/Kiritimati");
  return first.week === last.week ? [last] : [last, weekInfo(new Date(last.resetsAt), lastZone)];
}

export async function carryUsageBeforeDeletion(env: Env, uid: string, now: Date): Promise<D1PreparedStatement[]> {
  const digests = await identityDigests(env, uid);
  const statements = [
    env.DB.prepare(`DELETE FROM email_codes WHERE email IN (SELECT lower(trim(i.email)) ${IDENTITIES})`).bind(uid),
  ];
  if (!digests.length) return statements;
  for (const info of currentWeeks(now)) {
    const debit = crypto.randomUUID();
    const claims = `FROM usage_carry_claims c JOIN usage_carry_debits d ON d.id = c.debit_id
                    WHERE c.user_id = ? AND d.week = ?`;
    const fresh = COUNTERS.map((c) => `MAX(0, u.${c} - COALESCE((SELECT SUM(d.${c}) ${claims}), 0)) AS ${c}`);
    statements.push(env.DB.prepare(`
      INSERT INTO usage_carry_debits (id, week, expires_at, ${COLUMNS})
      SELECT ?, ?, ?, ${COLUMNS} FROM (
        SELECT ${fresh.join(", ")} FROM usage u WHERE u.subject = ? AND u.week = ?
      ) WHERE ${COUNTERS.join(" + ")} > 0
    `).bind(debit, info.week, Date.parse(info.resetsAt),
      ...COUNTERS.flatMap(() => [uid, info.week]), `user:${uid}`, info.week));
    statements.push(env.DB.prepare(`
      INSERT OR IGNORE INTO usage_carry_aliases (digest, debit_id)
      SELECT j.value, d.id FROM json_each(?) j CROSS JOIN usage_carry_debits d
      WHERE d.id = ? OR (d.week = ? AND d.id IN (SELECT debit_id FROM usage_carry_claims WHERE user_id = ?))
    `).bind(JSON.stringify(digests), debit, info.week, uid));
    statements.push(env.DB.prepare(`
      INSERT OR IGNORE INTO usage_carry_aliases (digest, debit_id)
      SELECT DISTINCT a.digest, n.id FROM usage_carry_aliases a
      JOIN usage_carry_claims c ON c.debit_id = a.debit_id
      JOIN usage_carry_debits d ON d.id = c.debit_id
      CROSS JOIN usage_carry_debits n
      WHERE c.user_id = ? AND d.week = ? AND n.id = ?
    `).bind(uid, info.week, debit));
  }
  return statements;
}

export async function restoreCarriedUsage(env: Env, uid: string, now: Date): Promise<void> {
  const digests = await identityDigests(env, uid);
  if (!digests.length) return;
  const time = now.getTime();
  const matched = `
    SELECT DISTINCT d.id, ${COUNTERS.map((c) => `d.${c}`).join(", ")}
    FROM usage_carry_aliases a JOIN usage_carry_debits d ON d.id = a.debit_id
    WHERE a.digest IN (SELECT value FROM json_each(?)) AND d.week = ? AND d.expires_at > ?
      AND EXISTS (SELECT 1 FROM users WHERE id = ?)
      AND NOT EXISTS (SELECT 1 FROM usage_carry_claims WHERE user_id = ? AND debit_id = d.id)
  `;
  await env.DB.batch(currentWeeks(now).flatMap(({ week }) => {
    const args = [JSON.stringify(digests), week, time, uid, uid];
    return [
      env.DB.prepare(`
        INSERT INTO usage (subject, week, ${COLUMNS}, updated_at)
        SELECT ?, ?, ${COUNTERS.map((c) => `SUM(${c})`).join(", ")}, ?
        FROM (${matched}) HAVING COUNT(*) > 0
        ON CONFLICT (subject, week) DO UPDATE SET
        ${COUNTERS.map((c) => `${c} = usage.${c} + excluded.${c}`).join(", ")}, updated_at = excluded.updated_at
      `).bind(`user:${uid}`, week, time, ...args),
      env.DB.prepare(`INSERT INTO usage_carry_claims (user_id, debit_id) SELECT ?, id FROM (${matched})`)
        .bind(uid, ...args),
    ];
  }));
}

export async function purgeCarriedUsage(env: Env, now: number): Promise<void> {
  await env.DB.batch([
    env.DB.prepare("DELETE FROM usage_carry_aliases WHERE debit_id IN (SELECT id FROM usage_carry_debits WHERE expires_at <= ?)").bind(now),
    env.DB.prepare("DELETE FROM usage_carry_claims WHERE debit_id IN (SELECT id FROM usage_carry_debits WHERE expires_at <= ?)").bind(now),
    env.DB.prepare("DELETE FROM usage_carry_debits WHERE expires_at <= ?").bind(now),
  ]);
}
