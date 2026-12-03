import { describe, it, expect, vi } from "vitest";
import { createHandler } from "../src/index";
import { InMemoryUsageCounter } from "../src/rateLimit";

const now = () => new Date("2026-12-03T10:00:00Z");
const env = { APP_ATTEST_MODE: "off", LLM_PROVIDER: "deepseek", LLM_API_KEY: "k" } as any;

const goodExtraction = {
  schemaVersion: 1,
  kind: "bill",
  title: "Hoa don",
  summary: "Electricity bill",
  language: "vi",
  fields: [{ key: "amount", value: "1000", valueType: "money", confidence: 0.9 }],
};

function llmFetch(payload: unknown) {
  return vi.fn(async () =>
    new Response(
      JSON.stringify({ choices: [{ message: { content: JSON.stringify(payload) } }] }),
      { status: 200, headers: { "content-type": "application/json" } }
    )
  );
}

function post(path: string, body: unknown) {
  return new Request(`https://x${path}`, {
    method: "POST",
    headers: { "X-Device-Token": "dev1" },
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
}

describe("POST /v1/extract", () => {
  it("returns schema-valid JSON for a stubbed LLM reply", async () => {
    const h = createHandler({
      fetch: llmFetch(goodExtraction) as any,
      counter: new InMemoryUsageCounter(),
      now,
      env,
    });
    const res = await h.fetch(post("/v1/extract", { text: "EVN bill", locale: "vi-VN" }));
    expect(res.status).toBe(200);
    const json = await res.json() as any;
    expect(json.kind).toBe("bill");
    expect(json.fields[0].key).toBe("amount");
  });

  it("malformed LLM output returns 502, not a partial result", async () => {
    const bad = { kind: "not-a-kind", fields: "oops" };
    const h = createHandler({
      fetch: llmFetch(bad) as any,
      counter: new InMemoryUsageCounter(),
      now,
      env,
    });
    const res = await h.fetch(post("/v1/extract", { text: "x", locale: "en" }));
    expect(res.status).toBe(502);
    expect(await res.json()).toEqual({ error: "invalid_model_output" });
  });

  it("malformed JSON body returns 400 without calling LLM", async () => {
    const f = llmFetch(goodExtraction);
    const h = createHandler({ fetch: f as any, counter: new InMemoryUsageCounter(), now, env });
    const res = await h.fetch(post("/v1/extract", "{not json"));
    expect(res.status).toBe(400);
    expect(f).not.toHaveBeenCalled();
  });
});
