/// Public meeting share page: palmyapp.com/m/<id>
/// Fetches the snapshot from the Worker (token is the capability) and renders
/// a standalone read page — summary, key points, decisions, action items, and
/// the transcript only when the sharer opted in.

type Env = { PALMY_API_URL?: string };
type Context = { request: Request; env: Env; params: { id: string } };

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

function render(s: ShareSnapshot): string {
  const lang = s.language?.startsWith("vi") ? "vi" : "en";
  const summary = s.summary.trim().split(/\n{2,}/)
    .map((p) => `<p>${esc(p).replace(/\n/g, "<br>")}</p>`).join("");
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

export async function onRequestGet({ env, params }: Context): Promise<Response> {
  const id = String(params.id ?? "");
  if (!/^[A-Za-z0-9_-]{16,32}$/.test(id)) {
    return new Response(gone(), { status: 404, headers: { "Content-Type": "text/html; charset=utf-8" } });
  }
  const api = env.PALMY_API_URL ?? "https://palmy-proxy.andrew-tran131415.workers.dev";
  let snap: ShareSnapshot | null = null;
  try {
    const res = await fetch(`${api}/v1/share/${id}`);
    if (res.ok) snap = await res.json();
  } catch { /* fall through to gone() */ }

  if (!snap) {
    return new Response(gone(), { status: 404, headers: { "Content-Type": "text/html; charset=utf-8" } });
  }
  return new Response(render(snap), {
    headers: {
      "Content-Type": "text/html; charset=utf-8",
      "Cache-Control": "private, no-store",
      "X-Robots-Tag": "noindex",
    },
  });
}
