import { describe, it, expect, vi, afterEach } from "vitest";
import { createHandler } from "../src/index";
import { InMemoryUsageCounter } from "../src/rateLimit";

const SECRET = "PRIVATE-BODY-9f8e7d";
const now = () => new Date("2026-12-03T10:00:00Z");

const fetchOk = vi.fn(async () =>
  new Response(
    JSON.stringify({
      choices: [{ message: { content: JSON.stringify({ schemaVersion: 1, kind: "note", title: "t", summary: "s", language: "en", fields: [] }) } }],
    }),
    { status: 200 }
  )
);

afterEach(() => vi.restoreAllMocks());

describe("privacy", () => {
  it("never logs request body or model output", async () => {
    const spies = ["log", "info", "warn", "error", "debug"].map((m) =>
      vi.spyOn(console, m as any).mockImplementation(() => {})
    );
    const h = createHandler({
      fetch: fetchOk as any,
      counter: new InMemoryUsageCounter(),
      now,
      env: { APP_ATTEST_MODE: "off", LLM_API_KEY: "k" } as any,
    });
    const res = await h.fetch(
      new Request("https://x/v1/extract", {
        method: "POST",
        headers: { "X-Device-Token": "dev1" },
        body: JSON.stringify({ text: SECRET, locale: "en" }),
      })
    );
    expect(res.status).toBe(200);
    for (const spy of spies) {
      for (const call of spy.mock.calls) {
        const text = call.map((a) => String(a)).join(" ");
        expect(text).not.toContain(SECRET);
      }
    }
  });
});
