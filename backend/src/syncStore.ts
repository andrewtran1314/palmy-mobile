/// Sync storage: an injectable interface so the LWW logic is unit-testable —
/// InMemorySyncStore in vitest, D1SyncStore in production.

export interface PushRecord {
  tbl: string;
  id: string;
  updatedAt: number;
  deletedAt: number | null;
  deviceId?: string;
  data: unknown;
}

export interface StoredRecord extends PushRecord {
  serverSeq: number;
}

export interface PushResult {
  applied: string[];
  stale: string[];
}

export interface PullResult {
  records: StoredRecord[];
  nextCursor: number;
  hasMore: boolean;
  /// True when tombstones were purged past the client's cursor — the client
  /// must do a full re-pull and drop orphans the server forgot.
  resync?: boolean;
}

export interface SyncStore {
  push(userId: string, records: PushRecord[]): Promise<PushResult>;
  pull(userId: string, cursor: number, limit: number): Promise<PullResult>;
  /// Lowest live server_seq for this user — cursors below it are stale.
  purgedBeforeSeq(userId: string): Promise<number>;
}

/// Pure LWW decision shared by both implementations.
export function shouldApply(incomingUpdatedAt: number, storedUpdatedAt: number | null): boolean {
  return storedUpdatedAt === null || incomingUpdatedAt > storedUpdatedAt;
}

export class D1SyncStore implements SyncStore {
  constructor(private db: D1Database) {}

  async push(userId: string, records: PushRecord[]): Promise<PushResult> {
    const applied: string[] = [];
    const stale: string[] = [];
    const seqRow = await this.db
      .prepare("SELECT COALESCE(MAX(server_seq), 0) AS m FROM records WHERE user_id = ?")
      .bind(userId)
      .first<{ m: number }>();
    let seq = seqRow?.m ?? 0;

    const stmts: D1PreparedStatement[] = [];
    for (const r of records) {
      const existing = await this.db
        .prepare("SELECT updated_at FROM records WHERE user_id = ? AND tbl = ? AND id = ?")
        .bind(userId, r.tbl, r.id)
        .first<{ updated_at: number }>();
      if (!shouldApply(r.updatedAt, existing?.updated_at ?? null)) {
        stale.push(r.id);
        continue;
      }
      seq += 1;
      stmts.push(
        this.db
          .prepare(
            "INSERT INTO records (user_id, tbl, id, updated_at, deleted_at, device_id, data, server_seq) " +
              "VALUES (?, ?, ?, ?, ?, ?, ?, ?) " +
              "ON CONFLICT (user_id, tbl, id) DO UPDATE SET " +
              "updated_at = excluded.updated_at, deleted_at = excluded.deleted_at, " +
              "device_id = excluded.device_id, data = excluded.data, server_seq = excluded.server_seq"
          )
          .bind(userId, r.tbl, r.id, r.updatedAt, r.deletedAt,
                r.deviceId ?? null,
                r.deletedAt == null ? JSON.stringify(r.data) : null, seq)
      );
      applied.push(r.id);
    }
    if (stmts.length) await this.db.batch(stmts);
    return { applied, stale };
  }

  async pull(userId: string, cursor: number, limit: number): Promise<PullResult> {
    // limit+1 so hasMore doesn't need a COUNT.
    const { results } = await this.db
      .prepare(
        "SELECT tbl, id, updated_at, deleted_at, device_id, data, server_seq FROM records " +
          "WHERE user_id = ? AND server_seq > ? ORDER BY server_seq LIMIT ?"
      )
      .bind(userId, cursor, limit + 1)
      .all();
    const rows = (results ?? []) as unknown as {
      tbl: string; id: string; updated_at: number; deleted_at: number | null;
      device_id: string | null; data: string | null; server_seq: number;
    }[];
    const hasMore = rows.length > limit;
    const page = rows.slice(0, limit);
    return {
      records: page.map((r) => ({
        tbl: r.tbl,
        id: r.id,
        updatedAt: r.updated_at,
        deletedAt: r.deleted_at,
        deviceId: r.device_id ?? undefined,
        // Tombstones carry no content — an empty payload + deletedAt is the
        // wire shape the app reads as "delete locally".
        data: r.data == null ? {} : JSON.parse(r.data),
        serverSeq: r.server_seq,
      })),
      nextCursor: page.length ? page[page.length - 1].server_seq : cursor,
      hasMore,
    };
  }

  async purgedBeforeSeq(userId: string): Promise<number> {
    const row = await this.db
      .prepare("SELECT purged_before_seq AS p FROM user_sync_state WHERE user_id = ?")
      .bind(userId)
      .first<{ p: number }>();
    return row?.p ?? 0;
  }
}

export class InMemorySyncStore implements SyncStore {
  private rows = new Map<string, Map<string, StoredRecord>>();
  private seqs = new Map<string, number>();
  private purged = new Map<string, number>();

  async push(userId: string, records: PushRecord[]): Promise<PushResult> {
    const applied: string[] = [];
    const stale: string[] = [];
    let table = this.rows.get(userId);
    if (!table) {
      table = new Map();
      this.rows.set(userId, table);
    }
    let seq = this.seqs.get(userId) ?? 0;
    for (const r of records) {
      const key = `${r.tbl}|${r.id}`;
      const existing = table.get(key);
      if (!shouldApply(r.updatedAt, existing?.updatedAt ?? null)) {
        stale.push(r.id);
        continue;
      }
      seq += 1;
      // Deleted records keep only their tombstone — no content is stored.
      table.set(key, {
        ...r,
        data: r.deletedAt == null ? r.data : null,
        serverSeq: seq,
      });
      applied.push(r.id);
    }
    this.seqs.set(userId, seq);
    return { applied, stale };
  }

  /// Test helper: hard-delete tombstones older than cutoff (mirrors the
  /// D1 cron purge) and raise the user's purge watermark.
  purgeTombstones(userId: string, cutoff: number): void {
    const table = this.rows.get(userId);
    if (!table) return;
    let maxSeq = this.purged.get(userId) ?? 0;
    for (const [k, r] of table) {
      if (r.deletedAt != null && r.deletedAt < cutoff) {
        maxSeq = Math.max(maxSeq, r.serverSeq);
        table.delete(k);
      }
    }
    this.purged.set(userId, maxSeq);
  }

  async purgedBeforeSeq(userId: string): Promise<number> {
    return this.purged.get(userId) ?? 0;
  }

  /// Test helper: the raw stored row, NULL-data tombstones and all.
  stored(userId: string, tbl: string, id: string): StoredRecord | undefined {
    return this.rows.get(userId)?.get(`${tbl}|${id}`);
  }

  async pull(userId: string, cursor: number, limit: number): Promise<PullResult> {
    const all = [...(this.rows.get(userId)?.values() ?? [])]
      .filter((r) => r.serverSeq > cursor)
      .sort((a, b) => a.serverSeq - b.serverSeq);
    const page = all.slice(0, limit);
    return {
      // Wire parity with D1: tombstones go over the wire as empty data.
      records: page.map((r) => ({ ...r, data: r.data ?? {} })),
      nextCursor: page.length ? page[page.length - 1].serverSeq : cursor,
      hasMore: all.length > limit,
    };
  }
}
