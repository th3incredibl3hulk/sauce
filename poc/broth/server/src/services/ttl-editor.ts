import { Parser, Store, Writer, DataFactory } from "n3";
import type { Quad, Term } from "n3";

const { namedNode, literal, blankNode, quad: makeQuad } = DataFactory;

export type TripleObjectKind = "iri" | "literal" | "bnode";

export interface Triple {
  subject: string;
  predicate: string;
  object: string;
  objectKind: TripleObjectKind;
  datatype?: string;
  language?: string;
}

export interface ProposalEdit {
  from: Triple;
  to: Triple;
}

export interface Proposal {
  additions: Triple[];
  removals: Triple[];
  edits: ProposalEdit[];
}

function tripleToTerm(t: Triple): Quad {
  const s = t.subject.startsWith("_:")
    ? blankNode(t.subject.slice(2))
    : namedNode(t.subject);
  const p = namedNode(t.predicate);
  let o: Term;
  if (t.objectKind === "iri") {
    o = namedNode(t.object);
  } else if (t.objectKind === "bnode") {
    o = blankNode(t.object.replace(/^_:/, ""));
  } else if (t.language) {
    o = literal(t.object, t.language);
  } else if (t.datatype) {
    o = literal(t.object, namedNode(t.datatype));
  } else {
    o = literal(t.object);
  }
  return makeQuad(s, p, o);
}

function termToTriple(q: Quad): Triple {
  const subject =
    q.subject.termType === "BlankNode" ? `_:${q.subject.value}` : q.subject.value;
  const predicate = q.predicate.value;
  if (q.object.termType === "NamedNode") {
    return { subject, predicate, object: q.object.value, objectKind: "iri" };
  }
  if (q.object.termType === "BlankNode") {
    return {
      subject,
      predicate,
      object: `_:${q.object.value}`,
      objectKind: "bnode",
    };
  }
  const lit = q.object as { value: string; language?: string; datatype?: { value: string } };
  return {
    subject,
    predicate,
    object: lit.value,
    objectKind: "literal",
    language: lit.language || undefined,
    datatype:
      lit.datatype && lit.datatype.value !== "http://www.w3.org/2001/XMLSchema#string"
        ? lit.datatype.value
        : undefined,
  };
}

function parseWithPrefixes(ttl: string): {
  store: Store;
  prefixes: Record<string, string>;
} {
  const parser = new Parser();
  const store = new Store();
  const prefixes: Record<string, string> = {};
  const quads = parser.parse(ttl, null, (prefix, iri) => {
    if (prefix && iri) prefixes[prefix] = (iri as { value?: string }).value ?? String(iri);
  });
  store.addQuads(quads);
  return { store, prefixes };
}

export async function applyProposal(
  ttl: string,
  proposal: Proposal
): Promise<string> {
  const { store, prefixes } = parseWithPrefixes(ttl);

  for (const t of [...proposal.removals, ...proposal.edits.map((e) => e.from)]) {
    store.removeQuad(tripleToTerm(t));
  }
  for (const t of [...proposal.additions, ...proposal.edits.map((e) => e.to)]) {
    store.addQuad(tripleToTerm(t));
  }

  const writer = new Writer({ prefixes });
  writer.addQuads(store.getQuads(null, null, null, null));
  return new Promise<string>((resolve, reject) => {
    writer.end((err, result) => {
      if (err) reject(err);
      else resolve(result);
    });
  });
}

export function ttlToTriples(ttl: string): Triple[] {
  const parser = new Parser();
  const quads = parser.parse(ttl);
  return quads.map(termToTriple);
}

export interface TriplePattern {
  subject?: string;
  predicate?: string;
  object?: string;
}

export function matchTriples(ttl: string, pattern: TriplePattern): Triple[] {
  const { store } = parseWithPrefixes(ttl);
  const s = pattern.subject ? namedNode(pattern.subject) : null;
  const p = pattern.predicate ? namedNode(pattern.predicate) : null;
  // Object may be IRI or literal — try IRI match first; callers can filter further.
  const o = pattern.object ? namedNode(pattern.object) : null;
  const quads = store.getQuads(s, p, o, null);
  return quads.map(termToTriple);
}
