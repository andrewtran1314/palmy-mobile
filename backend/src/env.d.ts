interface Env {
  APP_ATTEST_MODE?: string;
  LLM_PROVIDER?: string;
  LLM_API_KEY?: string;
  LLM_MODEL?: string;
  OCR_API_KEY?: string;
  OCR_MODEL?: string;
  USAGE_COUNTER: DurableObjectNamespace;
}
