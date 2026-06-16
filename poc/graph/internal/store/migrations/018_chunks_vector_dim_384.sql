-- WARNING: This migration intentionally NULLs ALL existing embeddings in
-- chunks, clusters, and facts tables. This is required because the embedding
-- dimension changes from 1536 to 384 and Postgres cannot cast between
-- different vector sizes.
--
-- After running, a full re-embed is needed via the ontologist pipeline to
-- regenerate embeddings at the new dimension.
--
-- Resize vector columns in ingestion tables from 1536 to 384
-- to match the embedding sidecar's actual output dimension.

BEGIN;

-- chunks.embedding
UPDATE chunks SET embedding = NULL WHERE embedding IS NOT NULL;
ALTER TABLE chunks ALTER COLUMN embedding TYPE vector(384);

-- clusters.centroid
UPDATE clusters SET centroid = NULL WHERE centroid IS NOT NULL;
ALTER TABLE clusters ALTER COLUMN centroid TYPE vector(384);

-- facts.embedding
UPDATE facts SET embedding = NULL WHERE embedding IS NOT NULL;
ALTER TABLE facts ALTER COLUMN embedding TYPE vector(384);

COMMIT;
