import { Hono } from "hono";
import { and, desc, eq } from "drizzle-orm";
import { db } from "../db/index.js";
import { projectFacts, projects } from "../db/schema.js";

export const factRoutes = new Hono();

// List facts for a project. Optional filters: ?status=ready|suggested, ?origin=ui|api
factRoutes.get("/:projectId/facts", async (c) => {
  const projectId = c.req.param("projectId");
  const statusFilter = c.req.query("status");
  const originFilter = c.req.query("origin");
  const conds = [eq(projectFacts.projectId, projectId)];
  if (statusFilter === "ready" || statusFilter === "suggested") {
    conds.push(eq(projectFacts.status, statusFilter));
  }
  if (originFilter === "ui" || originFilter === "api") {
    conds.push(eq(projectFacts.origin, originFilter));
  }
  const rows = await db
    .select({
      id: projectFacts.id,
      projectId: projectFacts.projectId,
      text: projectFacts.text,
      status: projectFacts.status,
      origin: projectFacts.origin,
      createdAt: projectFacts.createdAt,
      updatedAt: projectFacts.updatedAt,
    })
    .from(projectFacts)
    .where(and(...conds))
    .orderBy(desc(projectFacts.createdAt));
  return c.json(rows);
});

// Admin add — stored as status=ready, origin=ui.
factRoutes.post("/:projectId/facts", async (c) => {
  const projectId = c.req.param("projectId");
  const [project] = await db
    .select({ id: projects.id })
    .from(projects)
    .where(eq(projects.id, projectId));
  if (!project) return c.json({ error: "Project not found" }, 404);

  const body = await c.req.json<{ text: string; status?: "ready" | "suggested" }>();
  const text = body.text?.trim();
  if (!text) return c.json({ error: "text is required" }, 400);

  const [row] = await db
    .insert(projectFacts)
    .values({
      projectId,
      text,
      status: body.status === "suggested" ? "suggested" : "ready",
      origin: "ui",
    })
    .returning({
      id: projectFacts.id,
      projectId: projectFacts.projectId,
      text: projectFacts.text,
      status: projectFacts.status,
      origin: projectFacts.origin,
      createdAt: projectFacts.createdAt,
      updatedAt: projectFacts.updatedAt,
    });
  return c.json(row, 201);
});

// Edit a fact — change text and/or status.
factRoutes.patch("/:projectId/facts/:factId", async (c) => {
  const projectId = c.req.param("projectId");
  const factId = c.req.param("factId");
  const [existing] = await db
    .select()
    .from(projectFacts)
    .where(
      and(eq(projectFacts.projectId, projectId), eq(projectFacts.id, factId))
    );
  if (!existing) return c.json({ error: "Not found" }, 404);

  const body = await c.req.json<{ text?: string; status?: "ready" | "suggested" }>();
  const patch: Record<string, unknown> = { updatedAt: new Date() };
  if (body.text !== undefined) patch.text = body.text.trim();
  if (body.status !== undefined) patch.status = body.status;

  const [row] = await db
    .update(projectFacts)
    .set(patch)
    .where(eq(projectFacts.id, factId))
    .returning({
      id: projectFacts.id,
      projectId: projectFacts.projectId,
      text: projectFacts.text,
      status: projectFacts.status,
      origin: projectFacts.origin,
      createdAt: projectFacts.createdAt,
      updatedAt: projectFacts.updatedAt,
    });
  return c.json(row);
});

// Delete a fact.
factRoutes.delete("/:projectId/facts/:factId", async (c) => {
  const projectId = c.req.param("projectId");
  const factId = c.req.param("factId");
  await db
    .delete(projectFacts)
    .where(
      and(eq(projectFacts.projectId, projectId), eq(projectFacts.id, factId))
    );
  return c.json({ ok: true });
});
