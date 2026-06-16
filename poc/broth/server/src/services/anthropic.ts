import Anthropic from "@anthropic-ai/sdk";
import type { Triple } from "./ner.js";
import type { AltLabel, ResidualProse } from "./hybrid-extractors.js";

const client = new Anthropic();

export interface GenerationResult {
  ttl: string;
  inputTokens: number;
  outputTokens: number;
}

export interface StreamProgress {
  signal?: AbortSignal;
  onTokenProgress?: (outputTokenEstimate: number) => void;
}

const SYSTEM_PROMPT_DIRECT = `You are an ontology engineering expert. Your task is to analyze source documents and create a formal OWL/RDF ontology in Turtle (.ttl) format.

Rules:
1. Output ONLY valid Turtle syntax. Wrap it in a \`\`\`turtle code block.
2. Define a base namespace and appropriate prefixes (owl, rdf, rdfs, xsd, skos).
3. Extract key concepts as owl:Class instances with rdfs:label and rdfs:comment.
4. Define a class hierarchy using rdfs:subClassOf where appropriate.
5. Create owl:ObjectProperty and owl:DatatypeProperty for relationships and attributes.
6. Set rdfs:domain and rdfs:range on all properties.
7. Add rdfs:comment annotations to document the meaning of each term.
8. The ontology should be focused on the provided use case — do not model everything in the documents, only what is relevant.
9. Use descriptive, CamelCase names for classes (e.g., ReleaseProcess) and camelCase for properties (e.g., hasOwner).
10. Include a few representative owl:NamedIndividual instances if they help illustrate the ontology.
11. Provenance: declare \`:sourceFile a owl:AnnotationProperty .\` in the base namespace. For every owl:Class, owl:ObjectProperty, owl:DatatypeProperty, and owl:NamedIndividual you define, add one \`:sourceFile "<filename>"\` annotation for each source document whose content justifies the term. The filename MUST match exactly one of the \`--- <filename> ---\` markers from the input. If multiple documents justify the same term, emit multiple \`:sourceFile\` triples for it.`;

const SYSTEM_PROMPT_NER = `You are an ontology engineering expert. You receive a list of pre-extracted (Subject, Relation, Object) triples from source documents. Your task is to organize these into a formal OWL/RDF ontology in Turtle (.ttl) format.

Rules:
1. Output ONLY valid Turtle syntax. Wrap it in a \`\`\`turtle code block.
2. Define a base namespace and appropriate prefixes (owl, rdf, rdfs, xsd, skos).
3. Identify key concepts from subjects/objects and model them as owl:Class with rdfs:label and rdfs:comment.
4. Define a class hierarchy using rdfs:subClassOf where the triples imply taxonomic relationships (e.g., "is_a" relations).
5. Convert relation types into owl:ObjectProperty or owl:DatatypeProperty with rdfs:domain and rdfs:range.
6. Merge and deduplicate similar concepts (e.g., "release process" and "release processes" are the same class).
7. Focus on the provided use case — ignore triples that are not relevant.
8. Use descriptive, CamelCase names for classes (e.g., ReleaseProcess) and camelCase for properties (e.g., hasOwner).
9. Include a few representative owl:NamedIndividual instances if they help illustrate the ontology.`;

const SYSTEM_PROMPT_HYBRID = `You are an ontology engineering expert. You receive three kinds of inputs extracted from heterogeneous source documents: authoritative seed triples (from structured sources such as existing ontologies or glossary pages), alt-label mappings (acronyms / synonyms / definitions), and optionally a small amount of residual prose. Your task is to assemble them into one coherent OWL/RDF ontology in Turtle (.ttl) format.

Rules:
1. Output ONLY valid Turtle syntax. Wrap it in a \`\`\`turtle code block.
2. Define a base namespace and appropriate prefixes (owl, rdf, rdfs, xsd, skos).
3. Treat the Seed Triples as ground truth: preserve their labels verbatim and map each subject/object to an owl:Class (or owl:NamedIndividual when appropriate).
4. Use rdfs:subClassOf for "is_a" seed triples; convert other relations into owl:ObjectProperty with rdfs:domain and rdfs:range.
5. For every entry in the Alt Labels section:
   - kind="acronym" → add \`skos:hiddenLabel "<alt>"\` on the class matching \`<canonical>\`.
   - kind="synonym" → add \`skos:altLabel "<alt>"\` on the class matching \`<canonical>\`.
   - kind="definition" → add \`skos:definition "<alt>"\` (or rdfs:comment) on the class matching \`<canonical>\`.
   Do NOT create new classes for the alt strings themselves.
6. Use the Residual Prose only to fill gaps (extra rdfs:comment text, additional relations). Do not contradict seed triples.
7. Merge and deduplicate similar concepts (e.g., "release process" and "release processes" are the same class).
8. Use descriptive, CamelCase names for classes (e.g., ReleaseProcess) and camelCase for properties (e.g., hasOwner).
9. Focus on the provided use case — ignore inputs not relevant to it.`;

function extractTtl(text: string): string {
  const match = text.match(/```(?:turtle|ttl)?\s*\n([\s\S]*?)```/);
  return match ? match[1].trim() : text.trim();
}

const MODEL = "claude-sonnet-4-20250514";
const MAX_TOKENS = 8192;

async function streamToResult(
  params: Anthropic.MessageStreamParams,
  opts: StreamProgress
): Promise<GenerationResult> {
  const start = Date.now();
  const stream = client.messages.stream(params, { signal: opts.signal });

  if (opts.onTokenProgress) {
    stream.on("text", (_delta, snapshot) => {
      opts.onTokenProgress!(Math.ceil(snapshot.length / 4));
    });
  }

  const message = await stream.finalMessage();
  console.log(
    `[anthropic] ${MODEL} stream — tokens ${message.usage.input_tokens} in / ${message.usage.output_tokens} out — ${Date.now() - start}ms`
  );

  const text = message.content
    .filter((b): b is Anthropic.TextBlock => b.type === "text")
    .map((b) => b.text)
    .join("");

  return {
    ttl: extractTtl(text),
    inputTokens: message.usage.input_tokens,
    outputTokens: message.usage.output_tokens,
  };
}

export async function generateFromDocs(
  documents: { filename: string; content: string }[],
  useCase: string,
  opts: StreamProgress = {}
): Promise<GenerationResult> {
  const docContext = documents
    .map((d) => `--- ${d.filename} ---\n${d.content}`)
    .join("\n\n");

  return streamToResult(
    {
      model: MODEL,
      max_tokens: MAX_TOKENS,
      system: SYSTEM_PROMPT_DIRECT,
      messages: [
        {
          role: "user",
          content: `## Use Case\n${useCase}\n\n## Source Documents\n\n${docContext}`,
        },
      ],
    },
    opts
  );
}

export async function generateFromTriples(
  triples: Triple[],
  useCase: string,
  opts: StreamProgress = {}
): Promise<GenerationResult> {
  const triplesText = triples
    .map((t) => `(${t.subject}, ${t.relation}, ${t.object})`)
    .join("\n");

  return streamToResult(
    {
      model: MODEL,
      max_tokens: MAX_TOKENS,
      system: SYSTEM_PROMPT_NER,
      messages: [
        {
          role: "user",
          content: `## Use Case\n${useCase}\n\n## Extracted Triples (${triples.length} total)\n\n${triplesText}`,
        },
      ],
    },
    opts
  );
}

export async function generateHybrid(
  seedTriples: Triple[],
  altLabels: AltLabel[],
  residualProse: ResidualProse[],
  useCase: string,
  opts: StreamProgress = {}
): Promise<GenerationResult> {
  const sections: string[] = [`## Use Case\n${useCase}`];

  if (seedTriples.length > 0) {
    const lines = seedTriples
      .map((t) => `(${t.subject}, ${t.relation}, ${t.object})`)
      .join("\n");
    sections.push(`## Seed Triples (authoritative — ${seedTriples.length} total)\n\n${lines}`);
  }

  if (altLabels.length > 0) {
    const lines = altLabels
      .map((a) => `- ${a.kind}: "${a.canonical}" ← "${a.alt}"`)
      .join("\n");
    sections.push(`## Alt Labels (${altLabels.length} total)\n\n${lines}`);
  }

  if (residualProse.length > 0) {
    const chunks = residualProse
      .map((d) => `--- ${d.filename} ---\n${d.content}`)
      .join("\n\n");
    sections.push(`## Residual Prose\n\n${chunks}`);
  }

  return streamToResult(
    {
      model: MODEL,
      max_tokens: MAX_TOKENS,
      system: SYSTEM_PROMPT_HYBRID,
      messages: [{ role: "user", content: sections.join("\n\n") }],
    },
    opts
  );
}

export const MAX_OUTPUT_TOKENS = MAX_TOKENS;
