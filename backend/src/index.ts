import { authenticate, checkClientKey, jsonError } from "./auth";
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
import { chatCompletion, visionCompletion, LLMError } from "./llm";
import { isExtractionResult, isQueryFilter, isReminder, sanitizeCleanedText, sanitizeTags } from "./schema";
import { EXTRACT_SYSTEM, PARSE_QUERY_SYSTEM, PARSE_REMINDER_SYSTEM } from "./prompts";

export { UsageCounterDO };

export interface HandlerDeps {
  fetch: typeof fetch;
  counter: UsageCounter;
  now: () => Date;
  env: Env;
}

export function createHandler(deps: HandlerDeps) {
  return {
    async fetch(request: Request): Promise<Response> {
      const url = new URL(request.url);
      if (request.method !== "POST") {
        return jsonError(404, "not_found");
      }

      const keyCheck = await checkClientKey(request, deps.env);
      if (keyCheck) return keyCheck;

      const auth = authenticate(request, deps.env);
      if (auth instanceof Response) return auth;

      const bucket =
        url.pathname === "/v1/extract"
          ? "extract"
          : url.pathname === "/v1/ocr"
            ? "ocr"
            : url.pathname === "/v1/parse"
              ? "parse"
              : null;
      if (bucket === null) return jsonError(404, "not_found");

      const now = deps.now();
      const day = utcDay(now);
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

      try {
        if (url.pathname === "/v1/extract") return await extract(request, deps);
        if (url.pathname === "/v1/parse") return await parse(request, deps);
        return await ocr(request, deps);
      } catch (e) {
        if (e instanceof LLMError) {
          if (e.kind === "http") return jsonError(502, "upstream_error");
          if (e.kind === "invalid_json") return jsonError(502, "invalid_model_output");
        }
        return jsonError(500, "internal_error");
      }
    },
  };
}

async function readJson(request: Request): Promise<Record<string, unknown> | Response> {
  let body: unknown;
  try {
    body = await request.json();
  } catch {
    return jsonError(400, "invalid_json_body");
  }
  if (typeof body !== "object" || body === null || Array.isArray(body)) {
    return jsonError(400, "invalid_json_body");
  }
  return body as Record<string, unknown>;
}

async function extract(request: Request, deps: HandlerDeps): Promise<Response> {
  const body = await readJson(request);
  if (body instanceof Response) return body;
  if (typeof body.text !== "string") return jsonError(400, "missing_text");

  const output = await chatCompletion(deps.env, deps.fetch, [
    { role: "system", content: EXTRACT_SYSTEM },
    { role: "user", content: JSON.stringify({ text: body.text, locale: body.locale ?? "en", source: typeof body.source === "string" ? body.source : undefined }) },
  ]);
  if (!isExtractionResult(output)) {
    return jsonError(502, "invalid_model_output");
  }
  (output as Record<string, unknown>).tags =
    sanitizeTags((output as Record<string, unknown>).tags);
  const cleaned = sanitizeCleanedText((output as Record<string, unknown>).cleanedText);
  if (cleaned === null) delete (output as Record<string, unknown>).cleanedText;
  else (output as Record<string, unknown>).cleanedText = cleaned;
  return Response.json(output);
}

async function parse(request: Request, deps: HandlerDeps): Promise<Response> {
  const body = await readJson(request);
  if (body instanceof Response) return body;
  if (typeof body.text !== "string") return jsonError(400, "missing_text");
  const mode = body.mode;
  if (mode !== "query" && mode !== "reminder") return jsonError(400, "invalid_mode");

  const output = await chatCompletion(deps.env, deps.fetch, [
    { role: "system", content: mode === "query" ? PARSE_QUERY_SYSTEM : PARSE_REMINDER_SYSTEM },
    {
      role: "user",
      content: JSON.stringify({
        text: body.text,
        now: body.now ?? deps.now().toISOString(),
        timeZone: body.timeZone ?? "UTC",
      }),
    },
  ]);
  const valid = mode === "query" ? isQueryFilter(output) : isReminder(output);
  if (!valid) return jsonError(502, "invalid_model_output");
  return Response.json(output);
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

function toBase64(bytes: Uint8Array): string {
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s);
}

export default {
  fetch(request: Request, env: Env): Promise<Response> {
    return createHandler({
      fetch: globalThis.fetch,
      counter: new DOUsageCounter(env.USAGE_COUNTER),
      now: () => new Date(),
      env,
    }).fetch(request);
  },
} satisfies ExportedHandler<Env>;
