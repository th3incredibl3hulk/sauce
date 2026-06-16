-- +goose Up
-- GIN index for efficient alias-membership queries ($alias = ANY(n.aliases)).
CREATE INDEX IF NOT EXISTS idx_notes_aliases_gin
    ON notes USING GIN (aliases);

-- Composite index for the canonical list query sort (project_id + created_at DESC).
CREATE INDEX IF NOT EXISTS idx_notes_project_created
    ON notes (project_id, created_at DESC);

-- +goose Down
DROP INDEX IF EXISTS idx_notes_project_created;
DROP INDEX IF EXISTS idx_notes_aliases_gin;
