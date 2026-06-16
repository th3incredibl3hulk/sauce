-- +goose Up
-- +goose NO TRANSACTION
CREATE INDEX CONCURRENTLY IF NOT EXISTS edges_to_note_idx ON edges(to_note);

-- +goose Down
DROP INDEX IF EXISTS edges_to_note_idx;
