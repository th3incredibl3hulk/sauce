import { Hono } from "hono";
import { eq } from "drizzle-orm";
import { db } from "../db/index.js";
import { sourceImportJobs } from "../db/schema.js";

export const sourceJobRoutes = new Hono();

sourceJobRoutes.get("/:jobId", async (c) => {
  const jobId = c.req.param("jobId");
  const [row] = await db
    .select()
    .from(sourceImportJobs)
    .where(eq(sourceImportJobs.id, jobId));
  if (!row) return c.json({ error: "Not found" }, 404);
  return c.json(row);
});

sourceJobRoutes.post("/:jobId/cancel", async (c) => {
  const jobId = c.req.param("jobId");
  const [row] = await db
    .update(sourceImportJobs)
    .set({ cancelRequested: true })
    .where(eq(sourceImportJobs.id, jobId))
    .returning();
  if (!row) return c.json({ error: "Not found" }, 404);
  return c.json({ ok: true });
});
