BEGIN;

CREATE UNIQUE INDEX IF NOT EXISTS idx_project_sources_unique
    ON project_sources(project_id, source_type, name);

COMMIT;
