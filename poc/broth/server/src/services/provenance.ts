import { Parser } from "n3";
import type { Triple } from "./ner.js";
import type { AltLabel } from "./hybrid-extractors.js";

// Shape inserted into entity_provenance (ontologyId set by caller).
export interface ProvenanceRow {
  kind: "entity" | "relation";
  entityUri: string | null;
  subjectUri: string | null;
  predicateUri: string | null;
  objectUri: string | null;
  documentId: string | null;
  sentence: string | null;
  triple: { subject: string; relation: string; object: string } | null;
}

const RDF_TYPE = "http://www.w3.org/1999/02/22-rdf-syntax-ns#type";
const OWL_CLASS = "http://www.w3.org/2002/07/owl#Class";
const OWL_OBJECT_PROPERTY = "http://www.w3.org/2002/07/owl#ObjectProperty";
const OWL_DATATYPE_PROPERTY = "http://www.w3.org/2002/07/owl#DatatypeProperty";
const OWL_NAMED_INDIVIDUAL = "http://www.w3.org/2002/07/owl#NamedIndividual";
const OWL_ANNOTATION_PROPERTY =
  "http://www.w3.org/2002/07/owl#AnnotationProperty";

// URIs for built-ins that must not appear as entities / edge endpoints.
const BUILTIN_TYPES = new Set([
  OWL_CLASS,
  OWL_OBJECT_PROPERTY,
  OWL_DATATYPE_PROPERTY,
  OWL_NAMED_INDIVIDUAL,
  OWL_ANNOTATION_PROPERTY,
  "http://www.w3.org/2000/01/rdf-schema#Class",
  "http://www.w3.org/1999/02/22-rdf-syntax-ns#Property",
]);

function localName(uri: string): string {
  const i = Math.max(uri.lastIndexOf("#"), uri.lastIndexOf("/"));
  return uri.substring(i + 1) || uri;
}

// Normalise "ReleaseProcess" or "hasOwner" or "release_process" → "release process"
// so we can match entity URIs against raw NER strings.
function normalizeForMatch(s: string): string {
  return s
    .replace(/([a-z])([A-Z])/g, "$1 $2") // split camelCase
    .replace(/[_\-]+/g, " ")
    .replace(/\s+/g, " ")
    .trim()
    .toLowerCase();
}

interface ParsedTtl {
  entityUris: Set<string>;
  edges: Array<{ s: string; p: string; o: string }>;
  // filename → Set of URIs declared with :sourceFile "<filename>"
  sourceFileByUri: Map<string, Set<string>>;
}

function parseTtl(ttl: string): ParsedTtl {
  const parser = new Parser();
  const quads = parser.parse(ttl);

  const entityUris = new Set<string>();
  const edges: Array<{ s: string; p: string; o: string }> = [];
  const sourceFileByUri = new Map<string, Set<string>>();

  for (const q of quads) {
    const s = q.subject.value;
    const p = q.predicate.value;

    if (p === RDF_TYPE && q.object.termType === "NamedNode") {
      const t = q.object.value;
      if (
        t === OWL_CLASS ||
        t === OWL_OBJECT_PROPERTY ||
        t === OWL_DATATYPE_PROPERTY ||
        t === OWL_NAMED_INDIVIDUAL
      ) {
        entityUris.add(s);
      }
      continue;
    }

    // Detect :sourceFile by local name so it works regardless of which base prefix Claude picks.
    if (localName(p) === "sourceFile" && q.object.termType === "Literal") {
      const filename = q.object.value;
      const set = sourceFileByUri.get(s) ?? new Set<string>();
      set.add(filename);
      sourceFileByUri.set(s, set);
      continue;
    }

    if (q.object.termType === "NamedNode" && !BUILTIN_TYPES.has(q.object.value)) {
      edges.push({ s, p, o: q.object.value });
    }
  }

  return { entityUris, edges, sourceFileByUri };
}

// Label-based matching: every triple whose normalised subject or object
// equals the entity's normalised local name contributes one provenance row.
export function buildNerProvenance(
  ttl: string,
  triples: Triple[]
): ProvenanceRow[] {
  const { entityUris, edges } = parseTtl(ttl);
  const rows: ProvenanceRow[] = [];

  const tripleByTerm = new Map<string, Triple[]>();
  const tripleByRelation = new Map<string, Triple[]>();
  for (const t of triples) {
    for (const term of [t.subject, t.object]) {
      const list = tripleByTerm.get(term) ?? [];
      list.push(t);
      tripleByTerm.set(term, list);
    }
    const rList = tripleByRelation.get(t.relation) ?? [];
    rList.push(t);
    tripleByRelation.set(t.relation, rList);
  }

  const tripleJson = (t: Triple) => ({
    subject: t.subject,
    relation: t.relation,
    object: t.object,
  });

  // Entities
  const seenEntity = new Set<string>();
  for (const uri of entityUris) {
    const key = normalizeForMatch(localName(uri));
    if (!key) continue;
    const matches = tripleByTerm.get(key) ?? [];
    for (const t of matches) {
      const dedup = `${uri}|${t.sourceDocumentId}|${t.sourceSentence}`;
      if (seenEntity.has(dedup)) continue;
      seenEntity.add(dedup);
      rows.push({
        kind: "entity",
        entityUri: uri,
        subjectUri: null,
        predicateUri: null,
        objectUri: null,
        documentId: t.sourceDocumentId,
        sentence: t.sourceSentence,
        triple: tripleJson(t),
      });
    }
  }

  // Relations (edges): match by normalized (subject-URI, predicate-URI, object-URI) local names
  // against (subject, relation, object) of a triple.
  const seenEdge = new Set<string>();
  for (const e of edges) {
    const sKey = normalizeForMatch(localName(e.s));
    const pKey = normalizeForMatch(localName(e.p));
    const oKey = normalizeForMatch(localName(e.o));
    const candidates = tripleByRelation.get(pKey) ?? [];
    for (const t of candidates) {
      if (t.subject !== sKey || t.object !== oKey) continue;
      const dedup = `${e.s}|${e.p}|${e.o}|${t.sourceDocumentId}|${t.sourceSentence}`;
      if (seenEdge.has(dedup)) continue;
      seenEdge.add(dedup);
      rows.push({
        kind: "relation",
        entityUri: null,
        subjectUri: e.s,
        predicateUri: e.p,
        objectUri: e.o,
        documentId: t.sourceDocumentId,
        sentence: t.sourceSentence,
        triple: tripleJson(t),
      });
    }
  }

  return rows;
}

const RDFS_LABEL = "http://www.w3.org/2000/01/rdf-schema#label";

// Map AltLabels back to the class whose rdfs:label (or local name) matches `canonical`.
export function buildAltLabelProvenance(
  ttl: string,
  altLabels: AltLabel[]
): ProvenanceRow[] {
  if (altLabels.length === 0) return [];
  const parser = new Parser();
  const quads = parser.parse(ttl);

  const labelByUri = new Map<string, string>();
  const entityUris = new Set<string>();
  for (const q of quads) {
    if (q.predicate.value === RDF_TYPE && q.object.termType === "NamedNode") {
      const t = q.object.value;
      if (
        t === OWL_CLASS ||
        t === OWL_OBJECT_PROPERTY ||
        t === OWL_DATATYPE_PROPERTY ||
        t === OWL_NAMED_INDIVIDUAL
      ) {
        entityUris.add(q.subject.value);
      }
    }
    if (q.predicate.value === RDFS_LABEL && q.object.termType === "Literal") {
      labelByUri.set(q.subject.value, q.object.value);
    }
  }

  const uriByKey = new Map<string, string>();
  for (const uri of entityUris) {
    const labelKey = labelByUri.get(uri) && normalizeForMatch(labelByUri.get(uri)!);
    if (labelKey) uriByKey.set(labelKey, uri);
    const localKey = normalizeForMatch(localName(uri));
    if (localKey && !uriByKey.has(localKey)) uriByKey.set(localKey, uri);
  }

  const rows: ProvenanceRow[] = [];
  const seen = new Set<string>();
  for (const a of altLabels) {
    const key = normalizeForMatch(a.canonical);
    const uri = uriByKey.get(key);
    if (!uri) continue;
    const dedup = `${uri}|${a.sourceDocumentId}|${a.kind}|${a.alt}`;
    if (seen.has(dedup)) continue;
    seen.add(dedup);
    rows.push({
      kind: "entity",
      entityUri: uri,
      subjectUri: null,
      predicateUri: null,
      objectUri: null,
      documentId: a.sourceDocumentId,
      sentence: `${a.kind}: "${a.alt}"`,
      triple: null,
    });
  }
  return rows;
}

// Parse :sourceFile annotations emitted by Claude, resolve filenames to document IDs.
export function buildDirectProvenance(
  ttl: string,
  docs: { id: string; filename: string }[]
): ProvenanceRow[] {
  const { entityUris, edges, sourceFileByUri } = parseTtl(ttl);
  const rows: ProvenanceRow[] = [];

  const docByFilename = new Map<string, string>();
  for (const d of docs) docByFilename.set(d.filename, d.id);

  function resolveDocIds(uri: string): string[] {
    const filenames = sourceFileByUri.get(uri);
    if (!filenames) return [];
    const ids: string[] = [];
    for (const f of filenames) {
      const id = docByFilename.get(f);
      if (id) ids.push(id);
    }
    return ids;
  }

  for (const uri of entityUris) {
    for (const docId of resolveDocIds(uri)) {
      rows.push({
        kind: "entity",
        entityUri: uri,
        subjectUri: null,
        predicateUri: null,
        objectUri: null,
        documentId: docId,
        sentence: null,
        triple: null,
      });
    }
  }

  // For edges, inherit provenance from the predicate (the property's sources).
  const seenEdge = new Set<string>();
  for (const e of edges) {
    for (const docId of resolveDocIds(e.p)) {
      const dedup = `${e.s}|${e.p}|${e.o}|${docId}`;
      if (seenEdge.has(dedup)) continue;
      seenEdge.add(dedup);
      rows.push({
        kind: "relation",
        entityUri: null,
        subjectUri: e.s,
        predicateUri: e.p,
        objectUri: e.o,
        documentId: docId,
        sentence: null,
        triple: null,
      });
    }
  }

  return rows;
}
