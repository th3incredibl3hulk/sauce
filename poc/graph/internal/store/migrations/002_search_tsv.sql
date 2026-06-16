DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'nodes' AND column_name = 'search_tsv'
  ) THEN
    ALTER TABLE nodes
      ADD COLUMN search_tsv tsvector
      GENERATED ALWAYS AS (
        to_tsvector('english',
          coalesce(properties->>'name', '') || ' ' ||
          coalesce(properties->>'definition', ''))
      ) STORED;
  END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_nodes_search_tsv ON nodes USING GIN (search_tsv);
