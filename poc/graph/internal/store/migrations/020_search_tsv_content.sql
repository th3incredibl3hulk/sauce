BEGIN;

-- Expand search_tsv to include document content so full-text search
-- finds keywords inside ingested documents (Slack messages, metadata, etc.).
ALTER TABLE nodes DROP COLUMN IF EXISTS search_tsv;

ALTER TABLE nodes
  ADD COLUMN search_tsv tsvector
  GENERATED ALWAYS AS (
    to_tsvector('english',
      coalesce(properties->>'name', '') || ' ' ||
      coalesce(properties->>'definition', '') || ' ' ||
      coalesce(properties->>'content', ''))
  ) STORED;

CREATE INDEX IF NOT EXISTS idx_nodes_search_tsv ON nodes USING GIN (search_tsv);

COMMIT;
