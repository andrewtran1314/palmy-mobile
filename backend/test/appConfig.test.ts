import { describe, expect, it } from "vitest";
import { createHandler } from "../src/index";
import { InMemoryUsageCounter } from "../src/rateLimit";
import { fakeD1 } from "./fakeD1";

const empty = { minSupportedVersion: null, latestVersion: null, appStoreUrl: null, announcement: null };
const store = "https://apps.apple.com/us/app/palmy/id123456789";
const note = {
  id: "policy-1", severity: "important", title: { en: "Policy update", vi: "Cập nhật chính sách" },
  body: { en: "See what's new.", vi: "Xem nội dung mới." },
  ctaUrl: "https://palmy.example/privacy", ctaLabel: { en: "Read policy", vi: "Đọc chính sách" },
  expiresAt: "2026-12-21T00:00:00Z",
};

function setup(secret?: string) {
  const env = { DB: fakeD1(), ADMIN_SECRET: secret, CLIENT_KEY: "not-the-admin-key" } as Env;
  let now = new Date("2026-12-20T00:00:00Z");
  const h = createHandler({ env, now: () => now, counter: new InMemoryUsageCounter(), fetch });
  return {
    get: () => h.fetch(new Request("https://worker.test/v1/app/config", { headers: { "Accept-Language": "vi" } })),
    put: (body: unknown, token?: string) => h.fetch(new Request("https://worker.test/v1/admin/app-config", {
      method: "PUT", body: JSON.stringify(body),
      headers: token ? { Authorization: `Bearer ${token}` } : {},
    })),
    expire: () => { now = new Date(note.expiresAt); },
    env,
  };
}

describe("owner-published app config", () => {
  it("defaults to empty, has a public non-cacheable GET, and fails closed without an admin secret", async () => {
    const s = setup();
    const response = await s.get();
    expect(response.status).toBe(200);
    expect(response.headers.get("Cache-Control")).toBe("no-store");
    expect(await response.json()).toEqual(empty);
    expect((await s.put({ ...empty, announcement: note }, "any")).status).toBe(503);
    expect(await (await s.get()).json()).toEqual(empty);
  });

  it("only allows an owner to publish and retract; expires just the notice", async () => {
    const s = setup("admin-fixture");
    const config = { ...empty, minSupportedVersion: "1.2", latestVersion: "1.10.0", announcement: note, appStoreUrl: store };
    expect((await s.put(config)).status).toBe(401);
    expect((await s.put(config, "not-the-admin-key")).status).toBe(401);
    expect((await s.put(config, "admin-fixture")).status).toBe(200);
    expect(await (await s.get()).json()).toMatchObject({
      ...config, announcement: { ...note, expiresAt: "2026-12-21T00:00:00.000Z" },
    });
    s.expire();
    expect(await (await s.get()).json()).toEqual({ ...config, announcement: null });
    expect((await s.put(empty, "admin-fixture")).status).toBe(200);
    expect(await (await s.get()).json()).toEqual(empty);
  });

  it("rejects malformed or inconsistent config and a missing D1 table never returns an update rule", async () => {
    const s = setup("admin-fixture");
    const invalid = [
      { ...empty, minSupportedVersion: "2", latestVersion: "1.10", appStoreUrl: store },
      { ...empty, minSupportedVersion: "2beta", appStoreUrl: store },
      { ...empty, latestVersion: "1.10" },
      { ...empty, latestVersion: "1.10", appStoreUrl: "https://apps.apple.com.evil.test/app/id123" },
      { ...empty, announcement: { ...note, title: { en: "English only" } } },
      { ...empty, announcement: { ...note, expiresAt: "tomorrow" } },
      { ...empty, announcement: { ...note, ctaUrl: "http://palmy.example" } },
    ];
    for (const config of invalid) expect((await s.put(config, "admin-fixture")).status).toBe(400);
    expect(await (await s.get()).json()).toEqual(empty);
    await s.env.DB.prepare("DROP TABLE app_config").run();
    const response = await s.get();
    expect(response.status).toBe(503);
    expect(await response.json()).toEqual(empty);
  });
});
