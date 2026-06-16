import { Parser } from "n3";
import type { ElementDefinition } from "cytoscape";
import type { OntologyProvenance } from "./types";

function localName(uri: string): string {
  const hashIdx = uri.lastIndexOf("#");
  const slashIdx = uri.lastIndexOf("/");
  return uri.substring(Math.max(hashIdx, slashIdx) + 1) || uri;
}

// Well-known type URIs to color-code nodes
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

export function ttlToGraphElements(
  ttl: string,
  provenance?: OntologyProvenance | null
): ElementDefinition[] {
  const parser = new Parser();
  const quads = parser.parse(ttl);

  const nodeIds = new Set<string>();
  const nodeTypes = new Map<string, "class" | "property" | "individual">();
  const elements: ElementDefinition[] = [];

  // First pass: determine node types via rdf:type
  for (const quad of quads) {
    if (quad.predicate.value === RDF_TYPE && quad.object.termType === "NamedNode") {
      const subj = quad.subject.value;
      if (CLASS_TYPES.has(quad.object.value)) {
        nodeTypes.set(subj, "class");
      } else if (PROPERTY_TYPES.has(quad.object.value)) {
        nodeTypes.set(subj, "property");
      } else if (!nodeTypes.has(subj)) {
        nodeTypes.set(subj, "individual");
      }
    }
  }

  function ensureNode(uri: string) {
    if (nodeIds.has(uri)) return;
    nodeIds.add(uri);
    const type = nodeTypes.get(uri) ?? "individual";
    elements.push({
      data: { id: uri, label: localName(uri), nodeType: type },
    });
  }

  // Second pass: build edges for NamedNode objects
  for (const quad of quads) {
    if (quad.object.termType !== "NamedNode") continue;

    const subj = quad.subject.value;
    const obj = quad.object.value;
    const pred = quad.predicate.value;

    // Skip rdf:type edges to OWL built-in types (noisy)
    if (pred === RDF_TYPE && (CLASS_TYPES.has(obj) || PROPERTY_TYPES.has(obj))) {
      ensureNode(subj);
      continue;
    }

    ensureNode(subj);
    ensureNode(obj);

    elements.push({
      data: {
        id: `${subj}-${pred}-${obj}`,
        source: subj,
        target: obj,
        label: localName(pred),
      },
    });
  }

  if (provenance) {
    appendProvenance(elements, nodeIds, provenance);
  }

  return elements;
}

interface SourceAggregate {
  filename: string;
  sentences: string[];
}

function appendProvenance(
  elements: ElementDefinition[],
  existingNodeIds: Set<string>,
  provenance: OntologyProvenance
) {
  // Group sources by documentId so each source file is one node.
  const sourceById = new Map<string, SourceAggregate>();
  // targetKey → Set<documentId>
  const linksByTarget = new Map<string, Map<string, Set<string>>>();

  const noteLink = (
    targetKey: string,
    documentId: string,
    filename: string,
    sentence: string | null
  ) => {
    const agg = sourceById.get(documentId) ?? { filename, sentences: [] };
    if (sentence && !agg.sentences.includes(sentence)) {
      agg.sentences.push(sentence);
    }
    sourceById.set(documentId, agg);

    const perTarget = linksByTarget.get(targetKey) ?? new Map();
    const sentences = perTarget.get(documentId) ?? new Set<string>();
    if (sentence) sentences.add(sentence);
    perTarget.set(documentId, sentences);
    linksByTarget.set(targetKey, perTarget);
  };

  for (const e of provenance.entities) {
    if (!e.documentId || !e.filename) continue;
    if (!existingNodeIds.has(e.entityUri)) continue;
    noteLink(e.entityUri, e.documentId, e.filename, e.sentence);
  }
  for (const r of provenance.relations) {
    if (!r.documentId || !r.filename) continue;
    const edgeKey = `${r.subjectUri}-${r.predicateUri}-${r.objectUri}`;
    noteLink(edgeKey, r.documentId, r.filename, r.sentence);
  }

  for (const [documentId, agg] of sourceById) {
    const id = `source:${documentId}`;
    elements.push({
      data: {
        id,
        label: agg.filename,
        nodeType: "source",
        sentences: agg.sentences,
      },
    });
  }

  for (const [targetKey, perTarget] of linksByTarget) {
    for (const [documentId, sentences] of perTarget) {
      elements.push({
        data: {
          id: `foundIn:${targetKey}:${documentId}`,
          source: targetKey,
          target: `source:${documentId}`,
          label: "foundIn",
          edgeType: "foundIn",
          sentences: Array.from(sentences),
        },
      });
    }
  }
}
