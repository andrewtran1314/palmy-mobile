import { jsonError } from "./auth";
import { optionalUserId } from "./plan";

/// POST /v1/diag — fire-and-forget client diagnostics. Soft auth: a crash
/// can precede sign-in, so the row keeps whatever session exists (or null).
/// Trace is capped server-side so a runaway client can't fill D1.
export async function diagPost(request: Request, env: Env): Promise<Response> {
  const body = (await request.json().catch(() => null)) as
    | { kind?: unknown; trace?: unknown; appVersion?: unknown }
    | null;
  const trace = typeof body?.trace === "string" ? body.trace.slice(0, 16_000) : "";
  if (!trace) return jsonError(400, "bad_request");
  const uid = await optionalUserId(request, env).catch(() => null);
  await env.DB.prepare(
    "INSERT INTO diag_events (user_id, kind, trace, app_version, created_at) VALUES (?, ?, ?, ?, ?)"
  )
    .bind(
      uid,
      typeof body?.kind === "string" ? body.kind.slice(0, 40) : "generic",
      trace,
      typeof body?.appVersion === "string" ? body.appVersion.slice(0, 40) : null,
      Date.now()
    )
    .run();
  return Response.json({ ok: true });
}
