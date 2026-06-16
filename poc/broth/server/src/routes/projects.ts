import { Hono } from "hono";
import { and, desc, eq, inArray, sql } from "drizzle-orm";
import { db } from "../db/index.js";
import {
  projects,
  projectKbItems,
  projectKbVersions,
  documents,
  ontologies,
  mcpCallLogs,
  integrationSources,
  sourceImportJobs,
} from "../db/schema.js";
import { searchProjectContext } from "../services/project-search.js";
import {
  USER_TOOL_DEFS,
  ADMIN_TOOL_DEFS,
  DEFAULT_SERVER_INSTRUCTIONS,
  DEFAULT_ADMIN_SERVER_INSTRUCTIONS,
} from "../mcp/server.js";
import { uploadKbFiles } from "../services/kb-upload.js";
import {
  publishVersion,
  resolveVersion,
} from "../services/kb-versions.js";
import { enqueueSourceImport } from "../queue/boss.js";
import Anthropic from "@anthropic-ai/sdk";

type SourceKind =
  | "confluence_page"
  | "collibra_glossary"
  | "collibra_data_product";

export const projectRoutes = new Hono();

// List all projects
projectRoutes.get("/", async (c) => {
  const rows = await db
    .select()
    .from(projects)
    .orderBy(desc(projects.createdAt));
  return c.json(rows);
});

// Create project
projectRoutes.post("/", async (c) => {
  const body = await c.req.json<{
    name: string;
    description?: string | null;
    ontologyGroupId?: string | null;
  }>();
  if (!body.name?.trim()) {
    return c.json({ error: "name is required" }, 400);
  }
  const enabledTools = USER_TOOL_DEFS.map((t) => t.name);
  const [row] = await db
    .insert(projects)
    .values({
      name: body.name.trim(),
      description: body.description ?? null,
      ontologyGroupId: body.ontologyGroupId ?? null,
      enabledTools,
    })
    .returning();
  return c.json(row, 201);
});

// MCP tools exposed by this project, each flagged with its current enabled state.
projectRoutes.get("/:id/mcp/tools", async (c) => {
  const projectId = c.req.param("id");
  const [project] = await db
    .select({ enabledTools: projects.enabledTools })
    .from(projects)
    .where(eq(projects.id, projectId));
  if (!project) return c.json({ error: "Not found" }, 404);
  const enabled = new Set(project.enabledTools);
  return c.json(
    USER_TOOL_DEFS.map((t) => ({ ...t, enabled: enabled.has(t.name) }))
  );
});

// Admin MCP tools exposed by this project (read-only list — no per-tool toggle).
projectRoutes.get("/:id/mcp/admin-tools", async (c) => {
  return c.json(ADMIN_TOOL_DEFS.map((t) => ({ ...t, enabled: true })));
});

// Generate a candidate MCP "instructions" string for the project.
// Does not persist — the client decides whether to save it via PATCH.
projectRoutes.post("/:id/mcp-instructions/suggest", async (c) => {
  const projectId = c.req.param("id");
  const [project] = await db
    .select({
      id: projects.id,
      name: projects.name,
      description: projects.description,
      enabledTools: projects.enabledTools,
    })
    .from(projects)
    .where(eq(projects.id, projectId));
  if (!project) return c.json({ error: "Not found" }, 404);

  const enabled = new Set(project.enabledTools ?? []);
  const toolsBlock = USER_TOOL_DEFS.filter((t) => enabled.has(t.name))
    .map((t) => `- ${t.name}: ${t.description}`)
    .join("\n");

  const prompt = `You are writing the "instructions" string that an MCP server sends to connected LLM clients on initialize. It is the top-level hint that tells the client what this server is for and how to decide whether any of its tools are relevant to the user's question.

Project name: ${project.name}
Project description: ${project.description ?? "(none)"}

Enabled tools:
${toolsBlock || "(none)"}

Default fallback (what we'd send if no project-specific instructions were set):
"""
${DEFAULT_SERVER_INSTRUCTIONS}
"""

Write a single short paragraph (2-4 sentences, under 600 characters) tailored to THIS project. Front-load the domain (what the project is about) so a client can tell from one glance whether this server is relevant. End with a one-sentence hint on which tool to reach for first. No preamble, no markdown headings, no quotes around the output — just the paragraph.`;

  try {
    const client = new Anthropic();
    const resp = await client.messages.create({
      model: "claude-sonnet-4-20250514",
      max_tokens: 400,
      messages: [{ role: "user", content: prompt }],
    });
    const text = resp.content
      .filter((b): b is Anthropic.TextBlock => b.type === "text")
      .map((b) => b.text)
      .join("")
      .trim();
    if (!text) return c.json({ error: "Empty LLM response" }, 502);
    return c.json({ instructions: text });
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return c.json({ error: message }, 502);
  }
});

// Generate a candidate Admin MCP "instructions" string for the project.
projectRoutes.post("/:id/mcp-admin-instructions/suggest", async (c) => {
  const projectId = c.req.param("id");
  const [project] = await db
    .select({
      id: projects.id,
      name: projects.name,
      description: projects.description,
    })
    .from(projects)
    .where(eq(projects.id, projectId));
  if (!project) return c.json({ error: "Not found" }, 404);

  const toolsBlock = ADMIN_TOOL_DEFS.map((t) => `- ${t.name}: ${t.description}`)
    .join("\n");

  const prompt = `You are writing the "instructions" string that an ADMIN MCP server sends to connected LLM clients on initialize. This server is SEPARATE from the project's user/read MCP server: its tools MUTATE the project's knowledge base (add, list, edit, delete files). It is intended for curators/admins iterating on documentation, not for end-user Q&A.

Project name: ${project.name}
Project description: ${project.description ?? "(none)"}

Admin tools on this server:
${toolsBlock}

Default fallback (what we'd send if no project-specific instructions were set):
"""
${DEFAULT_ADMIN_SERVER_INSTRUCTIONS}
"""

Write a single short paragraph (2-4 sentences, under 600 characters) tailored to THIS project. Make it unmistakably clear this is the admin/write server for curating THIS project's knowledge base (name it). End with a one-sentence hint on which tool to reach for first when the user asks to add/edit/delete content. No preamble, no markdown headings, no quotes around the output — just the paragraph.`;

  try {
    const client = new Anthropic();
    const resp = await client.messages.create({
      model: "claude-sonnet-4-20250514",
      max_tokens: 400,
      messages: [{ role: "user", content: prompt }],
    });
    const text = resp.content
      .filter((b): b is Anthropic.TextBlock => b.type === "text")
      .map((b) => b.text)
      .join("")
      .trim();
    if (!text) return c.json({ error: "Empty LLM response" }, 502);
    return c.json({ instructions: text });
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return c.json({ error: message }, 502);
  }
});

// MCP call history.
projectRoutes.get("/:id/mcp/logs", async (c) => {
  const projectId = c.req.param("id");
  const limit = Math.min(Number(c.req.query("limit") ?? 100), 500);
  const rows = await db
    .select()
    .from(mcpCallLogs)
    .where(eq(mcpCallLogs.projectId, projectId))
    .orderBy(desc(mcpCallLogs.createdAt))
    .limit(limit);
  return c.json(rows);
});

// Get one project with KB items + linked ontology summary
projectRoutes.get("/:id", async (c) => {
  const id = c.req.param("id");
  const [project] = await db.select().from(projects).where(eq(projects.id, id));
  if (!project) return c.json({ error: "Not found" }, 404);

  const kbRows = await db
    .select({
      itemId: projectKbItems.id,
      documentId: projectKbItems.documentId,
      sourceId: projectKbItems.sourceId,
      folderPath: projectKbItems.folderPath,
      origin: projectKbItems.origin,
      metadata: projectKbItems.metadata,
      createdAt: projectKbItems.createdAt,
      originalName: documents.originalName,
      mimeType: documents.mimeType,
      sizeBytes: documents.sizeBytes,
    })
    .from(projectKbItems)
    .innerJoin(documents, eq(projectKbItems.documentId, documents.id))
    .where(eq(projectKbItems.projectId, id))
    .orderBy(projectKbItems.folderPath, documents.originalName);

  const sourceRows = await db
    .select()
    .from(integrationSources)
    .where(eq(integrationSources.projectId, id))
    .orderBy(desc(integrationSources.updatedAt));
  let sourcesWithJobs: Array<
    (typeof sourceRows)[number] & { latestJob: unknown }
  > = [];
  if (sourceRows.length > 0) {
    const latestJobs = await db
      .select()
      .from(sourceImportJobs)
      .where(
        inArray(
          sourceImportJobs.sourceId,
          sourceRows.map((r) => r.id)
        )
      )
      .orderBy(desc(sourceImportJobs.createdAt));
    const byId = new Map<string, (typeof latestJobs)[number]>();
    for (const j of latestJobs) {
      if (!byId.has(j.sourceId)) byId.set(j.sourceId, j);
    }
    sourcesWithJobs = sourceRows.map((r) => ({
      ...r,
      latestJob: byId.get(r.id) ?? null,
    }));
  }

  let ontologyGroup: { groupId: string; name: string; runs: { id: string; pipeline: string; status: string }[] } | null = null;
  if (project.ontologyGroupId) {
    const runs = await db
      .select({
        id: ontologies.id,
        name: ontologies.name,
        pipeline: ontologies.pipeline,
        status: ontologies.status,
      })
      .from(ontologies)
      .where(eq(ontologies.groupId, project.ontologyGroupId));
    if (runs.length) {
      ontologyGroup = {
        groupId: project.ontologyGroupId,
        name: runs[0].name,
        runs: runs.map((r) => ({ id: r.id, pipeline: r.pipeline, status: r.status })),
      };
    }
  }

  return c.json({
    ...project,
    kbItems: kbRows,
    ontologyGroup,
    sources: sourcesWithJobs,
  });
});

// Rename / relink ontology
projectRoutes.patch("/:id", async (c) => {
  const id = c.req.param("id");
  const body = await c.req.json<{
    name?: string;
    description?: string | null;
    ontologyGroupId?: string | null;
    mcpActive?: boolean;
    mcpInstructions?: string | null;
    adminMcpActive?: boolean;
    adminMcpInstructions?: string | null;
    enabledTools?: string[];
  }>();
  const patch: Record<string, unknown> = { updatedAt: new Date() };
  if (body.name !== undefined) patch.name = body.name.trim();
  if (body.description !== undefined) patch.description = body.description;
  if (body.ontologyGroupId !== undefined)
    patch.ontologyGroupId = body.ontologyGroupId;
  if (body.mcpActive !== undefined) patch.mcpActive = body.mcpActive;
  if (body.mcpInstructions !== undefined) {
    const v = body.mcpInstructions;
    patch.mcpInstructions =
      typeof v === "string" && v.trim().length > 0 ? v : null;
  }
  if (body.adminMcpActive !== undefined)
    patch.adminMcpActive = body.adminMcpActive;
  if (body.adminMcpInstructions !== undefined) {
    const v = body.adminMcpInstructions;
    patch.adminMcpInstructions =
      typeof v === "string" && v.trim().length > 0 ? v : null;
  }
  if (body.enabledTools !== undefined) {
    const known = new Set(USER_TOOL_DEFS.map((t) => t.name));
    patch.enabledTools = body.enabledTools.filter((n) => known.has(n));
  }

  const [row] = await db
    .update(projects)
    .set(patch)
    .where(eq(projects.id, id))
    .returning();
  if (!row) return c.json({ error: "Not found" }, 404);
  return c.json(row);
});

// Delete project. Local-only markdown notes (origin=local_md) are removed; linked docs remain.
projectRoutes.delete("/:id", async (c) => {
  const id = c.req.param("id");
  const localDocs = await db
    .select({ documentId: projectKbItems.documentId })
    .from(projectKbItems)
    .where(
      and(
        eq(projectKbItems.projectId, id),
        eq(projectKbItems.origin, "local_md")
      )
    );
  await db.delete(projects).where(eq(projects.id, id));
  if (localDocs.length) {
    await db.delete(documents).where(
      inArray(
        documents.id,
        localDocs.map((d) => d.documentId)
      )
    );
  }
  return c.json({ ok: true });
});

// Upload KB files (multipart). Optional `folderPath` form field for virtual folder.
projectRoutes.post("/:id/kb/upload", async (c) => {
  const projectId = c.req.param("id");
  const [project] = await db
    .select({ id: projects.id })
    .from(projects)
    .where(eq(projects.id, projectId));
  if (!project) return c.json({ error: "Not found" }, 404);

  const body = await c.req.parseBody({ all: true });
  const files = Array.isArray(body["files"]) ? body["files"] : [body["files"]];
  const folderPathRaw = body["folderPath"];
  const folderPath =
    typeof folderPathRaw === "string" && folderPathRaw.length > 0
      ? folderPathRaw
      : null;
  const origin = folderPath ? "linked_folder" : "linked_file";

  const actualFiles = files.filter((f): f is File => f instanceof File);
  const inputs = await Promise.all(
    actualFiles.map(async (f) => ({
      originalName: f.name,
      content: await f.text(),
      mimeType: f.type || "text/markdown",
    }))
  );
  const { uploaded } = await uploadKbFiles({
    projectId,
    files: inputs,
    folderPath,
    origin,
  });
  return c.json(uploaded, 201);
});

// Kick off async Confluence imports. One integrationSources row per selected
// root page; one sourceImportJob enqueued per source. Returns immediately with
// {sources:[{sourceId, jobId}]}.
projectRoutes.post("/:id/kb/confluence", async (c) => {
  const projectId = c.req.param("id");
  const [project] = await db
    .select({ id: projects.id })
    .from(projects)
    .where(eq(projects.id, projectId));
  if (!project) return c.json({ error: "Not found" }, 404);

  const body = await c.req.json<{
    selections?: {
      pageId: string;
      pageTitle?: string;
      includeChildren?: boolean;
    }[];
  }>();
  const selections = (body.selections ?? []).filter((s) => s.pageId);
  if (selections.length === 0) {
    return c.json({ error: "selections is required" }, 400);
  }

  const out: { sourceId: string; jobId: string }[] = [];
  for (const sel of selections) {
    const includeChildren = sel.includeChildren !== false;
    const externalRef = { rootPageId: sel.pageId, includeChildren };
    const refKey = `${sel.pageId}:${includeChildren ? "tree" : "page"}`;
    const displayName = sel.pageTitle?.trim() || `Confluence page ${sel.pageId}`;

    const [source] = await db
      .insert(integrationSources)
      .values({
        projectId,
        kind: "confluence_page",
        displayName,
        externalRef,
        externalRefKey: refKey,
      })
      .onConflictDoUpdate({
        target: [
          integrationSources.projectId,
          integrationSources.kind,
          integrationSources.externalRefKey,
        ],
        set: {
          displayName,
          externalRef,
          updatedAt: new Date(),
        },
      })
      .returning();

    const [job] = await db
      .insert(sourceImportJobs)
      .values({ sourceId: source.id, status: "pending" })
      .returning();

    await enqueueSourceImport({ jobId: job.id, sourceId: source.id });
    out.push({ sourceId: source.id, jobId: job.id });
  }

  return c.json({ sources: out }, 202);
});

// Kick off async Collibra imports. One integrationSources row per selected
// domain (glossary or data product); one job enqueued per source.
projectRoutes.post("/:id/kb/collibra", async (c) => {
  const projectId = c.req.param("id");
  const [project] = await db
    .select({ id: projects.id })
    .from(projects)
    .where(eq(projects.id, projectId));
  if (!project) return c.json({ error: "Not found" }, 404);

  const body = await c.req.json<{
    source: "glossary" | "data_product";
    selections: {
      domainId: string;
      domainName: string;
      assetIds?: string[];
    }[];
  }>();
  const src = body.source;
  if (src !== "glossary" && src !== "data_product") {
    return c.json({ error: "source must be 'glossary' or 'data_product'" }, 400);
  }
  const selections = (body.selections ?? []).filter((s) => s.domainId);
  if (selections.length === 0) {
    return c.json({ error: "selections is required" }, 400);
  }

  const kind: SourceKind =
    src === "glossary" ? "collibra_glossary" : "collibra_data_product";

  const out: { sourceId: string; jobId: string }[] = [];
  for (const sel of selections) {
    const assetIds = sel.assetIds?.filter(Boolean) ?? [];
    const externalRef = {
      domainId: sel.domainId,
      domainName: sel.domainName,
      assetIds: assetIds.length > 0 ? assetIds : null,
    };
    // Subset imports don't collapse into the "whole-domain" source — key them
    // separately so each re-import remains idempotent.
    const refKey =
      assetIds.length > 0
        ? `${sel.domainId}:${assetIds.slice().sort().join(",")}`
        : `${sel.domainId}:all`;
    const displayName = sel.domainName || `Collibra ${sel.domainId}`;

    const [source] = await db
      .insert(integrationSources)
      .values({
        projectId,
        kind,
        displayName,
        externalRef,
        externalRefKey: refKey,
      })
      .onConflictDoUpdate({
        target: [
          integrationSources.projectId,
          integrationSources.kind,
          integrationSources.externalRefKey,
        ],
        set: {
          displayName,
          externalRef,
          updatedAt: new Date(),
        },
      })
      .returning();

    const [job] = await db
      .insert(sourceImportJobs)
      .values({ sourceId: source.id, status: "pending" })
      .returning();

    await enqueueSourceImport({ jobId: job.id, sourceId: source.id });
    out.push({ sourceId: source.id, jobId: job.id });
  }

  return c.json({ sources: out }, 202);
});

// ---------- integrationSources listing / deletion ----------

projectRoutes.get("/:id/sources", async (c) => {
  const projectId = c.req.param("id");
  const rows = await db
    .select({
      id: integrationSources.id,
      projectId: integrationSources.projectId,
      kind: integrationSources.kind,
      displayName: integrationSources.displayName,
      externalRef: integrationSources.externalRef,
      lastSyncAt: integrationSources.lastSyncAt,
      lastSyncJobId: integrationSources.lastSyncJobId,
      itemCount: integrationSources.itemCount,
      createdAt: integrationSources.createdAt,
      updatedAt: integrationSources.updatedAt,
    })
    .from(integrationSources)
    .where(eq(integrationSources.projectId, projectId))
    .orderBy(desc(integrationSources.updatedAt));

  if (rows.length === 0) return c.json([]);

  // Attach the latest job per source so the UI can render status/progress.
  const latestJobs = await db
    .select()
    .from(sourceImportJobs)
    .where(
      inArray(
        sourceImportJobs.sourceId,
        rows.map((r) => r.id)
      )
    )
    .orderBy(desc(sourceImportJobs.createdAt));
  const byId = new Map<string, (typeof latestJobs)[number]>();
  for (const j of latestJobs) {
    if (!byId.has(j.sourceId)) byId.set(j.sourceId, j);
  }

  return c.json(
    rows.map((r) => ({ ...r, latestJob: byId.get(r.id) ?? null }))
  );
});

projectRoutes.delete("/:projectId/sources/:sourceId", async (c) => {
  const projectId = c.req.param("projectId");
  const sourceId = c.req.param("sourceId");
  const [row] = await db
    .select()
    .from(integrationSources)
    .where(
      and(
        eq(integrationSources.id, sourceId),
        eq(integrationSources.projectId, projectId)
      )
    );
  if (!row) return c.json({ error: "Not found" }, 404);

  // Remove the source's kb links (documents linger if referenced elsewhere).
  await db
    .delete(projectKbItems)
    .where(
      and(
        eq(projectKbItems.projectId, projectId),
        eq(projectKbItems.sourceId, sourceId)
      )
    );
  await db.delete(integrationSources).where(eq(integrationSources.id, sourceId));
  return c.json({ ok: true });
});

// Delete an entire folder (and nested subfolders) in one go. `path` is the
// folder prefix stored on project_kb_items.folder_path. All local_md documents
// under that subtree are removed too; linked file/folder rows just lose their
// kb link.
projectRoutes.delete("/:projectId/kb/folder", async (c) => {
  const projectId = c.req.param("projectId");
  const path = c.req.query("path") ?? "";
  if (!path.trim()) return c.json({ error: "path is required" }, 400);
  const normalized = path.replace(/\/+$/, "");

  const items = await db
    .select({
      itemId: projectKbItems.id,
      documentId: projectKbItems.documentId,
      origin: projectKbItems.origin,
    })
    .from(projectKbItems)
    .where(
      and(
        eq(projectKbItems.projectId, projectId),
        // folder_path = path OR folder_path LIKE path/%
        sql`(${projectKbItems.folderPath} = ${normalized}
             OR ${projectKbItems.folderPath} LIKE ${normalized + "/%"})`
      )
    );

  if (items.length === 0) return c.json({ ok: true, deletedItems: 0 });

  const localDocIds = items
    .filter((i) => i.origin === "local_md")
    .map((i) => i.documentId);
  const itemIds = items.map((i) => i.itemId);

  await db.transaction(async (tx) => {
    await tx.delete(projectKbItems).where(inArray(projectKbItems.id, itemIds));
    if (localDocIds.length > 0) {
      await tx.delete(documents).where(inArray(documents.id, localDocIds));
    }
  });

  return c.json({ ok: true, deletedItems: itemIds.length });
});

// Unlink a KB item. Deletes the underlying document only if it is a local note.
projectRoutes.delete("/:projectId/kb/items/:itemId", async (c) => {
  const projectId = c.req.param("projectId");
  const itemId = c.req.param("itemId");
  const [item] = await db
    .select()
    .from(projectKbItems)
    .where(
      and(eq(projectKbItems.projectId, projectId), eq(projectKbItems.id, itemId))
    );
  if (!item) return c.json({ error: "Not found" }, 404);

  await db.delete(projectKbItems).where(eq(projectKbItems.id, itemId));
  if (item.origin === "local_md") {
    await db.delete(documents).where(eq(documents.id, item.documentId));
  }
  return c.json({ ok: true });
});

// Search KB + ontology. Logged to mcp_call_logs with a synthetic tool name so the
// built-in Search tester shows up in the same History tab as external MCP clients.
projectRoutes.post("/:id/search", async (c) => {
  const projectId = c.req.param("id");
  const body = await c.req.json<{ query: string; limit?: number; version?: string }>();
  const args = { query: body.query ?? "", limit: body.limit ?? 10 };
  const startedAt = Date.now();
  let result: unknown = null;
  let errorMessage: string | null = null;
  try {
    const resolved = await resolveVersion(projectId, body.version ?? null);
    result = await searchProjectContext(
      projectId,
      args.query,
      args.limit,
      resolved?.id ?? null
    );
    return c.json(result);
  } catch (err) {
    errorMessage = err instanceof Error ? err.message : String(err);
    throw err;
  } finally {
    await db.insert(mcpCallLogs).values({
      projectId,
      toolName: "search (UI)",
      args,
      result: errorMessage ? null : (result as Record<string, unknown>),
      errorMessage,
      durationMs: Date.now() - startedAt,
    });
  }
});

// List all versions of a project. Returns them newest-first with a flag
// indicating which one is the project's current default.
projectRoutes.get("/:id/kb/versions", async (c) => {
  const projectId = c.req.param("id");
  const [project] = await db
    .select({ defaultVersionId: projects.defaultVersionId })
    .from(projects)
    .where(eq(projects.id, projectId));
  if (!project) return c.json({ error: "Project not found" }, 404);
  const rows = await db
    .select()
    .from(projectKbVersions)
    .where(eq(projectKbVersions.projectId, projectId))
    .orderBy(desc(projectKbVersions.createdAt));
  return c.json({
    defaultVersionId: project.defaultVersionId,
    versions: rows,
  });
});

// Publish a draft (or re-publish an archived version): flips status, stamps
// publishedAt, and makes this version the project's default.
projectRoutes.post("/:id/kb/versions/:versionId/publish", async (c) => {
  const projectId = c.req.param("id");
  const versionId = c.req.param("versionId");
  try {
    const published = await publishVersion(projectId, versionId);
    return c.json({ version: published });
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return c.json({ error: message }, 400);
  }
});
