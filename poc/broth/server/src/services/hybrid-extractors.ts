import { ttlToTriples } from "./ttl-editor.js";
import { extractTriples, type Triple, type NerInputDoc } from "./ner.js";
import type { DocClass } from "./doc-classifier.js";

export interface AltLabel {
  canonical: string;
  alt: string;
  kind: "acronym" | "synonym" | "definition";
  sourceDocumentId: string;
  sourceFilename: string;
}

export interface ResidualProse {
  id: string;
  filename: string;
  content: string;
}

export interface ExtractionResult {
  seedTriples: Triple[];
  altLabels: AltLabel[];
  residualProse: ResidualProse[];
}

const RDFS = "http://www.w3.org/2000/01/rdf-schema#";
const OWL = "http://www.w3.org/2002/07/owl#";

function localName(uri: string): string {
  const i = Math.max(uri.lastIndexOf("#"), uri.lastIndexOf("/"));
  return uri.substring(i + 1) || uri;
}

function humanize(uri: string): string {
  return localName(uri)
    .replace(/([a-z])([A-Z])/g, "$1 $2")
    .replace(/[_\-]+/g, " ")
    .trim()
    .toLowerCase();
}

function extractFromOntology(doc: NerInputDoc): ExtractionResult {
  const seedTriples: Triple[] = [];
  const altLabels: AltLabel[] = [];
  let raw;
  try {
    raw = ttlToTriples(doc.content);
  } catch (err) {
    console.warn(`[hybrid/ontology] parse failed for ${doc.filename}:`, err);
    // Fall back to treating as prose so we don't lose the content.
    return { seedTriples: [], altLabels: [], residualProse: [doc] };
  }

  const labelByUri = new Map<string, string>();
  for (const t of raw) {
    if (t.predicate === `${RDFS}label` && t.objectKind === "literal") {
      labelByUri.set(t.subject, t.object);
    }
  }

  const nameOf = (uri: string) => labelByUri.get(uri) ?? humanize(uri);

  for (const t of raw) {
    const p = t.predicate;

    if (p === `${RDFS}subClassOf` && t.objectKind === "iri") {
      seedTriples.push({
        subject: nameOf(t.subject),
        relation: "is_a",
        object: nameOf(t.object),
        sourceDocumentId: doc.id,
        sourceFilename: doc.filename,
        sourceSentence: "<existing ontology>",
      });
      continue;
    }

    if ((p === `${RDFS}domain` || p === `${RDFS}range`) && t.objectKind === "iri") {
      seedTriples.push({
        subject: nameOf(t.subject),
        relation: localName(p),
        object: nameOf(t.object),
        sourceDocumentId: doc.id,
        sourceFilename: doc.filename,
        sourceSentence: "<existing ontology>",
      });
      continue;
    }

    if (p === `${RDFS}comment` && t.objectKind === "literal") {
      altLabels.push({
        canonical: nameOf(t.subject),
        alt: t.object,
        kind: "definition",
        sourceDocumentId: doc.id,
        sourceFilename: doc.filename,
      });
      continue;
    }

    // Fall-through: for any ObjectProperty-like edge between two IRIs, emit a seed.
    if (t.objectKind === "iri" && !p.startsWith(OWL) && !p.startsWith(RDFS)) {
      seedTriples.push({
        subject: nameOf(t.subject),
        relation: humanize(p),
        object: nameOf(t.object),
        sourceDocumentId: doc.id,
        sourceFilename: doc.filename,
        sourceSentence: "<existing ontology>",
      });
    }
  }

  return { seedTriples, altLabels, residualProse: [] };
}

interface ParsedFrontmatter {
  [key: string]: string;
}

function parseFrontmatter(content: string): { fm: ParsedFrontmatter; body: string } {
  const m = content.match(/^---\n([\s\S]*?)\n---\n?([\s\S]*)$/);
  if (!m) return { fm: {}, body: content };
  const fm: ParsedFrontmatter = {};
  for (const line of m[1].split("\n")) {
    const kv = line.match(/^([a-zA-Z_][\w-]*):\s*(.*)$/);
    if (!kv) continue;
    let v = kv[2].trim();
    if (v.startsWith('"') && v.endsWith('"')) {
      v = v.slice(1, -1).replace(/\\"/g, '"').replace(/\\n/g, "\n").replace(/\\\\/g, "\\");
    }
    fm[kv[1]] = v;
  }
  return { fm, body: m[2] };
}

const DEFINITION_KEYS = /^(definition|description|comment|note|summary)\b/i;

function extractFromGlossaryPage(doc: NerInputDoc): ExtractionResult {
  const { fm, body } = parseFrontmatter(doc.content);
  const title = fm.title ?? doc.filename.replace(/\.md$/, "");
  const seedTriples: Triple[] = [];
  const altLabels: AltLabel[] = [];

  const provenance = {
    sourceDocumentId: doc.id,
    sourceFilename: doc.filename,
  };

  if (fm.type) {
    seedTriples.push({
      subject: title,
      relation: "is_a",
      object: fm.type,
      sourceSentence: "<glossary frontmatter>",
      ...provenance,
    });
  }
  if (fm.domain) {
    seedTriples.push({
      subject: title,
      relation: "in_domain",
      object: fm.domain,
      sourceSentence: "<glossary frontmatter>",
      ...provenance,
    });
  }

  // Parse "## Attributes" — collect definition-like attributes as altLabels, plus
  // every scalar attribute as (title, attr_name, value) seed triples.
  const attrSection = body.match(/##\s+Attributes\s*\n([\s\S]*?)(?=\n##\s+|\n*$)/);
  if (attrSection) {
    const blocks = attrSection[1].split(/\n###\s+/).slice(1);
    for (const block of blocks) {
      const nlIdx = block.indexOf("\n");
      if (nlIdx < 0) continue;
      const name = block.slice(0, nlIdx).trim();
      const value = block.slice(nlIdx + 1).trim();
      if (!name || !value) continue;
      if (DEFINITION_KEYS.test(name)) {
        altLabels.push({
          canonical: title,
          alt: value,
          kind: "definition",
          ...provenance,
        });
      } else {
        seedTriples.push({
          subject: title,
          relation: name,
          object: value.length > 200 ? value.slice(0, 200) + "…" : value,
          sourceSentence: `<glossary attribute: ${name}>`,
          ...provenance,
        });
      }
    }
  }

  // Parse "## Relations" — sections look like "### <label> (direction)" followed by
  // a markdown table with a "Related Asset" column.
  const relSection = body.match(/##\s+Relations\s*\n([\s\S]*?)(?=\n##\s+|\n*$)/);
  if (relSection) {
    const blocks = relSection[1].split(/\n###\s+/).slice(1);
    for (const block of blocks) {
      const header = block.split("\n", 1)[0];
      const h = header.match(/^(.+?)\s+\((outgoing|incoming)\)\s*$/);
      if (!h) continue;
      const relLabel = h[1].trim();
      const direction = h[2];
      const rows = block.split("\n").filter((l) => l.startsWith("| ") && !/^\|\s*#/.test(l) && !/^\|\s*-+/.test(l));
      for (const row of rows) {
        const cells = row.split("|").map((c) => c.trim()).filter((c, i, arr) => i > 0 && i < arr.length - 1);
        if (cells.length < 2) continue;
        const relatedName = cells[1];
        if (!relatedName) continue;
        const [subject, object] =
          direction === "outgoing" ? [title, relatedName] : [relatedName, title];
        seedTriples.push({
          subject,
          relation: relLabel,
          object,
          sourceSentence: `<glossary relation: ${relLabel} (${direction})>`,
          ...provenance,
        });
      }
    }
  }

  return { seedTriples, altLabels, residualProse: [] };
}

function extractSynonyms(doc: NerInputDoc): ExtractionResult {
  const altLabels: AltLabel[] = [];
  for (const rawLine of doc.content.split("\n")) {
    const line = rawLine.trim();
    if (!line) continue;

    let m = line.match(/^([A-Za-z][A-Za-z0-9 ]{1,60})\s*\(([A-Z0-9]{2,10})\)\s*$/);
    if (m) {
      altLabels.push({
        canonical: m[1].trim(),
        alt: m[2].trim(),
        kind: "acronym",
        sourceDocumentId: doc.id,
        sourceFilename: doc.filename,
      });
      continue;
    }
    m = line.match(/^([A-Z0-9]{2,10})\s*[-=:–—]\s*(.+?)\s*$/);
    if (m) {
      altLabels.push({
        canonical: m[2].trim(),
        alt: m[1].trim(),
        kind: "acronym",
        sourceDocumentId: doc.id,
        sourceFilename: doc.filename,
      });
      continue;
    }
    m = line.match(/^([A-Za-z][\w ]{1,60})\s*=\s*([A-Za-z][\w ]{1,60})\s*$/);
    if (m) {
      altLabels.push({
        canonical: m[1].trim(),
        alt: m[2].trim(),
        kind: "synonym",
        sourceDocumentId: doc.id,
        sourceFilename: doc.filename,
      });
    }
  }
  return { seedTriples: [], altLabels, residualProse: [] };
}

const PROSE_RESIDUAL_MAX_CHARS = 8000;

function extractFromProse(doc: NerInputDoc): ExtractionResult {
  const seedTriples = extractTriples([doc]);
  const residualProse: ResidualProse[] =
    doc.content.length <= PROSE_RESIDUAL_MAX_CHARS
      ? [{ id: doc.id, filename: doc.filename, content: doc.content }]
      : [];
  return { seedTriples, altLabels: [], residualProse };
}

export function extractFor(cls: DocClass, doc: NerInputDoc): ExtractionResult {
  switch (cls) {
    case "ontology":
      return extractFromOntology(doc);
    case "glossary_page":
      return extractFromGlossaryPage(doc);
    case "synonym_list":
      return extractSynonyms(doc);
    case "prose":
    default:
      return extractFromProse(doc);
  }
}

export function mergeResults(results: ExtractionResult[]): ExtractionResult {
  const seedTriples: Triple[] = [];
  const altLabels: AltLabel[] = [];
  const residualProse: ResidualProse[] = [];
  for (const r of results) {
    seedTriples.push(...r.seedTriples);
    altLabels.push(...r.altLabels);
    residualProse.push(...r.residualProse);
  }
  return { seedTriples, altLabels, residualProse };
}
