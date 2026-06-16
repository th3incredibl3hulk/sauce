import { sql } from "drizzle-orm";
import { createHash } from "node:crypto";
import { db } from "./index.js";

function sha256Hex(input: string): string {
  return createHash("sha256").update(input ?? "", "utf8").digest("hex");
}

// Idempotent bootstrap for the KB versioning system. Runs on every startup.
//
// Responsibilities:
//   1. Backfill `documents.content_hash` (sha256) where null.
//   2. Ensure a partial unique index enforcing "one draft per project".
//   3. For each existing project with kb items but no version row, create a
//      `v1` published version, point `projects.default_version_id` at it, and
//      backfill `project_kb_items.version_id`.
//   4. Once every row has a version_id, flip the column to NOT NULL.
export async function ensureKbVersions() {
  // 1. Backfill content_hash for pre-existing documents. Done in JS to avoid
  // requiring the pgcrypto extension.
  const missing = (await db.execute<{ id: string; content: string }>(sql`
    SELECT id, content FROM documents WHERE content_hash IS NULL
  `)) as unknown as { id: string; content: string }[];
  for (const row of missing) {
    const hash = sha256Hex(row.content ?? "");
    await db.execute(sql`
      UPDATE documents SET content_hash = ${hash} WHERE id = ${row.id}
    `);
  }

  // 2. Partial unique index: at most one draft per project.
  await db.execute(sql`
    CREATE UNIQUE INDEX IF NOT EXISTS project_kb_versions_one_draft_per_project
    ON project_kb_versions (project_id)
    WHERE status = 'draft'
  `);

  // 3. Backfill v1 versions for projects that don't have one yet.
  // We identify projects that already have kb items but no corresponding
  // version row. Projects with zero items get a version on first write.
  await db.execute(sql`
    WITH needs_version AS (
      SELECT DISTINCT p.id AS project_id
      FROM projects p
      LEFT JOIN project_kb_versions v ON v.project_id = p.id
      WHERE v.id IS NULL
        AND EXISTS (
          SELECT 1 FROM project_kb_items ki WHERE ki.project_id = p.id
        )
    ),
    inserted AS (
      INSERT INTO project_kb_versions (project_id, label, status, published_at)
      SELECT project_id, 'v1', 'published', now() FROM needs_version
      RETURNING id, project_id
    )
    UPDATE projects
    SET default_version_id = inserted.id
    FROM inserted
    WHERE projects.id = inserted.project_id
      AND projects.default_version_id IS NULL
  `);

  // Backfill version_id on orphan kb items by joining to each project's
  // published v1 version (the one we just created, or any existing one).
  await db.execute(sql`
    UPDATE project_kb_items ki
    SET version_id = v.id
    FROM project_kb_versions v
    WHERE ki.version_id IS NULL
      AND v.project_id = ki.project_id
      AND v.status = 'published'
  `);

  // 4. If every row has a version_id, we can safely enforce NOT NULL.
  const rows = (await db.execute<{ missing: string }>(sql`
    SELECT count(*)::text AS missing FROM project_kb_items WHERE version_id IS NULL
  `)) as unknown as { missing: string }[];
  if (rows[0] && Number(rows[0].missing) === 0) {
    await db.execute(sql`
      ALTER TABLE project_kb_items ALTER COLUMN version_id SET NOT NULL
    `);
  }

  console.log("[db] kb versions bootstrap complete");
}
