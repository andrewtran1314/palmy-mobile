// @ts-nocheck — test helper: workers-types has no Node typings.
/// Minimal D1Database over node:sqlite — just the surface the worker uses:
/// prepare/bind/first/all/run and batch. Applies the real migration files so
/// tests exercise the production schema.
import { DatabaseSync } from "node:sqlite";
import { readFileSync, readdirSync } from "node:fs";
import { fileURLToPath } from "node:url";

class Stmt {
  private args: unknown[] = [];
  constructor(private db: DatabaseSync, private sql: string) {}
  bind(...args: unknown[]): this {
    this.args = args;
    return this;
  }
  private s() {
    const stmt = this.db.prepare(this.sql);
    return { stmt, args: this.args.map((a) => (a === undefined ? null : a)) as never[] };
  }
  async first<T>(): Promise<T | null> {
    const { stmt, args } = this.s();
    return (stmt.get(...args) ?? null) as T | null;
  }
  async all<T>(): Promise<{ results: T[] }> {
    return this.execute<T>();
  }
  execute<T>(): { results: T[] } {
    const { stmt, args } = this.s();
    return { results: stmt.all(...args) as T[] };
  }
  async run(): Promise<{ success: boolean }> {
    const { stmt, args } = this.s();
    stmt.run(...args);
    return { success: true };
  }
}

export function fakeD1(): D1Database {
  const inner = new DatabaseSync(":memory:");
  const dir = fileURLToPath(new URL("../migrations/", import.meta.url));
  for (const f of readdirSync(dir).filter((f) => f.endsWith(".sql")).sort()) {
    inner.exec(readFileSync(dir + f, "utf8"));
  }
  return {
    prepare: (sql: string) => new Stmt(inner, sql),
    batch: async (stmts: Stmt[]) => {
      inner.exec("BEGIN");
      try {
        const out = stmts.map((s) => s.execute());
        inner.exec("COMMIT");
        return out;
      } catch (error) {
        inner.exec("ROLLBACK");
        throw error;
      }
    },
  } as unknown as D1Database;
}

/// In-memory R2 bucket: put/get/delete/list over a Map.
export function fakeR2() {
  const objects = new Map<string, Uint8Array>();
  return {
    objects,
    async put(key: string, body: string | Uint8Array) {
      objects.set(key, typeof body === "string" ? new TextEncoder().encode(body) : body);
      return { key };
    },
    async get(key: string) {
      const body = objects.get(key);
      return body ? { body, size: body.length, httpMetadata: {} } : null;
    },
    async delete(keys: string | string[]) {
      for (const k of Array.isArray(keys) ? keys : [keys]) objects.delete(k);
    },
    async list(opts: { prefix?: string; cursor?: string } = {}) {
      const keys = [...objects.keys()].filter((k) => !opts.prefix || k.startsWith(opts.prefix));
      return { objects: keys.map((key) => ({ key })), truncated: false };
    },
  } as unknown as R2Bucket & { objects: Map<string, Uint8Array> };
}
