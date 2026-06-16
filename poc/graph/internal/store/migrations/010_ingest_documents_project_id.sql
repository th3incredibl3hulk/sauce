BEGIN;

-- Add project_id to ingest_documents so documents are scoped per-project.
ALTER TABLE ingest_documents ADD COLUMN IF NOT EXISTS project_id TEXT;

-- Replace the old UNIQUE(source, path) with per-project partial indexes
-- so the same source/path can be ingested into different projects.
ALTER TABLE ingest_documents DROP CONSTRAINT IF EXISTS ingest_documents_source_path_key;

CREATE UNIQUE INDEX IF NOT EXISTS ingest_documents_src_path_proj
    ON ingest_documents(source, path, project_id)
    WHERE project_id IS NOT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS ingest_documents_src_path_global
    ON ingest_documents(source, path)
    WHERE project_id IS NULL;

CREATE INDEX IF NOT EXISTS idx_ingest_documents_project
    ON ingest_documents(project_id);

COMMIT;
