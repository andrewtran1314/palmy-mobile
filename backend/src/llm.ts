import { OCR_PROMPT } from "./prompts";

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
