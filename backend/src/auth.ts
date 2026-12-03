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
