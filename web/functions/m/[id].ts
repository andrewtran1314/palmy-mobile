/// Public meeting share page: palmyapp.com/m/<id>
/// Fetches the snapshot from the Worker (token is the capability) and renders
/// a standalone read page — summary, key points, decisions, action items, and
/// the transcript only when the sharer opted in.

type Env = { PALMY_API_URL?: string; TURNSTILE_SITE_KEY?: string; TURNSTILE_SECRET?: string };
type Context = { request: Request; env: Env; params: { id: string } };

/// Session: the Pages Function holds the Worker's viewer token in an HttpOnly
/// cookie (scoped to this share's path, 24h) and forwards it as Authorization.
const cookieName = (id: string) => `palmy_m_${id}`;
const readCookie = (req: Request, name: string) =>
  new RegExp(`(?:^|;\\s*)${name.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}=([^;]*)`)
    .exec(req.headers.get("Cookie") ?? "")?.[1] ?? "";

/// Turnstile — Cloudflare's bot check on the PIN form (managed mode). When
/// TURNSTILE_* env vars aren't set the widget/verify are skipped gracefully.
async function turnstileOk(env: Env, request: Request, token: string): Promise<boolean> {
  if (!env.TURNSTILE_SECRET) return true;
  if (!token) return false;
  const form = new FormData();
  form.set("secret", env.TURNSTILE_SECRET);
  form.set("response", token);
  form.set("remoteip", request.headers.get("CF-Connecting-IP") ?? "");
  try {
    const res = await fetch("https://challenges.cloudflare.com/turnstile/v0/siteverify", {
      method: "POST", body: form,
    });
    return ((await res.json()) as { success?: boolean }).success === true;
  } catch { return false; }
}

interface ShareSnapshot {
  v: number;
  title: string;
  date: string;
  durationSec: number | null;
  language: string | null;
  summary: string;
  keyPoints: string[];
  decisions: string[];
  actionItems: { who?: string; what?: string; due?: string }[];
  transcript?: string;
}

const esc = (s: string) =>
  s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")
   .replace(/"/g, "&quot;").replace(/'/g, "&#39;");

function metaLine(s: ShareSnapshot): string {
  const bits: string[] = [];
  const d = new Date(s.date);
  if (!isNaN(d.getTime())) {
    bits.push(new Intl.DateTimeFormat("en-US", {
      weekday: "short", day: "numeric", month: "short", year: "numeric",
    }).format(d));
  }
  if (s.durationSec && s.durationSec > 0) bits.push(`${Math.round(s.durationSec / 60)} min`);
  return bits.map(esc).join(" · ");
}

/// Summary fields may carry the structured MeetingSummaryResult JSON
/// ({title, sections:[{heading, paragraph, bullets}]}) rather than rendered
/// text — expand those into headed blocks so the page never shows raw JSON.
function renderSummary(raw: string): string {
  const trimmed = raw.trim();
  if (trimmed.startsWith("{")) {
    try {
      const j = JSON.parse(trimmed) as {
        sections?: { heading?: string; paragraph?: string; bullets?: string[] }[];
      };
      if (Array.isArray(j.sections)) {
        return j.sections.map((sec) =>
          (sec.heading ? `<h3>${esc(sec.heading)}</h3>` : "")
          + (sec.paragraph ? `<p>${esc(sec.paragraph)}</p>` : "")
          + (sec.bullets?.length
              ? `<ul>${sec.bullets.map((b) => `<li>${esc(b)}</li>`).join("")}</ul>`
              : "")
        ).join("");
      }
    } catch { /* not JSON — fall back to paragraphs */ }
  }
  return trimmed.split(/\n{2,}/)
    .map((p) => `<p>${esc(p).replace(/\n/g, "<br>")}</p>`).join("");
}

function render(s: ShareSnapshot): string {
  const lang = s.language?.startsWith("vi") ? "vi" : "en";
  const summary = renderSummary(s.summary);
  const list = (items: string[]) =>
    `<ul>${items.map((i) => `<li>${esc(i)}</li>`).join("")}</ul>`;
  const actions = s.actionItems.map((a) => {
    const what = esc(a.what ?? "");
    const who = a.who ? `<b>${esc(a.who)}</b> — ` : "";
    const due = a.due ? ` <span class="due">${esc(a.due)}</span>` : "";
    return `<li>${who}${what}${due}</li>`;
  }).join("");
  const transcript = s.transcript
    ? `<details class="transcript"><summary>Transcript</summary><pre>${esc(s.transcript)}</pre></details>`
    : "";

  return `<!doctype html>
<html lang="${lang}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex, nofollow">
<title>${esc(s.title)} — Palmy</title>
<meta property="og:title" content="${esc(s.title)}">
<meta property="og:description" content="Meeting notes shared via Palmy">
<meta property="og:type" content="article">
<style>
:root {
  color-scheme: light dark;
  --bg: #faf9f7; --surface: #fff; --fg: #1a1814; --fg-muted: #625d55;
  --border: #ded9cf; --accent: #f2a900; --accent-soft: #f7e3b5;
}
@media (prefers-color-scheme: dark) {
  :root {
    --bg: #121110; --surface: #1b1a18; --fg: #edeae4; --fg-muted: #a39e95;
    --border: #403d35; --accent: #ffc233; --accent-soft: #413317;
  }
}
* { box-sizing: border-box; }
body {
  margin: 0; background: var(--bg); color: var(--fg);
  font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
  font-size: 16px; line-height: 1.6;
}
.topbar {
  border-bottom: 1px solid var(--border);
  padding: 14px 20px; display: flex; align-items: center; gap: 12px;
}
.wordmark {
  display: flex; align-items: center; gap: 8px;
  font-weight: 700; font-size: 17px; color: var(--fg); text-decoration: none;
}
.wordmark img { width: 24px; height: 26px; }
.tag { margin-left: auto; font-size: 13px; color: var(--fg-muted); }
main { max-width: 640px; margin: 0 auto; padding: 40px 20px 64px; }
h1 { font-size: 28px; line-height: 1.25; letter-spacing: -0.02em; margin: 0 0 8px; }
.meta { color: var(--fg-muted); font-size: 14px; margin-bottom: 28px; }
section { border-top: 1px solid var(--border); padding: 20px 0; }
section:first-of-type { border-top: 0; padding-top: 0; }
h2 {
  font-size: 12px; font-weight: 600; letter-spacing: 0.06em;
  text-transform: uppercase; color: var(--fg-muted); margin: 0 0 10px;
}
h3 { font-size: 16px; font-weight: 650; margin: 16px 0 6px; }
h3:first-child { margin-top: 0; }
p { margin: 0 0 12px; }
ul { margin: 0; padding-left: 20px; }
li { margin-bottom: 8px; }
.due { color: var(--fg-muted); font-size: 14px; }
.transcript summary {
  cursor: pointer; font-weight: 600; color: var(--fg);
  padding: 6px 0; list-style-position: outside;
}
.transcript pre {
  white-space: pre-wrap; font-family: inherit; font-size: 14px;
  color: var(--fg-muted); margin: 12px 0 0;
}
footer {
  margin-top: 48px; padding-top: 20px; border-top: 1px solid var(--border);
  font-size: 13px; color: var(--fg-muted);
}
footer a { color: var(--fg); text-decoration: none; border-bottom: 1px solid var(--accent); }
</style>
</head>
<body>
<header class="topbar">
  <a class="wordmark" href="/"><img src="/palmy/mascot.webp" alt="">Palmy</a>
  <span class="tag">Shared meeting</span>
</header>
<main>
  <h1>${esc(s.title)}</h1>
  <div class="meta">${metaLine(s)}</div>
  ${summary ? `<section>${summary}</section>` : ""}
  ${s.keyPoints.length ? `<section><h2>Key points</h2>${list(s.keyPoints)}</section>` : ""}
  ${s.decisions.length ? `<section><h2>Decisions</h2>${list(s.decisions)}</section>` : ""}
  ${s.actionItems.length ? `<section><h2>Action items</h2><ul>${actions}</ul></section>` : ""}
  ${transcript}
  <footer>
    Shared via <a href="/">Palmy</a> — meetings stay private unless you share them.
  </footer>
</main>
</body>
</html>`;
}

// Public identifier — shipped to the client inside the widget markup anyway.
const TURNSTILE_SITE_KEY_FALLBACK = "0x4AAAAAAHBFcJ5mVI03lRqh";

function pinPage(env: Env, id: string, error: "" | "pin" | "bot"): string {
  const sitekey = env.TURNSTILE_SITE_KEY ?? TURNSTILE_SITE_KEY_FALLBACK;
  const errMsg = error === "pin" ? "Incorrect code — try again."
    : error === "bot" ? "Verification failed — try again." : "";
  return `<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
<title>Private meeting — Palmy</title>
${sitekey ? '<script src="https://challenges.cloudflare.com/turnstile/v0/api.js" async defer></script>' : ""}
<style>
:root{color-scheme:light dark;--bg:#faf9f7;--surface:#fff;--fg:#1a1814;--fg-muted:#625d55;
--border:#ded9cf;--accent:#f2a900;--danger:#c0392b}
@media (prefers-color-scheme:dark){:root{--bg:#121110;--surface:#1b1a18;--fg:#edeae4;
--fg-muted:#a39e95;--border:#403d35;--accent:#ffc233;--danger:#ff6b5e}}
*{box-sizing:border-box}
body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;
background:var(--bg);color:var(--fg);
font:16px/1.6 -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif}
main{max-width:380px;width:100%;padding:24px;text-align:center}
img.logo{width:44px;height:48px;margin-bottom:12px}
h1{font-size:22px;margin:0 0 6px;letter-spacing:-0.01em}
p.sub{color:var(--fg-muted);margin:0 0 24px;font-size:14px}
input[name=pin]{width:100%;padding:14px 16px;font-size:26px;letter-spacing:0.4em;
text-align:center;border:1.5px solid var(--border);border-radius:12px;
background:var(--surface);color:var(--fg);outline:none;font-variant-numeric:tabular-nums}
input[name=pin]:focus{border-color:var(--accent)}
input[name=pin]::placeholder{letter-spacing:0.4em;color:var(--fg-muted);opacity:.5}
button{width:100%;margin-top:14px;padding:14px;font-size:16px;font-weight:600;
border:0;border-radius:12px;background:var(--accent);color:#141310;cursor:pointer}
button:hover{filter:brightness(1.05)}
.err{color:var(--danger);font-size:14px;margin:12px 0 0;min-height:20px}
.cf-turnstile{margin-top:16px;display:flex;justify-content:center}
p.foot{margin-top:28px;font-size:13px;color:var(--fg-muted)}
</style></head>
<body><main>
<img class="logo" src="/palmy/mascot.webp" alt="">
<h1>This meeting is private</h1>
<p class="sub">Enter the 6-digit code the owner gave you.</p>
<form method="post" action="/m/${esc(id)}">
  <input name="pin" inputmode="numeric" pattern="[0-9]*" maxlength="6"
         autocomplete="one-time-code" placeholder="••••••" required autofocus>
  ${sitekey ? `<div class="cf-turnstile" data-sitekey="${esc(sitekey)}" data-theme="auto"></div>` : ""}
  <button type="submit">View meeting</button>
  <div class="err">${esc(errMsg)}</div>
</form>
<p class="foot">Shared via <a href="/" style="color:var(--fg);border-bottom:1px solid var(--accent);text-decoration:none">Palmy</a></p>
</main></body></html>`;
}

function gone(): string {
  return `<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
<title>Link unavailable — Palmy</title>
<style>body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;
background:#faf9f7;color:#1a1814;font:16px/1.6 -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif}
main{max-width:420px;padding:20px;text-align:center}h1{font-size:22px;margin:0 0 8px}
p{color:#625d55}a{color:#1a1814}</style></head>
<body><main><h1>This link isn't available</h1>
<p>It may have expired or been revoked by the owner.</p>
<p><a href="/">Go to Palmy</a></p></main></body></html>`;
}

const html = (body: string, status: number, extra: Record<string, string> = {}) =>
  new Response(body, {
    status,
    headers: { "Content-Type": "text/html; charset=utf-8", "X-Robots-Tag": "noindex",
               "Cache-Control": "private, no-store", ...extra },
  });

export async function onRequestGet({ request, env, params }: Context): Promise<Response> {
  const id = String(params.id ?? "");
  if (!/^[A-Za-z0-9_-]{16,32}$/.test(id)) return html(gone(), 404);
  const api = env.PALMY_API_URL ?? "https://palmy-proxy.andrew-tran131415.workers.dev";
  const viewer = readCookie(request, cookieName(id));
  try {
    const res = await fetch(`${api}/v1/share/${id}`, {
      headers: viewer ? { Authorization: `Bearer ${viewer}` } : {},
    });
    if (res.ok) return html(render((await res.json()) as ShareSnapshot), 200);
    if (res.status === 401) return html(pinPage(env, id, ""), 401);
    if (res.status === 429) return html(gone(), 429);
  } catch { /* fall through to gone() */ }
  return html(gone(), 404);
}

/// PIN submit: Turnstile first (bot gate), then Worker verify, then a scoped
/// HttpOnly cookie keeps the viewer session for 24h.
export async function onRequestPost({ request, env, params }: Context): Promise<Response> {
  const id = String(params.id ?? "");
  if (!/^[A-Za-z0-9_-]{16,32}$/.test(id)) return html(gone(), 404);
  const api = env.PALMY_API_URL ?? "https://palmy-proxy.andrew-tran131415.workers.dev";
  const form = await request.formData().catch(() => null);
  if (!form) return html(pinPage(env, id, ""), 400);
  const pin = String(form.get("pin") ?? "").trim();
  const tsToken = String(form.get("cf-turnstile-response") ?? "");
  if (!/^\d{6}$/.test(pin) || !(await turnstileOk(env, request, tsToken))) {
    return html(pinPage(env, id, "bot"), 401);
  }
  const res = await fetch(`${api}/v1/share/${id}/verify`, {
    method: "POST", body: JSON.stringify({ pin }),
    headers: { "Content-Type": "application/json" },
  });
  if (!res.ok) return html(pinPage(env, id, "pin"), res.status === 429 ? 429 : 401);
  const { token, expiresAt } = (await res.json()) as { token: string; expiresAt: number };
  const maxAge = Math.max(60, Math.floor((expiresAt - Date.now()) / 1000));
  const cookie = `${cookieName(id)}=${token}; HttpOnly; Secure; SameSite=Lax; ` +
    `Path=/m/${id}; Max-Age=${maxAge}`;
  return new Response(null, {
    status: 303,
    headers: { Location: `/m/${id}`, "Set-Cookie": cookie },
  });
}
