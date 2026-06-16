import nlp from "compromise";

export interface Triple {
  subject: string;
  relation: string;
  object: string;
  sourceDocumentId: string;
  sourceFilename: string;
  sourceSentence: string;
}

export interface NerInputDoc {
  id: string;
  filename: string;
  content: string;
}

export function extractTriples(docs: NerInputDoc[]): Triple[] {
  const triples: Triple[] = [];

  for (const doc of docs) {
    // Strip markdown syntax before NLP processing
    const cleanText = doc.content
      .replace(/^#{1,6}\s+/gm, "")       // headings
      .replace(/\[([^\]]+)\]\([^)]+\)/g, "$1") // links
      .replace(/[*_~`]/g, "")            // emphasis markers
      .replace(/^\s*[-*+]\s+/gm, "")     // list markers
      .replace(/^\s*\d+\.\s+/gm, "")     // ordered list markers
      .replace(/\|/g, " ")               // table pipes
      .replace(/-{3,}/g, "")             // horizontal rules

    const document = nlp(cleanText);
    const sentences = document.sentences();

    sentences.forEach((s) => {
      const sentence = s as ReturnType<typeof nlp>;
      const text = sentence.text();
      // Skip very short or very long sentences (noise)
      if (text.length < 15 || text.length > 500) return;

      // Strategy 1: Extract subject-verb-object from sentence structure
      const nouns = sentence.nouns().out("array") as string[];
      const verbs = sentence.verbs().out("array") as string[];

      if (nouns.length >= 2 && verbs.length >= 1) {
        // Pair first noun with each subsequent noun via the verb
        const subject = nouns[0];
        const relation = verbs[0];
        for (let i = 1; i < nouns.length; i++) {
          triples.push({
            subject: normalize(subject),
            relation: normalize(relation),
            object: normalize(nouns[i]),
            sourceDocumentId: doc.id,
            sourceFilename: doc.filename,
            sourceSentence: text,
          });
        }
      }

      // Strategy 2: Extract "X is/are Y" patterns
      const match = text.match(
        /^(.+?)\s+(?:is|are|was|were)\s+(?:a|an|the)?\s*(.+?)\.?$/i
      );
      if (match && match[1] && match[2]) {
        triples.push({
          subject: normalize(match[1]),
          relation: "is_a",
          object: normalize(match[2]),
          sourceDocumentId: doc.id,
          sourceFilename: doc.filename,
          sourceSentence: text,
        });
      }
    });
  }

  // Keep distinct (s, r, o, docId, sentence) tuples so provenance is preserved
  // but identical lines in the same doc are merged.
  return dedup(triples);
}

function normalize(text: string): string {
  return text.trim().replace(/\s+/g, " ").toLowerCase();
}

function dedup(triples: Triple[]): Triple[] {
  const seen = new Set<string>();
  return triples.filter((t) => {
    const key = `${t.subject}|${t.relation}|${t.object}|${t.sourceDocumentId}|${t.sourceSentence}`;
    if (seen.has(key)) return false;
    seen.add(key);
    return true;
  });
}
