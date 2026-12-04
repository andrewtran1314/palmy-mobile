export interface UsageCounter {
  increment(deviceKey: string, bucket: string, day: string): Promise<number>;
}

export const LIMITS: Record<string, number> = {
  extract: 50,
  ocr: 50,
  parse: 200,
};

export function utcDay(now: Date): string {
  return now.toISOString().slice(0, 10);
}

export function retryAfterSeconds(now: Date): number {
  const next = new Date(now);
  next.setUTCHours(24, 0, 0, 0);
  return Math.ceil((next.getTime() - now.getTime()) / 1000);
}

export class InMemoryUsageCounter implements UsageCounter {
  private counts = new Map<string, number>();

  increment(deviceKey: string, bucket: string, day: string): Promise<number> {
    const key = `${deviceKey}|${bucket}|${day}`;
    const n = (this.counts.get(key) ?? 0) + 1;
    this.counts.set(key, n);
    return Promise.resolve(n);
  }
}

export class DOUsageCounter implements UsageCounter {
  constructor(private namespace: DurableObjectNamespace) {}

  increment(deviceKey: string, bucket: string, day: string): Promise<number> {
    const stub = this.namespace.get(this.namespace.idFromName(deviceKey)) as unknown as {
      increment(bucket: string, day: string): Promise<number>;
    };
    return stub.increment(bucket, day);
  }
}

// DurableObject only exists inside the Workers runtime; tests import this
// module under plain Node, so fall back to an empty base class there.
interface DurableObjectBaseCtor {
  new (ctx: DurableObjectState, env: Env): { ctx: DurableObjectState };
}
const DurableObjectBase: DurableObjectBaseCtor =
  (globalThis as any).DurableObject ??
  (class {
    constructor(public ctx: DurableObjectState, _env: Env) {}
  } as any);

export class UsageCounterDO extends DurableObjectBase {
  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    ctx.storage.sql.exec(
      "CREATE TABLE IF NOT EXISTS counts (bucket TEXT NOT NULL, day TEXT NOT NULL, n INTEGER NOT NULL, PRIMARY KEY (bucket, day))"
    );
  }

  increment(bucket: string, day: string): Promise<number> {
    const rows = this.ctx.storage.sql
      .exec(
        "INSERT INTO counts (bucket, day, n) VALUES (?, ?, 1) " +
          "ON CONFLICT (bucket, day) DO UPDATE SET n = n + 1 RETURNING n",
        bucket,
        day
      )
      .toArray();
    return Promise.resolve(rows[0].n as number);
  }
}

/// Global daily caps under the fixed device key "__global__" — protects the
/// owner's provider balance while device tokens are trivially rotatable.
export const GLOBAL_DEVICE_KEY = "__global__";

export const GLOBAL_LIMITS: Record<string, number> = {
  extract: 300,
  ocr: 300,
  parse: 1000,
};

export function globalLimit(bucket: string, env: Env): number {
  const raw =
    bucket === "extract" ? env.GLOBAL_EXTRACT_CAP
    : bucket === "ocr" ? env.GLOBAL_OCR_CAP
    : env.GLOBAL_PARSE_CAP;
  const n = raw === undefined ? NaN : Number(raw);
  return Number.isFinite(n) && n > 0 ? n : GLOBAL_LIMITS[bucket];
}
