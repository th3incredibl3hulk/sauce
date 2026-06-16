-- Resize vector columns from 768 to 384 to match the default "fast" embedding model.
-- Clears any existing embeddings since dimension cast isn't possible.

BEGIN;

-- Drop HNSW index first.
DROP INDEX IF EXISTS idx_vectors_embedding_hnsw;

-- Clear stale embeddings then resize.
UPDATE vectors SET embedding = NULL WHERE embedding IS NOT NULL;
ALTER TABLE vectors ALTER COLUMN embedding TYPE vector(384);

-- Recreate HNSW index.
CREATE INDEX IF NOT EXISTS idx_vectors_embedding_hnsw
  ON vectors USING hnsw (embedding vector_cosine_ops)
  WITH (m = 16, ef_construction = 64);

COMMIT;

-- Note: chunks, clusters, and facts tables are created by 004_ingestion_pipeline.sql.
-- Only the vectors table embedding column is resized here.
