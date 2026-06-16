-- Add pre-computed layout positions for server-side graph rendering.
-- Populated by the layout engine after ontology build; queried by the
-- viewport API to return only the nodes visible at a given zoom+bbox.

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'nodes' AND column_name = 'layout_x'
  ) THEN
    ALTER TABLE nodes
      ADD COLUMN layout_x DOUBLE PRECISION,
      ADD COLUMN layout_y DOUBLE PRECISION;
  END IF;
END $$;

-- Composite index for bounding-box queries:
--   WHERE project_id = $1 AND layout_x BETWEEN $2 AND $3 AND layout_y BETWEEN $4 AND $5
CREATE INDEX IF NOT EXISTS idx_nodes_layout ON nodes (project_id, layout_x, layout_y)
    WHERE layout_x IS NOT NULL;
