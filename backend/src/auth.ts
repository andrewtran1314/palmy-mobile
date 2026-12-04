export function authenticate(request: Request, env: Env): { deviceKey: string } | Response {
  const token = request.headers.get("X-Device-Token");
  if (!token || token.trim() === "") {
    return jsonError(401, "missing_device_token");
  }
  if (env.APP_ATTEST_MODE === "on") {
    // TODO: verify App Attest assertion once the owner's Apple Developer
    // account is configured. Until then reject rather than trust blindly.
    return jsonError(401, "app_attest_not_configured");
  }
  return { deviceKey: token };
}

export function jsonError(status: number, error: string): Response {
  return Response.json({ error }, { status });
}

/// Shared-secret guard for the pre-App-Attest deploy. When CLIENT_KEY is set
/// every request must carry X-Palmy-Key equal to it; compared via SHA-256
/// digests so the compare time doesn't leak the prefix. Never logged.
export async function checkClientKey(request: Request, env: Env): Promise<Response | null> {
  const expected = env.CLIENT_KEY;
  if (!expected) return null;
  const given = request.headers.get("X-Palmy-Key") ?? "";
  const enc = new TextEncoder();
  const [a, b] = await Promise.all([
    crypto.subtle.digest("SHA-256", enc.encode(given)),
    crypto.subtle.digest("SHA-256", enc.encode(expected)),
  ]);
  const x = new Uint8Array(a);
  const y = new Uint8Array(b);
  let diff = 0;
  for (let i = 0; i < x.length; i++) diff |= x[i] ^ y[i];
  return diff === 0 ? null : jsonError(401, "bad_client_key");
}
