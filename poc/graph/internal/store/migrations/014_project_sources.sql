BEGIN;

CREATE TABLE IF NOT EXISTS project_sources (
    id              BIGSERIAL PRIMARY KEY,
    project_id      TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
    source_type     TEXT NOT NULL DEFAULT 'local_files',
    name            TEXT NOT NULL DEFAULT '',
    base_path       TEXT NOT NULL DEFAULT '',
    document_count  INT NOT NULL DEFAULT 0,
    crawled_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_project_sources_project ON project_sources(project_id);

COMMIT;
