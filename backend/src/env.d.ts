interface Env {
  APP_ATTEST_MODE?: string;
  CLIENT_KEY?: string;
  LLM_PROVIDER?: string;
  LLM_API_KEY?: string;
  LLM_MODEL?: string;
  OCR_API_KEY?: string;
  OCR_MODEL?: string;
  GLOBAL_EXTRACT_CAP?: string;
  GLOBAL_OCR_CAP?: string;
  GLOBAL_PARSE_CAP?: string;
  GLOBAL_EMBED_CAP?: string;
  SONIOX_API_KEY?: string;
  GOOGLE_CLIENT_IDS?: string;
  USAGE_COUNTER: DurableObjectNamespace;
  DB: D1Database;
  FILES?: R2Bucket;
}
