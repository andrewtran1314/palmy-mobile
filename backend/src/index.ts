import { authenticate, checkClientKey, jsonError } from "./auth";
import { getAppConfig, publishAppConfig } from "./appConfig";
import {
  DOUsageCounter,
  GLOBAL_DEVICE_KEY,
  globalLimit,
  LIMITS,
  retryAfterSeconds,
  utcDay,
  UsageCounterDO,
} from "./rateLimit";
import type { UsageCounter } from "./rateLimit";
import { chatCompletion, chatCompletionStream, visionCompletion, polishSpeech, stitchSpeech, LLMError } from "./llm";
import { legalLang, legalPage } from "./legal";
import { isExtractionResult, isPlainNoteSource, isQueryFilter, isReminder, isSubscriptionParse, plainNoteTitle, sanitizeAskSuggestions, sanitizeDocumentFields, sanitizeSummary, sanitizeTags, sanitizeTitle } from "./schema";
import { isScanSource, tidyScanText } from "./ocrTidy";
import { embedTexts, itemVectors } from "./vectors";
import { EXTRACT_SYSTEM, NOTE_TAGS_SYSTEM, MEETING_SYSTEM, MEETING_CHUNK_SYSTEM, MEETING_ASK_SYSTEM, MEETING_ASK_STREAM_SYSTEM, MEETING_REFINE_SYSTEM, PARSE_QUERY_SYSTEM, PARSE_REMINDER_SYSTEM, PARSE_SUBSCRIPTION_SYSTEM, POLISH_SYSTEM, CAPTURE_POLISH_SYSTEM, ARCHIVE_ASK_SYSTEM, meetingSummarySystem, meetingSummaryStreamSystem, formatSystem, emailRevisionSystem, SUMMARY_STYLE_KEYS, SUMMARY_TONES, SUMMARY_LENGTHS } from "./prompts";
import { D1SyncStore } from "./syncStore";
import type { SyncStore } from "./syncStore";
import {
  authApple, authGoogle, authLogout, deleteAccount, fileGet, filePut,
  filesStatus, me, parseFilePath, purgeTombstones, syncPull, syncPush,
} from "./userSync";
import { passwordLogin } from "./passwordAuth";
import { purgeEmailCodes, requestEmailCode, verifyEmailCode } from "./emailAuth";
import { expireFiles } from "./retention";
import { chargeHalfAi, refundAi } from "./usage";
import type { UserDeps } from "./userSync";
import { countAi, quotaError, usageGate, voiceExceeded } from "./usage";
import { purgeCarriedUsage } from "./usageCarryover";
import type { UsageGate } from "./usage";
import { planRefresh, revenuecatWebhook, usageGet, usageVoice } from "./plan";
import { referralGet, referralRedeem } from "./referral";
import { sttAsync, sttAsyncStatus } from "./sttAsync";
import { diagPost } from "./diag";
import { shareCreate, shareDelete, shareGet, shareList, shareVerify } from "./shares";

export { UsageCounterDO };

export interface HandlerDeps {
  fetch: typeof fetch;
  counter: UsageCounter;
  now: () => Date;
  env: Env;
  syncStore?: SyncStore;
  waitUntil?: (task: Promise<unknown>) => void;
}

export function createHandler(deps: HandlerDeps) {
  const userDeps: UserDeps = {
    env: deps.env,
    syncStore: deps.syncStore ?? (deps.env.DB ? new D1SyncStore(deps.env.DB) : undefined),
    counter: deps.counter,
    now: deps.now,
    fetchFn: deps.fetch,
    waitUntil: deps.waitUntil,
  };
  return {
    async fetch(request: Request): Promise<Response> {
      const url = new URL(request.url);

      const path = url.pathname;
      if (path === "/v1/app/config" && request.method === "GET") return getAppConfig(deps.env, deps.now());
      if (path === "/v1/admin/app-config" && request.method === "PUT") return publishAppConfig(request, deps.env);
      // RevenueCat calls this server-to-server: it carries its own
      // Authorization secret, not the app's client key.
      if (path === "/v1/revenuecat/webhook" && request.method === "POST") {
        return revenuecatWebhook(request, deps.env);
      }

      // Public legal pages — browsers and App Review send no client key.
      if (path === "/terms" && request.method === "GET") {
        return legalPage("terms", legalLang(request), deps.env.SUPPORT_EMAIL);
      }
      if (path === "/privacy" && request.method === "GET") {
        return legalPage("privacy", legalLang(request), deps.env.SUPPORT_EMAIL);
      }

      // Public share fetch — the Pages Function on palmyapp.com proxies this;
      // the unguessable id IS the capability. Create/delete/list stay authed.
      const shareMatch = path.match(/^\/v1\/share\/([A-Za-z0-9_-]{16,32})$/);
      if (shareMatch && request.method === "GET") {
        return shareGet(request, userDeps, shareMatch[1]);
      }
      const shareVerifyMatch = path.match(/^\/v1\/share\/([A-Za-z0-9_-]{16,32})\/verify$/);
      if (shareVerifyMatch && request.method === "POST") {
        return shareVerify(request, userDeps, shareVerifyMatch[1]);
      }

      // FX table for the Renewals dashboard — public static data, edge-cached
      // a month so upstream fetches are rare (monthly cadence is intentional).
      if (path === "/v1/fx" && request.method === "GET") {
        return fxRates(deps);
      }

      const keyCheck = await checkClientKey(request, deps.env);
      if (keyCheck) return keyCheck;

      if (path === "/v1/diag" && request.method === "POST") {
        return diagPost(request, deps.env);
      }

      // ---- account + sync + files (session auth) ----
      if (path === "/v1/auth/google" && request.method === "POST") {
        return authGoogle(request, userDeps);
      }
      if (path === "/v1/auth/apple" && request.method === "POST") {
        return authApple(request, userDeps);
      }
      if (path === "/v1/auth/email/code" && request.method === "POST") {
        return requestEmailCode(request, userDeps);
      }
      if (path === "/v1/auth/email/verify" && request.method === "POST") {
        return verifyEmailCode(request, userDeps);
      }
      if (path === "/v1/auth/password/login" && request.method === "POST") {
        return passwordLogin(request, userDeps);
      }
      if ((path === "/v1/auth/email/check" || path === "/v1/auth/password/signup") && request.method === "POST") {
        return jsonError(410, "email_code_required");
      }
      if (path === "/v1/plan/refresh" && request.method === "POST") {
        return planRefresh(request, deps.env);
      }
      if (path === "/v1/usage" && request.method === "GET") {
        return usageGet(request, deps.env, deps.now);
      }
      if (path === "/v1/usage/voice" && request.method === "POST") {
        return usageVoice(request, deps.env, deps.now);
      }
      if (path === "/v1/referral" && request.method === "GET") {
        return referralGet(request, deps.env);
      }
      if (path === "/v1/referral/redeem" && request.method === "POST") {
        return referralRedeem(request, deps.env);
      }
      if (path === "/v1/auth/logout" && request.method === "POST") {
        return authLogout(request, userDeps);
      }
      if (path === "/v1/me" && request.method === "GET") {
        return me(request, userDeps);
      }
      if (path === "/v1/account" && request.method === "DELETE") {
        return deleteAccount(request, userDeps);
      }
      if (path === "/v1/share" && request.method === "POST") {
        return shareCreate(request, userDeps);
      }
      if (path === "/v1/shares" && request.method === "GET") {
        return shareList(request, userDeps);
      }
      if (shareMatch && request.method === "DELETE") {
        return shareDelete(request, userDeps, shareMatch[1]);
      }
      if (path === "/v1/sync/push" && request.method === "POST") {
        return syncPush(request, userDeps);
      }
      if (path === "/v1/sync/pull" && request.method === "GET") {
        return syncPull(request, userDeps);
      }
      if (path === "/v1/files/status" && request.method === "POST") {
        return filesStatus(request, userDeps);
      }
      const filePath = parseFilePath(path);
      if (filePath && request.method === "PUT") {
        return filePut(request, userDeps, filePath.attachmentId, filePath.thumb);
      }
      if (filePath && request.method === "GET") {
        return fileGet(request, userDeps, filePath.attachmentId, filePath.thumb);
      }

      // ---- AI endpoints (device token + buckets) ----
      if (request.method !== "POST") {
        return jsonError(404, "not_found");
      }
      const auth = authenticate(request, deps.env);
      if (auth instanceof Response) return auth;

      const bucket =
        path === "/v1/polish"
          ? "polish"
          : path === "/v1/extract"
          ? "extract"
          : url.pathname === "/v1/ocr"
            ? "ocr"
            : url.pathname === "/v1/parse"
              ? "parse"
              : url.pathname === "/v1/embed"
                ? "embed"
                : url.pathname === "/v1/stt-token"
                ? "stt"
                : url.pathname === "/v1/stt/async" ||
                    url.pathname === "/v1/stt/async/status"
                  ? "stt"
                : url.pathname === "/v1/meeting/summarize"
                  ? "extract"
                  : url.pathname === "/v1/meeting/ask" || url.pathname === "/v1/ask"
                    ? "extract"
                    : url.pathname === "/v1/format" || path === "/v1/meeting/refine"
                  ? "parse"
                  : null;
      if (bucket === null) return jsonError(404, "not_found");

      const now = deps.now();
      const day = utcDay(now);
      // Resolve the plan BEFORE the daily buckets: Pro has no daily cap —
      // the weekly quota (20k AI/wk) is its only ceiling. Daily buckets
      // (per-device + global) only brake free/anonymous traffic.
      const gate: UsageGate | null = deps.env.DB ? await usageGate(request, deps.env, deps.now) : null;
      const isPro = gate?.plan.tier === "pro";
      if (!isPro) {
        const globalUsed = await deps.counter.increment(GLOBAL_DEVICE_KEY, bucket, day);
        if (globalUsed > globalLimit(bucket, deps.env)) {
          return Response.json(
            { error: "rate_limited_global" },
            { status: 429, headers: { "Retry-After": String(retryAfterSeconds(now)) } }
          );
        }
        const used = await deps.counter.increment(auth.deviceKey, bucket, day);
        if (used > LIMITS[bucket]) {
          return Response.json(
            { error: "rate_limited" },
            { status: 429, headers: { "Retry-After": String(retryAfterSeconds(now)) } }
          );
        }
      }
      // Anonymous subjects also cap per client IP — device tokens are free
      // to mint, so the daily per-IP ceiling is the real farming brake.
      if (bucket === "polish" ? !gate?.subject.userId : gate && !gate.subject.userId) {
        const ip = request.headers.get("CF-Connecting-IP") ?? "unknown";
        const ipUsed = await deps.counter.increment(`ip:${ip}`, bucket === "polish" ? "polish" : "ai", day);
        if (ipUsed > (bucket === "polish" ? LIMITS.polish : ANON_IP_DAILY_AI)) {
          return Response.json(
            { error: "rate_limited" },
            { status: 429, headers: { "Retry-After": String(retryAfterSeconds(now)) } }
          );
        }
      }
      try {
        if (path === "/v1/polish") return await polish(request, deps);
        if (url.pathname === "/v1/extract") return await extract(request, deps, gate);
        if (url.pathname === "/v1/embed") return await embed(request, deps, gate);
        if (url.pathname === "/v1/stt-token") return await sttToken(request, deps, auth.deviceKey, gate);
        if (url.pathname === "/v1/stt/async") {
          return await sttAsync(request, { env: deps.env, fetch: deps.fetch }, gate);
        }
        if (url.pathname === "/v1/stt/async/status") {
          return await sttAsyncStatus(request, { env: deps.env, fetch: deps.fetch }, gate);
        }
        if (url.pathname === "/v1/parse") return await parse(request, deps, gate);
        if (url.pathname === "/v1/format") return await format(request, deps, gate);
        if (path === "/v1/meeting/refine") return await meetingRefine(request, deps, gate);
        if (url.pathname === "/v1/meeting/summarize") {
          return await meetingSummarize(request, deps, gate);
        }
        if (url.pathname === "/v1/meeting/ask") {
          return await meetingAsk(request, deps, gate);
        }
        if (url.pathname === "/v1/ask") {
          return await archiveAsk(request, deps, gate);
        }
        return await ocr(request, deps);
      } catch (e) {
        if (gate) await refundAi(gate);
        if (e instanceof LLMError) {
          if (e.kind === "http") return jsonError(502, "upstream_error");
          if (e.kind === "timeout") return jsonError(504, "upstream_timeout");
          if (e.kind === "invalid_json") return jsonError(502, "invalid_model_output");
        }
        return jsonError(500, "internal_error");
      }
    },
  };
}

async function readJson(request: Request, maxBytes?: number): Promise<Record<string, unknown> | Response> {
  let body: unknown;
  try {
    if (maxBytes === undefined || !request.body) {
      body = await request.json();
    } else {
      if (Number(request.headers.get("content-length")) > maxBytes) {
        return jsonError(413, "body_too_large");
      }
      const reader = request.body.getReader();
      const buffer = new Uint8Array(maxBytes);
      let size = 0;
      try {
        while (true) {
          const { value, done } = await reader.read();
          if (done) break;
          if (value.byteLength > maxBytes - size) {
            void reader.cancel().catch(() => {});
            return jsonError(413, "body_too_large");
          }
          buffer.set(value, size);
          size += value.byteLength;
        }
      } finally {
        reader.releaseLock();
      }
      body = JSON.parse(new TextDecoder().decode(buffer.subarray(0, size)));
    }
  } catch {
    return jsonError(400, "invalid_json_body");
  }
  if (typeof body !== "object" || body === null || Array.isArray(body)) {
    return jsonError(400, "invalid_json_body");
  }
  return body as Record<string, unknown>;
}

/// Meeting transcripts get their own prompt and, past ~12k chars, a
/// hierarchical pass: per-chunk notes are condensed first, then summarized.
const MEETING_CAP = 60_000;
const MEETING_CHUNK = 8_000;
const MEETING_DIRECT = 12_000;
/// Input caps keep the AI endpoints doing Palmy's job only.
const EXTRACT_CAP: Record<string, number> = { free: 8_000, pro: 20_000 };
const PARSE_CAP = 300;
const FORMAT_CAP = 4_000;
const POLISH_CAP = 1_200;
/// Anonymous AI calls per client IP per day (CF-Connecting-IP).
const ANON_IP_DAILY_AI = 30;

async function polish(request: Request, deps: HandlerDeps): Promise<Response> {
  const body = await readJson(request, 26_000);
  if (body instanceof Response) return body;
  const text = typeof body.text === "string" ? body.text.trim() : "";
  const capture = body.mode === "capture";
  const stitch = body.mode === "stitch";
  const deepseek = body.engine === "deepseek";
  if (body.mode !== undefined && !capture && !stitch) return jsonError(400, "invalid_polish_mode");
  if (body.engine !== undefined && !deepseek) return jsonError(400, "invalid_polish_engine");
  if (!text) return jsonError(400, "missing_text");
  // Post-meeting cleanup batches many lines into one DeepSeek call — the
  // live per-fragment cap doesn't apply.
  const cap = deepseek ? 8_000 : capture ? FORMAT_CAP : POLISH_CAP;
  if (text.length > cap) return jsonError(400, "text_too_long");
  if (!deepseek && !deps.env.GEMINI_API_KEY) return jsonError(503, "polish_not_configured");
  if (stitch) {
    const previous = typeof body.previous === "string" ? body.previous.trim() : "";
    const { gapMs, sameSpeaker } = body;
    if (!previous || /[\r\n]/u.test(previous) || /[\r\n]/u.test(text) ||
        typeof gapMs !== "number" || !Number.isInteger(gapMs) || gapMs < 0 || gapMs > 1500 ||
        (sameSpeaker !== undefined && sameSpeaker !== true)) {
      return jsonError(400, "invalid_stitch_window");
    }
    if (previous.length + 1 + text.length > 480) return jsonError(400, "text_too_long");
    return Response.json(await stitchSpeech(deps.fetch, deps.env.GEMINI_API_KEY,
      { previous, transcript: text, gapMs, sameSpeaker }));
  }
  if (/^(?:(?:um|uh|erm|ừm|ờm)[\s,.…-]*)+$/iu.test(text)) {
    return Response.json({ text: "" });
  }
  if (deepseek) {
    const out = await chatCompletion(deps.env, deps.fetch, [
      { role: "system", content: (capture ? CAPTURE_POLISH_SYSTEM : POLISH_SYSTEM)
        + `\nFor this request wrap the result in JSON: {"text":"corrected text"}.` },
      { role: "user", content: text },
    ]) as { text?: unknown };
    return Response.json({ text: typeof out?.text === "string" ? out.text : text });
  }
  return Response.json({ text: await polishSpeech(deps.fetch, deps.env.GEMINI_API_KEY, text, capture) });
}

async function extractOutput(body: Record<string, unknown>,
                             deps: HandlerDeps, cap: number): Promise<unknown> {
  const knownTags = Array.isArray(body.knownTags)
    ? (body.knownTags as unknown[]).filter((t): t is string => typeof t === "string").slice(0, 40)
    : undefined;
  if (body.source === "meeting") {
    const text = String(body.text).slice(0, MEETING_CAP);
    let notes = text;
    if (text.length > MEETING_DIRECT) {
      const chunks = splitTranscript(text, MEETING_CHUNK);
      const parts: string[] = [];
      for (const c of chunks) {
        const part = await chatCompletion(deps.env, deps.fetch, [
          { role: "system", content: MEETING_CHUNK_SYSTEM },
          { role: "user", content: c },
        ]) as { notes?: string } | null;
        if (part && typeof part.notes === "string" && part.notes.trim()) {
          parts.push(part.notes);
        }
      }
      notes = parts.join("\n") || text.slice(0, MEETING_DIRECT);
    }
    const meetingDate = typeof body.meetingDate === "string" && /^\d{4}-\d{2}-\d{2}$/.test(body.meetingDate)
      ? body.meetingDate
      : undefined;
    const out = await chatCompletion(deps.env, deps.fetch, [
      { role: "system", content: MEETING_SYSTEM },
      { role: "user", content: JSON.stringify({ text: notes, uiLocale: body.uiLocale ?? body.locale ?? "en", source: "meeting", meetingDate, knownTags }) },
    ]);
    if (isObj(out)) mergeMeetingLists(out);
    return out;
  }
  return await chatCompletion(deps.env, deps.fetch, [
    { role: "system", content: isPlainNoteSource(body.source) ? NOTE_TAGS_SYSTEM : EXTRACT_SYSTEM },
    { role: "user", content: JSON.stringify({ text: String(body.text).slice(0, cap), uiLocale: body.uiLocale ?? body.locale ?? "en", source: typeof body.source === "string" ? body.source : undefined, knownTags }) },
  ]);
}

/// Fold the meeting output's top-level decisions/actionItems into fields so
/// the item pipeline (ExtractedField storage) stays unchanged.
function mergeMeetingLists(out: Record<string, unknown>): void {
  const fields = Array.isArray(out.fields) ? out.fields : [];
  if (Array.isArray(out.decisions)) {
    for (const d of out.decisions) {
      if (typeof d === "string" && d.trim()) {
        fields.push({ key: "decision", value: d.trim(), valueType: "text", confidence: 1 });
      }
    }
  }
  if (Array.isArray(out.actionItems)) {
    for (const a of out.actionItems) {
      if (!isObj(a)) continue;
      const title = typeof a.text === "string" ? a.text
        : typeof a.title === "string" ? a.title : "";
      if (!title.trim()) continue;
      const owner = typeof a.owner === "string" && a.owner.trim() ? a.owner.trim() : null;
      const rawDue = typeof a.due === "string" ? a.due
        : typeof a.dueDate === "string" ? a.dueDate : "";
      const dueDate = /^\d{4}-\d{2}-\d{2}$/.test(rawDue) ? rawDue : null;
      fields.push({
        key: "actionItem",
        value: JSON.stringify({ title: title.trim(), owner, dueDate }),
        valueType: "text",
        confidence: 1,
      });
    }
  }
  out.fields = fields;
}

function isObj(v: unknown): v is Record<string, unknown> {
  return typeof v === "object" && v !== null && !Array.isArray(v);
}

/// Split on line boundaries so "[mm:ss]" segments stay whole.
function splitTranscript(text: string, size: number): string[] {
  const out: string[] = [];
  let cur = "";
  for (const line of text.split("\n")) {
    if (cur.length + line.length + 1 > size && cur) {
      out.push(cur); cur = "";
    }
    cur = cur ? cur + "\n" + line : line;
  }
  if (cur) out.push(cur);
  return out;
}

async function extract(request: Request, deps: HandlerDeps, gate: UsageGate | null): Promise<Response> {
  const body = await readJson(request);
  if (body instanceof Response) return body;
  if (typeof body.text !== "string") return jsonError(400, "missing_text");
  // purpose "backfill" (old-format re-extracts) is free.
  if (gate && body.purpose !== "backfill") {
    const over = await countAi(gate);
    if (over) return over;
  }

  const cap = gate?.plan.tier === "pro" ? EXTRACT_CAP.pro : EXTRACT_CAP.free;
  // Scanned sources get a dedicated tidy call in parallel — one prompt, one
  // job. Extract no longer asks for cleanedText itself.
  const wantsTidy = isScanSource(body.source);
  const text = String(body.text).slice(0, cap);
  const [output, cleaned] = await Promise.all([
    extractOutput(body, deps, cap),
    wantsTidy
      ? tidyScanText(deps.env, deps.fetch, text,
          String(body.uiLocale ?? body.locale ?? "en"))
      : Promise.resolve(null),
  ]);
  console.log(`extract source=${String(body.source)} wantsTidy=${wantsTidy} cleaned=${cleaned?.length ?? "none"}`);
  if (!isExtractionResult(output)) {
    return jsonError(502, "invalid_model_output");
  }
  const o = output as Record<string, unknown>;
  o.tags = sanitizeTags(o.tags);
  if (cleaned === null) delete o.cleanedText;
  else o.cleanedText = cleaned;
  if (isPlainNoteSource(body.source) || (body.source !== "meeting" && o.kind === "note")) {
    o.kind = "note";
    o.title = sanitizeTitle(o.title) ?? plainNoteTitle(body.text);
    o.summary = "";
    o.fields = [];
    delete o.recurring;
  } else {
    const title = sanitizeTitle(o.title);
    if (title !== null) o.title = title;
    const summary = sanitizeSummary(o.summary);
    if (summary !== null) o.summary = summary;
    if (body.source === "meeting") delete o.recurring;
    else sanitizeDocumentFields(o, body.text);
  }
  if (body.source === "meeting") {
    o.askSuggestions = sanitizeAskSuggestions(o.askSuggestions);
  }

  // bge-m3 vectors are best-effort: never let them fail the extract.
  const vectors = await itemVectors(
    deps.env,
    String(o.title),
    String(o.summary),
    o.tags as string[],
    typeof body.text === "string" ? body.text : ""
  ).catch(() => []);
  if (vectors.length > 0) o.vectors = vectors;
  return Response.json(o);
}

async function embed(request: Request, deps: HandlerDeps, gate: UsageGate | null): Promise<Response> {
  const body = await readJson(request);
  if (body instanceof Response) return body;
  if (!Array.isArray(body.texts) || body.texts.length === 0 || body.texts.length > 16) {
    return jsonError(400, "invalid_texts");
  }
  // purpose "index" (item vectors) is free; "query" (search) counts.
  if (gate && body.purpose !== "index") {
    const over = await countAi(gate);
    if (over) return over;
  }
  const texts = (body.texts as unknown[]).map((t) => (typeof t === "string" ? t.trim() : ""));
  if (texts.some((t) => t.length === 0 || t.length > 2000)) {
    return jsonError(400, "invalid_texts");
  }
  const vectors = await embedTexts(deps.env, texts);
  if (!vectors) return jsonError(503, "embed_not_configured");
  return Response.json({ vectors });
}

async function parse(request: Request, deps: HandlerDeps, gate: UsageGate | null): Promise<Response> {
  const body = await readJson(request);
  if (body instanceof Response) return body;
  if (typeof body.text !== "string") return jsonError(400, "missing_text");
  const mode = body.mode;
  if (mode !== "query" && mode !== "reminder" && mode !== "subscription") {
    return jsonError(400, "invalid_mode");
  }
  // Ask Palmy counts; the capture-session reminder parse is free.
  if (gate && mode === "query") {
    const over = await countAi(gate);
    if (over) return over;
  }

  const photoLocations = mode === "query" && Array.isArray(body.photoLocations)
    ? body.photoLocations.filter((value): value is string => typeof value === "string" && value.trim().length > 0)
      .slice(0, 5).map((value) => value.trim().slice(0, 240)) : [];
  const output = await chatCompletion(deps.env, deps.fetch, [
    { role: "system", content: mode === "query" ? PARSE_QUERY_SYSTEM
        : mode === "subscription" ? PARSE_SUBSCRIPTION_SYSTEM : PARSE_REMINDER_SYSTEM },
    {
      role: "user",
      content: JSON.stringify({
        text: String(body.text).slice(0, PARSE_CAP),
        now: body.now ?? deps.now().toISOString(),
        timeZone: body.timeZone ?? "UTC",
        ...(photoLocations.length ? { photoLocations } : {}),
      }),
    },
  ]);
  // mode=query can decline off-topic requests; the pre-charged AI use is
  // swapped for a half so two refusals cost one use.
  if (mode === "query" && isObj(output) && output.offTopic === true) {
    if (gate) await chargeHalfAi(gate);
    return Response.json({ offTopic: true });
  }
  const valid = mode === "query" ? isQueryFilter(output)
    : mode === "subscription" ? isSubscriptionParse(output) : isReminder(output);
  if (!valid) return jsonError(502, "invalid_model_output");
  return Response.json(output);
}

/// Dictate-anywhere formatter: {text, style, tone, language, uiLocale} →
/// {text, subject?}. Keeps the input language, ≤4,000 chars, 1 AI use.
async function format(request: Request, deps: HandlerDeps,
                      gate: UsageGate | null): Promise<Response> {
  const body = await readJson(request, 132_000);
  if (body instanceof Response) return body;
  if (typeof body.text !== "string" || !body.text.trim()) {
    return jsonError(400, "missing_text");
  }
  const style = typeof body.style === "string" ? body.style : "message";
  const tone = typeof body.tone === "string" ? body.tone : "neutral";
  if (!["message", "email", "note", "bullets"].includes(style)) {
    return jsonError(400, "invalid_style");
  }
  if (!Object.hasOwn(SUMMARY_TONES, tone)) return jsonError(400, "invalid_tone");
  const revising = body.instruction !== undefined;
  const instruction = typeof body.instruction === "string" ? body.instruction.trim() : "";
  if (revising && (style !== "email" || !instruction || instruction.length > 1_000 ||
      typeof body.subject !== "string" || body.subject.length > 160)) {
    return jsonError(400, "invalid_email_revision");
  }
  if (body.text.length > (revising ? 20_000 : FORMAT_CAP)) return jsonError(400, "text_too_long");
  if (gate) {
    const over = await countAi(gate);
    if (over) return over;
  }

  const out = await chatCompletion(deps.env, deps.fetch, [
    { role: "system", content: revising ? emailRevisionSystem(tone) : formatSystem(style, tone) },
    { role: "user", content: JSON.stringify(revising ? {
        subject: body.subject, text: body.text, instruction,
      } : {
        text: body.text,
        language: typeof body.language === "string" && body.language ? body.language : undefined,
        uiLocale: body.uiLocale ?? "en",
      }) },
  ]) as Record<string, unknown> | null;
  if (!isObj(out) || typeof out.text !== "string" || !out.text.trim()) {
    return jsonError(502, "invalid_model_output");
  }
  if (style === "email") {
    const draft = cleanEmail(out.subject, out.text, 120);
    return draft.text && (!revising || draft.subject)
      ? Response.json(draft) : jsonError(502, "invalid_model_output");
  }
  const subject = typeof out.subject === "string" && out.subject.trim()
    ? out.subject.trim().slice(0, 120) : null;
  return Response.json({ text: out.text.trim().slice(0, 20_000), subject });
}

const SUBJECT_LABEL = /^(?:(?:subject|tiêu đề)\s*:\s*)+/iu;

function cleanEmailSubject(input: unknown, limit: number): string {
  return typeof input === "string"
    ? input.trim().replace(SUBJECT_LABEL, "").split(/\r\n?|\n/u)[0].trim().slice(0, limit) : "";
}

function cleanEmail(inputSubject: unknown, inputText: string, subjectLimit: number) {
  let subject = cleanEmailSubject(inputSubject, subjectLimit);
  const lines = inputText.trim().replace(/\r\n?/gu, "\n").split("\n");
  while (lines.length && (!lines[0].trim() || SUBJECT_LABEL.test(lines[0].trim()) ||
      (subject && lines[0].trim() === subject && lines[1]?.trim() === ""))) {
    const line = lines.shift()!.trim();
    if (!subject && SUBJECT_LABEL.test(line)) subject = cleanEmailSubject(line, subjectLimit);
  }
  const text = lines.join("\n").trim()
    .replace(/^((?:hi|hello|dear|chào|xin chào|kính gửi)(?=[\s,!])[^\n]*[,!])\n(?=\S)/iu, "$1\n\n")
    .replace(/(?<!\n)\n(?=(?:best regards|kind regards|regards|sincerely|thanks|trân trọng|thân mến|cảm ơn)[,.!]?(?:\n|$))/iu, "\n\n")
    .replace(/\n[ \t]*\n(?:[ \t]*\n)*/gu, "\n\n");
  return { subject: subject || null, text: text.slice(0, 20_000) };
}

async function meetingRefine(request: Request, deps: HandlerDeps,
                             gate: UsageGate | null): Promise<Response> {
  const body = await readJson(request, 26_000);
  if (body instanceof Response) return body;
  const text = typeof body.text === "string" ? body.text.trim() : "";
  const mode = body.mode;
  if (!text) return jsonError(400, "missing_text");
  if (text.length > FORMAT_CAP) return jsonError(400, "text_too_long");
  if (typeof mode !== "string" || !["grammar", "bullets", "todos", "reminders", "translate"].includes(mode)) {
    return jsonError(400, "invalid_refinement");
  }
  if (gate) {
    const over = await countAi(gate);
    if (over) return over;
  }
  const out = await chatCompletion(deps.env, deps.fetch, [
    { role: "system", content: MEETING_REFINE_SYSTEM },
    { role: "user", content: JSON.stringify({
      text, mode, uiLocale: validLanguage(body.uiLocale) ?? "en",
      localDate: validDay(body.localDate) ?? deps.now().toISOString().slice(0, 10),
    }) },
  ]);
  if (!isObj(out) || typeof out.text !== "string" || !Array.isArray(out.reminders)) {
    throw new LLMError("invalid_refinement_output", "invalid_json");
  }
  const result = out.text.trim();
  if ((mode !== "todos" && mode !== "reminders" && !result) || result.length > 8_000) {
    throw new LLMError("invalid_refinement_output", "invalid_json");
  }
  const reminders = mode === "reminders" ? out.reminders.filter(isObj)
    .map((r) => ({
      title: typeof r.title === "string" ? r.title.trim().slice(0, 200) : "",
      dueDate: validDay(r.dueDate),
    }))
    .filter((r) => r.title).slice(0, 8) : [];
  return Response.json({ text: mode === "reminders" ? "" : result, reminders });
}

function validDay(value: unknown): string | null {
  if (typeof value !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(value)) return null;
  const date = new Date(`${value}T00:00:00Z`);
  return Number.isFinite(date.getTime()) && date.toISOString().slice(0, 10) === value ? value : null;
}

/// Structured meeting re-summary in one of the styled formats. Counts as one
/// AI use; long transcripts get the same chunk+reduce pass as extract.
async function meetingSummarize(request: Request, deps: HandlerDeps,
                                gate: UsageGate | null): Promise<Response> {
  const body = await readJson(request);
  if (body instanceof Response) return body;
  if (typeof body.transcript !== "string" || !body.transcript.trim()) {
    return jsonError(400, "missing_transcript");
  }
  const style = typeof body.style === "string" ? body.style : "default";
  const tone = typeof body.tone === "string" ? body.tone : "neutral";
  const length = typeof body.length === "string" ? body.length : "short";
  if (!SUMMARY_STYLE_KEYS.includes(style)) {
    return jsonError(400, "invalid_style");
  }
  if (!Object.hasOwn(SUMMARY_TONES, tone)) return jsonError(400, "invalid_tone");
  if (!Object.hasOwn(SUMMARY_LENGTHS, length)) return jsonError(400, "invalid_length");
  const customFormat = style === "custom" && typeof body.customFormat === "string"
    ? body.customFormat.trim() : "";
  if (style === "custom" && !customFormat) return jsonError(400, "missing_custom_format");
  if (customFormat.length > 500) return jsonError(400, "custom_format_too_long");
  if (gate) {
    const over = await countAi(gate);
    if (over) return over;
  }

  const text = body.transcript.slice(0, MEETING_CAP);
  let notes = text;
  if (text.length > MEETING_DIRECT) {
    const parts: string[] = [];
    for (const c of splitTranscript(text, MEETING_CHUNK)) {
      const part = await chatCompletion(deps.env, deps.fetch, [
        { role: "system", content: MEETING_CHUNK_SYSTEM },
        { role: "user", content: c },
      ]) as { notes?: string } | null;
      if (part && typeof part.notes === "string" && part.notes.trim()) {
        parts.push(part.notes);
      }
    }
    notes = parts.join("\n") || text.slice(0, MEETING_DIRECT);
  }
  const meetingDate = typeof body.meetingDate === "string" && /^\d{4}-\d{2}-\d{2}$/.test(body.meetingDate)
    ? body.meetingDate
    : undefined;
  const userMessage = JSON.stringify({
    transcript: notes, uiLocale: body.uiLocale ?? "en",
    language: typeof body.language === "string" && body.language ? body.language : undefined,
    meetingDate,
    ...(customFormat ? { customFormat } : {}),
  });
  if (body.stream === true) {
    return await meetingSummarizeStream(deps, userMessage, style, tone, length, gate);
  }
  const out = await chatCompletion(deps.env, deps.fetch, [
    { role: "system", content: meetingSummarySystem(style, tone, length) },
    { role: "user", content: userMessage },
  ]);
  const result = summaryResult(out, style);
  return result ? Response.json(result) : jsonError(502, "invalid_model_output");
}

function summaryResult(out: unknown, style: string) {
  if (!isObj(out) || !Array.isArray(out.sections)) {
    return null;
  }

  const stripBullet = (value: string) => value.trim().replace(/^(?:[-•*]\s+)+/, "").trim();
  const sections = (out.sections as unknown[])
    .filter(isObj)
    .slice(0, 8)
    .map((s) => {
      const heading = typeof s.heading === "string" && s.heading.trim() &&
        !(style === "email" && SUBJECT_LABEL.test(s.heading.trim()))
        ? s.heading.trim().slice(0, 80) : null;
      const paragraph = typeof s.paragraph === "string" && s.paragraph.trim()
        ? (style === "email" ? cleanEmail(out.emailSubject, s.paragraph, 160).text
          : s.paragraph.trim()).slice(0, 4000) : null;
      const bullets = Array.isArray(s.bullets)
        ? (s.bullets as unknown[])
            .filter((b): b is string => typeof b === "string" && b.trim().length > 0)
            .map((b) => stripBullet(b).slice(0, 300))
            .filter((b) => b.length > 0).slice(0, 10)
        : null;
      return paragraph || (bullets && bullets.length)
        ? { heading, paragraph, bullets: bullets && bullets.length ? bullets : null }
        : null;
    })
    .filter((s): s is NonNullable<typeof s> => s !== null);
  const decisions = (Array.isArray(out.decisions) ? out.decisions : [])
    .filter((d): d is string => typeof d === "string" && d.trim().length > 0)
    .map((d) => stripBullet(d).slice(0, 300))
    .filter((d) => d.length > 0).slice(0, 20);
  const actionItems = (Array.isArray(out.actionItems) ? out.actionItems : [])
    .filter(isObj)
    .map((a) => {
      const t = typeof a.text === "string" ? a.text
        : typeof a.title === "string" ? a.title : "";
      if (!t.trim()) return null;
      const owner = typeof a.owner === "string" && a.owner.trim()
        ? a.owner.trim().slice(0, 60) : null;
      const rawDue = typeof a.due === "string" ? a.due
        : typeof a.dueDate === "string" ? a.dueDate : "";
      return { text: t.trim().slice(0, 300), owner,
               due: /^\d{4}-\d{2}-\d{2}$/.test(rawDue) ? rawDue : null };
    })
    .filter((a): a is NonNullable<typeof a> => a !== null)
    .slice(0, 20);
  const rawSubject = style === "email" ? cleanEmailSubject(out.emailSubject, 160) : "";
  return {
    title: typeof out.title === "string" && out.title.trim()
      ? out.title.trim().slice(0, 120) : null,
    emailSubject: rawSubject ? rawSubject.slice(0, 160) : null,
    sections,
    actionItems,
    decisions,
  };
}

function streamedSummarySections(text: string, style: string) {
  const sections: { heading: string | null; paragraph: string | null; bullets: string[] | null }[] = [];
  let emailSubject: string | undefined;
  let heading: string | null = null;
  let paragraph: string[] = [];
  let bullets: string[] = [];
  const flush = () => {
    if (paragraph.length || bullets.length) {
      sections.push({
        heading, paragraph: paragraph.join(" ") || null, bullets: bullets.length ? bullets : null,
      });
      heading = null;
    }
    paragraph = [];
    bullets = [];
  };
  for (const raw of text.split(/\r?\n/u)) {
    const line = raw.trim();
    if (!line) { flush(); continue; }
    if (SUBJECT_LABEL.test(line)) {
      if (style === "email" && !sections.length && !heading && !paragraph.length && !bullets.length) {
        emailSubject ??= cleanEmailSubject(line, 160) || undefined;
      }
      continue;
    }
    if (line.startsWith("## ")) {
      flush();
      heading = line.slice(3).trim();
    } else if (/^[-•*]\s/u.test(line)) {
      if (paragraph.length) flush();
      bullets.push(line.slice(2).trim());
    } else {
      if (bullets.length) flush();
      paragraph.push(line);
    }
  }
  flush();
  return { sections, emailSubject };
}

async function meetingSummarizeStream(deps: HandlerDeps, message: string, style: string,
                                      tone: string, length: string, gate: UsageGate | null) {
  const upstream = await chatCompletionStream(deps.env, deps.fetch, [
    { role: "system", content: meetingSummaryStreamSystem(style, tone, length) },
    { role: "user", content: message },
  ]);
  const reader = upstream.getReader();
  const enc = new TextEncoder();
  let settled = false;
  const refund = async () => {
    if (settled) return;
    settled = true;
    if (gate) await refundAi(gate);
  };
  const stream = new ReadableStream<Uint8Array>({
    async start(controller) {
      const send = (event: string, data: unknown) =>
        controller.enqueue(enc.encode(`event: ${event}\ndata: ${JSON.stringify(data)}\n\n`));
      const delim = /(^|\n)<<<META>>>\r?\n/u;
      const dec = new TextDecoder();
      let sse = "";
      let full = "";
      let emitted = 0;
      let metaStart = -1;
      let metaEnd = -1;
      let end = false;
      const consume = (line: string) => {
        if (!line.startsWith("data:")) return;
        const data = line.slice(5).trim();
        if (data === "[DONE]") { end = true; return; }
        const payload = JSON.parse(data);
        if (payload?.error) throw new LLMError("llm_stream_error", "http");
        const delta = payload?.choices?.[0]?.delta?.content;
        if (typeof delta === "string") full += delta;
        if (full.length > 64_000) throw new LLMError("llm_stream_too_long", "invalid_json");
        if (metaStart >= 0) return;
        const match = delim.exec(full);
        if (match) {
          metaStart = match.index;
          metaEnd = match.index + match[0].length;
        }
        let safeEnd = match ? metaStart : Math.max(0, full.length - "\n<<<META>>>\r".length);
        const last = full.charCodeAt(safeEnd - 1);
        if (last >= 0xd800 && last <= 0xdbff) safeEnd--;
        if (safeEnd > emitted) {
          send("delta", { t: full.slice(emitted, safeEnd) });
          emitted = safeEnd;
        }
      };
      try {
        while (!end && !settled) {
          const { done, value } = await reader.read();
          if (settled) return;
          sse += done ? dec.decode() : dec.decode(value, { stream: true });
          let nl: number;
          while (!end && (nl = sse.indexOf("\n")) >= 0) {
            consume(sse.slice(0, nl));
            sse = sse.slice(nl + 1);
          }
          if (sse.length > 128_000) throw new LLMError("llm_stream_too_long", "invalid_json");
          if (done) {
            if (!end && sse.trim()) consume(sse);
            break;
          }
        }
        const meta: unknown = metaEnd >= 0 ? JSON.parse(full.slice(metaEnd)) : null;
        const parsed = streamedSummarySections(full.slice(0, Math.max(0, metaStart)), style);
        const result = isObj(meta) ? summaryResult({
          ...meta, sections: parsed.sections, emailSubject: parsed.emailSubject ?? meta.emailSubject,
        }, style) : null;
        if (!result?.sections.length) throw new LLMError("llm_invalid_summary", "invalid_json");
        send("done", result);
        settled = true;
        controller.close();
      } catch (e) {
        if (settled) return;
        await refund();
        const code = e instanceof LLMError && e.kind === "http" ? "upstream_error"
          : e instanceof SyntaxError || e instanceof LLMError ? "invalid_model_output" : "internal_error";
        try {
          send("error", { code });
          controller.close();
        } catch { /* client already gone */ }
      } finally {
        if (!end) await reader.cancel().catch(() => {});
      }
    },
    async cancel() {
      await Promise.all([reader.cancel().catch(() => {}), refund()]);
    },
  });
  return new Response(stream, {
    headers: { "content-type": "text/event-stream; charset=utf-8", "cache-control": "no-store" },
  });
}

/// Meeting Q&A over client-retrieved transcript windows. 1 AI use; an
/// off-topic refusal is swapped to a half. Citations are dropped unless
/// their start+meetingId match a context window the client sent.
function validLanguage(value: unknown): string | null {
  if (typeof value !== "string") return null;
  const tag = value.trim().replace(/_/g, "-");
  return /^[a-z]{2,3}(-[a-z0-9]{2,8}){0,3}$/i.test(tag) ? tag : null;
}

function askReplyLanguage(body: Record<string, unknown>): string {
  return validLanguage(body.language) ?? validLanguage(body.uiLocale)?.split("-")[0] ?? "en";
}

const ASK_QUESTION_CAP = 500;
const ASK_CONTEXT_CAP = 12_000;
const ASK_CATALOG_CAP = 200;
const ASK_CATALOG_CHARS = 8_000;

async function meetingAsk(request: Request, deps: HandlerDeps,
                          gate: UsageGate | null): Promise<Response> {
  const body = await readJson(request);
  if (body instanceof Response) return body;
  const question = typeof body.question === "string" ? body.question.trim() : "";
  if (!question) return jsonError(400, "missing_question");
  if (question.length > ASK_QUESTION_CAP) return jsonError(400, "question_too_long");

  const windows: AskWindow[] = [];
  let budget = ASK_CONTEXT_CAP;
  for (const w of (Array.isArray(body.context) ? body.context : []) as unknown[]) {
    if (!isObj(w)) continue;
    const text = typeof w.text === "string" ? w.text.trim() : "";
    const start = typeof w.start === "number" || typeof w.start === "string"
      ? w.start : null;
    if (!text || start === null) continue;
    if (budget <= 0) break;
    const clipped = text.length > budget ? text.slice(0, budget) : text;
    budget -= clipped.length;
    windows.push({
      meetingId: typeof w.meetingId === "string" && w.meetingId ? w.meetingId : null,
      start, text: clipped,
    });
  }

  // Meetings catalog for metadata questions (dates, counts, durations) —
  // newest first from the client; over-budget drops summaries, then the
  // oldest entries.
  const catalog: AskCatalogEntry[] = (Array.isArray(body.meetings) ? body.meetings : [])
    .filter(isObj)
    .map((m) => ({
      meetingId: typeof m.meetingId === "string" ? m.meetingId : "",
      title: typeof m.title === "string" ? m.title.trim().slice(0, 200) : "",
      date: typeof m.date === "string" ? m.date : "",
      ...(typeof m.durationSeconds === "number"
        ? { durationSeconds: Math.max(0, Math.floor(m.durationSeconds)) } : {}),
      ...(typeof m.summary === "string" && m.summary.trim()
        ? { summary: m.summary.trim().slice(0, 160) } : {}),
    }))
    .filter((m) => m.meetingId && m.date)
    .slice(0, ASK_CATALOG_CAP);
  const catalogSize = (list: AskCatalogEntry[]) =>
    list.reduce((n, m) =>
      n + m.meetingId.length + m.title.length + m.date.length
        + (m.summary?.length ?? 0) + 24, 0);
  if (catalogSize(catalog) > ASK_CATALOG_CHARS) {
    for (const m of catalog) delete m.summary;
  }
  while (catalog.length > 0 && catalogSize(catalog) > ASK_CATALOG_CHARS) {
    catalog.pop();
  }

  if (windows.length === 0 && catalog.length === 0) {
    return jsonError(400, "missing_context");
  }

  const history = (Array.isArray(body.history) ? body.history : [])
    .filter(isObj)
    .map((h) => ({
      q: typeof h.q === "string" ? h.q.slice(0, ASK_QUESTION_CAP) : "",
      a: typeof h.a === "string" ? h.a.slice(0, 4000) : "",
    }))
    .filter((h) => h.q && h.a)
    .slice(-4);

  if (gate) {
    const over = await countAi(gate);
    if (over) return over;
  }

  const stream = (request.headers.get("accept") ?? "").includes("text/event-stream");
  if (stream) {
    return await meetingAskStream(request, deps, question, windows,
                                  catalog, history, body, gate);
  }

  const out = await chatCompletion(deps.env, deps.fetch, [
    { role: "system", content: MEETING_ASK_SYSTEM },
    { role: "user", content: JSON.stringify({
        question,
        context: windows,
        meetings: catalog,
        history,
        language: askReplyLanguage(body),
        uiLocale: body.uiLocale ?? "en",
        ...(typeof body.now === "string" ? { now: body.now.slice(0, 40) } : {}),
        ...(typeof body.timeZone === "string" ? { timeZone: body.timeZone.slice(0, 64) } : {}),
      }) },
  ]) as Record<string, unknown> | null;
  const payload = askBody(out, windows, catalog);
  if (!payload) return jsonError(502, "invalid_model_output");
  if (payload.offTopic === true && gate) await chargeHalfAi(gate);
  return Response.json(payload);
}

interface AskWindow { meetingId: string | null; start: number | string; text: string }
interface AskCatalogEntry {
  meetingId: string; title: string; date: string;
  durationSeconds?: number; summary?: string;
}

/// Shared validation for JSON and streamed meeting-ask answers. Returns the
/// response body, or null when the model output is unusable.
function askBody(out: Record<string, unknown> | null,
                 windows: AskWindow[], catalog: AskCatalogEntry[]):
    Record<string, unknown> | null {
  if (!isObj(out) || typeof out.answer !== "string" || !out.answer.trim()) {
    return null;
  }

  if (out.offTopic === true) {
    return {
      answer: out.answer.trim().slice(0, 2000),
      citations: [], followups: [], offTopic: true,
    };
  }

  // Citations must point at a window the client actually sent — or, for
  // metadata answers, at a catalog meeting (no start).
  const known = new Set(
    windows.map((w) => `${w.meetingId ?? ""}${String(w.start)}`)
  );
  const catalogIds = new Set(catalog.map((m) => m.meetingId));
  const citations = (Array.isArray(out.citations) ? out.citations : [])
    .filter(isObj)
    .map((c) => {
      const meetingId = typeof c.meetingId === "string" && c.meetingId
        ? c.meetingId : null;
      const quote = typeof c.quote === "string" ? c.quote.trim().slice(0, 300) : "";
      const hasStart = typeof c.start === "number" || typeof c.start === "string";
      if (hasStart) {
        if (!quote) return null;
        if (!known.has(`${meetingId ?? ""}${String(c.start)}`)) return null;
        return { meetingId, start: c.start as number | string, quote };
      }
      // Metadata citation: the whole meeting, no quote needed.
      if (!meetingId || !catalogIds.has(meetingId)) return null;
      return quote ? { meetingId, quote } : { meetingId };
    })
    .filter((c): c is NonNullable<typeof c> => c !== null)
    .slice(0, 5);

  const followups = (Array.isArray(out.followups) ? out.followups : [])
    .filter((f): f is string => typeof f === "string" && f.trim().length > 0)
    .map((f) => f.trim().slice(0, 80))
    .slice(0, 3);

  const actionItems = Array.isArray(out.actionItems)
    ? (out.actionItems as unknown[]).filter(isObj)
        .map((a) => {
          const t = typeof a.text === "string" ? a.text
            : typeof a.title === "string" ? a.title : "";
          if (!t.trim()) return null;
          const rawDue = typeof a.due === "string" ? a.due
            : typeof a.dueDate === "string" ? a.dueDate : "";
          return { text: t.trim().slice(0, 300),
                   due: /^\d{4}-\d{2}-\d{2}$/.test(rawDue) ? rawDue : null };
        })
        .filter((a): a is NonNullable<typeof a> => a !== null)
        .slice(0, 20)
    : undefined;

  const draft = isObj(out.email) && typeof out.email.body === "string"
    ? cleanEmail(out.email.subject, out.email.body, 160) : undefined;
  const email = draft?.subject && draft.text ? { subject: draft.subject, body: draft.text } : undefined;

  return {
    answer: out.answer.trim().slice(0, 4000),
    citations,
    followups,
    ...(actionItems ? { actionItems } : {}),
    ...(email ? { email } : {}),
    offTopic: false,
  };
}

/// SSE variant of meetingAsk: streams `delta {t}` events for the answer,
/// validates the <<<META>>> JSON tail, then one `done` event with the same
/// body shape as the JSON path, or `error {code}`.
async function meetingAskStream(
  request: Request, deps: HandlerDeps,
  question: string, windows: AskWindow[], catalog: AskCatalogEntry[],
  history: { q: string; a: string }[], body: Record<string, unknown>,
  gate: UsageGate | null
): Promise<Response> {
  // Upstream fetch is awaited before the SSE response is committed, so a
  // time-to-first-byte timeout still returns a real 504.
  const upstream = await chatCompletionStream(deps.env, deps.fetch, [
    { role: "system", content: MEETING_ASK_STREAM_SYSTEM },
    { role: "user", content: JSON.stringify({
        question,
        context: windows,
        meetings: catalog,
        history,
        language: askReplyLanguage(body),
        uiLocale: body.uiLocale ?? "en",
        ...(typeof body.now === "string" ? { now: (body.now as string).slice(0, 40) } : {}),
        ...(typeof body.timeZone === "string" ? { timeZone: (body.timeZone as string).slice(0, 64) } : {}),
      }) },
  ]);

  const enc = new TextEncoder();
  const DELIM = "<<<META>>>";
  const stream = new ReadableStream<Uint8Array>({
    async start(controller) {
      const send = (event: string, data: unknown) =>
        controller.enqueue(enc.encode(`event: ${event}\ndata: ${JSON.stringify(data)}\n\n`));
      try {
        const reader = upstream.getReader();
        const dec = new TextDecoder();
        let full = "";        // all model text so far
        let emitted = 0;      // answer chars already forwarded
        let metaAt = -1;      // offset of <<<META>>> once seen
        let sse = "";         // unparsed upstream SSE tail
        for (;;) {
          const { done, value } = await reader.read();
          if (!done && value) {
            sse += dec.decode(value, { stream: true });
            let nl;
            while ((nl = sse.indexOf("\n")) >= 0) {
              const line = sse.slice(0, nl).trimEnd();
              sse = sse.slice(nl + 1);
              if (!line.startsWith("data:")) continue;
              const payload = line.slice(5).trim();
              if (payload === "[DONE]") continue;
              let delta: unknown;
              try {
                delta = JSON.parse(payload)?.choices?.[0]?.delta?.content;
              } catch { continue; }
              if (typeof delta === "string" && delta) full += delta;
            }
          }
          if (metaAt < 0) {
            metaAt = full.indexOf(DELIM);
            // Keep a delimiter-length tail un-emitted so a delimiter split
            // across chunks is never leaked into the answer.
            const safeEnd = metaAt >= 0 ? metaAt
              : Math.max(emitted, full.length - (DELIM.length - 1));
            if (safeEnd > emitted) {
              send("delta", { t: full.slice(emitted, safeEnd) });
              emitted = safeEnd;
            }
          }
          if (done) break;
        }
        const answer = (metaAt >= 0 ? full.slice(0, metaAt) : full);
        if (emitted < answer.length) {
          send("delta", { t: answer.slice(emitted) });
        }
        let meta: unknown = null;
        if (metaAt >= 0) {
          try { meta = JSON.parse(full.slice(metaAt + DELIM.length)); }
          catch { meta = null; }
        }
        const out = isObj(meta) ? { ...meta, answer } : { answer };
        const payload = askBody(out as Record<string, unknown>, windows, catalog);
        if (!payload) {
          if (gate) await refundAi(gate);
          send("error", { code: "invalid_model_output" });
        } else {
          if (payload.offTopic === true && gate) await chargeHalfAi(gate);
          send("done", payload);
        }
        controller.close();
      } catch (e) {
        const code = e instanceof LLMError
          ? (e.kind === "timeout" ? "upstream_timeout"
             : e.kind === "http" ? "upstream_error" : "invalid_model_output")
          : "internal_error";
        if (gate) await refundAi(gate);
        try {
          send("error", { code });
          controller.close();
        } catch { /* client already gone */ }
      }
    },
  });
  return new Response(stream, {
    headers: {
      "content-type": "text/event-stream; charset=utf-8",
      "cache-control": "no-store",
    },
  });
}

const ARCHIVE_ASK_SECTION_CAP = 48;
const ARCHIVE_ASK_CHARS = 14_000;

interface ArchiveAskItem {
  id: string; kind: string; title: string; date: string;
  fields?: Record<string, string>; snippet?: string;
}

/// POST /v1/ask — Q&A over the whole archive. The client does retrieval and
/// ships a compact digest (items/subscriptions/reminders); the model reads
/// only that, so answers cite item ids the client can render as sources.
async function archiveAsk(request: Request, deps: HandlerDeps,
                          gate: UsageGate | null): Promise<Response> {
  const body = await readJson(request);
  if (body instanceof Response) return body;
  const question = typeof body.question === "string" ? body.question.trim() : "";
  if (!question) return jsonError(400, "missing_question");
  if (question.length > ASK_QUESTION_CAP) return jsonError(400, "question_too_long");

  let budget = ARCHIVE_ASK_CHARS;
  const items: ArchiveAskItem[] = [];
  for (const raw of (Array.isArray(body.items) ? body.items : []) as unknown[]) {
    if (!isObj(raw) || items.length >= ARCHIVE_ASK_SECTION_CAP || budget <= 0) break;
    const id = typeof raw.id === "string" ? raw.id.slice(0, 40) : "";
    const title = typeof raw.title === "string" ? raw.title.trim().slice(0, 200) : "";
    const date = typeof raw.date === "string" ? raw.date.slice(0, 40) : "";
    if (!id || !date) continue;
    const fields: Record<string, string> = {};
    if (isObj(raw.fields)) {
      for (const [k, v] of Object.entries(raw.fields).slice(0, 12)) {
        if (typeof v === "string" && v) fields[k.slice(0, 40)] = v.slice(0, 160);
      }
    }
    const snippet = typeof raw.snippet === "string" ? raw.snippet.trim() : "";
    const clipped = snippet.slice(0, Math.min(400, budget));
    budget -= clipped.length + title.length + 80;
    items.push({
      id, title, date,
      kind: typeof raw.kind === "string" ? raw.kind.slice(0, 24) : "note",
      ...(Object.keys(fields).length ? { fields } : {}),
      ...(clipped ? { snippet: clipped } : {}),
    });
  }

  const subscriptions = (Array.isArray(body.subscriptions) ? body.subscriptions : [])
    .filter(isObj)
    .map((s) => ({
      id: typeof s.id === "string" ? s.id.slice(0, 40) : "",
      itemId: typeof s.itemId === "string" ? s.itemId.slice(0, 40) : null,
      name: typeof s.name === "string" ? s.name.trim().slice(0, 200) : "",
      amount: typeof s.amount === "string" ? s.amount.slice(0, 40) : "",
      currency: typeof s.currency === "string" ? s.currency.slice(0, 8) : "",
      cycle: typeof s.cycle === "string" ? s.cycle.slice(0, 16) : "",
      ...(typeof s.intervalCount === "number"
        ? { intervalCount: Math.max(1, Math.floor(s.intervalCount)) } : {}),
      nextRenewal: typeof s.nextRenewal === "string" ? s.nextRenewal.slice(0, 40) : "",
      status: typeof s.status === "string" ? s.status.slice(0, 16) : "",
    }))
    .filter((s) => s.id && s.name)
    .slice(0, ARCHIVE_ASK_SECTION_CAP);

  const reminders = (Array.isArray(body.reminders) ? body.reminders : [])
    .filter(isObj)
    .map((r) => ({
      id: typeof r.id === "string" ? r.id.slice(0, 40) : "",
      itemId: typeof r.itemId === "string" ? r.itemId.slice(0, 40) : null,
      title: typeof r.title === "string" ? r.title.trim().slice(0, 200) : "",
      fireAt: typeof r.fireAt === "string" ? r.fireAt.slice(0, 40) : null,
      state: typeof r.state === "string" ? r.state.slice(0, 16) : "",
    }))
    .filter((r) => r.id && r.title)
    .slice(0, ARCHIVE_ASK_SECTION_CAP);

  const history = (Array.isArray(body.history) ? body.history : [])
    .filter(isObj)
    .map((h) => ({
      q: typeof h.q === "string" ? h.q.slice(0, ASK_QUESTION_CAP) : "",
      a: typeof h.a === "string" ? h.a.slice(0, 4000) : "",
    }))
    .filter((h) => h.q && h.a)
    .slice(-4);

  if (gate) {
    const over = await countAi(gate);
    if (over) return over;
  }

  const out = await chatCompletion(deps.env, deps.fetch, [
    { role: "system", content: ARCHIVE_ASK_SYSTEM },
    { role: "user", content: JSON.stringify({
        question, items, subscriptions, reminders, history,
        language: askReplyLanguage(body),
        uiLocale: body.uiLocale ?? "en",
        ...(typeof body.now === "string" ? { now: body.now.slice(0, 40) } : {}),
        ...(typeof body.timeZone === "string" ? { timeZone: body.timeZone.slice(0, 64) } : {}),
      }) },
  ]) as Record<string, unknown> | null;

  if (!isObj(out) || typeof out.answer !== "string" || !out.answer.trim()) {
    return jsonError(502, "invalid_model_output");
  }
  if (out.offTopic === true) {
    if (gate) await chargeHalfAi(gate);
    return Response.json({
      answer: out.answer.trim().slice(0, 2000),
      itemIds: [], followups: [], offTopic: true,
    });
  }

  // Citations may only point at items the client actually sent.
  const known = new Set(items.map((i) => i.id));
  const itemIds = (Array.isArray(out.itemIds) ? out.itemIds : [])
    .filter((i): i is string => typeof i === "string")
    .filter((i) => known.has(i))
    .slice(0, 8);
  const followups = (Array.isArray(out.followups) ? out.followups : [])
    .filter((f): f is string => typeof f === "string" && f.trim().length > 0)
    .map((f) => f.trim().slice(0, 80))
    .slice(0, 3);
  return Response.json({
    answer: out.answer.trim().slice(0, 4000),
    itemIds, followups, offTopic: false,
  });
}

async function ocr(request: Request, deps: HandlerDeps): Promise<Response> {
  // DeepSeek has no vision model: without a dedicated OCR key there is no
  // upstream to call — fail fast instead of leaking LLM_API_KEY to DashScope.
  if (!deps.env.OCR_API_KEY) return jsonError(503, "ocr_not_configured");
  const form = await request.formData().catch(() => null);
  if (!form) return jsonError(400, "invalid_multipart");
  const image = form.get("image");
  if (!(image instanceof File)) return jsonError(400, "missing_image");
  const bytes = new Uint8Array(await image.arrayBuffer());
  const dataUrl = `data:${image.type || "image/jpeg"};base64,${toBase64(bytes)}`;

  const output = (await visionCompletion(deps.env, deps.fetch, dataUrl)) as { text: string };
  const text = output.text.trim();
  return Response.json({ text, confidence: text.length > 0 ? 0.9 : 0 });
}

/// Mint a short-lived STT credential. Old clients get the Soniox shape
/// `{apiKey, expiresAt}`; a request body of `{"providers":[…]}` picks in
/// order (Deepgram first) and replies provider-labelled. 503 when nothing
/// is configured — the app silently falls back to on-device recognition.
async function sttToken(request: Request, deps: HandlerDeps, deviceKey: string,
                        gate: UsageGate | null): Promise<Response> {
  let providers: string[] | null = null;
  try {
    const body = await request.json() as { providers?: unknown };
    if (Array.isArray(body?.providers)) {
      providers = body.providers.filter((p): p is string => typeof p === "string");
    }
  } catch { /* no body — legacy client */ }
  const wants = providers ?? ["soniox"];
  if (!wants.includes("deepgram") && !wants.includes("soniox")) {
    return jsonError(503, "stt_not_configured");
  }
  // Legacy clients have no fallback: keep the old early 503.
  if (providers === null && !deps.env.SONIOX_API_KEY) {
    return jsonError(503, "stt_not_configured");
  }
  // Refuse new voice sessions once the weekly voice limit is reached.
  if (gate && await voiceExceeded(gate)) {
    return quotaError("voice", gate.info.resetsAt);
  }
  for (const provider of wants) {
    if (provider === "deepgram") {
      if (!deps.env.DEEPGRAM_API_KEY) continue;
      let res: Response;
      try {
        res = await deps.fetch("https://api.deepgram.com/v1/auth/grant", {
          method: "POST",
          headers: {
            "content-type": "application/json",
            authorization: `Token ${deps.env.DEEPGRAM_API_KEY}`,
          },
          body: JSON.stringify({ ttl_seconds: 60 }),
        });
      } catch (e) {
        console.log("stt-token deepgram grant threw", String(e));
        continue;
      }
      if (!res.ok) {
        console.log("stt-token deepgram grant status", res.status,
                    await res.text().catch(() => ""));
        continue;
      }
      const data = (await res.json().catch(() => null)) as
        | { access_token?: string; expires_in?: number } | null;
      if (!data?.access_token) continue;
      return Response.json({ provider: "deepgram",
                             accessToken: data.access_token,
                             expiresIn: data.expires_in ?? null });
    }
    if (provider === "soniox") {
      if (!deps.env.SONIOX_API_KEY) continue;
      let res: Response;
      try {
        res = await deps.fetch("https://api.soniox.com/v1/auth/temporary-api-key", {
          method: "POST",
          headers: {
            "content-type": "application/json",
            authorization: `Bearer ${deps.env.SONIOX_API_KEY}`,
          },
          body: JSON.stringify({
            usage_type: "transcribe_websocket",
            expires_in_seconds: 60,
            client_reference_id: deviceKey,
          }),
        });
      } catch {
        continue;
      }
      if (!res.ok) continue;
      const data = (await res.json().catch(() => null)) as
        | { api_key?: string; token?: string; expires_at?: string } | null;
      const key = data?.api_key ?? data?.token;
      if (!key) continue;
      if (providers === null) {
        // Legacy shape — new clients read `provider` instead.
        return Response.json({ apiKey: key, expiresAt: data?.expires_at ?? null });
      }
      return Response.json({ provider: "soniox", apiKey: key,
                             expiresAt: data?.expires_at ?? null });
    }
  }
  return jsonError(502, "stt_upstream_error");
}

/// GET /v1/fx — USD-based FX table for the Renewals dashboard's currency
/// conversion. Proxied through the Worker so the app talks to us (not a
/// third party), and cf.cacheTtl keeps the upstream call to ~once a month
/// per edge — real-time rates aren't needed for an estimate.
const FX_UPSTREAM = "https://open.er-api.com/v6/latest/USD";
const FX_CACHE_TTL = 30 * 86_400; // seconds

async function fxRates(deps: HandlerDeps): Promise<Response> {
  try {
    const res = await deps.fetch(FX_UPSTREAM, {
      cf: { cacheTtl: FX_CACHE_TTL, cacheEverything: true },
    } as RequestInit);
    if (!res.ok) return jsonError(502, "fx_unavailable");
    const data = (await res.json()) as { rates?: Record<string, number> };
    if (!data.rates || typeof data.rates !== "object") return jsonError(502, "fx_unavailable");
    return Response.json(
      { base: "USD", asOf: deps.now().getTime(), rates: data.rates },
      { headers: { "Cache-Control": "public, max-age=86400" } },
    );
  } catch {
    return jsonError(502, "fx_unavailable");
  }
}

function toBase64(bytes: Uint8Array): string {
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s);
}

export default {
  fetch(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
    return createHandler({
      // Wrap: handlers call deps.fetch(...) as a method, and the native
      // fetch throws "Illegal invocation" when called with a bound `this`.
      fetch: (...args: Parameters<typeof fetch>) => globalThis.fetch(...args),
      counter: new DOUsageCounter(env.USAGE_COUNTER),
      now: () => new Date(),
      env,
      waitUntil: (task) => ctx.waitUntil(task),
    }).fetch(request);
  },
  /// Daily: drop tombstones older than 30 days, expire Free-plan cloud files.
  async scheduled(_controller: ScheduledController, env: Env): Promise<void> {
    if (env.DB) {
      await purgeTombstones(env, Date.now());
      await purgeEmailCodes(env, Date.now());
      await purgeCarriedUsage(env, Date.now());
      await expireFiles(env, Date.now());
    }
  },
} satisfies ExportedHandler<Env>;
