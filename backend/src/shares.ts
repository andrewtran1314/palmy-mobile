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
const CREATE_SHARE_DAY_LIMIT = 60; // per user per UTC day
const SHARE_TTL_MS = 30 * 86_400_000; // links die after 30 days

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
  let body: { itemId?: unknown; transcript?: unknown };
  try { body = await request.json(); } catch { return jsonError(400, "invalid_json_body"); }
  const itemId = typeof body.itemId === "string" ? body.itemId : "";
  if (!/^[0-9a-fA-F-]{36}$/.test(itemId)) return jsonError(400, "missing_item");
  const includeTranscript = body.transcript === true;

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
    "INSERT INTO shares (id, user_id, item_id, snapshot, created_at, expires_at) " +
    "VALUES (?, ?, ?, ?, ?, ?)")
    .bind(id, session.userId, itemId, JSON.stringify(snap), now, expiresAt).run();
  const base = ((deps.env as { SHARE_BASE_URL?: string }).SHARE_BASE_URL ?? "https://palmyapp.com")
    .replace(/\/+$/, "");
  return Response.json({ id, url: `${base}/m/${id}`, expiresAt });
}

/// GET /v1/share/:id — public, rate-limited per IP. No auth: the id itself is
/// the capability (128-bit, unguessable).
export async function shareGet(request: Request, deps: UserDeps, id: string): Promise<Response> {
  if (!/^[A-Za-z0-9_-]{16,32}$/.test(id)) return jsonError(404, "share_not_found");
  if (await shareGetRateLimited(request, deps)) return jsonError(429, "rate_limited");
  const row = await deps.env.DB.prepare(
    "SELECT snapshot FROM shares WHERE id = ? AND (expires_at IS NULL OR expires_at > ?)")
    .bind(id, deps.now().getTime()).first<{ snapshot: string }>();
  if (!row) return jsonError(404, "share_not_found");
  return new Response(row.snapshot, {
    headers: { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" },
  });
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
    "SELECT id, item_id AS itemId, created_at AS createdAt, expires_at AS expiresAt " +
    "FROM shares WHERE user_id = ? ORDER BY created_at DESC LIMIT 100")
    .bind(session.userId)
    .all<{ id: string; itemId: string; createdAt: number; expiresAt: number | null }>();
  return Response.json({ shares: rows.results ?? [] });
}
