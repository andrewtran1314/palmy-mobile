import { describe, it, expect, vi } from "vitest";
import { createHandler } from "../src/index";
import { InMemoryUsageCounter } from "../src/rateLimit";
import { fakeD1 } from "./fakeD1";

const now = () => new Date("2026-12-03T10:00:00Z");
const env = { APP_ATTEST_MODE: "off", LLM_PROVIDER: "deepseek", LLM_API_KEY: "k" } as any;

const goodAnswer = {
  answer: "The team decided to ship in January.",
  citations: [
    { meetingId: "m1", start: 12, quote: "ship in January" },
    { meetingId: "nope", start: 12, quote: "invented" },
    { meetingId: "m1", start: 999, quote: "bad start" },
    { meetingId: "m1", start: 40, quote: "follow up next week" },
  ],
  followups: ["Who owns the launch?", "When is the review?", "What about QA?", "extra"],
  actionItems: [{ text: "Send the deck", due: "2026-12-11" }, { text: "", due: null }],
  email: { subject: "Launch recap", body: "Hi all, we decided to ship in January." },
  offTopic: false,
};

const ctx = [
  { meetingId: "m1", start: 12, text: "[0:12] let's ship in January" },
  { meetingId: "m1", start: 40, text: "[0:40] Mai will follow up next week" },
];

function llmFetch(payload: unknown, spy?: (body: any) => void) {
  return vi.fn(async (_url: any, init?: any) => {
    if (spy && init?.body) spy(JSON.parse(String(init.body)));
    return new Response(
      JSON.stringify({ choices: [{ message: { content: JSON.stringify(payload) } }] }),
      { status: 200, headers: { "content-type": "application/json" } }
    );
  });
}

function handler(payload: unknown = goodAnswer, spy?: (body: any) => void) {
  return createHandler({ fetch: llmFetch(payload, spy) as any, counter: new InMemoryUsageCounter(), now, env });
}

function post(body: unknown) {
  return new Request("https://x/v1/meeting/ask", {
    method: "POST",
    headers: { "X-Device-Token": "dev1" },
    body: JSON.stringify(body),
  });
}

describe("POST /v1/meeting/ask", () => {
  it("supplies the app language as a default and allows the latest question to override it", async () => {
    let sent: any;
    const question = "Pouvez-vous résumer la réunion en français ?";
    const res = await handler(goodAnswer, (body) => { sent = body; })
      .fetch(post({ question, context: ctx, language: "vi", uiLocale: "en_US" }));
    expect(res.status).toBe(200);
    expect(JSON.parse(sent.messages[1].content)).toMatchObject({ question, language: "vi" });
    expect(sent.messages[0].content).toContain("always reply in the language of the user's latest");
    expect(sent.messages[0].content).toContain("explicitly asks to reply or translate into another language");
    expect(sent.messages[0].content).toContain("Detect the question's dominant language even for short questions");
  });

  it("answers with filtered citations and sanitized fields", async () => {
    const res = await handler().fetch(post({ question: "When do we ship?", context: ctx }));
    expect(res.status).toBe(200);
    const json = await res.json() as any;
    expect(json.answer).toContain("January");
    // Only citations whose meetingId+start match a sent window survive.
    expect(json.citations).toEqual([
      { meetingId: "m1", start: 12, quote: "ship in January" },
      { meetingId: "m1", start: 40, quote: "follow up next week" },
    ]);
    expect(json.followups).toHaveLength(3);
    expect(json.actionItems).toEqual([{ text: "Send the deck", due: "2026-12-11" }]);
    expect(json.email.subject).toBe("Launch recap");
    expect(json.offTopic).toBe(false);
  });

  it("normalizes the email draft without flattening the body paragraphs", async () => {
    const res = await handler({
      ...goodAnswer, email: { subject: "Subject: Launch recap", body: "Subject: Launch recap\nHi all,\nShip in January.\nBest regards," },
    }).fetch(post({ question: "Draft a launch recap email", context: ctx }));
    expect(res.status).toBe(200);
    expect((await res.json() as any).email).toEqual({
      subject: "Launch recap", body: "Hi all,\n\nShip in January.\n\nBest regards,",
    });
  });

  it("400s on empty/missing question and context", async () => {
    for (const body of [
      {}, { question: "", context: ctx }, { question: "  ", context: ctx },
      { question: "q" }, { question: "q", context: [] },
      { question: "q", context: [{ text: "" }] },
      { question: "q", context: [{ text: "t" }] }, // start missing
    ]) {
      const res = await handler().fetch(post(body));
      expect(res.status).toBe(400);
    }
  });

  const catalog = [
    { meetingId: "m2", title: "Launch sync", date: "2026-12-02T09:00:00+07:00", durationSeconds: 900, summary: "s".repeat(200) },
    { meetingId: "m1", title: "Standup", date: "2026-12-01T09:00:00+07:00" },
  ];

  it("accepts a metadata-only request (meetings without context)", async () => {
    const res = await handler().fetch(
      post({ question: "Cuộc họp cũ nhất là hôm nào?", meetings: catalog }));
    expect(res.status).toBe(200);
  });

  it("400s when both context and meetings are empty", async () => {
    for (const body of [
      { question: "q", context: [], meetings: [] },
      { question: "q", meetings: [] },
      { question: "q", meetings: [{ meetingId: "", date: "" }] },
    ]) {
      const res = await handler().fetch(post(body));
      expect(res.status).toBe(400);
      expect((await res.json() as any).error).toBe("missing_context");
    }
  });

  it("sends the catalog + now/timeZone to the model, capped at 8k chars (summaries dropped first)", async () => {
    let sent: any;
    const big = Array.from({ length: 90 }, (_, i) => ({
      meetingId: `m${i}`, title: "t".repeat(60),
      date: "2026-12-01T09:00:00+07:00", summary: "s".repeat(160),
    }));
    await handler(undefined, (b) => { sent = b; })
      .fetch(post({
        question: "q", meetings: big,
        now: "2026-12-03T10:00:00+07:00", timeZone: "Asia/Ho_Chi_Minh",
      }));
    const userMsg = JSON.parse(sent.messages[1].content);
    expect(userMsg.now).toBe("2026-12-03T10:00:00+07:00");
    expect(userMsg.timeZone).toBe("Asia/Ho_Chi_Minh");
    // Summaries dropped first, then the oldest entries trimmed to ~8k chars.
    expect(userMsg.meetings.every((m: any) => m.summary === undefined)).toBe(true);
    expect(userMsg.meetings.length).toBeLessThan(90);
    expect(userMsg.meetings.length).toBeGreaterThan(20);
    expect(userMsg.meetings[0].meetingId).toBe("m0"); // newest first kept
  });

  it("keeps catalog citations (no start) only for known meetingIds", async () => {
    const meta = {
      answer: "Your earliest meeting was the standup on December 1.",
      citations: [
        { meetingId: "m1" },                                  // catalog hit
        { meetingId: "m1", quote: "standup notes" },          // catalog + quote
        { meetingId: "ghost" },                               // unknown → dropped
        { meetingId: "m1", start: 12, quote: "ship in January" }, // window hit
        { meetingId: "m1", start: 999, quote: "invented" },   // bad window
      ],
      followups: [], offTopic: false,
    };
    const res = await handler(meta).fetch(
      post({ question: "Which was my first meeting?", context: ctx, meetings: catalog }));
    const json = await res.json() as any;
    expect(json.citations).toEqual([
      { meetingId: "m1" },
      { meetingId: "m1", quote: "standup notes" },
      { meetingId: "m1", start: 12, quote: "ship in January" },
    ]);
  });

  it("400s questions over 500 chars", async () => {
    const res = await handler().fetch(
      post({ question: "x".repeat(501), context: ctx }));
    expect(res.status).toBe(400);
    expect((await res.json() as any).error).toBe("question_too_long");
    const ok = await handler().fetch(
      post({ question: "x".repeat(500), context: ctx }));
    expect(ok.status).toBe(200);
  });

  it("truncates context to 12k chars, dropping trailing windows", async () => {
    let sent: any;
    const big = [
      { meetingId: "m1", start: 0, text: "a".repeat(8000) },
      { meetingId: "m1", start: 10, text: "b".repeat(8000) },
      { meetingId: "m1", start: 20, text: "c".repeat(100) },
    ];
    const res = await handler(undefined, (b) => { sent = b; })
      .fetch(post({ question: "q", context: big }));
    expect(res.status).toBe(200);
    const userMsg = JSON.parse(sent.messages[1].content);
    expect(userMsg.context).toHaveLength(2);
    expect(userMsg.context[0].text).toHaveLength(8000);
    expect(userMsg.context[1].text).toHaveLength(4000);
  });

  it("trims history to the last 4 turns", async () => {
    let sent: any;
    const history = Array.from({ length: 6 }, (_, i) => ({ q: `q${i}`, a: `a${i}` }));
    await handler(undefined, (b) => { sent = b; })
      .fetch(post({ question: "q", context: ctx, history }));
    const userMsg = JSON.parse(sent.messages[1].content);
    expect(userMsg.history).toHaveLength(4);
    expect(userMsg.history[0].q).toBe("q2");
  });

  it("off-topic swaps the pre-charged use for a half and strips citations", async () => {
    const dbEnv = { ...env, DB: fakeD1() } as any;
    const h = createHandler({
      fetch: llmFetch({
        answer: "Sorry, your meetings don't cover that.",
        citations: [{ meetingId: "m1", start: 12, quote: "x" }],
        followups: ["f"], offTopic: true,
      }) as any,
      counter: new InMemoryUsageCounter(), now, env: dbEnv,
    });
    const res = await h.fetch(
      post({ question: "What's the capital of France?", context: ctx }));
    expect(res.status).toBe(200);
    const json = await res.json() as any;
    expect(json.offTopic).toBe(true);
    expect(json.citations).toEqual([]);
    expect(json.followups).toEqual([]);
    // Whole use pre-charged by countAi, then swapped to a half.
    const row = await dbEnv.DB.prepare(
      "SELECT ai, ai_half FROM usage WHERE subject = 'device:dev1'").first() as any;
    expect(row.ai).toBe(0);
    expect(row.ai_half).toBe(1);
  });

  it("502s on malformed model output", async () => {
    for (const bad of [{ nope: 1 }, { answer: "" }, "x"]) {
      const res = await handler(bad).fetch(post({ question: "q", context: ctx }));
      expect(res.status).toBe(502);
    }
  });
});

// ---------- SSE streaming ----------

function sseFetch(chunks: string[]) {
  const enc = new TextEncoder();
  return vi.fn(async () => new Response(
    new ReadableStream<Uint8Array>({
      start(c) {
        for (const t of chunks) {
          c.enqueue(enc.encode(
            `data: ${JSON.stringify({ choices: [{ delta: { content: t } }] })}\n\n`));
        }
        c.enqueue(enc.encode("data: [DONE]\n\n"));
        c.close();
      },
    }),
    { status: 200 }));
}

async function readSse(res: Response) {
  const events: { event: string; data: any }[] = [];
  const text = await res.text();
  for (const block of text.split("\n\n")) {
    const ev = block.match(/event: (\w+)/)?.[1];
    const data = block.match(/data: (.*)/)?.[1];
    if (ev && data) events.push({ event: ev, data: JSON.parse(data) });
  }
  return events;
}

function postSse(body: unknown) {
  return new Request("https://x/v1/meeting/ask", {
    method: "POST",
    headers: { "X-Device-Token": "dev1", accept: "text/event-stream" },
    body: JSON.stringify(body),
  });
}

const streamMeta = JSON.stringify({
  citations: [{ meetingId: "m1", start: 12, quote: "ship in January" },
              { meetingId: "nope", start: 12, quote: "invented" }],
  followups: ["One?", "Two?", "Three?", "dropped"],
  offTopic: false,
});

describe("POST /v1/meeting/ask (SSE)", () => {
  it("frames answer deltas then a done event with filtered extras", async () => {
    const chunks = ["The team ", "decided to ship ", "in January.", "\n<<<META>>>\n", streamMeta];
    const h = createHandler({
      fetch: sseFetch(chunks) as any,
      counter: new InMemoryUsageCounter(), now, env });
    const res = await h.fetch(postSse({ question: "When?", context: ctx }));
    expect(res.headers.get("content-type")).toContain("text/event-stream");
    const events = await readSse(res);
    const deltas = events.filter((e) => e.event === "delta").map((e) => e.data.t);
    expect(deltas.join("").trimEnd()).toBe("The team decided to ship in January.");
    const done = events.find((e) => e.event === "done")!.data;
    expect(done.answer).toBe("The team decided to ship in January.");
    expect(done.citations).toEqual(
      [{ meetingId: "m1", start: 12, quote: "ship in January" }]);
    expect(done.followups).toHaveLength(3);
    expect(done.offTopic).toBe(false);
  });

  it("handles <<<META>>> split across chunks", async () => {
    const chunks = ["Answer he", "re <<", "<MET", "A>>>" + streamMeta];
    const h = createHandler({
      fetch: sseFetch(chunks) as any,
      counter: new InMemoryUsageCounter(), now, env });
    const res = await h.fetch(postSse({ question: "q", context: ctx }));
    const events = await readSse(res);
    const deltas = events.filter((e) => e.event === "delta").map((e) => e.data.t);
    expect(deltas.join("")).toBe("Answer here ");
    expect(events.find((e) => e.event === "done")!.data.answer)
      .toBe("Answer here");
  });

  it("invalid META JSON still finishes with the answer and empty extras", async () => {
    const chunks = ["Fine answer.", "<<<META>>>", "{not json"];
    const h = createHandler({
      fetch: sseFetch(chunks) as any,
      counter: new InMemoryUsageCounter(), now, env });
    const res = await h.fetch(postSse({ question: "q", context: ctx }));
    const done = (await readSse(res)).find((e) => e.event === "done")!.data;
    expect(done.answer).toBe("Fine answer.");
    expect(done.citations).toEqual([]);
    expect(done.followups).toEqual([]);
  });

  it("streams off-topic with the half-charge swap", async () => {
    const dbEnv = { ...env, DB: fakeD1() } as any;
    const meta = JSON.stringify({ citations: [], followups: [], offTopic: true });
    const h = createHandler({
      fetch: sseFetch(["Off-topic reply.", "<<<META>>>", meta]) as any,
      counter: new InMemoryUsageCounter(), now, env: dbEnv });
    const res = await h.fetch(
      postSse({ question: "Capital of France?", context: ctx }));
    const done = (await readSse(res)).find((e) => e.event === "done")!.data;
    expect(done.offTopic).toBe(true);
    const row = await dbEnv.DB.prepare(
      "SELECT ai, ai_half FROM usage WHERE subject = 'device:dev1'").first() as any;
    expect(row.ai).toBe(0);
    expect(row.ai_half).toBe(1);
  });

  it("upstream timeout → 504 upstream_timeout", async () => {
    const timeout = new DOMException("t", "TimeoutError");
    const h = createHandler({
      fetch: vi.fn(async () => { throw timeout; }) as any,
      counter: new InMemoryUsageCounter(), now, env });
    const res = await h.fetch(postSse({ question: "q", context: ctx }));
    expect(res.status).toBe(504);
    expect((await res.json() as any).error).toBe("upstream_timeout");
  });

  it("non-stream timeout → 504 as well", async () => {
    const timeout = new DOMException("t", "TimeoutError");
    const h = createHandler({
      fetch: vi.fn(async () => { throw timeout; }) as any,
      counter: new InMemoryUsageCounter(), now, env });
    const res = await h.fetch(post({ question: "q", context: ctx }));
    expect(res.status).toBe(504);
  });
});
