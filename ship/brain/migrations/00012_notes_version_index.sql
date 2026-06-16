-- +goose NO TRANSACTION

-- +goose Up
-- Index on notes.version supports future reporting queries; avoids seq-scan
-- on the notes table when filtering or ordering by version.
CREATE INDEX CONCURRENTLY IF NOT EXISTS idx_notes_version ON notes (version);

-- +goose Down
DROP INDEX CONCURRENTLY IF EXISTS idx_notes_version;
