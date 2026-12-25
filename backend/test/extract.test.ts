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

/// The extract and OCR-tidy calls share one endpoint — route mock replies by
/// the system prompt so tests can stub them independently.
function llmFetch(payload: unknown, tidyPayload: unknown = { cleanedText: null }) {
  return vi.fn(async (_input: unknown, init?: { body?: unknown }) => {
    const sys = JSON.parse(String(init?.body ?? "{}"))?.messages?.[0]?.content ?? "";
    const reply = String(sys).startsWith("You rewrite raw OCR") ? tidyPayload : payload;
    return new Response(
      JSON.stringify({ choices: [{ message: { content: JSON.stringify(reply) } }] }),
      { status: 200, headers: { "content-type": "application/json" } }
    );
  });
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
    const res = await h.fetch(post("/v1/extract", { text: "HÓA ĐƠN TIỀN ĐIỆN\nTổng thanh toán: 1000 VND", locale: "vi-VN" }));
    expect(res.status).toBe(200);
    const json = await res.json() as any;
    expect(json.kind).toBe("bill");
    expect(json.fields[0].key).toBe("amount");
  });

  it.each(["document", "bill", "receipt"])("keeps a quoted price inside content even when the model says %s", async (kind) => {
    const text = "Tài liệu dịch về poker\n- Bộ video có phụ đề và PDF, giá 120K.\n- Xem 54 ván đấu từ WSOP 2014.";
    const summary = "Tài liệu về poker.\n- Bộ video có giá 120K.";
    const h = createHandler({
      fetch: llmFetch({
        ...goodExtraction, kind, title: "Tài liệu poker", summary, tags: ["poker"],
        fields: [
          { key: "amount", value: "120K", valueType: "money", confidence: 1 },
          { key: "currency", value: "VND", valueType: "text", confidence: 1 },
          { key: "handCount", value: "54", valueType: "text", confidence: 1 },
        ],
        recurring: { cycle: "month", vendor: "Video", amount: "120K", currency: "VND" },
      }) as any,
      counter: new InMemoryUsageCounter(), now, env,
    });
    const response = await h.fetch(post("/v1/extract", { text, source: "share" }));
    expect(response.status).toBe(200);
    const result = await response.json();
    expect(result).toMatchObject({ kind: "document", title: "Tài liệu poker", summary, tags: ["poker"], fields: [] });
    expect(result).not.toHaveProperty("recurring");
  });

  it("keeps supported transaction fields and recurring hints without arbitrary model keys", async () => {
    const recurring = { cycle: "month", vendor: "Music", amount: "1000", currency: "VND" };
    const h = createHandler({
      fetch: llmFetch({
        ...goodExtraction, kind: "receipt", recurring,
        fields: [...goodExtraction.fields, { key: "planName", value: "Premium", valueType: "text", confidence: 1 }],
      }) as any, counter: new InMemoryUsageCounter(), now, env,
    });
    const response = await h.fetch(post("/v1/extract", { text: "Subscription receipt\nAmount paid: 1000 VND", source: "email" }));
    expect(response.status).toBe(200);
    expect(await response.json()).toMatchObject({ kind: "receipt", fields: goodExtraction.fields, recurring });
  });

  it.each([
    ["text", "Ghé quầy 214\nMã nhận `0042`"],
    ["voice", "Pick up 3 boxes at stall 214"],
    ["paste", "Order 214\n2 kg rice"],
  ])("ignores invented document fields and rewrites for a %s note", async (source, text) => {
    const out = {
      ...goodExtraction, title: "Invoice", summary: "Pay 214 now", cleanedText: "Changed content",
      tags: ["shopping"],
      recurring: { cycle: "month", vendor: "Shop", amount: "214", currency: "USD" },
    };
    const h = createHandler({
      fetch: llmFetch(out) as any,
      counter: new InMemoryUsageCounter(),
      now,
      env,
    });
    const res = await h.fetch(post("/v1/extract", { text, locale: "vi", source }));
    expect(res.status).toBe(200);
    const json = await res.json() as any;
    expect(json).toMatchObject({ kind: "note", title: "Invoice", summary: "", fields: [], tags: ["shopping"] });
    expect(json).not.toHaveProperty("cleanedText");
    expect(json).not.toHaveProperty("recurring");
  });

  it("falls back to the first line when a note has no model title", async () => {
    const h = createHandler({
      fetch: llmFetch({ ...goodExtraction, kind: "note", title: "", summary: "", cleanedText: undefined }) as any,
      counter: new InMemoryUsageCounter(), now, env,
    });
    const res = await h.fetch(post("/v1/extract", { text: "Mua 2 kg gạo\nVà trứng", source: "text" }));
    expect(res.status).toBe(200);
    const json = await res.json() as any;
    expect(json).toMatchObject({ kind: "note", title: "Mua 2 kg gạo" });
  });

  it("drops an oversize cleanedText without failing the request", async () => {
    const h = createHandler({
      fetch: llmFetch(goodExtraction, { cleanedText: "x".repeat(5000) }) as any,
      counter: new InMemoryUsageCounter(),
      now,
      env,
    });
    const res = await h.fetch(post("/v1/extract", { text: "x", locale: "en", source: "camera" }));
    expect(res.status).toBe(200);
    const json = await res.json() as any;
    expect("cleanedText" in json).toBe(false);
  });

  it("a missing cleanedText is fine", async () => {
    const h = createHandler({
      fetch: llmFetch(goodExtraction) as any,
      counter: new InMemoryUsageCounter(),
      now,
      env,
    });
    const res = await h.fetch(post("/v1/extract", { text: "x", locale: "en" }));
    expect(res.status).toBe(200);
    const json = await res.json() as any;
    expect("cleanedText" in json).toBe(false);
  });

  it.each(["camera", "photo", "share", "email"])(
    "keeps cleanedText for a %s scan classified as a note", async (source) => {
      const out = {
        ...goodExtraction, kind: "note", title: "Ghi chú tay",
        summary: "", cleanedText: "Nội dung đã chỉnh",
      };
      const h = createHandler({
        fetch: llmFetch(out, { cleanedText: "Nội dung đã chỉnh" }) as any,
        counter: new InMemoryUsageCounter(),
        now,
        env,
      });
      const res = await h.fetch(post("/v1/extract", { text: "ocr mess", source }));
      expect(res.status).toBe(200);
      const json = await res.json() as any;
      expect(json).toMatchObject({ kind: "note", cleanedText: "Nội dung đã chỉnh" });
    },
  );

  it("takes cleanedText from the tidy pass, not the extract reply", async () => {
    // The extract schema no longer asks for cleanedText — if a model emits it
    // anyway it must not leak through; the tidy pass is the only source.
    const h = createHandler({
      fetch: llmFetch(
        { ...goodExtraction, kind: "document", cleanedText: "from extract" },
        { cleanedText: "from tidy" },
      ) as any,
      counter: new InMemoryUsageCounter(),
      now,
      env,
    });
    const res = await h.fetch(post("/v1/extract",
      { text: "HÓA ĐƠN\nTổng: 1000", source: "camera" }));
    expect(res.status).toBe(200);
    const json = await res.json() as any;
    expect(json.cleanedText).toBe("from tidy");
  });

  it("falls back to the heuristic tidy when the model omits cleanedText", async () => {
    const ocr = "20:07\nAn: chào chị\nW/ Đã nhận\n000\nQ\nOki chị cảm ơn";
    const h = createHandler({
      fetch: llmFetch({ ...goodExtraction, kind: "note" }, { cleanedText: null }) as any,
      counter: new InMemoryUsageCounter(),
      now,
      env,
    });
    const res = await h.fetch(post("/v1/extract", { text: ocr, source: "camera" }));
    expect(res.status).toBe(200);
    const json = await res.json() as any;
    // Universal-noise lines dropped; message lines kept. Language chrome
    // like "W/ Đã nhận" survives the fallback — removing it is the model's job.
    expect(json.cleanedText).toContain("An: chào chị");
    expect(json.cleanedText).toContain("Oki chị cảm ơn");
    expect(json.cleanedText).not.toContain("20:07");
    expect(json.cleanedText).not.toMatch(/\b000\b/);
  });

  it("drops cleanedText for a meeting", async () => {
    const out = { ...goodExtraction, kind: "note", cleanedText: "rewritten" };
    const h = createHandler({
      fetch: llmFetch(out) as any,
      counter: new InMemoryUsageCounter(),
      now,
      env,
    });
    const res = await h.fetch(post("/v1/extract",
      { text: "[0:00] hi", source: "meeting", meetingDate: "2026-12-06" }));
    expect(res.status).toBe(200);
    const json = await res.json() as any;
    expect("cleanedText" in json).toBe(false);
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

  it("valid tags pass through; missing tags decode as empty", async () => {
    const withTags = { ...goodExtraction, tags: ["electricity", "home"] };
    const h = createHandler({
      fetch: llmFetch(withTags) as any,
      counter: new InMemoryUsageCounter(), now, env,
    });
    const res = await h.fetch(post("/v1/extract", { text: "x", locale: "en" }));
    expect(res.status).toBe(200);
    expect((await res.json() as any).tags).toEqual(["electricity", "home"]);

    const h2 = createHandler({
      fetch: llmFetch(goodExtraction) as any,
      counter: new InMemoryUsageCounter(), now, env,
    });
    const res2 = await h2.fetch(post("/v1/extract", { text: "x", locale: "en" }));
    expect(res2.status).toBe(200);
    expect((await res2.json() as any).tags).toEqual([]);
  });

  it("over-long, empty and extra tags are dropped, not a 502", async () => {
    const messy = {
      ...goodExtraction,
      tags: ["ok", "  spaced  ", "", "x".repeat(31), 7, "fourth-tag-dropped"],
    };
    const h = createHandler({
      fetch: llmFetch(messy) as any,
      counter: new InMemoryUsageCounter(), now, env,
    });
    const res = await h.fetch(post("/v1/extract", { text: "x", locale: "en" }));
    expect(res.status).toBe(200);
    expect((await res.json() as any).tags).toEqual(["ok", "spaced"]);
  });
});

describe("POST /v1/extract — knownTags + 2-tag cap", () => {
  it("forwards knownTags to the LLM user message", async () => {
    const f = llmFetch(goodExtraction);
    const h = createHandler({ fetch: f as any, counter: new InMemoryUsageCounter(), now, env });
    const res = await h.fetch(post("/v1/extract",
      { text: "x", locale: "vi", knownTags: ["coffee", "bills"] }));
    expect(res.status).toBe(200);
    const call = f.mock.calls[0][1] as any;
    const sent = JSON.parse((JSON.parse(call.body).messages[1].content));
    expect(sent.knownTags).toEqual(["coffee", "bills"]);
  });

  it("non-string knownTags entries are filtered out", async () => {
    const f = llmFetch(goodExtraction);
    const h = createHandler({ fetch: f as any, counter: new InMemoryUsageCounter(), now, env });
    await h.fetch(post("/v1/extract",
      { text: "x", locale: "vi", knownTags: ["ok", 7, null, "bills"] }));
    const call = f.mock.calls[0][1] as any;
    const sent = JSON.parse((JSON.parse(call.body).messages[1].content));
    expect(sent.knownTags).toEqual(["ok", "bills"]);
  });

  it("caps returned tags at 2", async () => {
    const many = { ...goodExtraction, tags: ["one", "two", "three"] };
    const h = createHandler({
      fetch: llmFetch(many) as any,
      counter: new InMemoryUsageCounter(), now, env,
    });
    const res = await h.fetch(post("/v1/extract", { text: "x", locale: "en" }));
    expect(res.status).toBe(200);
    expect((await res.json() as any).tags).toEqual(["one", "two"]);
  });
});

describe("POST /v1/extract — meeting branch", () => {
  const meetingOut = {
    schemaVersion: 1,
    kind: "meeting",
    title: "Budget review",
    summary: "Overview",
    language: "en",
    fields: [{ key: "keyPoint", value: "Q1 budget reviewed", valueType: "text", confidence: 1 }],
    decisions: ["Ship v1 in January"],
    actionItems: [{ text: "Send the deck", owner: "Mai", due: "2026-12-11" }],
  };

  it("labels the UI locale as uiLocale, not locale", async () => {
    const f = llmFetch(meetingOut);
    const h = createHandler({ fetch: f as any, counter: new InMemoryUsageCounter(), now, env });
    const res = await h.fetch(post("/v1/extract",
      { text: "[0:00] hi", locale: "vi", source: "meeting", meetingDate: "2026-12-06" }));
    expect(res.status).toBe(200);
    const call = f.mock.calls[0][1] as any;
    const sent = JSON.parse(JSON.parse(call.body).messages[1].content);
    expect(sent.uiLocale).toBe("vi");
    expect(sent.locale).toBeUndefined();
    expect(sent.meetingDate).toBe("2026-12-06");
  });

  it("merges decisions and actionItems into fields", async () => {
    const h = createHandler({
      fetch: llmFetch(meetingOut) as any,
      counter: new InMemoryUsageCounter(), now, env,
    });
    const res = await h.fetch(post("/v1/extract",
      { text: "[0:00] hi", source: "meeting" }));
    expect(res.status).toBe(200);
    const json = await res.json() as any;
    const keys = json.fields.map((f: any) => f.key);
    expect(keys).toContain("keyPoint");
    expect(keys).toContain("decision");
    expect(keys).toContain("actionItem");
    const ai = json.fields.find((f: any) => f.key === "actionItem");
    expect(JSON.parse(ai.value)).toEqual(
      { title: "Send the deck", owner: "Mai", dueDate: "2026-12-11" });
    const dec = json.fields.find((f: any) => f.key === "decision");
    expect(dec.value).toBe("Ship v1 in January");
  });

  it("drops malformed actionItems and bad dates", async () => {
    const out = {
      ...meetingOut,
      actionItems: [
        { text: "Ok", owner: null, due: "next week" },
        { nope: true },
        "just a string",
      ],
      decisions: ["", 5, "Real decision"],
    };
    const h = createHandler({
      fetch: llmFetch(out) as any,
      counter: new InMemoryUsageCounter(), now, env,
    });
    const res = await h.fetch(post("/v1/extract",
      { text: "[0:00] hi", source: "meeting" }));
    expect(res.status).toBe(200);
    const json = await res.json() as any;
    const ai = json.fields.filter((f: any) => f.key === "actionItem");
    expect(ai).toHaveLength(1);
    expect(JSON.parse(ai[0].value).dueDate).toBeNull();
    const dec = json.fields.filter((f: any) => f.key === "decision");
    expect(dec).toHaveLength(1);
    expect(dec[0].value).toBe("Real decision");
  });

  it("sanitizes askSuggestions: max 5 short strings", async () => {
    const out = {
      ...meetingOut,
      askSuggestions: ["What was decided?", "", "  ", 42, "x".repeat(90),
                       "q3", "q4", "q5", "q6"],
    };
    const h = createHandler({
      fetch: llmFetch(out) as any,
      counter: new InMemoryUsageCounter(), now, env,
    });
    const res = await h.fetch(post("/v1/extract",
      { text: "[0:00] hi", source: "meeting" }));
    expect(res.status).toBe(200);
    const json = await res.json() as any;
    expect(json.askSuggestions).toEqual(
      ["What was decided?", "q3", "q4", "q5", "q6"]);
  });
});
