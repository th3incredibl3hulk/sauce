import { sql } from "drizzle-orm";
import { db } from "./index.js";

// Adds a generated tsvector column + GIN index on documents.content for BM25-style search.
// Idempotent: safe to run on every startup. Kept separate from the drizzle schema because
// drizzle-kit push does not model GENERATED columns.
export async function ensureDocumentsTsVector() {
  // Drizzle push erases the GENERATED expression on push since it doesn't model it.
  // We re-apply it here on every startup: only recreate when the column isn't generated
  // so this is a no-op in the steady state.
  const rows = (await db.execute<{ is_generated: string | null }>(sql`
    SELECT is_generated FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'documents' AND column_name = 'tsv'
  `)) as unknown as { is_generated: string | null }[];

  const isGenerated = rows[0]?.is_generated === "ALWAYS";
  if (!isGenerated) {
    await db.execute(sql`ALTER TABLE documents DROP COLUMN IF EXISTS tsv`);
    await db.execute(sql`
      ALTER TABLE documents
        ADD COLUMN tsv tsvector
        GENERATED ALWAYS AS (to_tsvector('english', coalesce(content, ''))) STORED
    `);
    console.log("[db] documents.tsv (re)created as generated column");
  }
  await db.execute(sql`
    CREATE INDEX IF NOT EXISTS documents_tsv_idx ON documents USING GIN (tsv)
  `);

  // Same pattern for project_facts.tsv, indexing the sentence text.
  const factRows = (await db.execute<{ is_generated: string | null }>(sql`
    SELECT is_generated FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'project_facts' AND column_name = 'tsv'
  `)) as unknown as { is_generated: string | null }[];

  if (factRows.length === 0) {
    // Table might not exist on first boot before drizzle-kit push — skip silently.
    return;
  }

  const factGenerated = factRows[0]?.is_generated === "ALWAYS";
  if (!factGenerated) {
    await db.execute(sql`ALTER TABLE project_facts DROP COLUMN IF EXISTS tsv`);
    await db.execute(sql`
      ALTER TABLE project_facts
        ADD COLUMN tsv tsvector
        GENERATED ALWAYS AS (to_tsvector('english', coalesce(text, ''))) STORED
    `);
    console.log("[db] project_facts.tsv (re)created as generated column");
  }
  await db.execute(sql`
    CREATE INDEX IF NOT EXISTS project_facts_tsv_idx ON project_facts USING GIN (tsv)
  `);

  // Same pattern for skills.tsv — indexes name, display_name, description, and
  // the stringified frontmatter jsonb so users can BM25-search over Skill
  // metadata (frontmatter keys like author/tags end up searchable too).
  const skillRows = (await db.execute<{ is_generated: string | null }>(sql`
    SELECT is_generated FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'skills' AND column_name = 'tsv'
  `)) as unknown as { is_generated: string | null }[];

  if (skillRows.length === 0) return;

  const skillGenerated = skillRows[0]?.is_generated === "ALWAYS";
  if (!skillGenerated) {
    await db.execute(sql`ALTER TABLE skills DROP COLUMN IF EXISTS tsv`);
    await db.execute(sql`
      ALTER TABLE skills
        ADD COLUMN tsv tsvector
        GENERATED ALWAYS AS (
          to_tsvector(
            'english',
            coalesce(name, '') || ' ' ||
            coalesce(display_name, '') || ' ' ||
            coalesce(description, '') || ' ' ||
            coalesce(frontmatter::text, '')
          )
        ) STORED
    `);
    console.log("[db] skills.tsv (re)created as generated column");
  }
  await db.execute(sql`
    CREATE INDEX IF NOT EXISTS skills_tsv_idx ON skills USING GIN (tsv)
  `);
}
