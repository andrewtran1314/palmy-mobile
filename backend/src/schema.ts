const KINDS = new Set(["bill", "receipt", "travel", "document", "note", "photo", "other"]);
const VALUE_TYPES = new Set(["text", "money", "date", "dateTime"]);

function isObj(v: unknown): v is Record<string, unknown> {
  return typeof v === "object" && v !== null && !Array.isArray(v);
}

function isStr(v: unknown): v is string {
  return typeof v === "string";
}

function isNum(v: unknown): v is number {
  return typeof v === "number" && Number.isFinite(v);
}

export function isExtractionResult(v: unknown): boolean {
  if (!isObj(v)) return false;
  if (!isNum(v.schemaVersion)) return false;
  if (!isStr(v.kind) || !KINDS.has(v.kind)) return false;
  if (!isStr(v.title) || !isStr(v.summary) || !isStr(v.language)) return false;
  if (!Array.isArray(v.fields)) return false;
  return v.fields.every(
    (f) =>
      isObj(f) &&
      isStr(f.key) &&
      isStr(f.value) &&
      isStr(f.valueType) &&
      VALUE_TYPES.has(f.valueType) &&
      isNum(f.confidence)
  );
}

export function isQueryFilter(v: unknown): boolean {
  if (!isObj(v)) return false;
  if (!isStr(v.keywords)) return false;
  if (v.kind !== null && !(isStr(v.kind) && KINDS.has(v.kind))) return false;
  for (const k of ["dateFrom", "dateTo"] as const) {
    const d = v[k];
    if (d !== null && !(isStr(d) && /^\d{4}-\d{2}-\d{2}$/.test(d))) return false;
  }
  if (!isObj(v.fieldEquals)) return false;
  return Object.values(v.fieldEquals).every(isStr);
}

export function isReminder(v: unknown): boolean {
  if (!isObj(v)) return false;
  if (!isStr(v.title)) return false;
  if (v.anchorFieldKey !== null && !isStr(v.anchorFieldKey)) return false;
  if (v.offsetSeconds !== null && !isNum(v.offsetSeconds)) return false;
  if (v.fireAt !== null && !isStr(v.fireAt)) return false;
  return true;
}
