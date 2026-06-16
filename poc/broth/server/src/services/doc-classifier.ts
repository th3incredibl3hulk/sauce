import Anthropic from "@anthropic-ai/sdk";
import { eq } from "drizzle-orm";
import { db } from "../db/index.js";
import { documents } from "../db/schema.js";

export type DocClass = "ontology" | "glossary_page" | "synonym_list" | "prose";

export interface ClassifiableDoc {
  id: string;
  filename: string;
  content: string;
  sourceId?: string | null;
  documentClass?: string | null;
}

export interface Classification {
  class: DocClass;
  confidence: number;
  method: "cached" | "heuristic" | "llm";
}

const ONTOLOGY_EXT = /\.(ttl|rdf|owl|nt|n3)$/i;
const ACRONYM_LINE =
  /^\s*(?:[A-Z0-9]{2,10}\s*[-=:–—]\s*.+|[A-Za-z][A-Za-z0-9 ]{1,40}\s*\([A-Z0-9]{2,10}\))\s*$/;

function classifyHeuristic(doc: ClassifiableDoc): Classification | null {
  const { filename, content, sourceId } = doc;

  if (ONTOLOGY_EXT.test(filename)) {
    return { class: "ontology", confidence: 0.99, method: "heuristic" };
  }
  if (/@prefix\s+\w*:\s*</.test(content) && /\ba\s+owl:(Class|ObjectProperty|DatatypeProperty|NamedIndividual)\b/.test(content)) {
    return { class: "ontology", confidence: 0.95, method: "heuristic" };
  }

  if (sourceId === "collibra") {
    return { class: "glossary_page", confidence: 0.95, method: "heuristic" };
  }
  const fm = content.match(/^---\n([\s\S]*?)\n---/);
  if (fm && /\bsource:\s*collibra\b/i.test(fm[1])) {
    return { class: "glossary_page", confidence: 0.95, method: "heuristic" };
  }

  if (content.length < 2000) {
    const lines = content.split("\n").map((l) => l.trim()).filter((l) => l.length > 0);
    if (lines.length >= 3) {
      const hits = lines.filter((l) => ACRONYM_LINE.test(l)).length;
      if (hits / lines.length >= 0.7) {
        return { class: "synonym_list", confidence: 0.85, method: "heuristic" };
      }
    }
  }

  return null;
}

const CLASSIFIER_MODEL = "claude-haiku-4-5-20251001";
let client: Anthropic | null = null;
function getClient(): Anthropic {
  if (!client) client = new Anthropic();
  return client;
}

async function classifyWithLlm(doc: ClassifiableDoc): Promise<Classification> {
  const snippet = doc.content.slice(0, 4000);
  const prompt = `Classify the document below into exactly one of these labels:
- ontology: already a formal ontology/RDF/OWL/TTL file
- glossary_page: a structured glossary entry (term + definition + metadata)
- synonym_list: mostly a list of acronyms or synonym mappings
- prose: free-form narrative / documentation

Reply with ONLY the label, nothing else.

--- ${doc.filename} ---
${snippet}`;

  try {
    const resp = await getClient().messages.create({
      model: CLASSIFIER_MODEL,
      max_tokens: 16,
      messages: [{ role: "user", content: prompt }],
    });
    const text = resp.content
      .filter((b): b is Anthropic.TextBlock => b.type === "text")
      .map((b) => b.text)
      .join("")
      .trim()
      .toLowerCase();
    const label = (["ontology", "glossary_page", "synonym_list", "prose"] as DocClass[]).find((l) =>
      text.includes(l)
    );
    return {
      class: label ?? "prose",
      confidence: label ? 0.7 : 0.3,
      method: "llm",
    };
  } catch (err) {
    console.warn(`[classifier] LLM fallback failed for ${doc.filename}:`, err);
    return { class: "prose", confidence: 0.2, method: "llm" };
  }
}

const VALID_CLASSES: ReadonlySet<DocClass> = new Set([
  "ontology",
  "glossary_page",
  "synonym_list",
  "prose",
]);

export async function classifyDocument(doc: ClassifiableDoc): Promise<Classification> {
  if (doc.documentClass && VALID_CLASSES.has(doc.documentClass as DocClass)) {
    return { class: doc.documentClass as DocClass, confidence: 1, method: "cached" };
  }

  const heuristic = classifyHeuristic(doc);
  if (heuristic) {
    await persistClass(doc.id, heuristic.class);
    return heuristic;
  }

  if (doc.content.length < 500 || doc.content.length > 20000) {
    await persistClass(doc.id, "prose");
    return { class: "prose", confidence: 0.4, method: "heuristic" };
  }

  const llm = await classifyWithLlm(doc);
  await persistClass(doc.id, llm.class);
  return llm;
}

async function persistClass(documentId: string, cls: DocClass): Promise<void> {
  try {
    await db
      .update(documents)
      .set({ documentClass: cls })
      .where(eq(documents.id, documentId));
  } catch (err) {
    console.warn(`[classifier] persist failed for ${documentId}:`, err);
  }
}
