import { createHash } from "node:crypto";

export interface Chunk {
  index: number;
  text: string;
  hash: string;
}

const TARGET = 2000;
const MIN_CHUNK = 80;
const MAX_CHUNKS_PER_DOC = 200;

function normalize(text: string): string {
  return text.replace(/\r\n/g, "\n").replace(/\t/g, "  ").trim();
}

function hashChunk(text: string): string {
  return createHash("sha256").update(text, "utf8").digest("hex");
}

// Paragraph-level chunking. Greedy packs paragraphs into chunks of ~TARGET chars.
// Long paragraphs are split on sentence boundaries; a single oversized run is
// hard-cut at TARGET. Trailing chunks < MIN_CHUNK are merged into the previous one.
export function chunkDocument(content: string): Chunk[] {
  const normalized = normalize(content);
  if (normalized.length === 0) return [];

  const paragraphs = normalized
    .split(/\n{2,}/)
    .map((p) => p.trim())
    .filter(Boolean);

  const pieces: string[] = [];
  for (const para of paragraphs) {
    if (para.length <= TARGET) {
      pieces.push(para);
      continue;
    }
    // Split long paragraphs by sentence, then hard-cut if still too long.
    const sentences = para
      .split(/(?<=[.!?])\s+(?=[A-Z(])/)
      .map((s) => s.trim())
      .filter(Boolean);
    for (const sent of sentences) {
      if (sent.length <= TARGET) {
        pieces.push(sent);
        continue;
      }
      for (let i = 0; i < sent.length; i += TARGET) {
        pieces.push(sent.slice(i, i + TARGET));
      }
    }
  }

  const chunks: string[] = [];
  let buf = "";
  for (const piece of pieces) {
    if (!buf) {
      buf = piece;
      continue;
    }
    if (buf.length + 2 + piece.length <= TARGET) {
      buf += "\n\n" + piece;
    } else {
      chunks.push(buf);
      buf = piece;
    }
  }
  if (buf) chunks.push(buf);

  if (chunks.length >= 2) {
    const last = chunks[chunks.length - 1];
    if (last.length < MIN_CHUNK) {
      const tail = chunks.pop()!;
      chunks[chunks.length - 1] += "\n\n" + tail;
    }
  }

  const capped = chunks
    .filter((c) => c.length >= MIN_CHUNK || chunks.length === 1)
    .slice(0, MAX_CHUNKS_PER_DOC);

  return capped.map((text, index) => ({
    index,
    text,
    hash: hashChunk(text),
  }));
}
