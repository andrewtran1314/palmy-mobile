import { describe, it, expect, vi } from "vitest";
import { createHandler } from "../src/index";
import { InMemoryUsageCounter } from "../src/rateLimit";

const goodExtraction = {
  schemaVersion: 1,
  kind: "note",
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

const now = () => new Date("2026-12-03T10:00:00Z");

function handler(extra: Record<string, unknown> = {}, counter = new InMemoryUsageCounter()) {
  return createHandler({
    fetch: fetchOk as any,
    counter,
    now,
    env: { APP_ATTEST_MODE: "off", LLM_API_KEY: "llm", ...extra } as any,
  });
}

function post(path = "/v1/extract", headers: Record<string, string> = {}) {
  return new Request(`https://x${path}`, {
    method: "POST",
    headers: { "X-Device-Token": "dev1", ...headers },
    body: JSON.stringify({ text: "hi", locale: "en" }),
  });
}

describe("client key", () => {
  it("missing key -> 401 bad_client_key", async () => {
    const res = await handler({ CLIENT_KEY: "sekrit" }).fetch(post());
    expect(res.status).toBe(401);
    expect(await res.json()).toEqual({ error: "bad_client_key" });
  });

  it("wrong key -> 401 bad_client_key", async () => {
    const res = await handler({ CLIENT_KEY: "sekrit" }).fetch(
      post("/v1/extract", { "X-Palmy-Key": "nope" })
    );
    expect(res.status).toBe(401);
    expect(await res.json()).toEqual({ error: "bad_client_key" });
  });

  it("correct key -> passes", async () => {
    fetchOk.mockClear();
    const res = await handler({ CLIENT_KEY: "sekrit" }).fetch(
      post("/v1/extract", { "X-Palmy-Key": "sekrit" })
    );
    expect(res.status).toBe(200);
    expect(fetchOk).toHaveBeenCalled();
  });

  it("unset key -> passes without the header", async () => {
    const res = await handler().fetch(post());
    expect(res.status).toBe(200);
  });
});

describe("global daily cap", () => {
  it("301st extract -> 429 rate_limited_global even for a fresh device", async () => {
    const counter = new InMemoryUsageCounter();
    const h = handler({ CLIENT_KEY: "k", GLOBAL_EXTRACT_CAP: "300" }, counter);
    const headers = { "X-Palmy-Key": "k" };
    for (let i = 0; i < 300; i++) {
      const res = await h.fetch(
        post("/v1/extract", { ...headers, "X-Device-Token": `dev${i}` })
      );
      expect(res.status).toBe(200);
    }
    const res = await h.fetch(
      post("/v1/extract", { ...headers, "X-Device-Token": "brand-new" })
    );
    expect(res.status).toBe(429);
    expect(await res.json()).toEqual({ error: "rate_limited_global" });
    expect(res.headers.get("Retry-After")).toBe(String(14 * 3600));
  });
});

describe("ocr without OCR_API_KEY", () => {
  it("503 ocr_not_configured and no upstream fetch", async () => {
    fetchOk.mockClear();
    const form = new FormData();
    form.set("image", new File([new Uint8Array([1, 2, 3])], "i.jpg", { type: "image/jpeg" }));
    const res = await handler({ LLM_API_KEY: "deepseek-key" }).fetch(
      new Request("https://x/v1/ocr", {
        method: "POST",
        headers: { "X-Device-Token": "dev1" },
        body: form,
      })
    );
    expect(res.status).toBe(503);
    expect(await res.json()).toEqual({ error: "ocr_not_configured" });
    expect(fetchOk).not.toHaveBeenCalled();
  });
});
