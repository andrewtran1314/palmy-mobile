import { CAPTURE_POLISH_SYSTEM, OCR_PROMPT, POLISH_SYSTEM, STITCH_POLISH_SYSTEM } from "./prompts";

export class LLMError extends Error {
  constructor(
    message: string,
    readonly kind: "http" | "network" | "invalid_json" | "timeout"
  ) {
    super(message);
  }
}

/// Non-stream completions: 25 s wall clock per provider attempt.
/// Streams: 20 s to the first response headers (generation runs after).
const LLM_TIMEOUT_MS = 25_000;
const LLM_STREAM_TTFB_MS = 20_000;

const PROVIDERS: Record<string, { base: string; model: string }> = {
  deepseek: { base: "https://api.deepseek.com", model: "deepseek-chat" },
  qwen: {
    base: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1",
    model: "qwen-plus",
  },
};

export interface ChatMessage {
  role: "system" | "user";
  content: string | Array<Record<string, unknown>>;
}

function isTimeout(e: unknown): boolean {
  return e instanceof DOMException && (e.name === "TimeoutError" || e.name === "AbortError");
}

export async function polishSpeech(
  fetchImpl: typeof fetch, apiKey: string, transcript: string, capture = false,
): Promise<string> {
  const text = await geminiPolish(fetchImpl, apiKey, capture ? CAPTURE_POLISH_SYSTEM : POLISH_SYSTEM,
    { transcript }, capture ? 3_000 : 2_000, { maxOutputTokens: capture ? 4096 : 1024 });
  if (text.startsWith("```") || text.length > Math.ceil(transcript.length * 1.25) + 8 ||
      (!capture && text.split("\n").length > transcript.split("\n").length)) {
    throw new LLMError("invalid_polish_response", "invalid_json");
  }
  return text;
}

export async function stitchSpeech(fetchImpl: typeof fetch, apiKey: string, input: {
  previous: string; transcript: string; gapMs: number; sameSpeaker?: boolean;
}): Promise<{ action: "merge" | "keep"; text: string }> {
  const raw = await geminiPolish(fetchImpl, apiKey, STITCH_POLISH_SYSTEM, input, 2_000,
    { maxOutputTokens: 1024, responseMimeType: "application/json" });
  let output: { action?: unknown; text?: unknown } | null;
  try { output = JSON.parse(raw); }
  catch { throw new LLMError("invalid_stitch_response", "invalid_json"); }
  const action = output?.action;
  const text = typeof output?.text === "string" ? output.text.trim() : "";
  const bound = (action === "merge" ? input.previous.length + 1 : 0) + input.transcript.length;
  const normalize = (line: string) => line.normalize("NFKD").toLowerCase().replace(/[^\p{L}\p{N}]/gu, "");
  if ((action !== "keep" && action !== "merge") || !text || /[\r\n]/u.test(text) ||
      text.length > Math.ceil(bound * 1.25) + 8 ||
      (action === "merge" && (normalize(text) === normalize(input.previous) ||
        normalize(text) === normalize(input.transcript)))) {
    throw new LLMError("invalid_stitch_response", "invalid_json");
  }
  return { action, text };
}

async function geminiPolish(
  fetchImpl: typeof fetch, apiKey: string, system: string, input: object, timeout: number,
  generation: { maxOutputTokens: number; responseMimeType?: string },
): Promise<string> {
  const signal = AbortSignal.timeout(timeout);
  let reply: { candidates?: {
    finishReason?: string;
    content?: { parts?: { text?: string; thought?: boolean }[] };
  }[] };
  try {
    const response = await fetchImpl(
      "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.1-flash-lite:generateContent",
      {
        method: "POST",
        headers: { "Content-Type": "application/json", "x-goog-api-key": apiKey },
        signal,
        body: JSON.stringify({
          systemInstruction: { parts: [{ text: system }] },
          contents: [{ role: "user", parts: [{ text: JSON.stringify(input) }] }],
          generationConfig: { temperature: 0, ...generation },
        }),
      }
    );
    if (!response.ok) throw new LLMError("polish_upstream_error", "http");
    try { reply = await response.json() as typeof reply; }
    catch (e) {
      if (signal.aborted || isTimeout(e)) throw e;
      throw new LLMError("invalid_polish_response", "invalid_json");
    }
  } catch (e) {
    if (signal.aborted || isTimeout(e)) throw new LLMError("polish_timeout", "timeout");
    if (e instanceof LLMError) throw e;
    throw new LLMError("polish_upstream_error", "http");
  }
  const candidate = reply?.candidates?.[0];
  const parts = candidate?.content?.parts;
  const text = Array.isArray(parts)
    ? parts.filter((p) => !p?.thought && typeof p?.text === "string").map((p) => p.text).join("").trim()
    : "";
  if (candidate?.finishReason !== "STOP" || !text) {
    throw new LLMError("invalid_polish_response", "invalid_json");
  }
  return text;
}

/// One non-stream attempt against a concrete provider/key.
async function chatCompletionOnce(
  fetchImpl: typeof fetch,
  provider: { base: string; model: string },
  model: string,
  apiKey: string,
  messages: ChatMessage[]
): Promise<unknown> {
  let res: Response;
  try {
    res = await fetchImpl(`${provider.base}/chat/completions`, {
      method: "POST",
      headers: {
        "content-type": "application/json",
        authorization: `Bearer ${apiKey}`,
      },
      body: JSON.stringify({
        model,
        temperature: 0,
        response_format: { type: "json_object" },
        messages,
      }),
      signal: AbortSignal.timeout(LLM_TIMEOUT_MS),
    });
  } catch (e) {
    if (isTimeout(e)) throw new LLMError("upstream_timeout", "timeout");
    throw e;
  }
  if (!res.ok) {
    throw new LLMError(`llm_http_${res.status}`, "http");
  }
  let body: any;
  try {
    body = await res.json();
  } catch {
    throw new LLMError("llm_bad_response", "invalid_json");
  }
  const content = body?.choices?.[0]?.message?.content;
  if (typeof content !== "string") {
    throw new LLMError("llm_bad_response", "invalid_json");
  }
  try {
    return JSON.parse(content);
  } catch {
    throw new LLMError("llm_bad_response", "invalid_json");
  }
}

export async function chatCompletion(
  env: Env,
  fetchImpl: typeof fetch,
  messages: ChatMessage[],
  opts: { model?: string } = {}
): Promise<unknown> {
  const provider = PROVIDERS[env.LLM_PROVIDER ?? "deepseek"] ?? PROVIDERS.deepseek;
  const model = opts.model ?? env.LLM_MODEL ?? provider.model;
  try {
    return await chatCompletionOnce(fetchImpl, provider, model,
      env.LLM_API_KEY ?? "", messages);
  } catch (e) {
    // One retry against the alternate provider, only when its key exists.
    if (e instanceof LLMError && e.kind === "timeout"
        && env.QWEN_API_KEY && provider !== PROVIDERS.qwen) {
      return await chatCompletionOnce(fetchImpl, PROVIDERS.qwen,
        env.QWEN_MODEL ?? PROVIDERS.qwen.model, env.QWEN_API_KEY, messages);
    }
    throw e;
  }
}

/// Streaming completion — returns the upstream SSE body for the caller to
/// re-frame. 20 s to first byte; generation time is not bounded here (the
/// caller closes on its own total budget).
export async function chatCompletionStream(
  env: Env,
  fetchImpl: typeof fetch,
  messages: ChatMessage[],
  opts: { model?: string } = {}
): Promise<ReadableStream<Uint8Array>> {
  const provider = PROVIDERS[env.LLM_PROVIDER ?? "deepseek"] ?? PROVIDERS.deepseek;
  const model = opts.model ?? env.LLM_MODEL ?? provider.model;
  const attempt = async (p: { base: string; model: string },
                         m: string, key: string) => {
    // Manual controller: the deadline covers time-to-first-byte only and is
    // cleared once headers arrive so generation isn't killed mid-stream.
    const ac = new AbortController();
    const timer = setTimeout(() => ac.abort("ttfb"), LLM_STREAM_TTFB_MS);
    let res: Response;
    try {
      res = await fetchImpl(`${p.base}/chat/completions`, {
        method: "POST",
        headers: {
          "content-type": "application/json",
          authorization: `Bearer ${key}`,
        },
        body: JSON.stringify({ model: m, temperature: 0, stream: true, messages }),
        signal: ac.signal,
      });
    } catch (e) {
      clearTimeout(timer);
      if (isTimeout(e) || ac.signal.aborted)
        throw new LLMError("upstream_timeout", "timeout");
      throw e;
    }
    clearTimeout(timer);
    if (!res.ok) throw new LLMError(`llm_http_${res.status}`, "http");
    if (!res.body) throw new LLMError("llm_bad_response", "invalid_json");
    return res.body;
  };
  try {
    return await attempt(provider, model, env.LLM_API_KEY ?? "");
  } catch (e) {
    if (e instanceof LLMError && e.kind === "timeout"
        && env.QWEN_API_KEY && provider !== PROVIDERS.qwen) {
      return await attempt(PROVIDERS.qwen,
        env.QWEN_MODEL ?? PROVIDERS.qwen.model, env.QWEN_API_KEY);
    }
    throw e;
  }
}

export async function visionCompletion(
  env: Env,
  fetchImpl: typeof fetch,
  imageDataUrl: string
): Promise<unknown> {
  const provider = PROVIDERS.qwen;
  const model = env.OCR_MODEL ?? "qwen-vl-ocr";
  const apiKey = env.OCR_API_KEY;
  if (!apiKey) throw new LLMError("ocr_not_configured", "http");
  const res = await fetchImpl(`${provider.base}/chat/completions`, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      authorization: `Bearer ${apiKey}`,
    },
    body: JSON.stringify({
      model,
      temperature: 0,
      messages: [
        {
          role: "user",
          content: [
            { type: "text", text: OCR_PROMPT },
            { type: "image_url", image_url: { url: imageDataUrl } },
          ],
        },
      ],
    }),
  });
  if (!res.ok) {
    throw new LLMError(`ocr_http_${res.status}`, "http");
  }
  const body: any = await res.json().catch(() => null);
  const content = body?.choices?.[0]?.message?.content;
  if (typeof content !== "string") {
    throw new LLMError("ocr_bad_response", "invalid_json");
  }
  return { text: content };
}
