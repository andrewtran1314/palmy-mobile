/// bge-m3 via the Workers AI binding: 1024-dim unit-normalised vectors.
/// Everything here is best-effort — callers must tolerate `null`.

export const EMBED_MODEL = "@cf/baai/bge-m3";
export const EMBED_DIM = 1024;

export interface ItemVector {
  kind: string;
  index: number;
  values: number[];
}

/// Split rawText into ~`size`-char chunks with `overlap`, preferring paragraph
/// then sentence boundaries, at most `maxChunks`.
export function chunkText(text: string, size = 1200, overlap = 150, maxChunks = 8): string[] {
  const chunks: string[] = [];
  let pos = 0;
  while (pos < text.length && chunks.length < maxChunks) {
    let end = Math.min(pos + size, text.length);
    if (end < text.length) {
      // walk back to a paragraph break, then sentence end, then word edge
      const window = text.slice(pos, end);
      const para = window.lastIndexOf("\n\n");
      const sent = Math.max(window.lastIndexOf(". "), window.lastIndexOf("! "), window.lastIndexOf("? "), window.lastIndexOf("\n"));
      const word = window.lastIndexOf(" ");
      if (para > size * 0.5) end = pos + para + 2;
      else if (sent > size * 0.5) end = pos + sent + 1;
      else if (word > size * 0.5) end = pos + word + 1;
    }
    const chunk = text.slice(pos, end).trim();
    if (chunk.length > 0) chunks.push(chunk);
    if (end >= text.length) break;
    pos = Math.max(end - overlap, pos + 1);
  }
  return chunks;
}

interface AIBinding {
  run(model: string, input: Record<string, unknown>): Promise<unknown>;
}

function aiBinding(env: Env): AIBinding | null {
  const ai = (env as unknown as Record<string, unknown>).AI;
  if (ai && typeof (ai as AIBinding).run === "function") return ai as AIBinding;
  return null;
}

/// Returns one vector per input text (same order), or null on any failure.
export async function embedTexts(env: Env, texts: string[]): Promise<number[][] | null> {
  const ai = aiBinding(env);
  if (!ai) return null;
  const out = (await ai.run(EMBED_MODEL, { text: texts })) as { data?: number[][] };
  if (!out || !Array.isArray(out.data) || out.data.length !== texts.length) return null;
  return out.data;
}

/// Vectors for one item: kind "summary" over title+summary+tags, then
/// kind "rawText" over chunks. Never throws — returns [] on failure.
export async function itemVectors(env: Env, title: string, summary: string, tags: string[], rawText: string): Promise<ItemVector[]> {
  try {
    const texts: string[] = [`${title}\n${summary}\n${tags.join(" ")}`];
    const chunks = rawText.trim().length > 0 ? chunkText(rawText) : [];
    const kinds: string[] = ["summary", ...chunks.map(() => "rawText")];
    const vecs = await embedTexts(env, [...texts, ...chunks]);
    if (!vecs) return [];
    return vecs.map((values, i) => ({ kind: kinds[i], index: i, values }));
  } catch {
    return [];
  }
}
