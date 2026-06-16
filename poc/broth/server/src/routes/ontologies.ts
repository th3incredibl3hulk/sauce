import { Hono } from "hono";
import { db } from "../db/index.js";
import {
  ontologies,
  ontologyDocuments,
  ontologyCollibraSources,
  appliedChangeSets,
  entityProvenance,
  documents,
} from "../db/schema.js";
import { eq, inArray, desc } from "drizzle-orm";
import { randomUUID } from "crypto";
import {
  enqueueGeneration,
  enqueueCollibraImport,
  abortLocalJob,
} from "../queue/boss.js";
import { listGlossaryAssets } from "../services/collibra.js";

export const ontologyRoutes = new Hono();

// List all ontologies
ontologyRoutes.get("/", async (c) => {
  const rows = await db
    .select()
    .from(ontologies)
    .orderBy(ontologies.createdAt);
  return c.json(rows);
});

// Get all ontologies in a group
ontologyRoutes.get("/group/:groupId", async (c) => {
  const groupId = c.req.param("groupId");
  const rows = await db
    .select()
    .from(ontologies)
    .where(eq(ontologies.groupId, groupId))
    .orderBy(ontologies.pipeline);
  if (!rows.length) return c.json({ error: "Not found" }, 404);

  const ontologyIds = rows.map((r) => r.id);

  const links = await db
    .select()
    .from(ontologyDocuments)
    .where(inArray(ontologyDocuments.ontologyId, ontologyIds));

  const docsByOntology = new Map<string, string[]>();
  for (const link of links) {
    const list = docsByOntology.get(link.ontologyId) ?? [];
    list.push(link.documentId);
    docsByOntology.set(link.ontologyId, list);
  }

  const collibraRows = await db
    .select()
    .from(ontologyCollibraSources)
    .where(inArray(ontologyCollibraSources.ontologyId, ontologyIds));

  // Backfill assetIds for sources imported before they were persisted.
  // Results are cached back into the row so this only runs once per source.
  const glossaryAssetCache = new Map<string, string[]>();
  for (const row of collibraRows) {
    const current = (row.assetIds as string[] | null) ?? [];
    if (current.length > 0) continue;
    try {
      let resolved = glossaryAssetCache.get(row.glossaryId);
      if (!resolved) {
        resolved = [];
        let cursor: string | undefined = undefined;
        while (true) {
          const { items, nextCursor } = await listGlossaryAssets(row.glossaryId, {
            cursor,
            limit: 500,
          });
          for (const a of items) resolved.push(a.id);
          if (!nextCursor || items.length === 0) break;
          cursor = nextCursor;
        }
        glossaryAssetCache.set(row.glossaryId, resolved);
      }
      if (resolved.length > 0) {
        await db
          .update(ontologyCollibraSources)
          .set({ assetIds: resolved })
          .where(eq(ontologyCollibraSources.id, row.id));
        row.assetIds = resolved;
      }
    } catch (err) {
      console.warn(
        `[ontologies] failed to backfill assetIds for glossary ${row.glossaryId}:`,
        err
      );
    }
  }

  const collibraByOntology = new Map<
    string,
    { glossaryId: string; glossaryName: string; assetIds: string[] }[]
  >();
  for (const row of collibraRows) {
    const list = collibraByOntology.get(row.ontologyId) ?? [];
    list.push({
      glossaryId: row.glossaryId,
      glossaryName: row.glossaryName,
      assetIds: (row.assetIds as string[]) ?? [],
    });
    collibraByOntology.set(row.ontologyId, list);
  }

  return c.json(
    rows.map((r) => ({
      ...r,
      documentIds: docsByOntology.get(r.id) ?? [],
      collibraSources: collibraByOntology.get(r.id) ?? [],
    }))
  );
});

// Source provenance for every entity/relation in an ontology
ontologyRoutes.get("/:id/provenance", async (c) => {
  const id = c.req.param("id");
  const rows = await db
    .select({
      kind: entityProvenance.kind,
      entityUri: entityProvenance.entityUri,
      subjectUri: entityProvenance.subjectUri,
      predicateUri: entityProvenance.predicateUri,
      objectUri: entityProvenance.objectUri,
      documentId: entityProvenance.documentId,
      filename: documents.filename,
      sentence: entityProvenance.sentence,
      triple: entityProvenance.triple,
    })
    .from(entityProvenance)
    .leftJoin(documents, eq(entityProvenance.documentId, documents.id))
    .where(eq(entityProvenance.ontologyId, id));

  const entities = rows
    .filter((r) => r.kind === "entity")
    .map(({ kind: _kind, subjectUri: _s, predicateUri: _p, objectUri: _o, ...rest }) => rest);
  const relations = rows
    .filter((r) => r.kind === "relation")
    .map(({ kind: _kind, entityUri: _e, ...rest }) => rest);

  return c.json({ entities, relations });
});

// Applied change history for an ontology
ontologyRoutes.get("/:id/history", async (c) => {
  const id = c.req.param("id");
  const rows = await db
    .select()
    .from(appliedChangeSets)
    .where(eq(appliedChangeSets.ontologyId, id))
    .orderBy(desc(appliedChangeSets.appliedAt));
  return c.json(rows);
});

// Get single ontology with its document IDs
ontologyRoutes.get("/:id", async (c) => {
  const id = c.req.param("id");
  const [ontology] = await db
    .select()
    .from(ontologies)
    .where(eq(ontologies.id, id));

  if (!ontology) return c.json({ error: "Not found" }, 404);

  const docs = await db
    .select({ documentId: ontologyDocuments.documentId })
    .from(ontologyDocuments)
    .where(eq(ontologyDocuments.ontologyId, id));

  return c.json({ ...ontology, documentIds: docs.map((d) => d.documentId) });
});

// Create ontology referencing already-uploaded documents (JSON) — supports multiple pipelines
ontologyRoutes.post("/", async (c) => {
  const body = await c.req.json<{
    name: string;
    useCase: string;
    pipelines?: ("direct" | "ner" | "hybrid")[];
    documentIds?: string[];
    collibraSelections?: {
      glossaryId: string;
      glossaryName: string;
      assetIds: string[];
    }[];
  }>();
  if (!body.name || !body.useCase) {
    return c.json({ error: "name and useCase are required" }, 400);
  }
  const pipelines = (body.pipelines?.length ? body.pipelines : ["direct"]) as (
    | "direct"
    | "ner"
    | "hybrid"
  )[];
  const docIds = body.documentIds ?? [];
  const collibraSelections = (body.collibraSelections ?? [])
    .filter((s) => s.glossaryId && s.glossaryName)
    .map((s) => ({
      glossaryId: s.glossaryId,
      glossaryName: s.glossaryName,
      assetIds: Array.isArray(s.assetIds) ? s.assetIds : [],
    }));
  const hasCollibra = collibraSelections.length > 0;
  const groupId = randomUUID();

  const collibraSummary = hasCollibra
    ? `${collibraSelections.length} glossaries (${collibraSelections
        .map((s) => (s.assetIds.length === 0 ? "all" : `${s.assetIds.length}`))
        .join(", ")})`
    : "none";
  console.log(
    `[ontologies] creating group ${groupId} "${body.name}" — pipelines: [${pipelines.join(", ")}] — docs: ${docIds.length} — collibra: ${collibraSummary}`
  );

  // Create one ontology per pipeline, all sharing the same groupId
  const created = [];
  for (const pipeline of pipelines) {
    const [ontology] = await db
      .insert(ontologies)
      .values({ groupId, name: body.name, useCase: body.useCase, pipeline, status: "pending" })
      .returning();

    if (docIds.length > 0) {
      await db.insert(ontologyDocuments).values(
        docIds.map((docId) => ({
          ontologyId: ontology.id,
          documentId: docId,
        }))
      );
    }

    if (hasCollibra) {
      await db.insert(ontologyCollibraSources).values(
        collibraSelections.map((s) => ({
          ontologyId: ontology.id,
          glossaryId: s.glossaryId,
          glossaryName: s.glossaryName,
          assetIds: s.assetIds,
        }))
      );
      await enqueueCollibraImport({
        ontologyId: ontology.id,
        useCase: body.useCase,
        pipeline,
        existingDocumentIds: docIds,
      });
    } else {
      await enqueueGeneration({
        ontologyId: ontology.id,
        documentIds: docIds,
        useCase: body.useCase,
        pipeline,
      });
    }
    created.push(ontology);
  }

  return c.json(created, 202);
});

// Cancel an in-flight (or queued) generation
ontologyRoutes.post("/:id/cancel", async (c) => {
  const id = c.req.param("id");
  const [row] = await db
    .select()
    .from(ontologies)
    .where(eq(ontologies.id, id));
  if (!row) return c.json({ error: "Not found" }, 404);
  if (row.status !== "pending" && row.status !== "generating") {
    return c.json({ error: `Cannot cancel: status is ${row.status}` }, 409);
  }

  await db
    .update(ontologies)
    .set({ cancelRequested: true, updatedAt: new Date() })
    .where(eq(ontologies.id, id));

  const abortedInMemory = abortLocalJob(id);
  console.log(
    `[ontologies] cancel requested for ${id} (in-memory abort: ${abortedInMemory})`
  );
  return c.json({ ok: true, abortedInMemory });
});

// Relaunch a failed/cancelled/completed ontology — resets and re-enqueues
ontologyRoutes.post("/:id/relaunch", async (c) => {
  const id = c.req.param("id");
  const [row] = await db
    .select()
    .from(ontologies)
    .where(eq(ontologies.id, id));
  if (!row) return c.json({ error: "Not found" }, 404);
  if (row.status === "pending" || row.status === "generating") {
    return c.json({ error: `Already active: status is ${row.status}` }, 409);
  }

  const docLinks = await db
    .select({ documentId: ontologyDocuments.documentId })
    .from(ontologyDocuments)
    .where(eq(ontologyDocuments.ontologyId, id));

  await db
    .update(ontologies)
    .set({
      status: "pending",
      ttlContent: null,
      errorMessage: null,
      inputTokens: null,
      outputTokens: null,
      generationTimeMs: null,
      progress: 0,
      progressStage: null,
      cancelRequested: false,
      updatedAt: new Date(),
    })
    .where(eq(ontologies.id, id));

  await enqueueGeneration({
    ontologyId: id,
    documentIds: docLinks.map((d) => d.documentId),
    useCase: row.useCase,
    pipeline: row.pipeline,
  });

  return c.json({ ok: true });
});

// Delete all ontologies in a group
ontologyRoutes.delete("/group/:groupId", async (c) => {
  const groupId = c.req.param("groupId");
  await db.delete(ontologies).where(eq(ontologies.groupId, groupId));
  return c.json({ ok: true });
});

// Delete single ontology
ontologyRoutes.delete("/:id", async (c) => {
  const id = c.req.param("id");
  await db.delete(ontologies).where(eq(ontologies.id, id));
  return c.json({ ok: true });
});

