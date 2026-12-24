// @ts-nocheck — fixtures like the other suites.
import { describe, it, expect, vi } from "vitest";
import { createHandler } from "../src/index";
import { InMemoryUsageCounter } from "../src/rateLimit";
import { fakeD1 } from "./fakeD1";
import { weekInfo, PLAN_LIMITS, readUsage } from "../src/usage";
import { tokensToSegments, MAX_STT_BYTES } from "../src/sttAsync";

const NOW = () => new Date("2026-12-08T10:00:00Z");
const WK = weekInfo(NOW(), "UTC").week;
const AAC = new Uint8Array([0xff, 0xf1, 1, 2, 3, 4]);

function env(db = fakeD1()) {
  return { APP_ATTEST_MODE: "off", DB: db, SONIOX_API_KEY: "sk" } as any;
}

function upload(bytes: Uint8Array = AAC, headers: Record<string, string> = {}) {
  return new Request("https://x/v1/stt/async", {
    method: "POST",
    headers: { "X-Device-Token": "dev1", "Content-Type": "audio/mp4",
               "content-length": String(bytes.length), ...headers },
    body: bytes,
  });
}

function status(jobId: string) {
  return new Request("https://x/v1/stt/async/status", {
    method: "POST",
    headers: { "X-Device-Token": "dev1" },
    body: JSON.stringify({ jobId }),
  });
}

/// Fake Soniox: url-keyed responses in call order per path. Keys match by
/// substring but "/transcript" is special-cased (it also prefixes
/// "/transcriptions"). Plain objects are the JSON body at 200; use
/// `{$status: n, $body: …}` for other codes.
function soniox(map: Record<string, any>) {
  return vi.fn(async (url: string | URL, init?: any) => {
    const u = String(url);
    for (const [path, res] of Object.entries(map)) {
      const hit = path === "/transcript" ? u.endsWith("/transcript")
                                         : u.includes(path);
      if (!hit) continue;
      const r = typeof res === "function" ? res(init) : res;
      if (r instanceof Response) return r;
      const code = r?.$status ?? 200;
      const body = r?.$body ?? r;
      return new Response(JSON.stringify(body), {
        status: code,
        headers: { "content-type": "application/json" },
      });
    }
    return new Response("not mocked: " + u, { status: 500 });
  });
}

function handler(e: any, f: any) {
  return createHandler({ fetch: f as any, counter: new InMemoryUsageCounter(),
                         now: NOW, env: e });
}

describe("POST /v1/stt/async", () => {
  it("503 stt_not_configured without SONIOX_API_KEY", async () => {
    const h = createHandler({ fetch: vi.fn() as any,
      counter: new InMemoryUsageCounter(), now: NOW,
      env: { APP_ATTEST_MODE: "off", DB: fakeD1() } as any });
    const res = await h.fetch(upload());
    expect(res.status).toBe(503);
    expect((await res.json()).error).toBe("stt_not_configured");
  });

  it("413 over the 25 MB cap", async () => {
    const e = env();
    const h = handler(e, soniox({}));
    const big = new Uint8Array(MAX_STT_BYTES + 1);
    big.set(AAC);
    expect((await h.fetch(upload(big))).status).toBe(413);
  });

  it("402 when the weekly voice quota is spent", async () => {
    const db = fakeD1();
    await db.prepare(
      "INSERT INTO usage (subject, week, voice_words, voice_seconds, updated_at) " +
        "VALUES (?, ?, ?, ?, ?)")
      .bind("device:dev1", WK, 0, PLAN_LIMITS.free.voiceSeconds, Date.now()).run();
    const res = await handler(env(db), soniox({})).fetch(upload());
    expect(res.status).toBe(402);
    expect((await res.json()).kind).toBe("voice");
  });

  it("uploads, creates a transcription and returns a packed jobId", async () => {
    const f = soniox({
      "/v1/files": { id: "file-1" },
      "/v1/transcriptions": { id: "tr-1" },
    });
    const res = await handler(env(), f).fetch(upload(AAC, { "X-Language": "en" }));
    expect(res.status).toBe(200);
    expect((await res.json()).jobId).toBe("tr-1:file-1");
    const create = f.mock.calls.find((c) => String(c[0]).endsWith("/v1/transcriptions"));
    expect(JSON.parse(create![1].body).language_hints).toEqual(["en"]);
    expect(JSON.parse(create![1].body).language_hints_strict).toBe(true);
    expect(JSON.parse(create![1].body).enable_speaker_diarization).toBe(true);
    expect(create![1].headers.authorization).toBe("Bearer sk");
  });

  it("502s when Soniox upload fails", async () => {
    const f = soniox({ "/v1/files": new Response("nope", { status: 500 }) });
    expect((await handler(env(), f).fetch(upload())).status).toBe(502);
  });
});

describe("POST /v1/stt/async/status", () => {
  it("maps queued/processing/error and charges nothing mid-flight", async () => {
    const e = env();
    const f = soniox({ "/v1/transcriptions/tr-1": { status: "queued" } });
    const h = handler(e, f);
    expect((await (await h.fetch(status("tr-1:f1"))).json()).status).toBe("queued");
    f.mockImplementation(async (url: any) =>
      new Response(JSON.stringify({ status: "processing" })));
    expect((await (await h.fetch(status("tr-1:f1"))).json()).status).toBe("processing");
    f.mockImplementation(async (url: any) =>
      new Response(JSON.stringify({ status: "error", error_message: "x" })));
    expect((await (await h.fetch(status("tr-1:f1"))).json()).status).toBe("error");
  });

  it("done returns utterance segments, charges voice seconds, cleans up", async () => {
    const e = env();
    const f = soniox({
      "/transcript": {
        tokens: [
          { text: "hello", start_ms: 0, end_ms: 400 },
          { text: " world.", start_ms: 400, end_ms: 900 },
          // 3s pause → new utterance
          { text: " next", start_ms: 3900, end_ms: 4300 },
          { text: " line", start_ms: 4300, end_ms: 4700 },
        ],
      },
      "/v1/transcriptions/tr-1": { status: "completed" },
    });
    const h = handler(e, f);
    const res = await h.fetch(status("tr-1:f1"));
    const json = await res.json();
    expect(json.status).toBe("done");
    expect(json.segments).toEqual([
      { start: 0, text: "hello world." },
      { start: 3, text: "next line" },
    ]);
    // Duration from the last token's end (4.7s → 5).
    const usage = await readUsage(e, "device:dev1", WK);
    expect(usage.voice_seconds).toBe(5);
    // Best-effort deletes hit Soniox for both objects.
    const deletes = f.mock.calls.filter((c) => c[1]?.method === "DELETE")
      .map((c) => String(c[0]));
    expect(deletes.some((u) => u.includes("/v1/transcriptions/tr-1"))).toBe(true);
    expect(deletes.some((u) => u.includes("/v1/files/f1"))).toBe(true);
  });

  it("done carries diarized speaker labels through to segments", async () => {
    const e = env();
    const f = soniox({
      "/transcript": {
        tokens: [
          { text: "hi", start_ms: 0, end_ms: 300, speaker: "1" },
          { text: " there.", start_ms: 300, end_ms: 700, speaker: "1" },
          // Speaker change breaks the utterance even without a pause.
          { text: "hello", start_ms: 800, end_ms: 1200, speaker: "2" },
          { text: " back.", start_ms: 1200, end_ms: 1600, speaker: "2" },
        ],
      },
      "/v1/transcriptions/tr-1": { status: "completed" },
    });
    const res = await handler(e, f).fetch(status("tr-1:f1"));
    const json = await res.json();
    expect(json.segments).toEqual([
      { start: 0, text: "hi there.", speaker: 1 },
      { start: 0, text: "hello back.", speaker: 2 },
    ]);
  });

  it("rejects a malformed jobId", async () => {
    expect((await handler(env(), soniox({})).fetch(status("nope"))).status).toBe(400);
  });
});

describe("tokensToSegments", () => {
  it("splits on gaps and sentence-ending punctuation", () => {
    const segs = tokensToSegments([
      { text: "one.", start_ms: 0, end_ms: 500 },
      { text: " two", start_ms: 600, end_ms: 1000 },
      { text: " thr", start_ms: 3000, end_ms: 3200 },
      { text: "ee", start_ms: 3200, end_ms: 3500 },
      { text: " Việt", start_ms: 3500, end_ms: 3800 },
    ]);
    // Sentence end splits after "one.", the 2s pause splits before "three".
    expect(segs.map((s) => s.text)).toEqual(["one.", "two", "three Việt"]);
  });

  it("splits on speaker changes and keeps the label", () => {
    const segs = tokensToSegments([
      { text: "first", start_ms: 0, end_ms: 400, speaker: "1" },
      { text: " line", start_ms: 500, end_ms: 900, speaker: 1 },
      { text: " reply", start_ms: 950, end_ms: 1400, speaker: "2" },
      { text: " again", start_ms: 4000, end_ms: 4400 }, // unlabeled after a gap
    ]);
    expect(segs).toEqual([
      { start: 0, text: "first line", speaker: 1 },
      { start: 0, text: "reply", speaker: 2 },
      { start: 4, text: "again", speaker: undefined },
    ]);
  });
});

describe("Deepgram async fallback", () => {
  it("completes a silent recording when Soniox is unavailable", async () => {
    const e = { ...env(), DEEPGRAM_API_KEY: "dg" };
    const f = soniox({
      "/v1/files": new Response("down", { status: 500 }),
      "/v1/listen": { metadata: { duration: 5 }, results: {
        utterances: [], channels: [{ alternatives: [{ transcript: "" }] }],
      } },
    });
    const res = await handler(e, f).fetch(upload());
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ status: "done", segments: [] });
    const call = f.mock.calls.find((c) => String(c[0]).includes("api.deepgram.com"))!;
    const params = new URL(String(call[0])).searchParams;
    expect(params.get("language")).toBe("multi");
    expect(params.getAll("language_hint")).toEqual(["vi", "en"]);
  });

  it("returns done synchronously from utterances", async () => {
    const e = env();
    (e as any).DEEPGRAM_API_KEY = "dg";
    const f = soniox({
      "/v1/files": new Response("down", { status: 500 }),
      "/v1/listen": { metadata: { duration: 62.4 }, results: {
        utterances: [
          { start: 0.5, transcript: "Xin chào mọi người", speaker: 0 },
          { start: 10.2, transcript: "Hôm nay họp sprint", speaker: 1 },
        ] } },
    });
    const res = await handler(e, f).fetch(upload(AAC, { "x-language": "vi" }));
    expect(res.status).toBe(200);
    const json = await res.json() as any;
    expect(json.status).toBe("done");
    expect(json.segments).toEqual([
      { start: 0, text: "Xin chào mọi người", speaker: 0 },
      { start: 10, text: "Hôm nay họp sprint", speaker: 1 },
    ]);
    const call = f.mock.calls.find((c) => String(c[0]).includes("api.deepgram.com"))!;
    const u = String(call[0]);
    expect(u).toContain("api.deepgram.com/v1/listen");
    expect(u).toContain("model=nova-3");
    expect(u).toContain("language=vi");
    expect(u).not.toContain("language_hint");
    expect(call[1].headers["content-type"]).toBe("audio/mp4");
    expect(call[1].headers.authorization).toBe("Token dg");
    // Voice seconds charged from metadata.duration (62.4 → 63).
    const u1 = await readUsage(e, "device:dev1", WK);
    expect(u1.voice_seconds).toBe(63);
  });

  it("returns the Soniox job first even when Deepgram is configured", async () => {
    const e = env();
    (e as any).DEEPGRAM_API_KEY = "dg";
    const f = soniox({
      "/v1/listen": { metadata: { duration: 5 }, results: { utterances: [] } },
      "/v1/files": { id: "file-1" },
      "/v1/transcriptions": { id: "tr-1" },
    });
    const res = await handler(e, f).fetch(upload());
    expect(res.status).toBe(200);
    const json = await res.json() as any;
    expect(json.jobId).toBe("tr-1:file-1");
    expect(f.mock.calls.some((c) => String(c[0]).includes("api.deepgram.com"))).toBe(false);
  });
});
