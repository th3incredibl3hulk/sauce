import { Parser } from "n3";
import type { OntologyProvenance } from "./types";

function localName(uri: string): string {
  const hashIdx = uri.lastIndexOf("#");
  const slashIdx = uri.lastIndexOf("/");
  return uri.substring(Math.max(hashIdx, slashIdx) + 1) || uri;
}

const CLASS_TYPES = new Set([
  "http://www.w3.org/2002/07/owl#Class",
  "http://www.w3.org/2000/01/rdf-schema#Class",
]);
const PROPERTY_TYPES = new Set([
  "http://www.w3.org/2002/07/owl#ObjectProperty",
  "http://www.w3.org/2002/07/owl#DatatypeProperty",
  "http://www.w3.org/1999/02/22-rdf-syntax-ns#Property",
]);
const RDF_TYPE = "http://www.w3.org/1999/02/22-rdf-syntax-ns#type";
const RDFS_SUBCLASS_OF = "http://www.w3.org/2000/01/rdf-schema#subClassOf";
const RDFS_DOMAIN = "http://www.w3.org/2000/01/rdf-schema#domain";
const RDFS_RANGE = "http://www.w3.org/2000/01/rdf-schema#range";

const OWL_OBJECT_PROPERTY = "http://www.w3.org/2002/07/owl#ObjectProperty";
const OWL_DATATYPE_PROPERTY = "http://www.w3.org/2002/07/owl#DatatypeProperty";

export interface SourceRef {
  documentId: string | null;
  filename: string;
  sentences: string[];
}

export interface TreePropertyInfo {
  uri: string;
  label: string;
  range?: string;
  kind: "object" | "datatype" | "property";
  sources?: SourceRef[];
}

export interface TreeClassNode {
  uri: string;
  label: string;
  properties: TreePropertyInfo[];
  children: TreeClassNode[];
  sources?: SourceRef[];
}

export interface OntologyTree {
  roots: TreeClassNode[];
  orphanProperties: TreePropertyInfo[];
}

function buildSourcesByUri(
  provenance: OntologyProvenance
): Map<string, SourceRef[]> {
  // uri → filename → { documentId, sentences }
  const bucket = new Map<
    string,
    Map<string, { documentId: string | null; sentences: Set<string> }>
  >();

  const add = (
    uri: string,
    documentId: string | null,
    filename: string | null,
    sentence: string | null
  ) => {
    if (!filename) return;
    const perFile = bucket.get(uri) ?? new Map();
    const entry = perFile.get(filename) ?? {
      documentId,
      sentences: new Set<string>(),
    };
    if (!entry.documentId && documentId) entry.documentId = documentId;
    if (sentence) entry.sentences.add(sentence);
    perFile.set(filename, entry);
    bucket.set(uri, perFile);
  };

  for (const e of provenance.entities) {
    add(e.entityUri, e.documentId, e.filename, e.sentence);
  }
  // For properties: attribute relations to their predicate URI.
  for (const r of provenance.relations) {
    add(r.predicateUri, r.documentId, r.filename, r.sentence);
  }

  const out = new Map<string, SourceRef[]>();
  for (const [uri, perFile] of bucket) {
    out.set(
      uri,
      Array.from(perFile, ([filename, entry]) => ({
        documentId: entry.documentId,
        filename,
        sentences: Array.from(entry.sentences),
      })).sort((a, b) => a.filename.localeCompare(b.filename))
    );
  }
  return out;
}

export function ttlToTree(
  ttl: string,
  provenance?: OntologyProvenance | null
): OntologyTree {
  const parser = new Parser();
  const quads = parser.parse(ttl);

  const classes = new Set<string>();
  const propertyKind = new Map<string, TreePropertyInfo["kind"]>();
  const subClassOf = new Map<string, string>();
  const domainOf = new Map<string, string>();
  const rangeOf = new Map<string, string>();

  for (const q of quads) {
    const s = q.subject.value;
    const p = q.predicate.value;
    const oIsNamed = q.object.termType === "NamedNode";
    const o = q.object.value;

    if (p === RDF_TYPE && oIsNamed) {
      if (CLASS_TYPES.has(o)) classes.add(s);
      else if (o === OWL_OBJECT_PROPERTY) propertyKind.set(s, "object");
      else if (o === OWL_DATATYPE_PROPERTY) propertyKind.set(s, "datatype");
      else if (PROPERTY_TYPES.has(o) && !propertyKind.has(s)) {
        propertyKind.set(s, "property");
      }
    } else if (p === RDFS_SUBCLASS_OF && oIsNamed) {
      subClassOf.set(s, o);
    } else if (p === RDFS_DOMAIN && oIsNamed) {
      domainOf.set(s, o);
    } else if (p === RDFS_RANGE && oIsNamed) {
      rangeOf.set(s, o);
    }
  }

  const sourcesByUri = provenance
    ? buildSourcesByUri(provenance)
    : new Map<string, SourceRef[]>();

  const propertiesByDomain = new Map<string, TreePropertyInfo[]>();
  const orphanProperties: TreePropertyInfo[] = [];

  for (const [uri, kind] of propertyKind) {
    const info: TreePropertyInfo = {
      uri,
      label: localName(uri),
      range: rangeOf.get(uri) ? localName(rangeOf.get(uri)!) : undefined,
      kind,
      sources: sourcesByUri.get(uri),
    };
    const domain = domainOf.get(uri);
    if (domain && classes.has(domain)) {
      const list = propertiesByDomain.get(domain) ?? [];
      list.push(info);
      propertiesByDomain.set(domain, list);
    } else {
      orphanProperties.push(info);
    }
  }

  const byUri = new Map<string, TreeClassNode>();
  for (const uri of classes) {
    byUri.set(uri, {
      uri,
      label: localName(uri),
      properties: (propertiesByDomain.get(uri) ?? []).sort((a, b) =>
        a.label.localeCompare(b.label)
      ),
      children: [],
      sources: sourcesByUri.get(uri),
    });
  }

  const roots: TreeClassNode[] = [];
  for (const node of byUri.values()) {
    const parentUri = subClassOf.get(node.uri);
    const parent = parentUri ? byUri.get(parentUri) : undefined;
    if (parent) parent.children.push(node);
    else roots.push(node);
  }

  const sortTree = (nodes: TreeClassNode[]) => {
    nodes.sort((a, b) => a.label.localeCompare(b.label));
    for (const n of nodes) sortTree(n.children);
  };
  sortTree(roots);

  orphanProperties.sort((a, b) => a.label.localeCompare(b.label));

  return { roots, orphanProperties };
}
