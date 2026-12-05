import { describe, it, expect, vi } from "vitest";
import { createHandler } from "../src/index";
import { InMemoryUsageCounter } from "../src/rateLimit";

const now = () => new Date("2026-12-03T10:00:00Z");

function post(path: string, body: unknown = {}) {
  return new Request(`https://x${path}`, {
    method: "POST",
    headers: { "X-Device-Token": "dev1" },
    body: JSON.stringify(body),
  });
}

describe("POST /v1/stt-token", () => {
  it("503 stt_not_configured without SONIOX_API_KEY", async () => {
    const h = createHandler({
      fetch: vi.fn() as any, counter: new InMemoryUsageCounter(), now,
      env: { APP_ATTEST_MODE: "off" } as any,
    });
    const res = await h.fetch(post("/v1/stt-token"));
    expect(res.status).toBe(503);
    expect(((await res.json()) as any).error).toBe("stt_not_configured");
  });

  it("mints a temporary key via the Soniox auth endpoint", async () => {
    const f = vi.fn(async () =>
      new Response(JSON.stringify({ api_key: "tmp-1", expires_at: "t" }),
        { status: 200, headers: { "content-type": "application/json" } }));
    const h = createHandler({
      fetch: f as any, counter: new InMemoryUsageCounter(), now,
      env: { APP_ATTEST_MODE: "off", SONIOX_API_KEY: "sk" } as any,
    });
    const res = await h.fetch(post("/v1/stt-token"));
    expect(res.status).toBe(200);
    const json = await res.json() as any;
    expect(json.apiKey).toBe("tmp-1");
    const call = f.mock.calls[0][1] as any;
    const sent = JSON.parse(call.body);
    expect(sent.usage_type).toBe("transcribe_websocket");
    expect(sent.expires_in_seconds).toBe(60);
    expect(call.headers.authorization).toBe("Bearer sk");
  });

  it("502s when Soniox is unreachable", async () => {
    const f = vi.fn(async () => new Response("down", { status: 502 }));
    const h = createHandler({
      fetch: f as any, counter: new InMemoryUsageCounter(), now,
      env: { APP_ATTEST_MODE: "off", SONIOX_API_KEY: "sk" } as any,
    });
    expect((await h.fetch(post("/v1/stt-token"))).status).toBe(502);
  });
});
