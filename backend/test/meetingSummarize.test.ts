import { describe, it, expect, vi } from "vitest";
import { createHandler } from "../src/index";
import { InMemoryUsageCounter } from "../src/rateLimit";

const now = () => new Date("2026-12-03T10:00:00Z");
const env = { APP_ATTEST_MODE: "off", LLM_PROVIDER: "deepseek", LLM_API_KEY: "k" } as any;

const goodSummary = {
  title: "Budget review",
  emailSubject: null,
  sections: [
    { heading: "Overview", paragraph: "A review.", bullets: null },
    { heading: "Key points", paragraph: null, bullets: ["Ship in January"] },
  ],
  actionItems: [{ text: "Send the deck", owner: "Mai", due: "2026-12-11" }],
  decisions: ["Ship v1 in January"],
};

function llmFetch(payload: unknown) {
  return vi.fn(async () =>
    new Response(
      JSON.stringify({ choices: [{ message: { content: JSON.stringify(payload) } }] }),
      { status: 200, headers: { "content-type": "application/json" } }
    )
  );
}

function handler(payload: unknown = goodSummary) {
  return createHandler({ fetch: llmFetch(payload) as any, counter: new InMemoryUsageCounter(), now, env });
}

function post(body: unknown) {
  return new Request("https://x/v1/meeting/summarize", {
    method: "POST",
    headers: { "X-Device-Token": "dev1" },
    body: JSON.stringify(body),
  });
}

describe("POST /v1/meeting/summarize", () => {
  it.each(["default", "todo", "report", "email", "brief", "daily"])(
    "returns a sanitized structured result for style %s", async (style) => {
      const res = await handler().fetch(post({ transcript: "[0:01] hi", style, tone: "formal", length: "detailed" }));
      expect(res.status).toBe(200);
      const json = await res.json() as any;
      expect(json.title).toBe("Budget review");
      expect(json.sections).toHaveLength(2);
      expect(json.sections[1].bullets).toEqual(["Ship in January"]);
      expect(json.actionItems[0]).toEqual({ text: "Send the deck", owner: "Mai", due: "2026-12-11" });
      expect(json.decisions).toEqual(["Ship v1 in January"]);
    }
  );

  it("rejects a bad style/tone/length", async () => {
    for (const [k, v] of [["style", "x"], ["tone", "x"], ["length", "x"]] as const) {
      const res = await handler().fetch(post({ transcript: "t", [k]: v }));
      expect(res.status).toBe(400);
    }
  });

  it("validates custom formatting before calling the model and forwards it only for custom", async () => {
    const fetch = vi.fn(async (_url: unknown, _init: RequestInit) =>
      llmFetch(goodSummary)());
    const api = createHandler({ fetch: fetch as typeof globalThis.fetch, counter: new InMemoryUsageCounter(), now, env });
    const send = (style: string, format: unknown) =>
      api.fetch(post({ transcript: "[0:01] Hi", style, customFormat: format }));
    for (const [format, error] of [[" \n ", "missing_custom_format"], [false, "missing_custom_format"],
                                   ["🎧".repeat(251), "custom_format_too_long"]]) {
      const response = await send("custom", format);
      expect(response.status).toBe(400);
      expect(await response.json()).toEqual({ error });
    }
    expect(fetch).not.toHaveBeenCalled();
    expect((await send("custom", "  Risks, then owners  ")).status).toBe(200);
    expect((await send("daily", "Ignored")).status).toBe(200);
    const modelRequests = fetch.mock.calls.map(([, init]) => JSON.parse(String(init.body)).messages);
    expect(JSON.parse(modelRequests[0][1].content).customFormat).toBe("Risks, then owners");
    expect(modelRequests[1][0].content).toContain("Outcomes");
    expect(JSON.parse(modelRequests[1][1].content)).not.toHaveProperty("customFormat");
  });

  function streamReply(deltas: string[]) {
    const enc = new TextEncoder();
    return new Response(new ReadableStream<Uint8Array>({
      start(controller) {
        for (const content of deltas) {
          const frame = enc.encode(`data: ${JSON.stringify({ choices: [{ delta: { content } }] })}\r\n\r\n`);
          for (const byte of frame) controller.enqueue(Uint8Array.of(byte));
        }
        controller.enqueue(enc.encode("data: [DONE]"));
        controller.close();
      },
    }));
  }

  async function events(response: Response) {
    return (await response.text()).trim().split("\n\n").map((frame) => {
      const [event, data] = frame.split("\n");
      return { event: event.slice(7), data: JSON.parse(data.slice(6)) };
    });
  }

  it("streams only the summary and settles into the same sanitized JSON shape", async () => {
    const summary = "## Outcomes\nChốt Friday.\n\n## Progress\n- Linh finished design.\n\n## Blockers\n- Waiting for review.";
    const { sections: _, ...meta } = goodSummary;
    const tail = JSON.stringify(meta);
    const fetch = vi.fn(async (_url: unknown, _init: RequestInit) =>
      streamReply([summary.slice(0, 22), summary.slice(22), "\n<<<ME", "TA>>>\n" + tail.slice(0, 10), tail.slice(10)]));
    const api = createHandler({ fetch: fetch as typeof globalThis.fetch, counter: new InMemoryUsageCounter(), now, env });
    const response = await api.fetch(post({ transcript: "t", style: "daily", stream: true }));
    expect(response.headers.get("content-type")).toContain("text/event-stream");
    expect(response.headers.get("cache-control")).toBe("no-store");
    const modelRequest = JSON.parse(String(fetch.mock.calls[0][1].body));
    expect(modelRequest.stream).toBe(true);
    expect(modelRequest.messages[0].content).toContain("PART 1");
    const frames = await events(response);
    expect(frames.filter((f) => f.event === "delta").map((f) => f.data.t).join("")).toBe(summary);
    expect(frames.at(-1)).toEqual({
      event: "done", data: { ...meta, sections: [
        { heading: "Outcomes", paragraph: "Chốt Friday.", bullets: null },
        { heading: "Progress", paragraph: null, bullets: ["Linh finished design."] },
        { heading: "Blockers", paragraph: null, bullets: ["Waiting for review."] },
      ] },
    });
  });

  it("emits a delta before the model has supplied any metadata", async () => {
    let upstream!: ReadableStreamDefaultController<Uint8Array>;
    const model = new ReadableStream<Uint8Array>({ start: (controller) => { upstream = controller; } });
    const api = createHandler({ fetch: (async () => new Response(model)) as typeof fetch,
                                counter: new InMemoryUsageCounter(), now, env });
    const response = await api.fetch(post({ transcript: "t", stream: true }));
    const reader = response.body!.getReader();
    const push = (content: string) => upstream.enqueue(new TextEncoder().encode(
      `data: ${JSON.stringify({ choices: [{ delta: { content } }] })}\n\n`));
    push("## Progress\n- Linh finished designing the onboarding flow.");
    try {
      const first = await reader.read();
      expect(new TextDecoder().decode(first.value)).toMatch(/^event: delta\ndata: /);
      push("\n<<<META>>>\n" + JSON.stringify(goodSummary));
      upstream.close();
      const remainder: string[] = [];
      while (true) {
        const { value, done } = await reader.read();
        if (done) break;
        remainder.push(new TextDecoder().decode(value));
      }
      expect(remainder.join("")).toContain("event: done");
    } finally {
      await reader.cancel();
    }
  });

  it.each(["email", "custom"])("handles unheaded paragraphs and subject rules for %s streaming output", async (style) => {
    const fetch = vi.fn(async (_url: unknown, _init: RequestInit) => streamReply([
      "SUBJECT: Meeting recap\nHi all,\n\nHere is the recap.\n\n## Next steps\n- Send the deck\n\nThanks!\n",
      "<<<META>>>\n" + JSON.stringify({ ...goodSummary, emailSubject: "Ignored fallback" }),
    ]));
    const api = createHandler({ fetch: fetch as typeof globalThis.fetch, counter: new InMemoryUsageCounter(), now, env });
    const result = (await events(await api.fetch(post({ transcript: "t", style, customFormat: "  Recap first  ", stream: true })))).at(-1);
    expect(result?.event).toBe("done");
    expect(result?.data.emailSubject).toBe(style === "email" ? "Meeting recap" : null);
    expect(result?.data.sections).toEqual([
      { heading: null, paragraph: "Hi all,", bullets: null },
      { heading: null, paragraph: "Here is the recap.", bullets: null },
      { heading: "Next steps", paragraph: null, bullets: ["Send the deck"] },
      { heading: null, paragraph: "Thanks!", bullets: null },
    ]);
    const messages = JSON.parse(String(fetch.mock.calls[0][1].body)).messages;
    expect(JSON.parse(messages[1].content).customFormat).toBe(style === "custom" ? "Recap first" : undefined);
  });

  it.each(["", "\n<<<META>>>\n{bad"])("does not settle incomplete streamed output", async (tail) => {
    const api = createHandler({ fetch: (async () => streamReply(["## Overview\nPartial summary.", tail])) as typeof fetch,
                                counter: new InMemoryUsageCounter(), now, env });
    const frames = await events(await api.fetch(post({ transcript: "t", stream: true })));
    expect(frames.at(-1)).toEqual({ event: "error", data: { code: "invalid_model_output" } });
  });

  it("drops empty sections and malformed action items", async () => {
    const out = {
      ...goodSummary,
      sections: [{ heading: "Empty", paragraph: "", bullets: [] }, "junk",
                 { heading: "Ok", paragraph: null, bullets: ["a"] }],
      actionItems: [{ text: "" }, { text: "Do it", due: "Friday" }, { title: "Alt" }],
    };
    const res = await handler(out).fetch(post({ transcript: "t", style: "default", tone: "neutral", length: "short" }));
    const json = await res.json() as any;
    expect(json.sections).toEqual([{ heading: "Ok", paragraph: null, bullets: ["a"] }]);
    expect(json.actionItems).toEqual([
      { text: "Do it", owner: null, due: null },
      { text: "Alt", owner: null, due: null },
    ]);
  });

  it("caps the input and chunks long transcripts", async () => {
    const big = "line\n".repeat(20000); // ~100k chars → chunk path + cap
    const res = await handler().fetch(post({ transcript: big, style: "brief", tone: "neutral", length: "short" }));
    expect(res.status).toBe(200);
  });

  it("502s on malformed model output", async () => {
    const res = await handler({ nope: 1 }).fetch(post({ transcript: "t" }));
    expect(res.status).toBe(502);
  });

  it("strips accidental bullet prefixes and normalizes emailSubject", async () => {
    const out = {
      title: "Sprint sync",
      emailSubject: "Subject: Sprint sync recap",
      sections: [
        { heading: "Việc cần làm", paragraph: null, bullets: ["- Gửi báo giá — Mai", "• Cập nhật lịch"] },
      ],
      actionItems: [],
      decisions: ["- Chốt phát hành thứ Sáu"],
    };
    const emailRes = await handler(out).fetch(post({ transcript: "[0:01] hi", style: "email", tone: "neutral", length: "short" }));
    const emailJson = await emailRes.json() as any;
    expect(emailJson.emailSubject).toBe("Sprint sync recap");
    expect(emailJson.sections[0].bullets).toEqual(["Gửi báo giá — Mai", "Cập nhật lịch"]);
    expect(emailJson.decisions).toEqual(["Chốt phát hành thứ Sáu"]);

    const todoRes = await handler(out).fetch(post({ transcript: "[0:01] hi", style: "todo", tone: "neutral", length: "short" }));
    const todoJson = await todoRes.json() as any;
    expect(todoJson.emailSubject).toBeNull();
  });

  it("keeps a Vietnamese recap subject out of the email sections", async () => {
    const res = await handler({
      ...goodSummary, emailSubject: "Tiêu đề: Kế hoạch",
      sections: [
        { heading: "Tiêu đề: Kế hoạch", paragraph: "Tiêu đề: Kế hoạch\nChào mọi người," },
        { heading: null, paragraph: "Nhóm đã chốt ngày phát hành." },
        { heading: null, paragraph: "Trân trọng," },
      ],
    }).fetch(post({ transcript: "[0:01] Chốt ngày", style: "email", tone: "concise" }));
    expect(res.status).toBe(200);
    const data = await res.json() as any;
    expect(data.emailSubject).toBe("Kế hoạch");
    expect(data.sections.map((section: any) => [section.heading, section.paragraph])).toEqual([
      [null, "Chào mọi người,"], [null, "Nhóm đã chốt ngày phát hành."], [null, "Trân trọng,"],
    ]);
  });
});
