import { describe, expect, it, vi } from "vitest";
import { createHandler } from "../src/index";
import { InMemoryUsageCounter } from "../src/rateLimit";

function post(body: object) {
  return new Request("https://x/v1/meeting/refine", {
    method: "POST",
    headers: { "X-Device-Token": "dev1" },
    body: JSON.stringify(body),
  });
}

function setup(reply: object) {
  const fetch = vi.fn<typeof globalThis.fetch>(async () => Response.json({
    choices: [{ message: { content: JSON.stringify(reply) } }],
  }));
  const handler = createHandler({
    fetch, counter: new InMemoryUsageCounter(), now: () => new Date("2026-12-16T15:00:00Z"),
    env: { APP_ATTEST_MODE: "off", LLM_API_KEY: "test-key" } as Env,
  });
  return { handler, fetch };
}

describe("POST /v1/meeting/refine", () => {
  it.each(["grammar", "bullets", "todos", "translate"])("refines %s with the app language available for translation", async (mode) => {
    const { handler, fetch } = setup({ text: "Bring the pricing sheet.", reminders: [{ title: "Ignore me" }] });
    const input = { text: "Bring pricing sheet", mode, uiLocale: "vi-VN", localDate: "2026-12-17" };
    const res = await handler.fetch(post(input));
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ text: "Bring the pricing sheet.", reminders: [] });
    const { messages } = JSON.parse(String(fetch.mock.calls[0][1]?.body));
    expect(messages[0].content).toContain("Keep the original language and language switches");
    expect(JSON.parse(messages[1].content)).toEqual(input);
  });

  it("returns only reviewable suggestions and drops invalid dates", async () => {
    const { handler } = setup({ text: "Unrequested rewrite", reminders: [
      { title: "Bring the pricing sheet", dueDate: "2026-12-17" },
      { title: "Call Mai", dueDate: "2026-02-31" },
      { title: " " },
    ] });
    const res = await handler.fetch(post({ text: "Bring the pricing sheet tomorrow. Call Mai.", mode: "reminders" }));
    expect(await res.json()).toEqual({ text: "", reminders: [
      { title: "Bring the pricing sheet", dueDate: "2026-12-17" },
      { title: "Call Mai", dueDate: null },
    ] });
  });

  it("rejects unknown modes and oversized text before calling the model", async () => {
    const { handler, fetch } = setup({ text: "unused", reminders: [] });
    expect((await handler.fetch(post({ text: "Note", mode: "arbitrary" }))).status).toBe(400);
    expect((await handler.fetch(post({ text: "x".repeat(4001), mode: "grammar" }))).status).toBe(400);
    expect(fetch).not.toHaveBeenCalled();
  });

  it("does not return empty rewrites on malformed responses", async () => {
    const { handler } = setup({ text: "", reminders: [] });
    expect((await handler.fetch(post({ text: "Note", mode: "bullets" }))).status).toBe(502);
  });
});
