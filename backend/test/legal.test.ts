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
