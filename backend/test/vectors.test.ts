import { describe, it, expect, vi } from "vitest";
import { createHandler } from "../src/index";
import { InMemoryUsageCounter } from "../src/rateLimit";
import { chunkText, EMBED_DIM } from "../src/vectors";
import { sanitizeTitle, sanitizeSummary, isRecurring } from "../src/schema";

const now = () => new Date("2026-12-03T10:00:00Z");

function fakeAI(dim = 8) {
  return {
    run: vi.fn(async (_model: string, input: any) => ({
      data: (input.text as string[]).map((_, i) =>
        Array.from({ length: dim }, (_, j) => i + j * 0.01)
      ),
    })),
  };
}

function envWithAI(ai: any) {
  return { APP_ATTEST_MODE: "off", LLM_PROVIDER: "deepseek", LLM_API_KEY: "k", AI: ai } as any;
}

const baseExtraction = {
  schemaVersion: 1, kind: "note", title: "T", summary: "S", language: "en",
  fields: [], tags: ["t1"],
};

function llmFetch(payload: unknown) {
  return vi.fn(async () =>
    new Response(JSON.stringify({ choices: [{ message: { content: JSON.stringify(payload) } }] }),
      { status: 200, headers: { "content-type": "application/json" } })
  );
}

function post(path: string, body: unknown) {
  return new Request(`https://x${path}`, {
    method: "POST",
    headers: { "X-Device-Token": "dev1" },
    body: JSON.stringify(body),
  });
}

describe("chunkText", () => {
  it("splits long text into ≤8 overlapping chunks near 1200 chars", () => {
    const text = Array.from({ length: 60 }, (_, i) => `Sentence number ${i} with some words.`).join(" ");
    const chunks = chunkText(text);
    expect(chunks.length).toBeGreaterThan(1);
    expect(chunks.length).toBeLessThanOrEqual(8);
    for (const c of chunks) expect(c.length).toBeLessThanOrEqual(1200);
    expect(chunks.join(" ")).toContain("Sentence number 0");
  });

  it("returns a single chunk for short text", () => {
    expect(chunkText("hello world")).toEqual(["hello world"]);
  });
});

describe("schema sanitizers", () => {
  it("title: trims, strips trailing period, caps at 60", () => {
    expect(sanitizeTitle("  EVN bill. ")).toBe("EVN bill");
    expect(sanitizeTitle("x".repeat(70) + " end")).toBe("x".repeat(60));
    expect(sanitizeTitle(("word ".repeat(15) + "tail"))).toBe("word ".repeat(12).trim());
    expect(sanitizeTitle("")).toBeNull();
  });

  it("summary: caps bullet lines at 5", () => {
    const s = sanitizeSummary("Overview.\n" + Array.from({ length: 8 }, (_, i) => `- fact ${i}`).join("\n"));
    expect(s).not.toBeNull();
    expect(s!.split("\n").filter((l) => l.startsWith("- ")).length).toBe(5);
  });

  it("recurring: accepts valid shape, rejects malformed", () => {
    expect(isRecurring({ cycle: "month", vendor: "Netflix", amount: "9.99", currency: "USD" })).toBe(true);
    expect(isRecurring({ cycle: "daily", vendor: "X", amount: "1", currency: "USD" })).toBe(false);
    expect(isRecurring("string")).toBe(false);
  });
});

describe("POST /v1/extract — vectors", () => {
  it("attaches summary + rawText vectors when AI binding present", async () => {
    const ai = fakeAI();
    const text = "Long note. ".repeat(400); // ~4400 chars → several chunks
    const h = createHandler({ fetch: llmFetch(baseExtraction) as any, counter: new InMemoryUsageCounter(), now, env: envWithAI(ai) });
    const res = await h.fetch(post("/v1/extract", { text }));
    expect(res.status).toBe(200);
    const json = await res.json() as any;
    expect(Array.isArray(json.vectors)).toBe(true);
    expect(json.vectors[0].kind).toBe("summary");
    expect(json.vectors.length).toBeGreaterThan(1);
    expect(json.vectors[0].values.length).toBe(8);
  });

  it("omits vectors when the AI binding is missing — extract still 200", async () => {
    const h = createHandler({
      fetch: llmFetch(baseExtraction) as any,
      counter: new InMemoryUsageCounter(), now,
      env: { APP_ATTEST_MODE: "off", LLM_PROVIDER: "deepseek", LLM_API_KEY: "k" } as any,
    });
    const res = await h.fetch(post("/v1/extract", { text: "x" }));
    expect(res.status).toBe(200);
    const json = await res.json() as any;
    expect(json.vectors).toBeUndefined();
  });

  it("omits vectors when AI.run throws — extract still 200", async () => {
    const ai = { run: vi.fn(async () => { throw new Error("ai_down"); }) };
    const h = createHandler({ fetch: llmFetch(baseExtraction) as any, counter: new InMemoryUsageCounter(), now, env: envWithAI(ai) });
    const res = await h.fetch(post("/v1/extract", { text: "x" }));
    expect(res.status).toBe(200);
    const json = await res.json() as any;
    expect(json.vectors).toBeUndefined();
  });
});

describe("POST /v1/embed", () => {
  it("returns vectors for valid texts", async () => {
    const h = createHandler({ fetch: vi.fn() as any, counter: new InMemoryUsageCounter(), now, env: envWithAI(fakeAI()) });
    const res = await h.fetch(post("/v1/embed", { texts: ["a", "b"] }));
    expect(res.status).toBe(200);
    const json = await res.json() as any;
    expect(json.vectors.length).toBe(2);
  });

  it("rejects >16 texts and >2000-char entries", async () => {
    const h = createHandler({ fetch: vi.fn() as any, counter: new InMemoryUsageCounter(), now, env: envWithAI(fakeAI()) });
    expect((await h.fetch(post("/v1/embed", { texts: Array(17).fill("x") }))).status).toBe(400);
    expect((await h.fetch(post("/v1/embed", { texts: ["x".repeat(2001)] }))).status).toBe(400);
    expect((await h.fetch(post("/v1/embed", { texts: [] }))).status).toBe(400);
  });

  it("503s when AI binding missing", async () => {
    const h = createHandler({ fetch: vi.fn() as any, counter: new InMemoryUsageCounter(), now, env: { APP_ATTEST_MODE: "off" } as any });
    expect((await h.fetch(post("/v1/embed", { texts: ["x"] }))).status).toBe(503);
  });
});
