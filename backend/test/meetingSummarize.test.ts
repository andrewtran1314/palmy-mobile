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
  it.each(["default", "todo", "report", "email", "brief"])(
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
});
