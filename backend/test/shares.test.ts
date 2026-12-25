import { describe, it, expect } from "vitest";
import { sha256Hex } from "../src/userSync";
import type { UserDeps } from "../src/userSync";
import { InMemoryUsageCounter } from "../src/rateLimit";
import { fakeD1 } from "./fakeD1";
import { createHandler } from "../src/index";

const SESSION = "viewer-session-token";
const ITEM = "01234567-89ab-cdef-0123-456789abcdef";
const now = () => new Date("2026-12-25T10:00:00Z");

async function deps(): Promise<UserDeps> {
  const d: UserDeps = {
    env: { DB: fakeD1(), APP_ATTEST_MODE: "off" } as Env,
    counter: new InMemoryUsageCounter(), now, fetchFn: fetch,
  };
  await d.env.DB.batch([
    d.env.DB.prepare("INSERT INTO users (id, email, name, created_at, email_verified) VALUES ('u1', 't@t.t', 'T', 1, 1)"),
    d.env.DB.prepare("INSERT INTO sessions (token_hash, user_id, device_id, created_at, expires_at) VALUES (?, 'u1', 'd', 1, ?)")
      .bind(await sha256Hex(SESSION), Date.now() + 86_400_000),
    d.env.DB.prepare("INSERT INTO records (id, user_id, tbl, data, updated_at, server_seq) VALUES (?, 'u1', 'item', ?, 1, 1)")
      .bind(ITEM, JSON.stringify({
        title: "Standup", summary: "One line.", rawText: "full transcript",
        createdAt: 1_766_000_000, language: "en",
      })),
    d.env.DB.prepare("INSERT INTO records (id, user_id, tbl, data, updated_at, server_seq) VALUES ('f1', 'u1', 'extractedField', ?, 1, 2)")
      .bind(JSON.stringify({ itemId: ITEM, key: "summary.meeting", value: "Longer styled summary." })),
  ]);
  return d;
}

function authed(path: string, init: RequestInit = {}) {
  return new Request(`https://w${path}`, {
    ...init,
    headers: { Authorization: `Bearer ${SESSION}`, "CF-Connecting-IP": "9.9.9.9", ...(init.headers ?? {}) },
  });
}
function pub(path: string, init: RequestInit = {}) {
  return new Request(`https://w${path}`, {
    ...init,
    headers: { "CF-Connecting-IP": "1.2.3.4", ...(init.headers ?? {}) },
  });
}

async function createShare(d: UserDeps, body: object) {
  const h = createHandler({ fetch: fetch, counter: d.counter, now, env: d.env });
  const res = await h.fetch(authed("/v1/share", { method: "POST", body: JSON.stringify(body) }));
  return { res, h };
}

describe("shares", () => {
  it("public share serves the snapshot without auth", async () => {
    const d = await deps();
    const { res, h } = await createShare(d, { itemId: ITEM });
    const { id } = await res.json<{ id: string; pin?: string }>();
    const get = await h.fetch(pub(`/v1/share/${id}`));
    expect(get.status).toBe(200);
    expect((await get.json<{ summary: string }>()).summary).toBe("Longer styled summary.");
  });

  it("private share returns a 6-digit pin and gates GET until verified", async () => {
    const d = await deps();
    const { res, h } = await createShare(d, { itemId: ITEM, private: true });
    expect(res.status).toBe(200);
    const { id, pin } = await res.json<{ id: string; pin: string }>();
    expect(pin).toMatch(/^\d{6}$/);

    // Unauthenticated GET → 401 pin_required, snapshot never leaks.
    const locked = await h.fetch(pub(`/v1/share/${id}`));
    expect(locked.status).toBe(401);
    expect(await locked.json()).toEqual({ error: "pin_required" });

    // Wrong pin → 401; right pin → viewer token.
    const wrong = pin === "000000" ? "111111" : "000000";
    const bad = await h.fetch(pub(`/v1/share/${id}/verify`, { method: "POST", body: JSON.stringify({ pin: wrong }) }));
    expect(bad.status).toBe(401);
    expect(await bad.json()).toEqual({ error: "pin_incorrect" });
    const good = await h.fetch(pub(`/v1/share/${id}/verify`, { method: "POST", body: JSON.stringify({ pin }) }));
    expect(good.status).toBe(200);
    const { token } = await good.json<{ token: string; expiresAt: number }>();

    // Token opens the share; forged token does not.
    const ok = await h.fetch(pub(`/v1/share/${id}`, { headers: { Authorization: `Bearer ${token}` } }));
    expect(ok.status).toBe(200);
    const forged = await h.fetch(pub(`/v1/share/${id}`, { headers: { Authorization: "Bearer 9999999999999.deadbeef" } }));
    expect(forged.status).toBe(401);
  });

  it("verify on a public share 404s; expired share 404s", async () => {
    const d = await deps();
    const { res, h } = await createShare(d, { itemId: ITEM });
    const { id } = await res.json<{ id: string }>();
    const v = await h.fetch(pub(`/v1/share/${id}/verify`, { method: "POST", body: JSON.stringify({ pin: "123456" }) }));
    expect(v.status).toBe(404);
    await d.env.DB.prepare("UPDATE shares SET expires_at = 1 WHERE id = ?").bind(id).run();
    expect((await h.fetch(pub(`/v1/share/${id}`))).status).toBe(404);
  });

  it("verify is rate-limited per IP (10/10min)", async () => {
    const d = await deps();
    const { res, h } = await createShare(d, { itemId: ITEM, private: true });
    const { id } = await res.json<{ id: string }>();
    let last = 0;
    for (let i = 0; i < 12; i++) {
      last = (await h.fetch(pub(`/v1/share/${id}/verify`, { method: "POST", body: JSON.stringify({ pin: "000000" }) }))).status;
    }
    expect(last).toBe(429);
  });
});
