import { describe, it, expect } from "vitest";
import { D1SyncStore, InMemorySyncStore } from "../src/syncStore";
import type { PushRecord } from "../src/syncStore";
import {
  deleteAccount, purgeTombstones, sha256Hex, syncPull, syncPush,
  TOMBSTONE_TTL_MS,
} from "../src/userSync";
import type { UserDeps } from "../src/userSync";
import { InMemoryUsageCounter } from "../src/rateLimit";
import { fakeD1, fakeR2 } from "./fakeD1";

function rec(tbl: string, id: string, updatedAt: number,
             extra: Partial<PushRecord> = {}): PushRecord {
  return { tbl, id, updatedAt, deletedAt: null, data: { title: `${tbl}-${id}` }, ...extra };
}

/// Fake env with a real-SQLite D1 (migrations applied) and a Map-backed R2.
function makeEnv() {
  return { DB: fakeD1(), FILES: fakeR2() } as unknown as Env & {
    DB: D1Database; FILES: R2Bucket & { objects: Map<string, Uint8Array> };
  };
}

async function seedSession(env: Env, userId = "u1", token = "tok") {
  const hash = await sha256Hex(token);
  await env.DB
    .prepare("INSERT INTO sessions (token_hash, user_id, created_at, expires_at) VALUES (?, ?, 0, ?)")
    .bind(hash, userId, Date.now() + 60_000)
    .run();
  return token;
}

function authed(url: string, token: string, init: RequestInit = {}) {
  return new Request(url, {
    ...init,
    headers: { authorization: `Bearer ${token}`, ...(init.headers ?? {}) },
  });
}

function deps(env: Env): UserDeps {
  return {
    env,
    syncStore: new D1SyncStore(env.DB),
    counter: new InMemoryUsageCounter(),
    now: () => new Date(),
    fetchFn: fetch,
  };
}

describe("tombstones", () => {
  it("stores NULL data for a deleted record", async () => {
    const env = makeEnv();
    const store = new D1SyncStore(env.DB);
    await store.push("u1", [rec("item", "a", 100)]);
    await store.push("u1", [rec("item", "a", 200, { deletedAt: 200, data: { title: "gone" } })]);

    const row = await env.DB
      .prepare("SELECT data, deleted_at FROM records WHERE user_id='u1' AND id='a'")
      .first<{ data: string | null; deleted_at: number }>();
    expect(row!.data).toBeNull();
    expect(row!.deleted_at).toBe(200);

    // ...but over the wire it is an empty payload + deletedAt.
    const page = await store.pull("u1", 0, 500);
    const a = page.records.find((r) => r.id === "a")!;
    expect(a.deletedAt).toBe(200);
    expect(a.data).toEqual({});

    const mem = new InMemorySyncStore();
    await mem.push("u1", [rec("item", "a", 200, { deletedAt: 200 })]);
    expect(mem.stored("u1", "item", "a")!.data).toBeNull();
  });

  it("attachment delete removes both R2 keys and the files rows", async () => {
    const env = makeEnv();
    const token = await seedSession(env);
    const id = "att1";
    env.FILES.objects.set(`u/u1/${id}`, new Uint8Array([1]));
    env.FILES.objects.set(`u/u1/${id}/thumb`, new Uint8Array([2]));
    await env.DB.batch([
      env.DB.prepare("INSERT INTO files (user_id, key, size, created_at) VALUES ('u1', ?, 1, 0)").bind(id),
      env.DB.prepare("INSERT INTO files (user_id, key, size, created_at) VALUES ('u1', ?, 1, 0)").bind(`${id}/thumb`),
    ]);

    const res = await syncPush(authed("https://x/v1/sync/push", token, {
      method: "POST",
      body: JSON.stringify({ records: [rec("attachment", id, 300, { deletedAt: 300 })] }),
    }), deps(env));
    expect(res.status).toBe(200);
    const body = (await res.json()) as { applied: string[] };
    expect(body.applied).toEqual([id]);

    expect(env.FILES.objects.has(`u/u1/${id}`)).toBe(false);
    expect(env.FILES.objects.has(`u/u1/${id}/thumb`)).toBe(false);
    const left = await env.DB
      .prepare("SELECT COUNT(*) AS n FROM files WHERE user_id='u1'")
      .first<{ n: number }>();
    expect(left!.n).toBe(0);
  });

  it("is idempotent — re-pushing a delete is a stale no-op", async () => {
    const env = makeEnv();
    const token = await seedSession(env);
    const push = () => syncPush(authed("https://x/v1/sync/push", token, {
      method: "POST",
      body: JSON.stringify({ records: [rec("item", "a", 300, { deletedAt: 300 })] }),
    }), deps(env));

    const first = await push();
    const b1 = (await first.json()) as { applied: string[] };
    expect(b1.applied).toEqual(["a"]);
    const second = await push();
    const body = (await second.json()) as { applied: string[]; stale: string[] };
    expect(body.applied).toEqual([]);
    expect(body.stale).toEqual(["a"]);
    const row = await env.DB
      .prepare("SELECT deleted_at, data FROM records WHERE user_id='u1' AND id='a'")
      .first<{ deleted_at: number; data: string | null }>();
    expect(row!.deleted_at).toBe(300);
    expect(row!.data).toBeNull();
  });
});

describe("tombstone purge", () => {
  it("drops tombstones older than 30 days and raises the watermark", async () => {
    const env = makeEnv();
    const store = new D1SyncStore(env.DB);
    const now = Date.now();
    const old = now - TOMBSTONE_TTL_MS - 1000;
    const fresh = now - 1000;
    // Live rows land at seqs 1-3; the client's cursor (2) is in there.
    await store.push("u1", [
      rec("item", "old", 100), rec("item", "fresh", 100), rec("item", "live", 100),
    ]);
    // The delete gives "old" a new seq (4) — older than the purge horizon.
    await store.push("u1", [rec("item", "old", 200, { deletedAt: old })]);
    await store.push("u1", [rec("item", "fresh", 200, { deletedAt: fresh })]);
    await purgeTombstones(env, now);

    const ids = (await env.DB
      .prepare("SELECT id FROM records WHERE user_id='u1'")
      .all<{ id: string }>()).results.map((r) => r.id);
    expect(ids.sort()).toEqual(["fresh", "live"]);

    const wm = await env.DB
      .prepare("SELECT purged_before_seq AS p FROM user_sync_state WHERE user_id='u1'")
      .first<{ p: number }>();
    expect(wm!.p).toBe(4);

    // A client whose cursor sat under the purged seq is told to resync.
    const token = await seedSession(env);
    const res = await syncPull(authed("https://x/v1/sync/pull?cursor=2", token), deps(env));
    expect(await res.json()).toEqual({ resync: true });
    // A cursor at/above the watermark pulls normally.
    const ok = await syncPull(
      authed(`https://x/v1/sync/pull?cursor=${wm!.p}`, token), deps(env));
    const page = (await ok.json()) as { resync?: boolean; records: unknown[] };
    expect(page.resync).toBeUndefined();
    expect(page.records.length).toBe(1);
  });
});

describe("delete account", () => {
  it("clears records, files rows and every R2 object under u/{userId}/", async () => {
    const env = makeEnv();
    const store = new D1SyncStore(env.DB);
    await store.push("u1", [rec("item", "a", 100, { deletedAt: 100 })]);
    env.FILES.objects.set("u/u1/att1", new Uint8Array([1]));
    env.FILES.objects.set("u/u1/att1/thumb", new Uint8Array([2]));
    env.FILES.objects.set("u/u2/other", new Uint8Array([3]));
    await env.DB.prepare("INSERT INTO files (user_id, key, size, created_at) VALUES ('u1', 'att1', 1, 0)").run();
    const token = await seedSession(env);

    const res = await deleteAccount(authed("https://x/v1/account", token, { method: "DELETE" }), deps(env));
    expect(res.status).toBe(200);
    const n = await env.DB.prepare("SELECT COUNT(*) AS n FROM records WHERE user_id='u1'").first<{ n: number }>();
    expect(n!.n).toBe(0);
    expect(env.FILES.objects.has("u/u1/att1")).toBe(false);
    expect(env.FILES.objects.has("u/u1/att1/thumb")).toBe(false);
    expect(env.FILES.objects.has("u/u2/other")).toBe(true);
  });

  it("clears every per-user row: credentials, plans, usage, sync state", async () => {
    const env = makeEnv();
    const token = await seedSession(env);
    await env.DB.batch([
      env.DB.prepare(
        "INSERT INTO credentials (user_id, password_hash, salt, iterations, created_at, updated_at) " +
        "VALUES ('u1','h','s',1,0,0)"),
      env.DB.prepare(
        "INSERT INTO plans (user_id, tier, expires_at, updated_at) VALUES ('u1','pro',1,0)"),
      env.DB.prepare(
        "INSERT INTO usage (subject, week, ai, voice_words, voice_seconds, updated_at) " +
        "VALUES ('user:u1','2026-01',5,0,0,0)"),
      env.DB.prepare(
        "INSERT INTO user_sync_state (user_id, purged_before_seq) VALUES ('u1',7)"),
    ]);

    const res = await deleteAccount(
      authed("https://x/v1/account", token, { method: "DELETE" }), deps(env));
    expect(res.status).toBe(200);
    const checks: [string, string][] = [
      ["records", "user_id='u1'"], ["files", "user_id='u1'"],
      ["sessions", "user_id='u1'"], ["identities", "user_id='u1'"],
      ["credentials", "user_id='u1'"], ["plans", "user_id='u1'"],
      ["usage", "subject='user:u1'"], ["user_sync_state", "user_id='u1'"],
      ["users", "id='u1'"],
    ];
    for (const [table, where] of checks) {
      const row = await env.DB
        .prepare(`SELECT COUNT(*) AS n FROM ${table} WHERE ${where}`)
        .first<{ n: number }>();
      expect(row!.n, table).toBe(0);
    }
  });
});
