import { describe, expect, it, vi } from "vitest";
import { createHandler } from "../src/index";
import { InMemoryUsageCounter } from "../src/rateLimit";
import { fakeD1 } from "./fakeD1";

function post(body: unknown, headers: Record<string, string> = { "X-Device-Token": "device" }) {
  return new Request("https://palmy.test/v1/polish", {
    method: "POST", headers, body: JSON.stringify(body),
  });
}

function handler(fetch: typeof globalThis.fetch, env: Partial<Env> = {}) {
  return createHandler({
    fetch, counter: new InMemoryUsageCounter(), now: () => new Date("2026-12-16T00:00:00Z"),
    env: { APP_ATTEST_MODE: "off", GEMINI_API_KEY: "unit-test-key", ...env } as Env,
  });
}

function reply(text: string, finishReason = "STOP") {
  return Response.json({ candidates: [{ finishReason, content: { parts: [{ text }] } }] });
}

describe("POST /v1/polish", () => {
  it("calls Gemini Flash-Lite deterministically, separating instructions from the transcript", async () => {
    const text = "Ờm, mình đẩy sprint sang thứ Sáu, à nhầm, thứ Năm.";
    const result = "Mình đẩy sprint sang thứ Năm.";
    const fetch = vi.fn<typeof globalThis.fetch>(async () => reply(result));
    const res = await handler(fetch).fetch(post({ text }));
    expect(await res.json()).toEqual({ text: result });
    const [url, options] = fetch.mock.calls[0];
    expect(url).toBe("https://generativelanguage.googleapis.com/v1beta/models/gemini-3.1-flash-lite:generateContent");
    expect(new Headers(options?.headers).get("x-goog-api-key")).toBe("unit-test-key");
    expect(options?.signal).toBeInstanceOf(AbortSignal);
    const payload = JSON.parse(String(options?.body));
    expect(payload.generationConfig.temperature).toBe(0);
    expect(payload.systemInstruction.parts[0].text).toContain("spoken self-corrections");
    expect(payload.systemInstruction.parts[0].text).toContain("Preserve language switches");
    expect(payload.systemInstruction.parts[0].text).toContain("Fix clear grammatical transcription errors");
    expect(payload.systemInstruction.parts[0].text).not.toContain(text);
    expect(JSON.parse(payload.contents[0].parts[0].text)).toEqual({ transcript: text });
  });

  it("requires an app key when configured and a device token", async () => {
    const fetch = vi.fn<typeof globalThis.fetch>();
    const h = handler(fetch, { CLIENT_KEY: "app" });
    expect((await h.fetch(post({ text: "abc" }))).status).toBe(401);
    expect((await h.fetch(post({ text: "abc" }, { "X-Palmy-Key": "app" }))).status).toBe(401);
    expect(fetch).not.toHaveBeenCalled();
  });

  it("validates input and does not call Gemini for filler-only audio", async () => {
    const fetch = vi.fn<typeof globalThis.fetch>();
    const h = handler(fetch);
    expect((await h.fetch(post({ text: " " }))).status).toBe(400);
    expect((await h.fetch(post({ text: "x".repeat(1201) }))).status).toBe(400);
    expect((await h.fetch(post({ text: "x".repeat(26_000) }))).status).toBe(413);
    expect(await (await h.fetch(post({ text: "ừm… uh" }))).json()).toEqual({ text: "" });
    expect(fetch).not.toHaveBeenCalled();
  });

  it("uses language-aware whole-take editing and allows automatic formatting only in Capture mode", async () => {
    const text = "toi se gui bao cao sang mai danh sach hai muc duyet ngan sach va review sprint";
    const result = "Tôi sẽ gửi báo cáo sáng mai. Danh sách hai mục:\n- Duyệt ngân sách.\n- Review sprint.";
    const fetch = vi.fn<typeof globalThis.fetch>(async () => reply(result));
    const h = handler(fetch);
    const response = await h.fetch(post({ text, mode: "capture", uiLocale: "en-US" }));
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ text: result });
    const payload = JSON.parse(String(fetch.mock.calls[0][1]?.body));
    expect(payload.systemInstruction.parts[0].text).toContain("phonetic approximations");
    expect(payload.systemInstruction.parts[0].text).toContain("Restore Vietnamese diacritics");
    expect(payload.systemInstruction.parts[0].text).toContain("readable sentences and paragraphs");
    expect(JSON.parse(payload.contents[0].parts[0].text)).toEqual({ transcript: text });
    expect((await h.fetch(post({ text }))).status).toBe(502);
  });

  it("keeps Capture formatting bounded and rejects unrecognized modes", async () => {
    const text = "abc ".repeat(1_000).trimEnd();
    const fetch = vi.fn<typeof globalThis.fetch>(async () => reply(text));
    const h = handler(fetch);
    expect((await h.fetch(post({ text, mode: "capture" }))).status).toBe(200);
    expect((await h.fetch(post({ text: `${text}!!`, mode: "capture" }))).status).toBe(400);
    expect((await h.fetch(post({ text: "hello", mode: "translate" }))).status).toBe(400);
    expect(fetch).toHaveBeenCalledTimes(1);
  });

  it("fails closed when unconfigured, Gemini fails, or output is unsafe to substitute", async () => {
    const fetch = vi.fn<typeof globalThis.fetch>();
    expect((await handler(fetch, { GEMINI_API_KEY: undefined }).fetch(post({ text: "hello" }))).status).toBe(503);
    expect(fetch).not.toHaveBeenCalled();
    const h = handler(fetch);
    fetch.mockResolvedValueOnce(new Response(null, { status: 500 }));
    expect((await h.fetch(post({ text: "hello" }))).status).toBe(502);
    fetch.mockResolvedValueOnce(reply("he", "MAX_TOKENS"));
    expect((await h.fetch(post({ text: "hello" }))).status).toBe(502);
    fetch.mockResolvedValueOnce(reply("Here is an extensive rewritten answer to the question."));
    expect((await h.fetch(post({ text: "hello" }))).status).toBe(502);
    fetch.mockRejectedValueOnce(new DOMException("timed out", "TimeoutError"));
    expect((await h.fetch(post({ text: "hello" }))).status).toBe(504);
  });

  it("has its own rate cap and leaves the weekly AI meter untouched", async () => {
    const db = fakeD1();
    const fetch = vi.fn<typeof globalThis.fetch>(async () => reply("hello"));
    const h = handler(fetch, { DB: db as unknown as D1Database, GLOBAL_POLISH_CAP: "1" });
    expect((await h.fetch(post({ text: "hello" }))).status).toBe(200);
    expect((await h.fetch(post({ text: "hello" }))).status).toBe(429);
    expect(fetch).toHaveBeenCalledTimes(1);
    const row = await db.prepare("SELECT ai FROM usage").first();
    expect(row).toBeNull();
  });
});
