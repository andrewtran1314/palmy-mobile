import { describe, it, expect, vi } from "vitest";
import { createHandler } from "../src/index";
import { InMemoryUsageCounter } from "../src/rateLimit";

const goodExtraction = {
  schemaVersion: 1,
  kind: "bill",
  title: "t",
  summary: "s",
  language: "en",
  fields: [],
};

const fetchOk = vi.fn(async () =>
  new Response(
    JSON.stringify({ choices: [{ message: { content: JSON.stringify(goodExtraction) } }] }),
    { status: 200 }
  )
);

function post() {
  return new Request("https://x/v1/extract", {
    method: "POST",
    headers: { "X-Device-Token": "dev1" },
    body: JSON.stringify({ text: "hi", locale: "en" }),
  });
}

describe("rate limit", () => {
  it("51st extract in a day for one device returns 429 with Retry-After", async () => {
    // 10:00 UTC -> next midnight is 14h away
    const now = () => new Date("2026-12-03T10:00:00Z");
    const counter = new InMemoryUsageCounter();
    const h = createHandler({
      fetch: fetchOk as any,
      counter,
      now,
      env: { APP_ATTEST_MODE: "off", LLM_API_KEY: "k" } as any,
    });
    fetchOk.mockClear();
    let last: Response | undefined;
    for (let i = 0; i < 50; i++) {
      last = await h.fetch(post());
      expect(last.status).toBe(200);
    }
    const res = await h.fetch(post());
    expect(res.status).toBe(429);
    expect(res.headers.get("Retry-After")).toBe(String(14 * 3600));
    expect(fetchOk).toHaveBeenCalledTimes(50); // 51st never reached the LLM
  });

  it("other devices are not affected", async () => {
    const counter = new InMemoryUsageCounter();
    const now = () => new Date("2026-12-03T10:00:00Z");
    const h = createHandler({
      fetch: fetchOk as any,
      counter,
      now,
      env: { APP_ATTEST_MODE: "off", LLM_API_KEY: "k" } as any,
    });
    for (let i = 0; i < 50; i++) await h.fetch(post());
    const other = new Request("https://x/v1/extract", {
      method: "POST",
      headers: { "X-Device-Token": "dev2" },
      body: JSON.stringify({ text: "hi", locale: "en" }),
    });
    expect((await h.fetch(other)).status).toBe(200);
  });
});
