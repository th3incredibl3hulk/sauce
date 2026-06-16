import { Hono } from "hono";
import { and, desc, eq, isNull, sql } from "drizzle-orm";
import matter from "gray-matter";
import { db } from "../db/index.js";
import {
  skills,
  skillVersions,
  skillFiles,
  projects,
} from "../db/schema.js";

export const skillRoutes = new Hono();

const SKILL_FILE = "SKILL.md";
const TEXT_MIME_PREFIXES = ["text/", "application/json", "application/xml"];

function isTextMime(mime: string): boolean {
  return TEXT_MIME_PREFIXES.some((p) => mime.startsWith(p));
}

function sanitizePath(p: string): string {
  // Remove leading slashes, collapse ..
  const parts = p.split("/").filter((s) => s && s !== "." && s !== "..");
  return parts.join("/");
}

function slugify(s: string): string {
  return s
    .toLowerCase()
    .replace(/[^a-z0-9-]+/g, "-")
    .replace(/^-+|-+$/g, "")
    .slice(0, 64);
}

function seedSkillMd(frontmatter: Record<string, unknown>, body: string): string {
  return matter.stringify(body, frontmatter);
}

// Parse a SKILL.md file's frontmatter and return it + rejects if name/description missing.
function parseSkillFrontmatter(content: string): {
  data: Record<string, unknown>;
  error?: string;
} {
  try {
    const parsed = matter(content);
    const data = parsed.data as Record<string, unknown>;
    if (!data.name || typeof data.name !== "string") {
      return { data, error: "SKILL.md frontmatter must include a string `name`" };
    }
    if (!data.description || typeof data.description !== "string") {
      return { data, error: "SKILL.md frontmatter must include a string `description`" };
    }
    return { data };
  } catch (e) {
    return { data: {}, error: `Failed to parse frontmatter: ${(e as Error).message}` };
  }
}

// --------- Skills list / CRUD ----------

// List with filters ?q= ?scope=generic|project|all ?projectId=
skillRoutes.get("/", async (c) => {
  const q = c.req.query("q")?.trim() ?? "";
  const scope = c.req.query("scope") ?? "all";
  const projectId = c.req.query("projectId");

  const conds = [] as ReturnType<typeof eq>[];
  if (scope === "generic") conds.push(isNull(skills.projectId) as never);
  if (scope === "project" && !projectId) {
    // any project-scoped
    // drizzle: IS NOT NULL
  }
  if (projectId) conds.push(eq(skills.projectId, projectId));

  if (q) {
    const rows = (await db.execute<{
      id: string;
      name: string;
      display_name: string;
      description: string;
      project_id: string | null;
      latest_published_version_id: string | null;
      current_version_id: string | null;
      updated_at: Date;
      score: number;
    }>(sql`
      SELECT s.id, s.name, s.display_name, s.description, s.project_id,
             s.latest_published_version_id, s.current_version_id, s.updated_at,
             ts_rank_cd(s.tsv, q) AS score
      FROM skills s, plainto_tsquery('english', ${q}) q
      WHERE s.tsv @@ q
        ${projectId ? sql`AND s.project_id = ${projectId}` : sql``}
        ${scope === "generic" ? sql`AND s.project_id IS NULL` : sql``}
        ${scope === "project" && !projectId ? sql`AND s.project_id IS NOT NULL` : sql``}
      ORDER BY score DESC
      LIMIT 100
    `)) as unknown as Array<{
      id: string;
      name: string;
      display_name: string;
      description: string;
      project_id: string | null;
      latest_published_version_id: string | null;
      current_version_id: string | null;
      updated_at: Date;
      score: number;
    }>;
    return c.json(
      rows.map((r) => ({
        id: r.id,
        name: r.name,
        displayName: r.display_name,
        description: r.description,
        projectId: r.project_id,
        latestPublishedVersionId: r.latest_published_version_id,
        currentVersionId: r.current_version_id,
        updatedAt: r.updated_at,
        score: Number(r.score),
      }))
    );
  }

  let where;
  if (scope === "generic") where = isNull(skills.projectId);
  else if (scope === "project" && !projectId)
    where = sql`${skills.projectId} IS NOT NULL`;
  else if (projectId) where = eq(skills.projectId, projectId);

  const rows = await db
    .select({
      id: skills.id,
      name: skills.name,
      displayName: skills.displayName,
      description: skills.description,
      projectId: skills.projectId,
      latestPublishedVersionId: skills.latestPublishedVersionId,
      currentVersionId: skills.currentVersionId,
      updatedAt: skills.updatedAt,
    })
    .from(skills)
    .where(where as never)
    .orderBy(desc(skills.updatedAt));
  return c.json(rows);
});

// Create skill + initial draft version + seed SKILL.md
skillRoutes.post("/", async (c) => {
  const body = await c.req.json<{
    name?: string;
    displayName: string;
    description: string;
    projectId?: string | null;
    version?: string;
  }>();
  const displayName = body.displayName?.trim();
  const description = body.description?.trim();
  if (!displayName) return c.json({ error: "displayName required" }, 400);
  if (!description) return c.json({ error: "description required" }, 400);
  const name = slugify(body.name?.trim() || displayName);
  if (!name) return c.json({ error: "could not derive a valid skill slug" }, 400);

  // Optional project binding
  if (body.projectId) {
    const [p] = await db
      .select({ id: projects.id })
      .from(projects)
      .where(eq(projects.id, body.projectId));
    if (!p) return c.json({ error: "project not found" }, 404);
  }

  const existing = await db.select({ id: skills.id }).from(skills).where(eq(skills.name, name));
  if (existing.length > 0) return c.json({ error: "skill name already exists" }, 409);

  const frontmatter = { name, description };
  const [skill] = await db
    .insert(skills)
    .values({
      name,
      displayName,
      description,
      projectId: body.projectId ?? null,
      frontmatter,
    })
    .returning();

  const [version] = await db
    .insert(skillVersions)
    .values({
      skillId: skill.id,
      version: body.version?.trim() || "0.1.0",
      status: "draft",
      frontmatter,
    })
    .returning();

  const skillMd = seedSkillMd(frontmatter, "\nDescribe what this skill does and when Claude should use it.\n");
  await db.insert(skillFiles).values({
    versionId: version.id,
    path: SKILL_FILE,
    content: skillMd,
    mimeType: "text/markdown",
    sizeBytes: Buffer.byteLength(skillMd, "utf8"),
  });

  await db
    .update(skills)
    .set({ currentVersionId: version.id, updatedAt: new Date() })
    .where(eq(skills.id, skill.id));

  return c.json({ ...skill, currentVersionId: version.id }, 201);
});

skillRoutes.get("/:id", async (c) => {
  const id = c.req.param("id");
  const [skill] = await db.select().from(skills).where(eq(skills.id, id));
  if (!skill) return c.json({ error: "not found" }, 404);
  const versions = await db
    .select({
      id: skillVersions.id,
      version: skillVersions.version,
      status: skillVersions.status,
      publishedAt: skillVersions.publishedAt,
      createdAt: skillVersions.createdAt,
      updatedAt: skillVersions.updatedAt,
    })
    .from(skillVersions)
    .where(eq(skillVersions.skillId, id))
    .orderBy(desc(skillVersions.createdAt));
  return c.json({ ...skill, versions });
});

skillRoutes.patch("/:id", async (c) => {
  const id = c.req.param("id");
  const body = await c.req.json<{
    displayName?: string;
    description?: string;
    projectId?: string | null;
  }>();
  const patch: Record<string, unknown> = { updatedAt: new Date() };
  if (body.displayName !== undefined) patch.displayName = body.displayName.trim();
  if (body.description !== undefined) patch.description = body.description.trim();
  if (body.projectId !== undefined) patch.projectId = body.projectId;
  const [row] = await db.update(skills).set(patch).where(eq(skills.id, id)).returning();
  if (!row) return c.json({ error: "not found" }, 404);
  return c.json(row);
});

skillRoutes.delete("/:id", async (c) => {
  const id = c.req.param("id");
  await db.delete(skills).where(eq(skills.id, id));
  return c.json({ ok: true });
});

// --------- Versions ----------

skillRoutes.get("/:id/versions/:versionId", async (c) => {
  const skillId = c.req.param("id");
  const versionId = c.req.param("versionId");
  const [version] = await db
    .select()
    .from(skillVersions)
    .where(and(eq(skillVersions.skillId, skillId), eq(skillVersions.id, versionId)));
  if (!version) return c.json({ error: "not found" }, 404);

  const files = await db
    .select({
      id: skillFiles.id,
      path: skillFiles.path,
      mimeType: skillFiles.mimeType,
      sizeBytes: skillFiles.sizeBytes,
      updatedAt: skillFiles.updatedAt,
    })
    .from(skillFiles)
    .where(eq(skillFiles.versionId, versionId))
    .orderBy(skillFiles.path);
  return c.json({ ...version, files });
});

// Create new draft version (copies files from sourceVersionId or current draft)
skillRoutes.post("/:id/versions", async (c) => {
  const skillId = c.req.param("id");
  const body = await c.req.json<{ version: string; sourceVersionId?: string }>();
  const version = body.version?.trim();
  if (!version) return c.json({ error: "version required" }, 400);

  const [skill] = await db.select().from(skills).where(eq(skills.id, skillId));
  if (!skill) return c.json({ error: "not found" }, 404);

  const sourceId =
    body.sourceVersionId ??
    skill.latestPublishedVersionId ??
    skill.currentVersionId ??
    null;

  const [source] = sourceId
    ? await db.select().from(skillVersions).where(eq(skillVersions.id, sourceId))
    : [null];

  const [newVersion] = await db
    .insert(skillVersions)
    .values({
      skillId,
      version,
      status: "draft",
      frontmatter: source?.frontmatter ?? skill.frontmatter,
    })
    .returning();

  if (sourceId) {
    const sourceFiles = await db
      .select()
      .from(skillFiles)
      .where(eq(skillFiles.versionId, sourceId));
    if (sourceFiles.length > 0) {
      await db.insert(skillFiles).values(
        sourceFiles.map((f) => ({
          versionId: newVersion.id,
          path: f.path,
          content: f.content,
          binaryContent: f.binaryContent,
          mimeType: f.mimeType,
          sizeBytes: f.sizeBytes,
        }))
      );
    }
  }

  await db
    .update(skills)
    .set({ currentVersionId: newVersion.id, updatedAt: new Date() })
    .where(eq(skills.id, skillId));

  return c.json(newVersion, 201);
});

// Update version status (publish / unpublish) or rename version string
skillRoutes.patch("/:id/versions/:versionId", async (c) => {
  const skillId = c.req.param("id");
  const versionId = c.req.param("versionId");
  const body = await c.req.json<{ status?: "draft" | "published"; version?: string }>();

  const [existing] = await db
    .select()
    .from(skillVersions)
    .where(and(eq(skillVersions.skillId, skillId), eq(skillVersions.id, versionId)));
  if (!existing) return c.json({ error: "not found" }, 404);

  const patch: Record<string, unknown> = { updatedAt: new Date() };
  if (body.version !== undefined) patch.version = body.version.trim();
  if (body.status !== undefined) {
    patch.status = body.status;
    patch.publishedAt = body.status === "published" ? new Date() : null;
  }

  const [updated] = await db
    .update(skillVersions)
    .set(patch)
    .where(eq(skillVersions.id, versionId))
    .returning();

  if (body.status === "published") {
    // Mark skill's latest published
    await db
      .update(skills)
      .set({ latestPublishedVersionId: versionId, updatedAt: new Date() })
      .where(eq(skills.id, skillId));
  } else if (body.status === "draft") {
    // If this version was the latest published, recompute
    const [skill] = await db.select().from(skills).where(eq(skills.id, skillId));
    if (skill?.latestPublishedVersionId === versionId) {
      const [newest] = await db
        .select()
        .from(skillVersions)
        .where(and(eq(skillVersions.skillId, skillId), eq(skillVersions.status, "published")))
        .orderBy(desc(skillVersions.publishedAt))
        .limit(1);
      await db
        .update(skills)
        .set({
          latestPublishedVersionId: newest?.id ?? null,
          updatedAt: new Date(),
        })
        .where(eq(skills.id, skillId));
    }
  }

  return c.json(updated);
});

// --------- Files ----------

async function assertVersionEditable(skillId: string, versionId: string) {
  const [v] = await db
    .select()
    .from(skillVersions)
    .where(and(eq(skillVersions.skillId, skillId), eq(skillVersions.id, versionId)));
  if (!v) return { error: "version not found", code: 404 as const };
  if (v.status === "published") return { error: "version is published; create a new draft", code: 409 as const };
  return { version: v };
}

// Read a single file's content
skillRoutes.get("/:id/versions/:versionId/files/*", async (c) => {
  const skillId = c.req.param("id");
  const versionId = c.req.param("versionId");
  const path = sanitizePath(
    c.req.path.split(`/versions/${versionId}/files/`)[1] ?? ""
  );
  if (!path) return c.json({ error: "path required" }, 400);

  const [v] = await db
    .select({ id: skillVersions.id })
    .from(skillVersions)
    .where(and(eq(skillVersions.skillId, skillId), eq(skillVersions.id, versionId)));
  if (!v) return c.json({ error: "version not found" }, 404);

  const [file] = await db
    .select()
    .from(skillFiles)
    .where(and(eq(skillFiles.versionId, versionId), eq(skillFiles.path, path)));
  if (!file) return c.json({ error: "not found" }, 404);
  return c.json(file);
});

// Create or update a file (JSON body: { content, mimeType? })
skillRoutes.put("/:id/versions/:versionId/files/*", async (c) => {
  const skillId = c.req.param("id");
  const versionId = c.req.param("versionId");
  const path = sanitizePath(
    c.req.path.split(`/versions/${versionId}/files/`)[1] ?? ""
  );
  if (!path) return c.json({ error: "path required" }, 400);

  const check = await assertVersionEditable(skillId, versionId);
  if ("error" in check) return c.json({ error: check.error }, check.code);

  const body = await c.req.json<{ content: string; mimeType?: string }>();
  const mimeType = body.mimeType ?? (path.endsWith(".md") ? "text/markdown" : "text/plain");
  const sizeBytes = Buffer.byteLength(body.content ?? "", "utf8");

  const [existing] = await db
    .select()
    .from(skillFiles)
    .where(and(eq(skillFiles.versionId, versionId), eq(skillFiles.path, path)));

  let row;
  if (existing) {
    [row] = await db
      .update(skillFiles)
      .set({
        content: body.content,
        binaryContent: null,
        mimeType,
        sizeBytes,
        updatedAt: new Date(),
      })
      .where(eq(skillFiles.id, existing.id))
      .returning();
  } else {
    [row] = await db
      .insert(skillFiles)
      .values({
        versionId,
        path,
        content: body.content,
        mimeType,
        sizeBytes,
      })
      .returning();
  }

  // If SKILL.md, parse frontmatter and mirror into version + (if current) skill
  if (path === SKILL_FILE) {
    const { data, error } = parseSkillFrontmatter(body.content);
    if (error) return c.json({ error }, 400);
    await db
      .update(skillVersions)
      .set({ frontmatter: data, updatedAt: new Date() })
      .where(eq(skillVersions.id, versionId));
    const [skill] = await db.select().from(skills).where(eq(skills.id, skillId));
    if (skill?.currentVersionId === versionId) {
      await db
        .update(skills)
        .set({
          frontmatter: data,
          description: (data.description as string) ?? skill.description,
          updatedAt: new Date(),
        })
        .where(eq(skills.id, skillId));
    }
  }

  return c.json(row, existing ? 200 : 201);
});

skillRoutes.delete("/:id/versions/:versionId/files/*", async (c) => {
  const skillId = c.req.param("id");
  const versionId = c.req.param("versionId");
  const path = sanitizePath(
    c.req.path.split(`/versions/${versionId}/files/`)[1] ?? ""
  );
  if (!path) return c.json({ error: "path required" }, 400);

  const check = await assertVersionEditable(skillId, versionId);
  if ("error" in check) return c.json({ error: check.error }, check.code);

  await db
    .delete(skillFiles)
    .where(and(eq(skillFiles.versionId, versionId), eq(skillFiles.path, path)));
  return c.json({ ok: true });
});

// Multipart upload — supports folder upload. Form fields:
//   files[]: File with optional webkitRelativePath-style field "paths" (one per file, same order)
//   folderPath?: virtual prefix to prepend
skillRoutes.post("/:id/versions/:versionId/upload", async (c) => {
  const skillId = c.req.param("id");
  const versionId = c.req.param("versionId");
  const check = await assertVersionEditable(skillId, versionId);
  if ("error" in check) return c.json({ error: check.error }, check.code);

  const body = await c.req.parseBody({ all: true });
  const files = Array.isArray(body["files"]) ? body["files"] : [body["files"]];
  const rawPaths = Array.isArray(body["paths"]) ? body["paths"] : [body["paths"]];
  const folderPathRaw = body["folderPath"];
  const folderPath =
    typeof folderPathRaw === "string" && folderPathRaw.length > 0
      ? sanitizePath(folderPathRaw)
      : null;

  const actualFiles = files.filter((f): f is File => f instanceof File);
  const created: unknown[] = [];

  for (let i = 0; i < actualFiles.length; i++) {
    const file = actualFiles[i];
    const rawPath = typeof rawPaths[i] === "string" ? (rawPaths[i] as string) : file.name;
    const rel = sanitizePath(rawPath);
    const fullPath = folderPath ? `${folderPath}/${rel}` : rel;
    const mime = file.type || (fullPath.endsWith(".md") ? "text/markdown" : "application/octet-stream");
    const isText = isTextMime(mime);

    let content: string | null = null;
    let binaryContent: string | null = null;
    if (isText) {
      content = await file.text();
    } else {
      const buf = Buffer.from(await file.arrayBuffer());
      binaryContent = buf.toString("base64");
    }
    const sizeBytes = file.size;

    const [existing] = await db
      .select()
      .from(skillFiles)
      .where(and(eq(skillFiles.versionId, versionId), eq(skillFiles.path, fullPath)));

    let row;
    if (existing) {
      [row] = await db
        .update(skillFiles)
        .set({
          content,
          binaryContent,
          mimeType: mime,
          sizeBytes,
          updatedAt: new Date(),
        })
        .where(eq(skillFiles.id, existing.id))
        .returning();
    } else {
      [row] = await db
        .insert(skillFiles)
        .values({
          versionId,
          path: fullPath,
          content,
          binaryContent,
          mimeType: mime,
          sizeBytes,
        })
        .returning();
    }

    if (fullPath === SKILL_FILE && content) {
      const { data, error } = parseSkillFrontmatter(content);
      if (!error) {
        await db
          .update(skillVersions)
          .set({ frontmatter: data, updatedAt: new Date() })
          .where(eq(skillVersions.id, versionId));
        const [skill] = await db.select().from(skills).where(eq(skills.id, skillId));
        if (skill?.currentVersionId === versionId) {
          await db
            .update(skills)
            .set({
              frontmatter: data,
              description: (data.description as string) ?? skill.description,
              updatedAt: new Date(),
            })
            .where(eq(skills.id, skillId));
        }
      }
    }

    created.push({
      id: row.id,
      path: row.path,
      mimeType: row.mimeType,
      sizeBytes: row.sizeBytes,
    });
  }

  return c.json(created, 201);
});
