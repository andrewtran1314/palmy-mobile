interface Env {
  APP_ATTEST_MODE?: string;
  CLIENT_KEY?: string;
  ADMIN_SECRET?: string;
  USAGE_CARRYOVER_PEPPER?: string;
  LLM_PROVIDER?: string;
  LLM_API_KEY?: string;
  LLM_MODEL?: string;
  GEMINI_API_KEY?: string;
  /// Alternate provider used once when the primary LLM times out.
  QWEN_API_KEY?: string;
  QWEN_MODEL?: string;
  OCR_API_KEY?: string;
  OCR_MODEL?: string;
  GLOBAL_EXTRACT_CAP?: string;
  GLOBAL_OCR_CAP?: string;
  GLOBAL_PARSE_CAP?: string;
  GLOBAL_EMBED_CAP?: string;
  GLOBAL_POLISH_CAP?: string;
  SONIOX_API_KEY?: string;
  DEEPGRAM_API_KEY?: string;
  GOOGLE_CLIENT_IDS?: string;
  /// RevenueCat: Authorization-header secret for /v1/revenuecat/webhook and
  /// the REST secret key for /v1/plan/refresh. Unset → everyone stays Free.
  RC_WEBHOOK_SECRET?: string;
  RC_SECRET_KEY?: string;
  USAGE_COUNTER: DurableObjectNamespace;
  DB: D1Database;
  FILES?: R2Bucket;
  /// Optional contact shown on the public /terms and /privacy pages.
  SUPPORT_EMAIL?: string;
  RESEND_API_KEY?: string;
  EMAIL_FROM?: string;
}
