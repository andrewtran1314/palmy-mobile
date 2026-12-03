import { describe, it, expect, vi } from "vitest";
import { createHandler } from "../src/index";
import { InMemoryUsageCounter } from "../src/rateLimit";

const env = { APP_ATTEST_MODE: "off" } as any;
const stubFetch = vi.fn(async () => new Response("{}", { status: 200 }));
const now = () => new Date("2026-12-03T10:00:00Z");

function handler(extra: Partial<any> = {}) {
  return createHandler({
    fetch: stubFetch as any,
    counter: new InMemoryUsageCounter(),
    now,
    env: { ...env, ...extra },
  });
}

describe("auth", () => {
  it("rejects request without X-Device-Token with 401", async () => {
    const res = await handler().fetch(
      new Request("https://x/v1/extract", { method: "POST", body: "{}" })
    );
    expect(res.status).toBe(401);
  });

  it("rejects empty token with 401", async () => {
    const res = await handler().fetch(
      new Request("https://x/v1/extract", {
        method: "POST",
        headers: { "X-Device-Token": "" },
        body: "{}",
      })
    );
    expect(res.status).toBe(401);
  });

  it("returns app_attest_not_configured when mode is on", async () => {
    const res = await handler({ APP_ATTEST_MODE: "on" }).fetch(
      new Request("https://x/v1/extract", {
        method: "POST",
        headers: { "X-Device-Token": "tok" },
        body: "{}",
      })
    );
    expect(res.status).toBe(401);
    expect(await res.json()).toEqual({ error: "app_attest_not_configured" });
  });
});
