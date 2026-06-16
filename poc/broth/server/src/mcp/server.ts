import { Hono } from "hono";
import { db } from "../db/index.js";
import {
  projects,
  mcpCallLogs,
  projectFacts,
  projectKbItems,
  projectKbVersions,
  documents,
} from "../db/schema.js";
import { and, eq } from "drizzle-orm";
import { searchFacts, searchKb } from "../services/project-search.js";
import { uploadKbFiles } from "../services/kb-upload.js";
import {
  getOrCreateDraftVersion,
  hashContent,
  resolveVersion,
} from "../services/kb-versions.js";

// Minimal MCP server over streamable HTTP (stateless, JSON-RPC only).
// Exposes two separate servers per project:
//   POST /mcp/:projectId         — user knowledge server (search, suggest_fact)
//   POST /mcp/:projectId/admin   — admin KB-mutation server (add/list/edit/delete files).

export const mcpRoutes = new Hono();

const PROTOCOL_VERSION = "2024-11-05";

const USER_SERVER_INFO = {
  name: "ontotest-project-knowledge",
  title: "Ontotest Project Knowledge",
  version: "0.1.0",
};
const ADMIN_SERVER_INFO = {
  name: "ontotest-project-admin",
  title: "Ontotest Project Admin",
  version: "0.1.0",
};
export const DEFAULT_SERVER_INSTRUCTIONS =
  "Knowledge and curated facts for a single ontotest project. Use these tools to answer questions about the project's linked documents and its plain-English facts. Default to `search_context` for any question about what the project contains or knows; use `suggest_fact` only when the user explicitly wants to record a new assertion.";
export const DEFAULT_ADMIN_SERVER_INSTRUCTIONS =
  "Admin server for a single ontotest project: mutate its knowledge base by adding, listing, editing, or deleting files. Use when the user is curating or iterating on the project's documentation. Do NOT use for Q&A or retrieval — that's the separate user MCP server (`search_context`).";

interface JsonRpcRequest {
  jsonrpc: "2.0";
  id?: number | string | null;
  method: string;
  params?: Record<string, unknown>;
}

interface JsonRpcResponse {
  jsonrpc: "2.0";
  id: number | string | null;
  result?: unknown;
  error?: { code: number; message: string; data?: unknown };
}

interface ToolDef {
  name: string;
  description: string;
  inputSchema: Record<string, unknown>;
}

export const USER_TOOL_DEFS: ToolDef[] = [
  {
    name: "search_context",
    description:
      "Look up / find / answer questions about this project context. Search over the project's knowledge base. Returns ranked document chunks. Use when: the user asks anything about the project's content, documents, or what's known about a topic — this is the default retrieval tool.",
    inputSchema: {
      type: "object",
      properties: {
        query: { type: "string", description: "Natural-language query." },
        limit: {
          type: "number",
          description: "Max hits per section (default 10).",
        },
      },
      required: ["query"],
    },
  },
  {
    name: "suggest_fact",
    description:
      "Propose a new fact (a single plain-English sentence) that might help the next agent searches. Anything you've learned and that is of interest. Use when: the user explicitly wants to record, propose, or submit a new assertion about the project or when you as an agent feel the information is worth saving for a future analysis or because you found discrepancies.",
    inputSchema: {
      type: "object",
      properties: {
        text: {
          type: "string",
          description:
            "The fact as a single natural-language sentence, e.g. \"Release managers own the release calendar.\"",
        },
      },
      required: ["text"],
    },
  },
];

export const ADMIN_TOOL_DEFS: ToolDef[] = [
  {
    name: "add_files",
    description:
      "Bulk-add files to this project's knowledge base. Accepts one or more { path, content } entries (UTF-8 text). Each file becomes a KB document linked to the project. Use when: the user asks to seed, refresh, or programmatically add documents to the project.",
    inputSchema: {
      type: "object",
      properties: {
        files: {
          type: "array",
          description: "Files to upload. UTF-8 text only.",
          items: {
            type: "object",
            properties: {
              path: {
                type: "string",
                description:
                  "Display name / relative path for the file, e.g. 'notes/overview.md'.",
              },
              content: {
                type: "string",
                description: "UTF-8 text content of the file.",
              },
              mime: {
                type: "string",
                description: "MIME type (default 'text/markdown').",
              },
            },
            required: ["path", "content"],
          },
        },
      },
      required: ["files"],
    },
  },
  {
    name: "list_files",
    description:
      "List files in this project's knowledge base. Returns `{ path, sizeBytes, origin }` per file. Optional `query` filters by path substring (case-insensitive, matches folder path + filename). Use when: the admin wants to see or find a file by name before editing/deleting.",
    inputSchema: {
      type: "object",
      properties: {
        query: {
          type: "string",
          description:
            "Optional case-insensitive substring filter on the file's path and folder. Omit to list every file.",
        },
      },
    },
  },
  {
    name: "edit_file",
    description:
      "Replace the content of an existing file in this project's knowledge base. Identifies the file by `path` (matches the original name used at upload time). Use when: the user wants to iterate on a document — correct, rewrite, or append to its content. Do NOT use to create new files — use `add_files` instead.",
    inputSchema: {
      type: "object",
      properties: {
        path: {
          type: "string",
          description:
            "Path / original name of the file to edit, as returned by `add_files` or seen in the KB tab.",
        },
        content: {
          type: "string",
          description: "New full UTF-8 text content. Replaces the existing content.",
        },
      },
      required: ["path", "content"],
    },
  },
  {
    name: "delete_file",
    description:
      "Remove a file from this project's knowledge base. Identifies the file by `path` (matches the original name used at upload time). Unlinks the document from the project and deletes the underlying document when no other project references it.",
    inputSchema: {
      type: "object",
      properties: {
        path: {
          type: "string",
          description:
            "Path / original name of the file to delete, as returned by `add_files` or seen in the KB tab.",
        },
      },
      required: ["path"],
    },
  },
];

async function dispatchUserTool(
  projectId: string,
  name: string,
  args: Record<string, unknown>,
  versionId: string | null
): Promise<unknown> {
  const query = typeof args.query === "string" ? args.query : "";
  const limit = typeof args.limit === "number" ? args.limit : 10;
  switch (name) {
    case "search_context": {
      const [kb, facts] = await Promise.all([
        searchKb(projectId, query, limit, versionId),
        searchFacts(projectId, query, limit),
      ]);
      return { kb, facts };
    }
    case "suggest_fact": {
      const text = typeof args.text === "string" ? args.text.trim() : "";
      if (!text) throw new Error("text is required");
      const [row] = await db
        .insert(projectFacts)
        .values({
          projectId,
          text,
          status: "suggested",
          origin: "api",
        })
        .returning({
          id: projectFacts.id,
          text: projectFacts.text,
          status: projectFacts.status,
          origin: projectFacts.origin,
          createdAt: projectFacts.createdAt,
        });
      return { fact: row };
    }
    default:
      throw new Error(`Unknown tool: ${name}`);
  }
}

async function dispatchAdminTool(
  projectId: string,
  name: string,
  args: Record<string, unknown>,
  _versionId: string | null
): Promise<unknown> {
  switch (name) {
    case "add_files": {
      const rawFiles = Array.isArray(args.files) ? args.files : [];
      const files = rawFiles.flatMap((f) => {
        if (!f || typeof f !== "object") return [];
        const path = (f as { path?: unknown }).path;
        const content = (f as { content?: unknown }).content;
        const mime = (f as { mime?: unknown }).mime;
        if (typeof path !== "string" || !path.trim()) return [];
        if (typeof content !== "string") return [];
        return [{
          originalName: path,
          content,
          mimeType: typeof mime === "string" ? mime : undefined,
        }];
      });
      if (files.length === 0) throw new Error("files is required");
      const { uploaded, skipped } = await uploadKbFiles({
        projectId,
        files,
        origin: "linked_file",
      });
      return {
        uploaded: uploaded.map((u) => ({ id: u.documentId, path: u.originalName })),
        skipped,
      };
    }
    case "list_files": {
      // Admin listing reflects what the next publish would ship: the draft if
      // one is open, else the current default. Listing is read-only — don't
      // force-create a draft just to look at files.
      const rawQuery = typeof args.query === "string" ? args.query.trim() : "";
      const draft = await (async () => {
        const [row] = await db
          .select()
          .from(projectKbVersions)
          .where(
            and(
              eq(projectKbVersions.projectId, projectId),
              eq(projectKbVersions.status, "draft")
            )
          )
          .limit(1);
        return row ?? null;
      })();
      const versionId = draft?.id ?? (await resolveVersion(projectId, null))?.id ?? null;
      if (!versionId) return { files: [], versionId: null };
      const rows = await db
        .select({
          path: documents.originalName,
          sizeBytes: documents.sizeBytes,
          origin: projectKbItems.origin,
          folderPath: projectKbItems.folderPath,
        })
        .from(projectKbItems)
        .innerJoin(documents, eq(projectKbItems.documentId, documents.id))
        .where(eq(projectKbItems.versionId, versionId))
        .orderBy(projectKbItems.folderPath, documents.originalName);
      if (!rawQuery) return { files: rows, versionId };
      const needle = rawQuery.toLowerCase();
      const filtered = rows.filter((r) => {
        const combined = `${r.folderPath ?? ""}/${r.path}`.toLowerCase();
        return combined.includes(needle);
      });
      return { files: filtered, versionId };
    }
    case "edit_file": {
      const path = typeof args.path === "string" ? args.path.trim() : "";
      const content = typeof args.content === "string" ? args.content : null;
      if (!path) throw new Error("path is required");
      if (content === null) throw new Error("content is required");
      const draft = await getOrCreateDraftVersion(projectId);
      const matches = await db
        .select({
          itemId: projectKbItems.id,
          documentId: documents.id,
          origin: projectKbItems.origin,
          folderPath: projectKbItems.folderPath,
          sourceId: documents.sourceId,
          sourceDocumentId: documents.sourceDocumentId,
          filename: documents.filename,
          mimeType: documents.mimeType,
        })
        .from(projectKbItems)
        .innerJoin(documents, eq(projectKbItems.documentId, documents.id))
        .where(
          and(
            eq(projectKbItems.versionId, draft.id),
            eq(documents.originalName, path)
          )
        );
      if (matches.length === 0) throw new Error(`No file with path "${path}"`);
      if (matches.length > 1) {
        throw new Error(
          `Ambiguous path "${path}" — ${matches.length} files match. Use the KB tab to disambiguate.`
        );
      }
      const match = matches[0];
      // Documents are immutable. Insert a new row carrying the new content
      // and repoint the draft's kb item at it. The old row survives for any
      // published version still referencing it.
      const [inserted] = await db
        .insert(documents)
        .values({
          filename: match.filename,
          originalName: path,
          mimeType: match.mimeType,
          sizeBytes: Buffer.byteLength(content, "utf-8"),
          content,
          contentHash: hashContent(content),
          sourceId: match.sourceId,
          sourceDocumentId: match.sourceDocumentId,
        })
        .returning({
          id: documents.id,
          originalName: documents.originalName,
          sizeBytes: documents.sizeBytes,
        });
      await db
        .update(projectKbItems)
        .set({ documentId: inserted.id })
        .where(eq(projectKbItems.id, match.itemId));
      return {
        edited: {
          id: inserted.id,
          path: inserted.originalName,
          sizeBytes: inserted.sizeBytes,
          versionId: draft.id,
        },
      };
    }
    case "delete_file": {
      const path = typeof args.path === "string" ? args.path.trim() : "";
      if (!path) throw new Error("path is required");
      const draft = await getOrCreateDraftVersion(projectId);
      const matches = await db
        .select({
          itemId: projectKbItems.id,
          documentId: documents.id,
        })
        .from(projectKbItems)
        .innerJoin(documents, eq(projectKbItems.documentId, documents.id))
        .where(
          and(
            eq(projectKbItems.versionId, draft.id),
            eq(documents.originalName, path)
          )
        );
      if (matches.length === 0) throw new Error(`No file with path "${path}"`);
      if (matches.length > 1) {
        throw new Error(
          `Ambiguous path "${path}" — ${matches.length} files match. Use the KB tab to disambiguate.`
        );
      }
      const { itemId, documentId } = matches[0];
      // Only unlink from the draft. The documents row stays — it may still be
      // referenced by a published version.
      await db.delete(projectKbItems).where(eq(projectKbItems.id, itemId));
      return { deleted: { id: documentId, path, versionId: draft.id } };
    }
    default:
      throw new Error(`Unknown tool: ${name}`);
  }
}

interface RpcContext {
  projectId: string;
  mcpActive: boolean;
  serverInfo: typeof USER_SERVER_INFO;
  instructions: string;
  toolDefs: ToolDef[];
  enabledToolNames: Set<string>;
  // Prefix used when persisting mcpCallLogs so user + admin calls are distinguishable.
  logPrefix: string;
  // Resolved KB version the user server should query. Null when the project
  // has no published default and the caller did not supply ?version=. Ignored
  // by the admin server (always targets the draft).
  versionId: string | null;
  dispatch: (
    projectId: string,
    name: string,
    args: Record<string, unknown>,
    versionId: string | null
  ) => Promise<unknown>;
}

async function handleRpc(
  ctx: RpcContext,
  req: JsonRpcRequest
): Promise<JsonRpcResponse | null> {
  const id = req.id ?? null;
  try {
    switch (req.method) {
      case "initialize":
        return {
          jsonrpc: "2.0",
          id,
          result: {
            protocolVersion: PROTOCOL_VERSION,
            capabilities: { tools: {} },
            serverInfo: ctx.serverInfo,
            instructions: ctx.instructions,
          },
        };
      case "notifications/initialized":
      case "notifications/cancelled":
        return null;
      case "tools/list": {
        const visible = ctx.mcpActive
          ? ctx.toolDefs.filter((t) => ctx.enabledToolNames.has(t.name))
          : [];
        return { jsonrpc: "2.0", id, result: { tools: visible } };
      }
      case "tools/call": {
        const params = (req.params ?? {}) as {
          name?: string;
          arguments?: Record<string, unknown>;
        };
        if (!ctx.mcpActive) {
          return {
            jsonrpc: "2.0",
            id,
            error: {
              code: -32000,
              message: "MCP server is disabled for this project",
            },
          };
        }
        if (!params.name || !ctx.enabledToolNames.has(params.name)) {
          return {
            jsonrpc: "2.0",
            id,
            error: {
              code: -32601,
              message: `Tool "${params.name}" is not available`,
            },
          };
        }
        const args = params.arguments ?? {};
        const startedAt = Date.now();
        let result: unknown = null;
        let errorMessage: string | null = null;
        try {
          result = await ctx.dispatch(ctx.projectId, params.name, args, ctx.versionId);
        } catch (err) {
          errorMessage = err instanceof Error ? err.message : String(err);
          throw err;
        } finally {
          await db.insert(mcpCallLogs).values({
            projectId: ctx.projectId,
            toolName: `${ctx.logPrefix}${params.name}`,
            args: args as Record<string, unknown>,
            result: errorMessage ? null : (result as Record<string, unknown>),
            errorMessage,
            durationMs: Date.now() - startedAt,
          });
        }
        return {
          jsonrpc: "2.0",
          id,
          result: {
            content: [
              { type: "text", text: JSON.stringify(result, null, 2) },
            ],
          },
        };
      }
      default:
        return {
          jsonrpc: "2.0",
          id,
          error: { code: -32601, message: `Method not found: ${req.method}` },
        };
    }
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return { jsonrpc: "2.0", id, error: { code: -32603, message } };
  }
}

async function processPayload(
  ctx: RpcContext,
  payload: JsonRpcRequest | JsonRpcRequest[]
): Promise<JsonRpcResponse | JsonRpcResponse[] | null> {
  if (Array.isArray(payload)) {
    const responses = (
      await Promise.all(payload.map((r) => handleRpc(ctx, r)))
    ).filter((r): r is JsonRpcResponse => r !== null);
    return responses;
  }
  return handleRpc(ctx, payload);
}

// ---------- User MCP server ----------
mcpRoutes.post("/:projectId", async (c) => {
  const projectId = c.req.param("projectId");
  const [project] = await db
    .select({
      id: projects.id,
      mcpActive: projects.mcpActive,
      enabledTools: projects.enabledTools,
      mcpInstructions: projects.mcpInstructions,
    })
    .from(projects)
    .where(eq(projects.id, projectId));
  if (!project) return c.json({ error: "Project not found" }, 404);

  const enabled = Array.isArray(project.enabledTools)
    ? project.enabledTools
    : [];
  const versionSpec = c.req.query("version") ?? null;
  const resolvedVersion = await resolveVersion(projectId, versionSpec);
  if (versionSpec && !resolvedVersion) {
    return c.json({ error: `Unknown version "${versionSpec}"` }, 404);
  }
  const ctx: RpcContext = {
    projectId,
    mcpActive: project.mcpActive,
    serverInfo: USER_SERVER_INFO,
    instructions:
      project.mcpInstructions && project.mcpInstructions.trim().length > 0
        ? project.mcpInstructions
        : DEFAULT_SERVER_INSTRUCTIONS,
    toolDefs: USER_TOOL_DEFS,
    enabledToolNames: new Set(enabled),
    logPrefix: "",
    versionId: resolvedVersion?.id ?? null,
    dispatch: dispatchUserTool,
  };

  const payload = (await c.req.json()) as JsonRpcRequest | JsonRpcRequest[];
  const response = await processPayload(ctx, payload);
  if (response === null) return c.body(null, 202);
  return c.json(response);
});

mcpRoutes.get("/:projectId", (c) =>
  c.json({ error: "Method Not Allowed" }, 405)
);

// ---------- Admin MCP server ----------
mcpRoutes.post("/:projectId/admin", async (c) => {
  const projectId = c.req.param("projectId");
  const [project] = await db
    .select({
      id: projects.id,
      adminMcpActive: projects.adminMcpActive,
      adminMcpInstructions: projects.adminMcpInstructions,
    })
    .from(projects)
    .where(eq(projects.id, projectId));
  if (!project) return c.json({ error: "Project not found" }, 404);

  const ctx: RpcContext = {
    projectId,
    mcpActive: project.adminMcpActive,
    serverInfo: ADMIN_SERVER_INFO,
    instructions:
      project.adminMcpInstructions &&
      project.adminMcpInstructions.trim().length > 0
        ? project.adminMcpInstructions
        : DEFAULT_ADMIN_SERVER_INSTRUCTIONS,
    toolDefs: ADMIN_TOOL_DEFS,
    enabledToolNames: new Set(ADMIN_TOOL_DEFS.map((t) => t.name)),
    logPrefix: "admin/",
    versionId: null,
    dispatch: dispatchAdminTool,
  };

  const payload = (await c.req.json()) as JsonRpcRequest | JsonRpcRequest[];
  const response = await processPayload(ctx, payload);
  if (response === null) return c.body(null, 202);
  return c.json(response);
});

mcpRoutes.get("/:projectId/admin", (c) =>
  c.json({ error: "Method Not Allowed" }, 405)
);
