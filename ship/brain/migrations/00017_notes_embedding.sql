-- +goose Up
-- Embedding vector for concept notes. Dimension 384 matches all-MiniLM-L6-v2.
ALTER TABLE notes ADD COLUMN embedding vector(384);
CREATE INDEX notes_embedding_idx ON notes USING ivfflat (embedding vector_cosine_ops) WITH (lists = 100);

-- +goose Down
DROP INDEX IF EXISTS notes_embedding_idx;
ALTER TABLE notes DROP COLUMN IF EXISTS embedding;
