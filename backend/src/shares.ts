import { jsonError } from "./auth";
import { requireSession } from "./userSync";
import type { UserDeps } from "./userSync";

/// Public meeting shares: POST /v1/share snapshots a meeting's summary into a
/// `shares` row; GET /v1/share/:id serves the snapshot without auth so a Pages
/// Function can render palmyapp.com/m/<id>. Transcript stays opt-in — the
/// default share is summary-only (Granola's default-link lesson: links leak).
///
/// Snapshot JSON:
///   { v, title, date, durationSec, language, summary,
///     keyPoints[], decisions[], actionItems[{who,what,due}], transcript? }

const SHARE_ID_BYTES = 16; // 128-bit → 22-char base64url, unguessable
const GET_SHARE_IP_LIMIT = 120; // per 10 min per IP
const VERIFY_SHARE_IP_LIMIT = 10; // per 10 min per IP — stops PIN brute force
const CREATE_SHARE_DAY_LIMIT = 60; // per user per UTC day
const SHARE_TTL_MS = 30 * 86_400_000; // links die after 30 days
const VIEWER_TTL_MS = 24 * 3_600_000; // verified-viewer token lifetime

function sharePin(): string {
  // 6 digits, crypto-random. 1M space + verify rate-limit = not brute-forceable online.
  return String(100_000 + (crypto.getRandomValues(new Uint32Array(1))[0] % 900_000));
}

function viewSecret(env: unknown): string {
  // Dedicated Worker secret in prod; static fallback keeps tests/miniflare simple.
  return (env as { SHARE_VIEW_SECRET?: string }).SHARE_VIEW_SECRET ?? "palmy-share-view";
}

async function hmacHex(secret: string, msg: string): Promise<string> {
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret),
    { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const sig = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(msg));
  return [...new Uint8Array(sig)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

/// Viewer token: `${expMs}.${hmac(secret, `${id}.${expMs}`)}` — stateless, so
/// the Pages Function can hold it in an HttpOnly cookie and forward it.
async function makeViewerToken(deps: UserDeps, shareId: string): Promise<{ token: string; expiresAt: number }> {
  const exp = deps.now().getTime() + VIEWER_TTL_MS;
  const sig = await hmacHex(viewSecret(deps.env), `${shareId}.${exp}`);
  return { token: `${exp}.${sig}`, expiresAt: exp };
}

async function viewerTokenOk(deps: UserDeps, shareId: string, token: string): Promise<boolean> {
  const dot = token.indexOf(".");
  if (dot < 1) return false;
  const expS = token.slice(0, dot);
  const exp = Number(expS);
  if (!Number.isFinite(exp) || exp <= deps.now().getTime()) return false;
  return token.slice(dot + 1) === (await hmacHex(viewSecret(deps.env), `${shareId}.${expS}`));
}

function shareId(): string {
  const bytes = crypto.getRandomValues(new Uint8Array(SHARE_ID_BYTES));
  return btoa(String.fromCharCode(...bytes))
    .replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

async function shareGetRateLimited(request: Request, deps: UserDeps): Promise<boolean> {
  const ip = request.headers.get("CF-Connecting-IP") ?? "";
  if (!ip) return false;
  const w = `w${Math.floor(deps.now().getTime() / 600_000) * 10}`;
  return (await deps.counter.increment(`ip:${ip}`, "shareGet", w)) > GET_SHARE_IP_LIMIT;
}

interface ShareSnapshot {
  v: number;
  title: string;
  date: string;
  durationSec: number | null;
  language: string | null;
  summary: string;
  keyPoints: string[];
  decisions: string[];
  actionItems: unknown[];
  transcript?: string;
}

function buildSnapshot(item: Record<string, unknown>,
                       fields: { key: string; value: string }[],
                       includeTranscript: boolean): ShareSnapshot {
  const byKey = (k: string) => fields.filter((f) => f.key === k).map((f) => f.value);
  const actionItems = byKey("actionItem").flatMap((raw) => {
    try {
      const a = JSON.parse(raw) as { who?: unknown; owner?: unknown;
        what?: unknown; title?: unknown; due?: unknown; dueDate?: unknown };
      return [{
        who: String(a.who ?? a.owner ?? "") || undefined,
        what: String(a.what ?? a.title ?? "") || undefined,
        due: String(a.due ?? a.dueDate ?? "") || undefined,
      }];
    } catch { return []; }
  });
  // The styled meeting summary (summary.<style>) reads better than the
  // one-line item.summary when both exist — prefer the longest cached one.
  const styled = fields
    .filter((f) => f.key.startsWith("summary.") && f.key !== "summary.degraded")
    .map((f) => f.value)
    .sort((a, b) => b.length - a.length)[0];
  const duration = fields.find((f) => f.key === "durationSeconds")?.value;
  const createdSec = typeof item.createdAt === "number" ? item.createdAt : 0;
  const snap: ShareSnapshot = {
    v: 1,
    title: String(item.title ?? "") || "Meeting",
    date: createdSec ? new Date(createdSec * 1000).toISOString() : new Date().toISOString(),
    durationSec: duration ? Math.round(Number(duration)) || null : null,
    language: typeof item.language === "string" ? item.language : null,
    summary: styled ?? String(item.summary ?? ""),
    keyPoints: byKey("keyPoint"),
    decisions: byKey("decision"),
    actionItems,
  };
  if (includeTranscript) {
    const raw = String(item.rawText ?? "").trim();
    if (raw) snap.transcript = raw.slice(0, 60_000);
  }
  return snap;
}

/// POST /v1/share { itemId, transcript? } → { id, url }
export async function shareCreate(request: Request, deps: UserDeps): Promise<Response> {
  const session = await requireSession(request, deps.env);
  if (session instanceof Response) return session;
  const day = `d${Math.floor(deps.now().getTime() / 86_400_000)}`;
  if (await deps.counter.increment(`u:${session.userId}`, "shareCreate", day) > CREATE_SHARE_DAY_LIMIT) {
    return jsonError(429, "share_quota");
  }
  let body: { itemId?: unknown; transcript?: unknown; private?: unknown };
  try { body = await request.json(); } catch { return jsonError(400, "invalid_json_body"); }
  const itemId = typeof body.itemId === "string" ? body.itemId : "";
  if (!/^[0-9a-fA-F-]{36}$/.test(itemId)) return jsonError(400, "missing_item");
  const includeTranscript = body.transcript === true;
  const pin = body.private === true ? sharePin() : null;

  const [itemRow, fieldRows] = await Promise.all([
    deps.env.DB.prepare(
      "SELECT data FROM records WHERE user_id = ? AND tbl = 'item' " +
      "AND id = ? COLLATE NOCASE AND deleted_at IS NULL")
      .bind(session.userId, itemId).first<{ data: string }>(),
    deps.env.DB.prepare(
      "SELECT json_extract(data, '$.key') AS k, json_extract(data, '$.value') AS v " +
      "FROM records WHERE user_id = ? AND tbl = 'extractedField' " +
      "AND json_extract(data, '$.itemId') = ? COLLATE NOCASE AND deleted_at IS NULL")
      .bind(session.userId, itemId).all<{ k: string | null; v: string | null }>(),
  ]);
  if (!itemRow?.data) return jsonError(404, "item_not_found");
  let item: Record<string, unknown>;
  try { item = JSON.parse(itemRow.data); } catch { return jsonError(500, "item_corrupt"); }

  const snap = buildSnapshot(
    item,
    (fieldRows.results ?? [])
      .filter((f): f is { k: string; v: string } => typeof f.k === "string" && typeof f.v === "string")
      .map((f) => ({ key: f.k, value: f.v })),
    includeTranscript);
  const id = shareId();
  const now = deps.now().getTime();
  const expiresAt = now + SHARE_TTL_MS;
  await deps.env.DB.prepare(
    "INSERT INTO shares (id, user_id, item_id, snapshot, created_at, expires_at, pin) " +
    "VALUES (?, ?, ?, ?, ?, ?, ?)")
    .bind(id, session.userId, itemId, JSON.stringify(snap), now, expiresAt, pin).run();
  const base = ((deps.env as { SHARE_BASE_URL?: string }).SHARE_BASE_URL ?? "https://palmyapp.com")
    .replace(/\/+$/, "");
  return Response.json({ id, url: `${base}/m/${id}`, expiresAt, ...(pin ? { pin } : {}) });
}

/// GET /v1/share/:id — public, rate-limited per IP. No auth: the id itself is
/// the capability (128-bit, unguessable). PIN-protected shares also need a
/// viewer token in `Authorization: Bearer` (minted by shareVerify).
export async function shareGet(request: Request, deps: UserDeps, id: string): Promise<Response> {
  if (!/^[A-Za-z0-9_-]{16,32}$/.test(id)) return jsonError(404, "share_not_found");
  if (await shareGetRateLimited(request, deps)) return jsonError(429, "rate_limited");
  const row = await deps.env.DB.prepare(
    "SELECT snapshot, pin FROM shares WHERE id = ? AND (expires_at IS NULL OR expires_at > ?)")
    .bind(id, deps.now().getTime()).first<{ snapshot: string; pin: string | null }>();
  if (!row) return jsonError(404, "share_not_found");
  if (row.pin) {
    const token = request.headers.get("Authorization")?.replace(/^Bearer\s+/i, "") ?? "";
    if (!(await viewerTokenOk(deps, id, token))) return jsonError(401, "pin_required");
  }
  return new Response(row.snapshot, {
    headers: { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" },
  });
}

/// POST /v1/share/:id/verify { pin } → { token, expiresAt } — public but hard
/// rate-limited per IP (10/10min): 6-digit PINs are only safe behind this.
export async function shareVerify(request: Request, deps: UserDeps, id: string): Promise<Response> {
  if (!/^[A-Za-z0-9_-]{16,32}$/.test(id)) return jsonError(404, "share_not_found");
  const ip = request.headers.get("CF-Connecting-IP") ?? "";
  if (ip) {
    const w = `w${Math.floor(deps.now().getTime() / 600_000) * 10}`;
    if (await deps.counter.increment(`ip:${ip}`, "shareVerify", w) > VERIFY_SHARE_IP_LIMIT) {
      return jsonError(429, "rate_limited");
    }
  }
  const row = await deps.env.DB.prepare(
    "SELECT pin FROM shares WHERE id = ? AND (expires_at IS NULL OR expires_at > ?)")
    .bind(id, deps.now().getTime()).first<{ pin: string | null }>();
  if (!row?.pin) return jsonError(404, "share_not_found");
  let body: { pin?: unknown };
  try { body = await request.json(); } catch { return jsonError(400, "invalid_json_body"); }
  if (String(body.pin ?? "") !== row.pin) return jsonError(401, "pin_incorrect");
  const { token, expiresAt } = await makeViewerToken(deps, id);
  return Response.json({ token, expiresAt });
}

/// DELETE /v1/share/:id — revoke (owner only).
export async function shareDelete(request: Request, deps: UserDeps, id: string): Promise<Response> {
  const session = await requireSession(request, deps.env);
  if (session instanceof Response) return session;
  const result = await deps.env.DB.prepare(
    "DELETE FROM shares WHERE id = ? AND user_id = ?").bind(id, session.userId).run();
  return result.meta.changes ? Response.json({ ok: true }) : jsonError(404, "share_not_found");
}

/// GET /v1/shares — the caller's live links (for a "Shared" state / revoke UI).
export async function shareList(request: Request, deps: UserDeps): Promise<Response> {
  const session = await requireSession(request, deps.env);
  if (session instanceof Response) return session;
  const rows = await deps.env.DB.prepare(
    "SELECT id, item_id AS itemId, created_at AS createdAt, expires_at AS expiresAt, pin " +
    "FROM shares WHERE user_id = ? ORDER BY created_at DESC LIMIT 100")
    .bind(session.userId)
    .all<{ id: string; itemId: string; createdAt: number; expiresAt: number | null; pin: string | null }>();
  return Response.json({ shares: rows.results ?? [] });
}
