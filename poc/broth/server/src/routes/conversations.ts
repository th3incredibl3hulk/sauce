import { Hono } from "hono";
import { db } from "../db/index.js";
import {
  conversations,
  messages,
  pendingProposals,
  appliedChangeSets,
  ontologies,
} from "../db/schema.js";
import { eq, asc, sql } from "drizzle-orm";
import { runAgentTurn } from "../services/ontology-agent.js";
import { applyProposal } from "../services/ttl-editor.js";
import type { Proposal } from "../services/ttl-editor.js";
import type Anthropic from "@anthropic-ai/sdk";

export const conversationRoutes = new Hono();

type MessageRow = typeof messages.$inferSelect;
type ConversationRow = typeof conversations.$inferSelect;
type ProposalRow = typeof pendingProposals.$inferSelect;

async function loadSnapshot(conversationId: string) {
  const [conv] = await db
    .select()
    .from(conversations)
    .where(eq(conversations.id, conversationId));
  if (!conv) return null;

  const msgs = await db
    .select()
    .from(messages)
    .where(eq(messages.conversationId, conversationId))
    .orderBy(asc(messages.createdAt));

  const [proposal] = await db
    .select()
    .from(pendingProposals)
    .where(eq(pendingProposals.conversationId, conversationId));

  let previewTtl: string | null = null;
  if (proposal) {
    const [ont] = await db
      .select({ ttl: ontologies.ttlContent })
      .from(ontologies)
      .where(eq(ontologies.id, conv.ontologyId));
    if (ont?.ttl) {
      try {
        previewTtl = await applyProposal(ont.ttl, {
          additions: proposal.additions as Proposal["additions"],
          removals: proposal.removals as Proposal["removals"],
          edits: proposal.edits as Proposal["edits"],
        });
      } catch (err) {
        console.warn(
          `[conversation ${conversationId}] preview proposal failed:`,
          err instanceof Error ? err.message : err
        );
        previewTtl = null;
      }
    }
  }

  return {
    conversation: conv,
    messages: msgs,
    pendingProposal: proposal
      ? {
          ...proposal,
          previewTtl,
        }
      : null,
  } satisfies {
    conversation: ConversationRow;
    messages: MessageRow[];
    pendingProposal: (ProposalRow & { previewTtl: string | null }) | null;
  };
}

// Create a new conversation for an ontology
conversationRoutes.post("/", async (c) => {
  const body = await c.req.json<{ ontologyId: string }>();
  if (!body.ontologyId) return c.json({ error: "ontologyId required" }, 400);

  const [ont] = await db
    .select()
    .from(ontologies)
    .where(eq(ontologies.id, body.ontologyId));
  if (!ont) return c.json({ error: "ontology not found" }, 404);

  const [conv] = await db
    .insert(conversations)
    .values({ ontologyId: body.ontologyId })
    .returning();

  console.log(`[conversation] created ${conv.id} for ontology ${body.ontologyId}`);

  return c.json({
    conversation: conv,
    messages: [],
    pendingProposal: null,
  });
});

// Get a conversation with messages + pending proposal
conversationRoutes.get("/:id", async (c) => {
  const snap = await loadSnapshot(c.req.param("id"));
  if (!snap) return c.json({ error: "not found" }, 404);
  return c.json(snap);
});

// Send a user message; runs the agent tool loop
conversationRoutes.post("/:id/messages", async (c) => {
  const conversationId = c.req.param("id");
  const body = await c.req.json<{ content: string }>();
  if (!body.content?.trim()) return c.json({ error: "content required" }, 400);

  const [conv] = await db
    .select()
    .from(conversations)
    .where(eq(conversations.id, conversationId));
  if (!conv) return c.json({ error: "not found" }, 404);
  if (conv.closedAt) return c.json({ error: "conversation is closed" }, 400);

  const existing = await db
    .select()
    .from(messages)
    .where(eq(messages.conversationId, conversationId))
    .orderBy(asc(messages.createdAt));

  const priorForApi: Anthropic.Messages.MessageParam[] = existing
    .filter((m) => m.role !== "system")
    .map((m) => ({
      role: m.role as "user" | "assistant",
      content: m.content as Anthropic.Messages.ContentBlockParam[],
    }));

  console.log(
    `[conversation ${conversationId}] user message (${body.content.length} chars)`
  );
  const turnStart = Date.now();

  const result = await runAgentTurn(
    conv.ontologyId,
    priorForApi,
    body.content,
    async (m) => {
      await db.insert(messages).values({
        conversationId,
        role: m.role,
        content: m.content,
      });
    }
  );

  console.log(
    `[conversation ${conversationId}] agent done in ${Date.now() - turnStart}ms — tokens: ${result.inputTokensDelta} in / ${result.outputTokensDelta} out — proposal: ${result.proposal ? "yes" : "no"}`
  );

  // Update token counters
  await db
    .update(conversations)
    .set({
      inputTokens: sql`${conversations.inputTokens} + ${result.inputTokensDelta}`,
      outputTokens: sql`${conversations.outputTokens} + ${result.outputTokensDelta}`,
    })
    .where(eq(conversations.id, conversationId));

  // Upsert pending proposal if the agent produced one
  if (result.proposal) {
    const p = result.proposal;
    await db
      .delete(pendingProposals)
      .where(eq(pendingProposals.conversationId, conversationId));
    await db.insert(pendingProposals).values({
      conversationId,
      summary: p.summary,
      additions: p.additions,
      removals: p.removals,
      edits: p.edits,
    });
  }

  const snap = await loadSnapshot(conversationId);
  return c.json(snap);
});

// Approve the pending proposal: apply to ontology, archive, delete pending
conversationRoutes.post("/:id/approve", async (c) => {
  const conversationId = c.req.param("id");
  const [conv] = await db
    .select()
    .from(conversations)
    .where(eq(conversations.id, conversationId));
  if (!conv) return c.json({ error: "not found" }, 404);

  const [proposal] = await db
    .select()
    .from(pendingProposals)
    .where(eq(pendingProposals.conversationId, conversationId));
  if (!proposal) return c.json({ error: "no pending proposal" }, 400);

  const [ont] = await db
    .select()
    .from(ontologies)
    .where(eq(ontologies.id, conv.ontologyId));
  if (!ont) return c.json({ error: "ontology missing" }, 404);

  const newTtl = await applyProposal(ont.ttlContent ?? "", {
    additions: proposal.additions as Proposal["additions"],
    removals: proposal.removals as Proposal["removals"],
    edits: proposal.edits as Proposal["edits"],
  });

  await db
    .update(ontologies)
    .set({ ttlContent: newTtl, updatedAt: new Date() })
    .where(eq(ontologies.id, conv.ontologyId));

  await db.insert(appliedChangeSets).values({
    ontologyId: conv.ontologyId,
    conversationId,
    summary: proposal.summary,
    additions: proposal.additions,
    removals: proposal.removals,
    edits: proposal.edits,
    inputTokens: conv.inputTokens,
    outputTokens: conv.outputTokens,
  });

  const additionsCount = (proposal.additions as unknown[]).length;
  const removalsCount = (proposal.removals as unknown[]).length;
  const editsCount = (proposal.edits as unknown[]).length;
  const counts = additionsCount + removalsCount + editsCount;
  await db.insert(messages).values({
    conversationId,
    role: "system",
    content: [{ type: "text", text: `Applied ${counts} changes.` }],
  });

  await db
    .delete(pendingProposals)
    .where(eq(pendingProposals.conversationId, conversationId));

  console.log(
    `[conversation ${conversationId}] proposal approved — +${additionsCount} -${removalsCount} ~${editsCount}`
  );

  const snap = await loadSnapshot(conversationId);
  return c.json(snap);
});

// Reject the pending proposal
conversationRoutes.post("/:id/reject", async (c) => {
  const conversationId = c.req.param("id");
  await db
    .delete(pendingProposals)
    .where(eq(pendingProposals.conversationId, conversationId));
  await db.insert(messages).values({
    conversationId,
    role: "system",
    content: [{ type: "text", text: "Proposal rejected." }],
  });
  console.log(`[conversation ${conversationId}] proposal rejected`);
  const snap = await loadSnapshot(conversationId);
  if (!snap) return c.json({ error: "not found" }, 404);
  return c.json(snap);
});

// Close the conversation, discarding any pending proposal
conversationRoutes.post("/:id/close", async (c) => {
  const conversationId = c.req.param("id");
  await db
    .delete(pendingProposals)
    .where(eq(pendingProposals.conversationId, conversationId));
  await db
    .update(conversations)
    .set({ closedAt: new Date() })
    .where(eq(conversations.id, conversationId));
  console.log(`[conversation ${conversationId}] closed`);
  return c.json({ ok: true });
});
