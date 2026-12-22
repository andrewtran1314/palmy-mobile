import { describe, it, expect, vi } from "vitest";
import { createHandler } from "../src/index";
import { InMemoryUsageCounter } from "../src/rateLimit";

const now = () => new Date("2026-12-03T10:00:00Z");
const env = {
  APP_ATTEST_MODE: "off",
  CLIENT_KEY: "sekrit",
  LLM_API_KEY: "llm",
} as any;

function handler(e: Record<string, unknown> = {}) {
  return createHandler({
    fetch: vi.fn() as any,
    counter: new InMemoryUsageCounter(),
    now,
    env: { ...env, ...e } as any,
  });
}

describe("legal pages", () => {
  it("serves /terms and /privacy as public HTML without the client key", async () => {
    for (const path of ["/terms", "/privacy"]) {
      const res = await handler().fetch(new Request(`https://x${path}`));
      expect(res.status).toBe(200);
      expect(res.headers.get("content-type")).toContain("text/html");
    }
  });

  it("honours ?lang=vi", async () => {
    const res = await handler().fetch(new Request("https://x/terms?lang=vi"));
    expect(await res.text()).toContain("Điều khoản sử dụng");
  });

  it("honours Accept-Language", async () => {
    const res = await handler().fetch(new Request("https://x/privacy", {
      headers: { "Accept-Language": "vi-VN,vi;q=0.9" },
    }));
    expect(await res.text()).toContain("Chính sách quyền riêng tư");
  });

  it.each([
    ["en", "optional download", "may send audio", "text or images", "third-party cloud hosting provider", "7 days after upload"],
    ["vi", "nếu bạn tải thêm", "có thể gửi âm thanh", "văn bản hoặc hình ảnh", "dịch vụ lưu trữ đám mây của bên thứ ba", "7 ngày sau khi tải lên"],
  ])("discloses privacy practices without naming internal providers or models (%s)", async (lang, ...disclosures) => {
    const html = await (await handler().fetch(new Request(`https://x/privacy?lang=${lang}`))).text();
    for (const disclosure of disclosures) expect(html).toContain(disclosure);
    expect(html).not.toMatch(/\b(?:DeepSeek|Alibaba|Qwen|Cloudflare|Gemini|Deepgram|Soniox|Whisper|RevenueCat)\b/i);
  });

  it("renders the support email only when configured", async () => {
    const withMail = await handler({ SUPPORT_EMAIL: "hi@palmy.app" })
      .fetch(new Request("https://x/terms"));
    expect(await withMail.text()).toContain("mailto:hi@palmy.app");
    const without = await handler().fetch(new Request("https://x/terms"));
    expect(await without.text()).not.toContain("mailto:");
  });

  it("other paths still require the client key", async () => {
    const res = await handler().fetch(new Request("https://x/v1/me"));
    expect(res.status).toBe(401);
  });
});
