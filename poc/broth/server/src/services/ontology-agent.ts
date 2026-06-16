import Anthropic from "@anthropic-ai/sdk";
import { db } from "../db/index.js";
import { documents, ontologyDocuments, ontologies } from "../db/schema.js";
import { eq, inArray } from "drizzle-orm";
import { matchTriples, applyProposal } from "./ttl-editor.js";
import type { Proposal, Triple, ProposalEdit } from "./ttl-editor.js";

const client = new Anthropic();
const MODEL = "claude-sonnet-4-20250514";
const MAX_ITERATIONS = 10;

const SYSTEM_PROMPT = `You are an ontology editor assistant. You help a user refine an OWL/RDF ontology (Turtle/.ttl) by proposing precise changes as structured triple edits.

Available tools let you:
- read_ttl: inspect the current ontology
- find_triples: locate existing triples by subject/predicate/object pattern
- search_documents: keyword-search the linked source documents
- read_document: read a (slice of a) source document
- propose_changes: submit a batch of additions/removals/edits for the user to approve

Rules:
1. Use full/expanded IRIs (e.g. http://www.w3.org/2002/07/owl#Class), not prefixed names.
2. Before proposing edits that affect existing triples, call find_triples to confirm the exact current shape — otherwise removals may not match and the edit will fail silently.
3. Gather document evidence with search_documents / read_document when the user's request is ambiguous or factual.
4. When you have a concrete plan, call propose_changes exactly once with:
   - additions: new triples to add
   - removals: existing triples to delete
   - edits: { from, to } pairs where one triple is replaced by another
   - summary: one short human sentence (e.g. "Add Hotfix class with rdfs:label and rdfs:subClassOf Release.")
5. You CANNOT apply changes directly — the user must approve. Do not pretend to have applied anything.
6. If the user just asks a question, answer in prose without calling propose_changes.

Triple shape (JSON):
  { subject: IRI-or-_:bnode, predicate: IRI, object: IRI-or-literal-or-bnode, objectKind: "iri"|"literal"|"bnode", datatype?: IRI, language?: string }`;

type AnthropicMessage = Anthropic.Messages.MessageParam;
type ContentBlock = Anthropic.Messages.ContentBlockParam;

interface Tool {
  name: string;
  description: string;
  input_schema: Record<string, unknown>;
}

const TRIPLE_SCHEMA = {
  type: "object",
  properties: {
    subject: { type: "string", description: "IRI or _:bnode" },
    predicate: { type: "string", description: "IRI" },
    object: { type: "string" },
    objectKind: { type: "string", enum: ["iri", "literal", "bnode"] },
    datatype: { type: "string", description: "Literal datatype IRI (optional)" },
    language: { type: "string", description: "Literal language tag (optional)" },
  },
  required: ["subject", "predicate", "object", "objectKind"],
  additionalProperties: false,
};

const TOOLS: Tool[] = [
  {
    name: "read_ttl",
    description: "Return the current TTL content of the ontology being edited.",
    input_schema: { type: "object", properties: {}, additionalProperties: false },
  },
  {
    name: "find_triples",
    description:
      "Find triples matching a pattern. Any of subject/predicate/object can be omitted to leave it unconstrained. IRI matching only; do not use for literal objects.",
    input_schema: {
      type: "object",
      properties: {
        subject: { type: "string" },
        predicate: { type: "string" },
        object: { type: "string", description: "IRI only" },
      },
      additionalProperties: false,
    },
  },
  {
    name: "search_documents",
    description:
      "Case-insensitive keyword search across source documents linked to this ontology. Returns matched documents with short excerpts around each hit.",
    input_schema: {
      type: "object",
      properties: {
        query: { type: "string" },
      },
      required: ["query"],
      additionalProperties: false,
    },
  },
  {
    name: "read_document",
    description:
      "Read a source document's content. Optionally slice with start/end character offsets for large documents.",
    input_schema: {
      type: "object",
      properties: {
        documentId: { type: "string" },
        start: { type: "number" },
        end: { type: "number" },
      },
      required: ["documentId"],
      additionalProperties: false,
    },
  },
  {
    name: "propose_changes",
    description:
      "Submit a batch of proposed changes for user approval. Terminates the turn. Call at most once per turn.",
    input_schema: {
      type: "object",
      properties: {
        additions: { type: "array", items: TRIPLE_SCHEMA },
        removals: { type: "array", items: TRIPLE_SCHEMA },
        edits: {
          type: "array",
          items: {
            type: "object",
            properties: { from: TRIPLE_SCHEMA, to: TRIPLE_SCHEMA },
            required: ["from", "to"],
            additionalProperties: false,
          },
        },
        summary: { type: "string" },
      },
      required: ["additions", "removals", "edits", "summary"],
      additionalProperties: false,
    },
  },
];

async function linkedDocuments(ontologyId: string) {
  const links = await db
    .select({ documentId: ontologyDocuments.documentId })
    .from(ontologyDocuments)
    .where(eq(ontologyDocuments.ontologyId, ontologyId));
  const ids = links.map((l) => l.documentId);
  if (ids.length === 0) return [];
  return db
    .select()
    .from(documents)
    .where(inArray(documents.id, ids));
}

async function executeTool(
  name: string,
  input: Record<string, unknown>,
  ontologyId: string
): Promise<{ result: unknown; proposal?: Proposal & { summary: string } }> {
  if (name === "read_ttl") {
    const [row] = await db
      .select({ ttl: ontologies.ttlContent })
      .from(ontologies)
      .where(eq(ontologies.id, ontologyId));
    return { result: row?.ttl ?? "" };
  }
  if (name === "find_triples") {
    const [row] = await db
      .select({ ttl: ontologies.ttlContent })
      .from(ontologies)
      .where(eq(ontologies.id, ontologyId));
    if (!row?.ttl) return { result: [] };
    const matches = matchTriples(row.ttl, {
      subject: input.subject as string | undefined,
      predicate: input.predicate as string | undefined,
      object: input.object as string | undefined,
    });
    return { result: matches.slice(0, 50) };
  }
  if (name === "search_documents") {
    const query = String(input.query ?? "").trim();
    if (!query) return { result: [] };
    const docs = await linkedDocuments(ontologyId);
    const needle = query.toLowerCase();
    const results = docs
      .map((d) => {
        const content = d.content;
        const lower = content.toLowerCase();
        const excerpts: string[] = [];
        let idx = 0;
        while (excerpts.length < 5) {
          const hit = lower.indexOf(needle, idx);
          if (hit === -1) break;
          const start = Math.max(0, hit - 80);
          const end = Math.min(content.length, hit + needle.length + 80);
          excerpts.push(
            (start > 0 ? "…" : "") + content.slice(start, end) + (end < content.length ? "…" : "")
          );
          idx = hit + needle.length;
        }
        return excerpts.length > 0
          ? { documentId: d.id, filename: d.originalName, excerpts }
          : null;
      })
      .filter((r): r is NonNullable<typeof r> => r !== null);
    return { result: results };
  }
  if (name === "read_document") {
    const docId = String(input.documentId);
    const [doc] = await db
      .select()
      .from(documents)
      .where(eq(documents.id, docId));
    if (!doc) return { result: { error: "document not found" } };
    const start = typeof input.start === "number" ? input.start : 0;
    const end = typeof input.end === "number" ? input.end : doc.content.length;
    return {
      result: {
        filename: doc.originalName,
        totalLength: doc.content.length,
        slice: doc.content.slice(start, end),
      },
    };
  }
  if (name === "propose_changes") {
    const proposal = {
      additions: (input.additions ?? []) as Triple[],
      removals: (input.removals ?? []) as Triple[],
      edits: (input.edits ?? []) as ProposalEdit[],
      summary: String(input.summary ?? "Proposed changes"),
    };
    // Validate that it applies cleanly.
    const [row] = await db
      .select({ ttl: ontologies.ttlContent })
      .from(ontologies)
      .where(eq(ontologies.id, ontologyId));
    try {
      await applyProposal(row?.ttl ?? "", proposal);
    } catch (err) {
      return {
        result: {
          error: `Proposal could not be applied cleanly: ${
            err instanceof Error ? err.message : String(err)
          }. Revisit your triples and try again.`,
        },
      };
    }
    return {
      result: {
        ok: true,
        summary: proposal.summary,
        counts: {
          additions: proposal.additions.length,
          removals: proposal.removals.length,
          edits: proposal.edits.length,
        },
      },
      proposal,
    };
  }
  return { result: { error: `Unknown tool: ${name}` } };
}

export interface AgentRunResult {
  inputTokensDelta: number;
  outputTokensDelta: number;
  proposal: (Proposal & { summary: string }) | null;
}

export type PersistMessage = (msg: {
  role: "user" | "assistant";
  content: ContentBlock[];
}) => Promise<void>;

export async function runAgentTurn(
  ontologyId: string,
  priorMessages: AnthropicMessage[],
  userContent: string,
  persistMessage: PersistMessage
): Promise<AgentRunResult> {
  const messages: AnthropicMessage[] = [
    ...priorMessages,
    { role: "user", content: userContent },
  ];

  await persistMessage({
    role: "user",
    content: [{ type: "text", text: userContent }],
  });

  let inputTokensDelta = 0;
  let outputTokensDelta = 0;
  let proposal: (Proposal & { summary: string }) | null = null;
  let finalStopReason: string | null = null;

  for (let iter = 0; iter < MAX_ITERATIONS; iter++) {
    const iterStart = Date.now();
    const response = await client.messages.create({
      model: MODEL,
      max_tokens: 4096,
      system: SYSTEM_PROMPT,
      tools: TOOLS as unknown as Anthropic.Messages.Tool[],
      messages,
    });

    inputTokensDelta += response.usage.input_tokens;
    outputTokensDelta += response.usage.output_tokens;
    finalStopReason = response.stop_reason ?? null;

    console.log(
      `[agent] iter ${iter + 1}/${MAX_ITERATIONS} — ${Date.now() - iterStart}ms — tokens ${response.usage.input_tokens}/${response.usage.output_tokens} — stop=${response.stop_reason}`
    );

    const assistantBlocks = response.content as ContentBlock[];
    messages.push({ role: "assistant", content: assistantBlocks });
    await persistMessage({ role: "assistant", content: assistantBlocks });

    const toolUses = response.content.filter(
      (b): b is Anthropic.Messages.ToolUseBlock => b.type === "tool_use"
    );

    if (response.stop_reason !== "tool_use" || toolUses.length === 0) {
      break;
    }

    const toolResults: ContentBlock[] = [];
    for (const tu of toolUses) {
      const argPreview = summarizeToolArgs(tu.input);
      console.log(`[agent] tool ${tu.name}${argPreview ? ` ${argPreview}` : ""}`);
      const { result, proposal: maybeProposal } = await executeTool(
        tu.name,
        tu.input as Record<string, unknown>,
        ontologyId
      );
      if (maybeProposal) proposal = maybeProposal;
      toolResults.push({
        type: "tool_result",
        tool_use_id: tu.id,
        content: JSON.stringify(result),
      });
    }

    messages.push({ role: "user", content: toolResults });
    await persistMessage({ role: "user", content: toolResults });

    if (proposal) break;
  }

  console.log(
    `[agent] final — stop=${finalStopReason} — tokens in/out=${inputTokensDelta}/${outputTokensDelta} — proposal=${proposal ? "yes" : "no"}`
  );

  return { inputTokensDelta, outputTokensDelta, proposal };
}

function summarizeToolArgs(input: unknown): string {
  try {
    const str = JSON.stringify(input);
    if (!str || str === "{}") return "";
    return str.length > 120 ? str.slice(0, 117) + "..." : str;
  } catch {
    return "";
  }
}
