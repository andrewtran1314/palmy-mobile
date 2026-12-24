/// Deferred meeting transcription over Soniox's async file API:
///   POST /v1/stt/async        — raw m4a bytes → {jobId}
///   POST /v1/stt/async/status — {jobId} → queued|processing|done|error
/// The app records meetings while offline into AAC segments and uploads
/// them here when the network returns; Apple on-device recognition is the
/// client-side fallback when STT is unconfigured or over quota.

import { jsonError } from "./auth";
import {
  addUsage,
  quotaError,
  voiceExceeded,
  type UsageGate,
} from "./usage";

export const MAX_STT_BYTES = 25 * 1024 * 1024;
const SONIOX_BASE = "https://api.soniox.com";
const SONIOX_MODEL = "stt-async-v6";
/// New utterance when consecutive tokens pause this long (seconds).
const UTTERANCE_GAP_S = 1.0;
const SENTENCE_END = /[.?!。？！]$/;

export interface SttDeps {
  env: Env;
  fetch: typeof fetch;
}

interface SonioxToken {
  text?: string;
  start_ms?: number;
  end_ms?: number;
  /// Diarized speaker — "1","2",… or a number depending on the model
  /// version. Only present with enable_speaker_diarization.
  speaker?: string | number;
}

/// jobId packs the transcription + uploaded file ids so the status call
/// can clean up the file without a lookup table.
function packJobId(transcriptionId: string, fileId: string): string {
  return `${transcriptionId}:${fileId}`;
}

function unpackJobId(jobId: string): { trId: string; fileId: string } | null {
  const i = jobId.indexOf(":");
  if (i <= 0 || i === jobId.length - 1) return null;
  return { trId: jobId.slice(0, i), fileId: jobId.slice(i + 1) };
}

async function sonioxDelete(deps: SttDeps, path: string): Promise<void> {
  try {
    await deps.fetch(`${SONIOX_BASE}${path}`, {
      method: "DELETE",
      headers: { authorization: `Bearer ${deps.env.SONIOX_API_KEY}` },
    });
  } catch {
    // best-effort cleanup
  }
}

/// Deepgram prerecorded: sync {status:"done"} reply. Returns null on any
/// failure so the caller falls through to the Soniox job path.
async function deepgramAsync(bytes: Uint8Array, language: string | undefined,
                             deps: SttDeps): Promise<
  { status: "done";
    segments: { start: number; text: string; speaker?: number }[];
    duration: number } | null> {
  if (!deps.env.DEEPGRAM_API_KEY) return null;
  const lang = language?.trim() || "multi";
  const url = "https://api.deepgram.com/v1/listen?model=nova-3" +
    "&smart_format=true&punctuate=true&utterances=true&diarize=true" +
    `&language=${encodeURIComponent(lang)}` +
    (lang === "multi" ? "&language_hint=vi&language_hint=en" : "");
  let res: Response;
  try {
    res = await deps.fetch(url, {
      method: "POST",
      headers: {
        authorization: `Token ${deps.env.DEEPGRAM_API_KEY}`,
        "content-type": "audio/mp4",
      },
      body: bytes,
    });
  } catch {
    return null;
  }
  if (!res.ok) return null;
  const data = (await res.json().catch(() => null)) as {
    metadata?: { duration?: number };
    results?: {
      utterances?: { start?: number; transcript?: string; speaker?: number }[];
      channels?: { alternatives?: { transcript?: string }[] }[];
    };
  } | null;
  const utt = (data?.results?.utterances ?? [])
    .filter((u) => (u.transcript ?? "").trim().length > 0)
    .map((u) => ({ start: Math.floor(u.start ?? 0), text: u.transcript!.trim(),
                   speaker: u.speaker }));
  let segments = utt;
  if (!segments.length) {
    const t = data?.results?.channels?.[0]?.alternatives?.[0]?.transcript;
    if (typeof t !== "string") return null;
    if (t.trim()) segments = [{ start: 0, text: t.trim() }];
  }
  return { status: "done", segments,
           duration: data?.metadata?.duration ?? 0 };
}

export async function sttAsync(request: Request, deps: SttDeps,
                               gate: UsageGate | null): Promise<Response> {
  if (!deps.env.SONIOX_API_KEY && !deps.env.DEEPGRAM_API_KEY) {
    return jsonError(503, "stt_not_configured");
  }
  // Refuse new voice work once the weekly voice limit is reached.
  if (gate && (await voiceExceeded(gate))) {
    return quotaError("voice", gate.info.resetsAt);
  }
  const len = Number(request.headers.get("content-length") ?? 0);
  if (len > MAX_STT_BYTES) return jsonError(413, "file_too_large");
  if (!request.body) return jsonError(400, "missing_body");
  const bytes = new Uint8Array(await request.arrayBuffer());
  if (bytes.length > MAX_STT_BYTES) return jsonError(413, "file_too_large");
  if (!bytes.length) return jsonError(400, "missing_body");

  const requested = request.headers.get("x-language")?.trim();
  const language = requested && /^[a-z]{2,3}(?:[-_][a-z0-9]{2,8}){0,3}$/i.test(requested)
    ? requested.replace(/_/g, "-") : undefined;
  // Soniox async first — strict vi/en hints keep meetings from flipping to a
  // wrong language mid-way and it's ~3x cheaper than Deepgram prerecorded.
  // Deepgram stays as the synchronous fallback when Soniox is absent or its
  // upload/create fails.
  if (deps.env.SONIOX_API_KEY) {
    const jobId = await sonioxCreate(bytes, language, deps);
    if (jobId) return Response.json({ jobId });
  }
  const dg = await deepgramAsync(bytes, language, deps);
  if (dg) {
    const seconds = Math.ceil(dg.duration);
    if (gate && seconds > 0) {
      await addUsage(gate.env, gate.subject.subject, gate.info.week,
                     0, 0, seconds);
    }
    return Response.json({ status: "done", segments: dg.segments });
  }
  return jsonError(502, "stt_upstream_error");
}

/// Upload + create a Soniox async transcription. Returns the packed job id,
/// or null on any upstream failure so the caller can fall back to Deepgram.
async function sonioxCreate(bytes: Uint8Array, language: string | undefined,
                            deps: SttDeps): Promise<string | null> {
  const form = new FormData();
  form.append("file", new Blob([bytes], { type: "audio/mp4" }), "segment.m4a");
  const up = await deps.fetch(`${SONIOX_BASE}/v1/files`, {
    method: "POST",
    headers: { authorization: `Bearer ${deps.env.SONIOX_API_KEY}` },
    body: form,
  }).catch(() => null);
  if (!up?.ok) return null;
  const uploaded = (await up.json().catch(() => null)) as { id?: string } | null;
  if (!uploaded?.id) return null;

  const body: Record<string, unknown> = {
    model: SONIOX_MODEL,
    file_id: uploaded.id,
    enable_speaker_diarization: true,
    language_hints: language ? [language.toLowerCase().split("-")[0]] : ["vi", "en"],
    language_hints_strict: true,
    // Same bias as the realtime stream — without these, strict vi+en hints
    // vietnamize borrowed tech terms ("roadmap" → "doanh mức").
    context: {
      general: [
        { key: "domain", value: "Work meeting" },
        { key: "topic", value: "team discussion mixing Vietnamese and English technical terms" },
      ],
      terms: [
        "API", "QA", "UI", "UX", "PR", "app", "backend", "frontend", "bug",
        "deadline", "demo", "deploy", "feedback", "meeting", "merge",
        "offline", "online", "project", "refactor", "release", "review",
        "roadmap", "sprint", "staging", "timeline", "update",
      ],
    },
  };
  const created = await deps.fetch(`${SONIOX_BASE}/v1/transcriptions`, {
    method: "POST",
    headers: {
      authorization: `Bearer ${deps.env.SONIOX_API_KEY}`,
      "content-type": "application/json",
    },
    body: JSON.stringify(body),
  }).catch(() => null);
  const tr = created?.ok
    ? ((await created.json().catch(() => null)) as { id?: string } | null)
    : null;
  if (!tr?.id) {
    await sonioxDelete(deps, `/v1/files/${uploaded.id}`);
    return null;
  }
  return packJobId(tr.id, uploaded.id);
}

/// Soniox `speaker` arrives as a numeric string or a number depending on
/// the model version — normalize to an int. nil when diarization is off.
function speakerIndex(value: string | number | undefined): number | undefined {
  if (typeof value === "number") return Number.isFinite(value) ? value : undefined;
  if (typeof value === "string") {
    const n = parseInt(value.replace(/\D/g, ""), 10);
    return Number.isFinite(n) ? n : undefined;
  }
  return undefined;
}

/// Soniox tokens → utterance lines: a new line on a >=1s pause,
/// sentence-ending punctuation, or a speaker change. `start` is seconds
/// inside the file; `speaker` is the Soniox label for that file (speaker
/// ids are only consistent within one uploaded file — each deferred chunk
/// re-labels independently).
export function tokensToSegments(tokens: SonioxToken[]):
  { start: number; text: string; speaker?: number }[] {
  const out: { start: number; text: string; speaker?: number }[] = [];
  let text = "";
  let start = 0;
  let speaker: number | undefined;
  let prevEnd: number | null = null;
  // Soniox token text carries its own leading spaces (sub-word pieces have
  // none) — join raw, exactly like the realtime engine does.
  for (const t of tokens) {
    const raw = t.text ?? "";
    if (!raw.trim()) {
      if (text) text += raw;
      continue;
    }
    const tStart = (t.start_ms ?? 0) / 1000;
    const tEnd = (t.end_ms ?? t.start_ms ?? 0) / 1000;
    const tSpeaker = speakerIndex(t.speaker);
    const gapBreak = prevEnd !== null && tStart - prevEnd >= UTTERANCE_GAP_S;
    const punctBreak = SENTENCE_END.test(text.trimEnd());
    const speakerBreak = speaker !== undefined && tSpeaker !== undefined
      && tSpeaker !== speaker;
    if ((gapBreak || punctBreak || speakerBreak) && text.trim()) {
      out.push({ start: Math.floor(start), text: text.trim(), speaker });
      text = "";
    }
    if (!text.trim()) {
      start = tStart;
      text = raw.trimStart();
      speaker = tSpeaker;
    } else {
      text += raw;
    }
    prevEnd = tEnd;
  }
  if (text.trim()) out.push({ start: Math.floor(start), text: text.trim(), speaker });
  return out;
}

export async function sttAsyncStatus(request: Request, deps: SttDeps,
                                     gate: UsageGate | null): Promise<Response> {
  if (!deps.env.SONIOX_API_KEY) return jsonError(503, "stt_not_configured");
  let body: { jobId?: unknown };
  try {
    body = await request.json();
  } catch {
    return jsonError(400, "invalid_json_body");
  }
  const ids = typeof body.jobId === "string" ? unpackJobId(body.jobId) : null;
  if (!ids) return jsonError(400, "invalid_job_id");

  const res = await deps.fetch(`${SONIOX_BASE}/v1/transcriptions/${ids.trId}`, {
    headers: { authorization: `Bearer ${deps.env.SONIOX_API_KEY}` },
  });
  if (!res.ok) return jsonError(502, "stt_upstream_error");
  const data = (await res.json().catch(() => null)) as
    | { status?: string; error_message?: string }
    | null;
  const status = data?.status;
  if (status === "queued" || status === "processing") {
    return Response.json({ status });
  }
  if (status !== "completed") {
    await sonioxDelete(deps, `/v1/transcriptions/${ids.trId}`);
    await sonioxDelete(deps, `/v1/files/${ids.fileId}`);
    return Response.json({ status: "error" });
  }

  const tr = await deps.fetch(
    `${SONIOX_BASE}/v1/transcriptions/${ids.trId}/transcript`,
    { headers: { authorization: `Bearer ${deps.env.SONIOX_API_KEY}` } }
  );
  if (!tr.ok) {
    return jsonError(502, "stt_upstream_error");
  }
  const payload = (await tr.json().catch(() => null)) as
    | { tokens?: SonioxToken[] }
    | null;
  const tokens = payload?.tokens ?? [];
  const segments = tokensToSegments(tokens);

  // Charge voice seconds once the transcript exists — audio duration from
  // the last token's end timestamp.
  const lastEnd = tokens.reduce(
    (m, t) => Math.max(m, (t.end_ms ?? 0) / 1000), 0);
  const seconds = Math.ceil(lastEnd);
  if (gate && seconds > 0) {
    await addUsage(gate.env, gate.subject.subject, gate.info.week, 0, 0, seconds);
  }

  await sonioxDelete(deps, `/v1/transcriptions/${ids.trId}`);
  await sonioxDelete(deps, `/v1/files/${ids.fileId}`);
  return Response.json({ status: "done", segments });
}
