import { describe, it, expect, vi } from "vitest";
import { createHandler } from "../src/index";
import { InMemoryUsageCounter } from "../src/rateLimit";

const now = () => new Date("2026-12-06T10:00:00Z");
const env = { APP_ATTEST_MODE: "off", LLM_PROVIDER: "deepseek", LLM_API_KEY: "k" } as any;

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

function handler(payload: unknown) {
  return createHandler({
    fetch: llmFetch(payload) as any,
    counter: new InMemoryUsageCounter(),
    now,
    env,
  });
}

describe("POST /v1/format", () => {
  it("message style returns {text}", async () => {
    const res = await handler({ text: "hey running late, 10 minutes", subject: null })
      .fetch(post("/v1/format", { text: "um hey so like running late maybe 10 minutes", style: "message" }));
    expect(res.status).toBe(200);
    const j = await res.json() as any;
    expect(j.text).toContain("10 minutes");
  });

  it("email style returns a subject", async () => {
    const res = await handler({ text: "Hi Mai, …", subject: "Friday sync" })
      .fetch(post("/v1/format", { text: "write to mai about the friday sync", style: "email", tone: "formal" }));
    const j = await res.json() as any;
    expect(j.subject).toBe("Friday sync");
  });

  it("drops a Subject line the model echoed into the body", async () => {
    const res = await handler({
      subject: "Moving Friday's Sync to 3 PM",
      text: "Subject: Moving Friday's Sync to 3 PM\n\nHi Mai,\n\nCan we move it?\n\nThanks.",
    }).fetch(post("/v1/format", { text: "…", style: "email" }));
    const j = await res.json() as any;
    expect(j.subject).toBe("Moving Friday's Sync to 3 PM");
    expect(j.text.startsWith("Subject")).toBe(false);
    expect(j.text).toContain("Hi Mai");
  });

  it("normalizes a Vietnamese draft while keeping greeting, body and sign-off separate", async () => {
    const res = await handler({
      subject: "Tiêu đề: Họp thứ Sáu\r\nBcc: a@example.com",
      text: "Tiêu đề: Họp thứ Sáu\r\nChào Mai,\r\nMình sẽ gửi báo cáo.\r\nTrân trọng,",
    }).fetch(post("/v1/format", { text: "mai gửi báo cáo", style: "email", tone: "concise" }));
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({
      subject: "Họp thứ Sáu", text: "Chào Mai,\n\nMình sẽ gửi báo cáo.\n\nTrân trọng,",
    });
  });

  it("revises the current draft rather than the spoken source", async () => {
    const fetch = vi.fn(async (_url: unknown, _init: RequestInit) =>
      llmFetch({ subject: "Subject: Revised", text: "Hi Mai,\n\nIncluding Duy’s note.\n\nBest regards," })());
    const h = createHandler({ fetch: fetch as typeof globalThis.fetch, counter: new InMemoryUsageCounter(), now, env });
    const body = {
      subject: "Report update", text: "Hi Mai,\n\nThe current edited email.\n\nBest regards,",
      style: "email", tone: "formal", instruction: "  Viết chuyên nghiệp hơn, thêm ý của Duy  ",
    };
    const response = await h.fetch(post("/v1/format", body));
    expect(await response.json()).toEqual({
      subject: "Revised", text: "Hi Mai,\n\nIncluding Duy’s note.\n\nBest regards,",
    });
    const messages = JSON.parse(String(fetch.mock.calls[0][1].body)).messages;
    expect(JSON.parse(messages[1].content)).toEqual({
      subject: body.subject, text: body.text, instruction: body.instruction.trim(),
    });
    expect(messages[0].content).toContain("Preserve the email's original language");
    expect(messages[0].content).toContain("formal and precise");
  });

  it("rejects invalid email revisions and keeps legacy styles working", async () => {
    for (const invalid of [{ instruction: "" }, { instruction: "x".repeat(1001) },
                           { style: "message" }, { subject: 3 }, { tone: "toString" }]) {
      const response = await handler({ text: "unused" }).fetch(post("/v1/format", {
        text: "Current email", subject: "Current subject", style: "email", instruction: "Be direct", ...invalid,
      }));
      expect(response.status).toBe(400);
    }
  });

  it("rejects over-long input before the model call", async () => {
    const res = await handler({ text: "x" })
      .fetch(post("/v1/format", { text: "a".repeat(4001), style: "note" }));
    expect(res.status).toBe(400);
    expect((await res.json() as any).error).toBe("text_too_long");
  });

  it("rejects invalid style and tone", async () => {
    const h = handler({ text: "x" });
    expect((await h.fetch(post("/v1/format", { text: "hi", style: "poem" }))).status).toBe(400);
    expect((await h.fetch(post("/v1/format", { text: "hi", tone: "sassy" }))).status).toBe(400);
  });

  it("502s when the model returns no text", async () => {
    const res = await handler({ subject: "x" })
      .fetch(post("/v1/format", { text: "hi", style: "bullets" }));
    expect(res.status).toBe(502);
  });
});
