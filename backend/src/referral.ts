/// Refer-a-friend: GET /v1/referral (my code + stats) and
/// POST /v1/referral/redeem (enter a friend's code). Bonus quota folds into
/// plan limits via referralBonus()/limitsFor() in usage.ts.
import { jsonError } from "./auth";
import { requireUserId } from "./plan";
import { referralBonus, REFERRAL_BONUS, REFERRAL_MAX_REFERRALS } from "./usage";
import { sha256Hex } from "./userSync";

/// Crockford-ish: no 0/O/1/I/L — codes get typed by humans.
const CODE_ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789";

async function codeFor(env: Env, userId: string): Promise<string | Response> {
  const existing = await env.DB
    .prepare("SELECT code FROM referral_codes WHERE user_id = ?")
    .bind(userId)
    .first<{ code: string }>();
  if (existing) return existing.code;
  // Deterministic seed from the user id; random retry on collision.
  const digest = await sha256Hex(userId);
  for (let attempt = 0; attempt < 8; attempt++) {
    const seed = attempt === 0
      ? digest
      : await sha256Hex(`${userId}:${crypto.randomUUID()}`);
    let code = "";
    for (let i = 0; i < 8; i++) {
      code += CODE_ALPHABET[parseInt(seed.slice(i * 2, i * 2 + 2), 16) % CODE_ALPHABET.length];
    }
    const clash = await env.DB
      .prepare("SELECT 1 AS x FROM referral_codes WHERE code = ?")
      .bind(code)
      .first();
    if (clash) continue;
    try {
      await env.DB
        .prepare("INSERT INTO referral_codes (user_id, code, created_at) VALUES (?, ?, ?)")
        .bind(userId, code, Date.now())
        .run();
      return code;
    } catch {
      // Concurrent codeFor for the same user — re-read the winner.
      const winner = await env.DB
        .prepare("SELECT code FROM referral_codes WHERE user_id = ?")
        .bind(userId)
        .first<{ code: string }>();
      if (winner) return winner.code;
    }
  }
  // 8 attempts over a 30^8 space — unreachable, but never hang.
  return jsonError(500, "referral_code_exhausted");
}

// ---------- GET /v1/referral ----------

export async function referralGet(request: Request, env: Env): Promise<Response> {
  const uid = await requireUserId(request, env);
  if (uid instanceof Response) return uid;
  const code = await codeFor(env, uid);
  if (code instanceof Response) return code;
  const bonus = await referralBonus(env, uid);
  return Response.json({
    code,
    joined: bonus.joined,
    bonus: { ai: bonus.ai, voiceWords: bonus.voiceWords, voiceSeconds: bonus.voiceSeconds },
    perFriend: REFERRAL_BONUS,
    maxFriends: REFERRAL_MAX_REFERRALS,
  });
}

// ---------- POST /v1/referral/redeem ----------

export async function referralRedeem(request: Request, env: Env): Promise<Response> {
  const uid = await requireUserId(request, env);
  if (uid instanceof Response) return uid;
  let body: { code?: unknown };
  try {
    body = await request.json();
  } catch {
    return jsonError(400, "invalid_json_body");
  }
  const code = (typeof body.code === "string" ? body.code : "")
    .toUpperCase().replace(/[^A-Z0-9]/g, "");
  if (!code) return jsonError(400, "code_required");
  const owner = await env.DB
    .prepare("SELECT user_id FROM referral_codes WHERE code = ?")
    .bind(code)
    .first<{ user_id: string }>();
  if (!owner) return jsonError(404, "code_unknown");
  if (owner.user_id === uid) return jsonError(409, "own_code");
  try {
    await env.DB
      .prepare(
        "INSERT INTO referral_redemptions (referee_id, referrer_id, code, created_at) " +
          "VALUES (?, ?, ?, ?)"
      )
      .bind(uid, owner.user_id, code, Date.now())
      .run();
  } catch {
    return jsonError(409, "already_referred");
  }
  const bonus = await referralBonus(env, uid);
  return Response.json({
    ok: true,
    bonus: { ai: bonus.ai, voiceWords: bonus.voiceWords, voiceSeconds: bonus.voiceSeconds },
  });
}
