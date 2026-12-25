// @ts-nocheck — fixtures like the other suites.
import { describe, it, expect, vi } from "vitest";
import { createHandler } from "../src/index";
import { InMemoryUsageCounter } from "../src/rateLimit";
import { fakeD1, fakeR2 } from "./fakeD1";
import { expireFiles, recomputeFileExpiry, FILE_RETENTION_MS } from "../src/retention";
import { sniffMime, sha256Hex } from "../src/userSync";
import { readUsage, effectiveAi } from "../src/usage";

const NOW = () => new Date("2026-12-08T10:00:00Z");

const PNG = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 1, 2, 3]);
const JPEG = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3]);
const PDF = new Uint8Array([0x25, 0x50, 0x44, 0x46, 0x2d, 0x31, 0x2e, 0x34]);
const HEIC = new Uint8Array([0, 0, 0, 0x18, 0x66, 0x74, 0x79, 0x70, 0x68, 0x65, 0x69, 0x63, 1]);
const EXE = new Uint8Array([0x4d, 0x5a, 1, 2, 3, 4, 5, 6]);

function env() {
  return { APP_ATTEST_MODE: "off", DB: fakeD1(), FILES: fakeR2() } as any;
}

async function seedUser(e: any, id = "u1", proExpiresAt: number | null = null) {
  await e.DB.prepare("INSERT INTO users (id, email, created_at) VALUES (?, ?, ?)")
    .bind(id, `${id}@x.c`, Date.now()).run();
  if (proExpiresAt !== null) {
    await e.DB.prepare(
      "INSERT INTO plans (user_id, tier, expires_at, updated_at) VALUES (?, 'pro', ?, ?)")
      .bind(id, proExpiresAt, Date.now()).run();
  }
  const token = `tok-${id}`;
  await e.DB.prepare(
    "INSERT INTO sessions (token_hash, user_id, created_at, expires_at) VALUES (?, ?, ?, ?)")
    .bind(await sha256Hex(token), id, Date.now(), Date.now() + 3600_000).run();
  return token;
}

function put(token: string, id: string, bytes: Uint8Array, mime = "image/png") {
  return new Request(`https://x/v1/files/${id}`, {
    method: "PUT",
    headers: { Authorization: `Bearer ${token}`, "x-file-mime": mime,
               "content-length": String(bytes.length) },
    body: bytes,
  });
}
function getFile(token: string, id: string) {
  return new Request(`https://x/v1/files/${id}`, {
    headers: { Authorization: `Bearer ${token}` },
  });
}
function statusReq(token: string, ids: string[]) {
  return new Request("https://x/v1/files/status", {
    method: "POST",
    headers: { Authorization: `Bearer ${token}` },
    body: JSON.stringify({ ids }),
  });
}

function handler(e: any, counter = new InMemoryUsageCounter()) {
  return createHandler({ fetch: vi.fn() as any, counter, now: NOW, env: e });
}

const fileRow = (e: any, uid: string, key: string) =>
  e.DB.prepare("SELECT * FROM files WHERE user_id = ? AND key = ?").bind(uid, key).first();

describe("upload guards", () => {
  it("accepts whitelisted magic bytes and records expires_at for Free", async () => {
    const e = env();
    const token = await seedUser(e);
    const h = handler(e);
    for (const [i, b] of [PNG, JPEG, PDF, HEIC].entries()) {
      const res = await h.fetch(put(token, `a${i}`, b as Uint8Array));
      expect(res.status).toBe(200);
    }
    const row = await fileRow(e, "u1", "a0");
    expect(row.expires_at).toBe(row.created_at + FILE_RETENTION_MS);
    expect(row.mime).toBe("image/png");
  });

  it("Pro uploads get expires_at NULL", async () => {
    const e = env();
    const token = await seedUser(e, "u1", Date.now() + 86400_000);
    const res = await handler(e).fetch(put(token, "a", PNG));
    expect(res.status).toBe(200);
    expect((await fileRow(e, "u1", "a")).expires_at).toBeNull();
  });

  it("rejects non-whitelisted bytes even with an image mime header", async () => {
    const e = env();
    const token = await seedUser(e);
    const res = await handler(e).fetch(put(token, "a", EXE, "image/png"));
    expect(res.status).toBe(415);
    expect((await res.json()).error).toBe("unsupported_file_type");
  });

  it("caps every plan at 25 MB per file", async () => {
    const e = env();
    const free = await seedUser(e, "free");
    const pro = await seedUser(e, "pro", Date.now() + 86400_000);
    const h = handler(e);
    const ok = new Uint8Array(11 * 1024 * 1024); // under the shared cap
    ok.set(PNG);
    const big = new Uint8Array(26 * 1024 * 1024); // over
    big.set(PNG);
    expect((await h.fetch(put(free, "a", ok))).status).toBe(200);
    expect((await h.fetch(put(free, "b", big))).status).toBe(413);
    expect((await h.fetch(put(pro, "a", big))).status).toBe(413);
  });

  it("Free users get 30 uploads/day", async () => {
    const e = env();
    const token = await seedUser(e);
    const h = handler(e);
    for (let i = 0; i < 30; i++) {
      expect((await h.fetch(put(token, `a${i}`, PNG))).status).toBe(200);
    }
    expect((await h.fetch(put(token, "a31", PNG))).status).toBe(429);
  });

  it("unsigned requests cannot upload", async () => {
    const e = env();
    const res = await handler(e).fetch(put("nope", "a", PNG));
    expect(res.status).toBe(401);
  });
});

describe("plan-change retention", () => {
  it("upgrading clears expires_at", async () => {
    const e = env();
    const token = await seedUser(e);
    await handler(e).fetch(put(token, "a", PNG));
    await e.DB.prepare(
      "INSERT INTO plans (user_id, tier, expires_at, updated_at) VALUES ('u1','pro',?,?)")
      .bind(Date.now() + 86400_000, Date.now()).run();
    await recomputeFileExpiry(e, "u1");
    expect((await fileRow(e, "u1", "a")).expires_at).toBeNull();
  });

  it("Pro lapse gives max(created+7d, expiry+7d) and stores grace_until", async () => {
    const e = env();
    const token = await seedUser(e);
    // Upload as pro (no expiry), then lapse.
    await e.DB.prepare(
      "INSERT INTO plans (user_id, tier, expires_at, updated_at) VALUES ('u1','pro',?,?)")
      .bind(Date.now() + 86400_000, Date.now()).run();
    await recomputeFileExpiry(e, "u1");
    await handler(e).fetch(put(token, "new", PNG));
    // Old free upload too — pretend it was created 10 days ago.
    await e.DB.prepare(
      "INSERT INTO files (user_id, key, size, mime, created_at, expires_at) " +
        "VALUES ('u1','old',10,'image/png',?,?)")
      .bind(Date.now() - 10 * 86400_000, Date.now() - 3 * 86400_000).run();
    const lapse = Date.now() - 1000; // pro ended a second ago
    await e.DB.prepare("UPDATE plans SET expires_at = ? WHERE user_id = 'u1'")
      .bind(lapse).run();
    await recomputeFileExpiry(e, "u1");
    const grace = lapse + FILE_RETENTION_MS;
    expect((await e.DB.prepare("SELECT grace_until FROM plans WHERE user_id='u1'").first()).grace_until)
      .toBe(grace);
    // Old file: own expiry (past) vs grace (future) → grace wins.
    expect((await fileRow(e, "u1", "old")).expires_at).toBe(grace);
    // New file: created+7d is later than grace → keeps its own window.
    const nw = await fileRow(e, "u1", "new");
    expect(nw.expires_at).toBe(Math.max(nw.created_at + FILE_RETENTION_MS, grace));
  });
});

describe("cron + 410 + status", () => {
  it("expireFiles deletes R2 objects, flags rows, and GET answers 410", async () => {
    const e = env();
    const token = await seedUser(e);
    const h = handler(e);
    await h.fetch(put(token, "a", PNG));
    await h.fetch(put(token, "a/thumb".replace("a/thumb", "a") , PNG)); // same id
    // Backdate expiry into the past.
    await e.DB.prepare("UPDATE files SET expires_at = ? WHERE user_id = 'u1'")
      .bind(Date.now() - 1000).run();
    const n = await expireFiles(e, Date.now());
    expect(n).toBe(1);
    expect(e.FILES.objects.has("u/u1/a")).toBe(false);
    const row = await fileRow(e, "u1", "a");
    expect(row.expired).toBe(1);
    expect(row.mime).toBe("image/png"); // row kept for the "why" answer

    const res = await h.fetch(getFile(token, "a"));
    expect(res.status).toBe(410);
    expect(await res.json()).toEqual({ error: "cloud_copy_expired", plan: "free" });
  });

  it("GET also 410s when expires_at passed but the cron hasn't run", async () => {
    const e = env();
    const token = await seedUser(e);
    const h = handler(e);
    await h.fetch(put(token, "a", PNG));
    await e.DB.prepare("UPDATE files SET expires_at = ? WHERE user_id = 'u1'")
      .bind(Date.now() - 1000).run();
    expect((await h.fetch(getFile(token, "a"))).status).toBe(410);
  });

  it("status reports available / expiring / expired", async () => {
    const e = env();
    const token = await seedUser(e);
    const h = handler(e);
    await h.fetch(put(token, "exp", PNG));
    await h.fetch(put(token, "gone", PNG));
    await e.DB.prepare("UPDATE files SET expired = 1 WHERE user_id='u1' AND key='gone'").run();
    const res = await h.fetch(statusReq(token, ["exp", "gone", "never"]));
    const body = await res.json();
    expect(body.exp.state).toBe("expiring");
    expect(body.exp.expiresAt).toBeTruthy();
    expect(body.gone.state).toBe("expired");
    expect(body.never.state).toBe("missing");
  });

  it("re-uploading an expired file restores it: R2 object + expired=0", async () => {
    const e = env();
    const token = await seedUser(e);
    const h = handler(e);
    await h.fetch(put(token, "a", PNG));
    await e.DB.prepare(
      "UPDATE files SET expired = 1, expires_at = NULL WHERE user_id='u1' AND key='a'")
      .run();
    await e.FILES.objects.delete("u/u1/a"); // cron already removed it
    const res = await h.fetch(put(token, "a", PNG));
    expect(res.status).toBe(200);
    expect(e.FILES.objects.has("u/u1/a")).toBe(true);
    const row = await fileRow(e, "u1", "a");
    expect(row.expired).toBe(0);
    expect(row.size).toBe(PNG.length);
    expect((await h.fetch(getFile(token, "a"))).status).toBe(200);
  });

  it("re-upload on Pro clears expiry (NULL); on Free gets a fresh 7-day window", async () => {
    const e = env();
    const token = await seedUser(e);
    const h = handler(e);
    await h.fetch(put(token, "pro", PNG));
    await h.fetch(put(token, "free", PNG));
    await e.DB.prepare(
      "UPDATE files SET expired = 1, expires_at = NULL WHERE user_id = 'u1'").run();
    // Upgrade, re-upload one file, lapse back to Free, re-upload the other.
    await e.DB.prepare(
      "INSERT INTO plans (user_id, tier, expires_at, updated_at) VALUES ('u1','pro',?,?)")
      .bind(Date.now() + 86400_000, Date.now()).run();
    expect((await h.fetch(put(token, "pro", PNG))).status).toBe(200);
    const proRow = await fileRow(e, "u1", "pro");
    expect(proRow.expired).toBe(0);
    expect(proRow.expires_at).toBeNull();
    await e.DB.prepare("DELETE FROM plans WHERE user_id = 'u1'").run();
    expect((await h.fetch(put(token, "free", PNG))).status).toBe(200);
    const freeRow = await fileRow(e, "u1", "free");
    expect(freeRow.expired).toBe(0);
    expect(freeRow.expires_at).toBe(freeRow.created_at + FILE_RETENTION_MS);
  });
});

describe("anonymous + IP abuse caps", () => {
  const goodExtraction = {
    schemaVersion: 1, kind: "note", title: "t", summary: "s",
    language: "en", fields: [],
  };
  const llm = () => vi.fn(async () =>
    new Response(JSON.stringify({
      choices: [{ message: { content: JSON.stringify(goodExtraction) } }],
    }), { status: 200 }));
  const extractReq = (headers = {}) => new Request("https://x/v1/extract", {
    method: "POST",
    headers: { "X-Device-Token": "devX", ...headers },
    body: JSON.stringify({ text: "hi", uiLocale: "en" }),
  });

  it("anonymous subjects get 10 AI uses/week", async () => {
    const e = env();
    const h = createHandler({ fetch: llm() as any, counter: new InMemoryUsageCounter(),
                              now: NOW, env: e });
    for (let i = 0; i < 10; i++) {
      expect((await h.fetch(extractReq())).status).toBe(200);
    }
    const res = await h.fetch(extractReq());
    expect(res.status).toBe(402);
  });

  it("anonymous calls also cap per CF-Connecting-IP at 30/day", async () => {
    const e = env();
    const counter = new InMemoryUsageCounter();
    const h = createHandler({ fetch: llm() as any, counter, now: NOW, env: e });
    // Fresh device token each call: only the IP cap can stop this.
    for (let i = 0; i < 30; i++) {
      const res = await h.fetch(new Request("https://x/v1/extract", {
        method: "POST",
        headers: { "X-Device-Token": `farm-${i}`, "CF-Connecting-IP": "1.2.3.4" },
        body: JSON.stringify({ text: "hi", uiLocale: "en" }),
      }));
      expect(res.status).toBe(200);
    }
    const res = await h.fetch(new Request("https://x/v1/extract", {
      method: "POST",
      headers: { "X-Device-Token": "farm-31", "CF-Connecting-IP": "1.2.3.4" },
      body: JSON.stringify({ text: "hi", uiLocale: "en" }),
    }));
    expect(res.status).toBe(429);
  });
});

describe("off-topic Ask Palmy", () => {
  it("returns {offTopic:true} and charges half a use", async () => {
    const e = env();
    const offTopic = vi.fn(async () =>
      new Response(JSON.stringify({
        choices: [{ message: { content: JSON.stringify({
          keywords: "", kind: null, dateFrom: null, dateTo: null,
          fieldEquals: {}, offTopic: true,
        }) } }],
      }), { status: 200 }));
    const h = createHandler({ fetch: offTopic as any, counter: new InMemoryUsageCounter(),
                              now: NOW, env: e });
    const req = () => new Request("https://x/v1/parse", {
      method: "POST",
      headers: { "X-Device-Token": "devA" },
      body: JSON.stringify({ mode: "query", text: "what is the capital of France" }),
    });
    for (let i = 0; i < 4; i++) {
      const res = await h.fetch(req());
      expect(res.status).toBe(200);
      expect(await res.json()).toEqual({ offTopic: true });
    }
    const { weekInfo } = await import("../src/usage");
    const wk = weekInfo(NOW(), "UTC").week;
    const row = await readUsage(e, "device:devA", wk);
    expect(effectiveAi(row)).toBe(2); // 4 half-uses = 2 uses
  });
});
