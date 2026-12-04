import { describe, it, expect } from "vitest";
import { InMemorySyncStore, shouldApply } from "../src/syncStore";
import type { PushRecord } from "../src/syncStore";

function rec(tbl: string, id: string, updatedAt: number,
             extra: Partial<PushRecord> = {}): PushRecord {
  return { tbl, id, updatedAt, deletedAt: null, data: { title: `${tbl}-${id}` }, ...extra };
}

describe("LWW push/pull", () => {
  it("newer writes apply, older writes are stale", async () => {
    const s = new InMemorySyncStore();
    const r1 = await s.push("u1", [rec("item", "a", 100), rec("item", "b", 100)]);
    expect(r1.applied).toEqual(["a", "b"]);

    const r2 = await s.push("u1", [rec("item", "a", 150), rec("item", "b", 90)]);
    expect(r2.applied).toEqual(["a"]);
    expect(r2.stale).toEqual(["b"]);

    const page = await s.pull("u1", 0, 500);
    const a = page.records.find((r) => r.id === "a")!;
    const b = page.records.find((r) => r.id === "b")!;
    expect(a.updatedAt).toBe(150);
    expect(b.updatedAt).toBe(100);
  });

  it("soft deletes propagate as records", async () => {
    const s = new InMemorySyncStore();
    await s.push("u1", [rec("item", "a", 100)]);
    const r = await s.push("u1", [rec("item", "a", 200, { deletedAt: 200, data: {} })]);
    expect(r.applied).toEqual(["a"]);
    const page = await s.pull("u1", 0, 500);
    expect(page.records[0].deletedAt).toBe(200);
  });

  it("assigns monotonic server_seq and paginates by cursor", async () => {
    const s = new InMemorySyncStore();
    const batch = Array.from({ length: 5 }, (_, i) => rec("item", `i${i}`, 100 + i));
    await s.push("u1", batch);
    await s.push("u1", [rec("item", "i0", 500)]); // update → new seq

    const p1 = await s.pull("u1", 0, 2);
    expect(p1.records).toHaveLength(2);
    expect(p1.hasMore).toBe(true);
    // i0's update replaced its row and moved it to seq 6 — seqs run 2..6.
    expect(p1.records.map((r) => r.serverSeq)).toEqual([2, 3]);

    const p2 = await s.pull("u1", p1.nextCursor, 3);
    expect(p2.hasMore).toBe(false);
    const all = [...p1.records, ...p2.records];
    const seqs = all.map((r) => r.serverSeq);
    expect(seqs).toEqual([2, 3, 4, 5, 6]);
    // The updated i0 carries the latest seq → last record.
    expect(all[all.length - 1]).toMatchObject({ id: "i0", updatedAt: 500 });
  });

  it("users are isolated", async () => {
    const s = new InMemorySyncStore();
    await s.push("u1", [rec("item", "a", 100)]);
    await s.push("u2", [rec("item", "a", 100)]);
    const p1 = await s.pull("u1", 0, 500);
    const p2 = await s.pull("u2", 0, 500);
    expect(p1.records).toHaveLength(1);
    expect(p2.records).toHaveLength(1);
    expect(p1.records[0].serverSeq).toBe(1);
    expect(p2.records[0].serverSeq).toBe(1); // seq is per-user
  });
});

describe("shouldApply", () => {
  it("is a strict greater-than", () => {
    expect(shouldApply(2, 1)).toBe(true);
    expect(shouldApply(1, 1)).toBe(false);
    expect(shouldApply(1, 2)).toBe(false);
    expect(shouldApply(1, null)).toBe(true);
  });
});
