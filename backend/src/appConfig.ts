import { jsonError } from "./auth";

const EMPTY = { minSupportedVersion: null, latestVersion: null, appStoreUrl: null, announcement: null };
const HEADERS = { "Cache-Control": "no-store" };
const MAX_BYTES = 8192;

function object(value: unknown): Record<string, unknown> | null {
  return value !== null && typeof value === "object" && !Array.isArray(value)
    ? value as Record<string, unknown> : null;
}

function version(value: unknown): number[] | null {
  if (typeof value !== "string" || !/^(0|[1-9][0-9]{0,4})(\.(0|[1-9][0-9]{0,4})){0,2}$/.test(value)) return null;
  return value.split(".").map(Number).concat([0, 0]).slice(0, 3);
}

function httpsURL(value: unknown, store = false): string | null {
  if (typeof value !== "string" || value.length > 1024) return null;
  try {
    const url = new URL(value);
    if (url.protocol !== "https:" || url.username || url.password) return null;
    if (store && (url.host !== "apps.apple.com" || !/\/id[0-9]+\/?$/.test(url.pathname))) return null;
    return url.href;
  } catch { return null; }
}

function localized(value: unknown, limit: number) {
  const row = object(value);
  const en = typeof row?.en === "string" ? row.en.trim() : "";
  const vi = typeof row?.vi === "string" ? row.vi.trim() : "";
  return en && vi && en.length <= limit && vi.length <= limit ? { en, vi } : null;
}

function validate(input: unknown) {
  const data = object(input);
  if (!data || !Object.hasOwn(data, "minSupportedVersion") || !Object.hasOwn(data, "latestVersion")
      || !Object.hasOwn(data, "announcement")) return null;
  const min = version(data.minSupportedVersion);
  const latest = version(data.latestVersion);
  const appStoreUrl = httpsURL(data.appStoreUrl, true);
  if ((data.minSupportedVersion !== null && !min) || (data.latestVersion !== null && !latest)
      || (data.appStoreUrl != null && !appStoreUrl) || ((min || latest) && !appStoreUrl)) return null;
  if (min && latest) {
    const first = min.findIndex((part, i) => part !== latest[i]);
    if (first >= 0 && min[first] > latest[first]) return null;
  }
  let announcement = null;
  if (data.announcement !== null) {
    const note = object(data.announcement);
    if (!note || typeof note.id !== "string" || !/^[a-zA-Z0-9._-]{1,80}$/.test(note.id)
        || (note.severity !== "info" && note.severity !== "important" && note.severity !== "maintenance")) return null;
    const title = localized(note.title, 80);
    const body = localized(note.body, 350);
    const ctaUrl = httpsURL(note.ctaUrl);
    const ctaLabel = localized(note.ctaLabel, 40);
    const expires = typeof note.expiresAt === "string"
      && /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,3})?(?:Z|[+-]\d\d:\d\d)$/.test(note.expiresAt)
      ? Date.parse(note.expiresAt) : NaN;
    if (!title || !body || ((note.ctaUrl != null || note.ctaLabel != null) && (!ctaUrl || !ctaLabel))
        || (note.expiresAt != null && !Number.isFinite(expires))) return null;
    announcement = { id: note.id, severity: note.severity, title, body, ctaUrl, ctaLabel,
      expiresAt: Number.isFinite(expires) ? new Date(expires).toISOString() : null };
  }
  return { minSupportedVersion: data.minSupportedVersion, latestVersion: data.latestVersion, appStoreUrl, announcement };
}

export async function getAppConfig(env: Env, now: Date): Promise<Response> {
  try {
    const row = await env.DB.prepare("SELECT config_json FROM app_config WHERE id = 1").first<{ config_json: string }>();
    const config = row ? validate(JSON.parse(row.config_json)) : EMPTY;
    if (!config) throw new Error("Invalid app config");
    if (config.announcement?.expiresAt && Date.parse(config.announcement.expiresAt) <= now.getTime()) {
      config.announcement = null;
    }
    return Response.json(config, { headers: HEADERS });
  } catch {
    return Response.json(EMPTY, { status: 503, headers: HEADERS });
  }
}

export async function publishAppConfig(request: Request, env: Env): Promise<Response> {
  const secret = env.ADMIN_SECRET;
  if (!secret?.trim()) return jsonError(503, "admin_not_configured");
  const token = request.headers.get("Authorization")?.match(/^Bearer ([^\s]+)$/i)?.[1];
  if (!token) return jsonError(401, "unauthorized");
  const enc = new TextEncoder();
  const [a, b] = await Promise.all([token, secret].map(async (s) =>
    new Uint8Array(await crypto.subtle.digest("SHA-256", enc.encode(s)))));
  let difference = 0;
  for (let i = 0; i < a.length; i++) difference |= a[i] ^ b[i];
  if (difference !== 0) return jsonError(401, "unauthorized");

  let config;
  try {
    if (Number(request.headers.get("content-length")) > MAX_BYTES) return jsonError(413, "body_too_large");
    const reader = request.body?.getReader();
    if (!reader) return jsonError(400, "invalid_app_config");
    const bytes = new Uint8Array(MAX_BYTES);
    let size = 0;
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      if (value.length > MAX_BYTES - size) {
        await reader.cancel();
        return jsonError(413, "body_too_large");
      }
      bytes.set(value, size);
      size += value.length;
    }
    config = validate(JSON.parse(new TextDecoder("utf-8", { fatal: true, ignoreBOM: false }).decode(bytes.subarray(0, size))));
  } catch { return jsonError(400, "invalid_app_config"); }
  if (!config) return jsonError(400, "invalid_app_config");
  await env.DB.prepare("INSERT INTO app_config (id, config_json) VALUES (1, ?) " +
    "ON CONFLICT (id) DO UPDATE SET config_json = excluded.config_json").bind(JSON.stringify(config)).run();
  return Response.json(config, { headers: HEADERS });
}
