import { Hono } from "hono";
import { db } from "../db/index.js";
import { documents } from "../db/schema.js";
import { eq } from "drizzle-orm";

export const documentRoutes = new Hono();

// List all documents
documentRoutes.get("/", async (c) => {
  const docs = await db
    .select({
      id: documents.id,
      filename: documents.filename,
      originalName: documents.originalName,
      mimeType: documents.mimeType,
      sizeBytes: documents.sizeBytes,
      createdAt: documents.createdAt,
      sourceId: documents.sourceId,
      sourceDocumentId: documents.sourceDocumentId,
    })
    .from(documents)
    .orderBy(documents.createdAt);
  return c.json(docs);
});

// Get one document including its text content
documentRoutes.get("/:id", async (c) => {
  const id = c.req.param("id");
  const [doc] = await db
    .select()
    .from(documents)
    .where(eq(documents.id, id))
    .limit(1);
  if (!doc) return c.json({ error: "Not found" }, 404);
  return c.json(doc);
});

// Upload documents (multipart). Clients should upload one file per request
// to keep server memory bounded; the route still accepts batches for convenience.
documentRoutes.post("/upload", async (c) => {
  const body = await c.req.parseBody({ all: true });
  const files = Array.isArray(body["files"]) ? body["files"] : [body["files"]];

  const actualFiles = files.filter((f): f is File => f instanceof File);
  const totalBytes = actualFiles.reduce((sum, f) => sum + f.size, 0);
  console.log(`[upload] received ${actualFiles.length} files (${totalBytes} bytes total)`);

  const uploaded = [];
  const errors: { name: string; error: string }[] = [];
  for (const file of actualFiles) {
    try {
      const content = await file.text();
      const [doc] = await db
        .insert(documents)
        .values({
          filename: file.name.replace(/[^\w.\-]/g, "_"),
          originalName: file.name,
          mimeType: file.type || "text/markdown",
          sizeBytes: file.size,
          content,
        })
        .returning();
      uploaded.push(doc);
      console.log(`[upload] stored ${file.name} (${file.size} bytes) as ${doc.id}`);
    } catch (err) {
      const message = err instanceof Error ? err.message : String(err);
      console.error(`[upload] failed for ${file.name}:`, message);
      errors.push({ name: file.name, error: message });
    }
  }

  if (uploaded.length === 0 && errors.length > 0) {
    return c.json({ error: "All uploads failed", errors }, 500);
  }
  return c.json(uploaded, 201);
});

// Delete a document
documentRoutes.delete("/:id", async (c) => {
  const id = c.req.param("id");
  await db.delete(documents).where(eq(documents.id, id));
  console.log(`[documents] deleted ${id}`);
  return c.json({ ok: true });
});
