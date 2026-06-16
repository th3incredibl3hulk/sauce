BEGIN;

-- HNSW index on embedding column for fast approximate nearest neighbor search.
-- cosine ops = cosine distance; m=16 and ef_construction=64 are good defaults
-- that scale to millions of rows.
CREATE INDEX IF NOT EXISTS idx_vectors_embedding_hnsw
  ON vectors USING hnsw (embedding vector_cosine_ops)
  WITH (m = 16, ef_construction = 64);

COMMIT;
