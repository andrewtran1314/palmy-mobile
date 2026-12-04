import { OCR_PROMPT } from "./prompts";

export class LLMError extends Error {
  constructor(
    message: string,
    readonly kind: "http" | "network" | "invalid_json"
  ) {
    super(message);
  }
}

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

export async function chatCompletion(
  env: Env,
  fetchImpl: typeof fetch,
  messages: ChatMessage[],
  opts: { model?: string } = {}
): Promise<unknown> {
  const provider = PROVIDERS[env.LLM_PROVIDER ?? "deepseek"] ?? PROVIDERS.deepseek;
  const model = opts.model ?? env.LLM_MODEL ?? provider.model;
  const res = await fetchImpl(`${provider.base}/chat/completions`, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      authorization: `Bearer ${env.LLM_API_KEY}`,
    },
    body: JSON.stringify({
      model,
      temperature: 0,
      response_format: { type: "json_object" },
      messages,
    }),
  });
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
