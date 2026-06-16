import { Hono } from "hono";
import { and, desc, eq } from "drizzle-orm";
import { db } from "../db/index.js";
import { projectWarnings, projects } from "../db/schema.js";

export const warningRoutes = new Hono();

type WarningLevel = "error" | "warning" | "info";
type WarningTargetType = "fact" | "triple" | "document";

const LEVELS: WarningLevel[] = ["error", "warning", "info"];
const TARGETS: WarningTargetType[] = ["fact", "triple", "document"];

const warningCols = {
  id: projectWarnings.id,
  projectId: projectWarnings.projectId,
  targetType: projectWarnings.targetType,
  targetId: projectWarnings.targetId,
  level: projectWarnings.level,
  category: projectWarnings.category,
  message: projectWarnings.message,
  lineNumber: projectWarnings.lineNumber,
  createdAt: projectWarnings.createdAt,
  updatedAt: projectWarnings.updatedAt,
};

// List warnings for a project. Optional filters: ?targetType=fact|triple|document, ?targetId=<uuid>, ?level=error|warning|info
warningRoutes.get("/:projectId/warnings", async (c) => {
  const projectId = c.req.param("projectId");
  const targetTypeQ = c.req.query("targetType");
  const targetIdQ = c.req.query("targetId");
  const levelQ = c.req.query("level");

  const conds = [eq(projectWarnings.projectId, projectId)];
  if (targetTypeQ && (TARGETS as string[]).includes(targetTypeQ)) {
    conds.push(eq(projectWarnings.targetType, targetTypeQ as WarningTargetType));
  }
  if (targetIdQ) conds.push(eq(projectWarnings.targetId, targetIdQ));
  if (levelQ && (LEVELS as string[]).includes(levelQ)) {
    conds.push(eq(projectWarnings.level, levelQ as WarningLevel));
  }

  const rows = await db
    .select(warningCols)
    .from(projectWarnings)
    .where(and(...conds))
    .orderBy(desc(projectWarnings.createdAt));
  return c.json(rows);
});

warningRoutes.post("/:projectId/warnings", async (c) => {
  const projectId = c.req.param("projectId");
  const [project] = await db
    .select({ id: projects.id })
    .from(projects)
    .where(eq(projects.id, projectId));
  if (!project) return c.json({ error: "Project not found" }, 404);

  const body = await c.req.json<{
    targetType: WarningTargetType;
    targetId: string;
    level: WarningLevel;
    category: string;
    message: string;
    lineNumber?: number | null;
  }>();

  if (!(TARGETS as string[]).includes(body.targetType)) {
    return c.json({ error: "targetType must be fact|triple|document" }, 400);
  }
  if (!(LEVELS as string[]).includes(body.level)) {
    return c.json({ error: "level must be error|warning|info" }, 400);
  }
  const category = body.category?.trim();
  const message = body.message?.trim();
  const targetId = body.targetId?.trim();
  if (!category) return c.json({ error: "category is required" }, 400);
  if (!message) return c.json({ error: "message is required" }, 400);
  if (!targetId) return c.json({ error: "targetId is required" }, 400);

  const [row] = await db
    .insert(projectWarnings)
    .values({
      projectId,
      targetType: body.targetType,
      targetId,
      level: body.level,
      category,
      message,
      lineNumber:
        typeof body.lineNumber === "number" && Number.isFinite(body.lineNumber)
          ? Math.trunc(body.lineNumber)
          : null,
    })
    .returning(warningCols);
  return c.json(row, 201);
});

warningRoutes.patch("/:projectId/warnings/:warningId", async (c) => {
  const projectId = c.req.param("projectId");
  const warningId = c.req.param("warningId");
  const [existing] = await db
    .select()
    .from(projectWarnings)
    .where(
      and(
        eq(projectWarnings.projectId, projectId),
        eq(projectWarnings.id, warningId)
      )
    );
  if (!existing) return c.json({ error: "Not found" }, 404);

  const body = await c.req.json<{
    level?: WarningLevel;
    category?: string;
    message?: string;
    lineNumber?: number | null;
  }>();

  const patch: Record<string, unknown> = { updatedAt: new Date() };
  if (body.level !== undefined) {
    if (!(LEVELS as string[]).includes(body.level)) {
      return c.json({ error: "level must be error|warning|info" }, 400);
    }
    patch.level = body.level;
  }
  if (body.category !== undefined) patch.category = body.category.trim();
  if (body.message !== undefined) patch.message = body.message.trim();
  if (body.lineNumber !== undefined) {
    patch.lineNumber =
      body.lineNumber === null
        ? null
        : Number.isFinite(body.lineNumber)
          ? Math.trunc(body.lineNumber as number)
          : null;
  }

  const [row] = await db
    .update(projectWarnings)
    .set(patch)
    .where(eq(projectWarnings.id, warningId))
    .returning(warningCols);
  return c.json(row);
});

warningRoutes.delete("/:projectId/warnings/:warningId", async (c) => {
  const projectId = c.req.param("projectId");
  const warningId = c.req.param("warningId");
  await db
    .delete(projectWarnings)
    .where(
      and(
        eq(projectWarnings.projectId, projectId),
        eq(projectWarnings.id, warningId)
      )
    );
  return c.json({ ok: true });
});
